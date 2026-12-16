#!/usr/bin/env python3
"""Generate a reviewable, checksum-pinned 3PM recipe from supported upstream sources.

This tool NEVER executes source code and NEVER installs a generated recipe.
Supported adapters: GNU FTP directory listings; PyPI JSON source distributions.
"""
import argparse
import hashlib
from html.parser import HTMLParser
import io
import json
from pathlib import Path
import re
import sys
import tarfile
import tempfile
from urllib.parse import quote, urlparse
from urllib.request import Request, urlopen

LIMIT = 512 * 1024 * 1024
IDENTITY = re.compile(r"^[a-zA-Z0-9][a-zA-Z0-9._+-]{0,119}$")
VERSION = re.compile(r"^[0-9]+(?:\.[0-9]+){1,4}$")


class Links(HTMLParser):
    def __init__(self):
        super().__init__()
        self.links = []

    def handle_starttag(self, tag, attrs):
        if tag == "a":
            href = dict(attrs).get("href")
            if href:
                self.links.append(href)


def fetch(url, limit=2_000_000):
    request = Request(url, headers={"User-Agent": "3PM-recipe-draft/0.2"})
    with urlopen(request, timeout=30) as response:
        if urlparse(response.geturl()).scheme != "https":
            raise ValueError("insecure URL redirect")
        payload = response.read(limit + 1)
    if len(payload) > limit:
        raise ValueError("metadata exceeds size limit")
    return payload


def gnu_source(name):
    origin = f"https://ftp.gnu.org/gnu/{quote(name)}/"
    parser = Links()
    parser.feed(fetch(origin).decode("utf-8", errors="replace"))
    candidates = []
    pattern = re.compile(rf"^{re.escape(name)}-(\d+(?:\.\d+){{1,4}})\.tar\.gz$")
    for link in parser.links:
        match = pattern.fullmatch(link)
        if match and VERSION.fullmatch(match.group(1)):
            candidates.append((tuple(map(int, match.group(1).split("."))), match.group(1), link))
    if not candidates:
        raise ValueError("no stable .tar.gz GNU release found")
    _, version, filename = max(candidates)
    return {
        "name": name, "version": version, "origin": origin,
        "archive": origin + quote(filename), "hash": None,
        "repository": "gnu-ftp",
    }


def pypi_source(name):
    data = json.loads(fetch(f"https://pypi.org/pypi/{quote(name)}/json", 10_000_000))
    version = str(data["info"]["version"])
    if not IDENTITY.fullmatch(version):
        raise ValueError("PyPI version cannot be represented by 3PM")
    sources = [u for u in data.get("urls", []) if u.get("packagetype") == "sdist"
               and str(u.get("filename", "")).endswith(".tar.gz")]
    if not sources:
        raise ValueError("no compatible PyPI source tarball found")
    chosen = sources[0]
    return {
        "name": name, "version": version,
        "origin": f"https://pypi.org/project/{quote(name)}/",
        "archive": chosen["url"], "hash": chosen["digests"]["sha256"],
        "repository": "pypi",
    }


def download(url, destination, expected=None):
    if urlparse(url).scheme != "https":
        raise ValueError("non-HTTPS archive rejected")
    request = Request(url, headers={"User-Agent": "3PM-recipe-draft/0.2"})
    digest = hashlib.sha256()
    size = 0
    with tempfile.NamedTemporaryFile(dir=destination.parent, prefix=".download-", delete=False) as temp:
        temporary = Path(temp.name)
        try:
            with urlopen(request, timeout=30) as response:
                if urlparse(response.geturl()).scheme != "https":
                    raise ValueError("insecure archive redirect")
                while True:
                    chunk = response.read(65536)
                    if not chunk:
                        break
                    size += len(chunk)
                    if size > LIMIT:
                        raise ValueError("archive exceeds 512 MiB")
                    temp.write(chunk)
                    digest.update(chunk)
            actual = digest.hexdigest()
            if expected and actual.lower() != expected.lower():
                raise ValueError("upstream SHA-256 did not match archive")
            if destination.exists():
                raise FileExistsError(f"archive already exists: {destination}")
            temporary.replace(destination)
            return actual
        finally:
            temporary.unlink(missing_ok=True)


def detect_build(archive):
    # Inspection only. Never extract, import, or execute archive members.
    try:
        with tarfile.open(archive, mode="r:gz") as tar:
            found = set()
            for index, entry in enumerate(tar):
                if index >= 100000:
                    raise ValueError("too many source archive members")
                parts = entry.name.removeprefix("./").split("/")
                if len(parts) == 2 and entry.isfile():
                    found.add(parts[1])
    except tarfile.TarError as exc:
        raise ValueError(f"invalid gzip source tarball: {exc}") from exc
    for filename, build in (
        ("configure", "autotools"), ("CMakeLists.txt", "cmake"),
        ("meson.build", "meson"), ("Cargo.toml", "cargo"), ("Makefile", "make")
    ):
        if filename in found:
            return build
    return "manual"


def render(d, system):
    def value(text):
        return json.dumps(text, ensure_ascii=True)
    return (
        "# GENERATED DRAFT: review provenance, dependencies and build flags.\n"
        "# SHA-256 here pins the downloaded bytes; it is not a signature.\n"
        "[package]\n"
        f"name = {value(d['name'])}\n"
        f"version = {value(d['version'])}\n"
        "[recipe]\n"
        'repository = "3pm-generated-draft"\n'
        "revision = 1\n"
        "[source]\n"
        f"repository = {value(d['repository'])}\n"
        f"origin = {value(d['origin'])}\n"
        f"archive = {value(d['archive'])}\n"
        f"sha256 = {value(d['hash'])}\n"
        "[dependencies]\n"
        "runtime = []\n"
        "build = []\n"
        "[build]\n"
        f"system = {value(system)}\n"
    )


def self_test():
    p = Links()
    p.feed('<a href="make-4.4.tar.gz">a</a><a href="make-4.4.1.tar.gz">b</a>')
    assert p.links == ["make-4.4.tar.gz", "make-4.4.1.tar.gz"]
    assert IDENTITY.fullmatch("make") and not IDENTITY.fullmatch("../make")
    sample = io.BytesIO()
    with tarfile.open(fileobj=sample, mode="w:gz") as t:
        info = tarfile.TarInfo("make-1.0/configure")
        info.size = 0
        t.addfile(info, io.BytesIO())
    assert sample.getvalue()
    data = {"name": "make", "version": "1.0", "repository": "gnu-ftp",
            "origin": "https://ftp.gnu.org/gnu/make/",
            "archive": "https://ftp.gnu.org/gnu/make/make-1.0.tar.gz", "hash": "a" * 64}
    assert 'system = "autotools"' in render(data, "autotools")
    print("3PM auto-recipe tests: passed")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", nargs="?", choices=("gnu-ftp", "pypi"))
    parser.add_argument("package", nargs="?")
    parser.add_argument("--output-dir", default="generated")
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        self_test()
        return 0
    if not args.source or not args.package or not IDENTITY.fullmatch(args.package):
        parser.error("source and valid package name are required")
    dest = Path(args.output_dir)
    recipe_file = dest / (args.package + ".toml")
    if recipe_file.exists():
        parser.error(f"recipe already exists: {recipe_file}")
    d = gnu_source(args.package) if args.source == "gnu-ftp" else pypi_source(args.package)
    if not IDENTITY.fullmatch(d["version"]):
        raise ValueError("unsupported package version")
    dest.mkdir(parents=True, exist_ok=True)
    cache_dir = dest / "archives"
    cache_dir.mkdir(parents=True, exist_ok=True)
    local = cache_dir / f"{args.package}-{d['version']}.tar.gz"
    if local.exists():
        raise ValueError("archive already exists: refusing to reuse unverified bytes")
    d["hash"] = download(d["archive"], local, d["hash"])
    build = "manual" if args.source == "pypi" else detect_build(local)
    with recipe_file.open("x", encoding="utf-8") as f:
        f.write(render(d, build))
    print(f"[3PM] ARCHIVE    {local}")
    print(f"[3PM] SHA-256   {d['hash']}")
    print(f"[3PM] RECIPE    {recipe_file} (draft; review before installation)")
    print(f"[3PM] BUILD     {build} (inferred, not validated)")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, KeyError, json.JSONDecodeError) as exc:
        print(f"3pm draft: {exc}", file=sys.stderr)
        sys.exit(1)
