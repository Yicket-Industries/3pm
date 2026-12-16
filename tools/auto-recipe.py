#!/usr/bin/env python3
"""Discover source archives, inspect build metadata and produce auditable 3PM drafts.

Never execute upstream code. The 50-source registry is the authority for source IDs;
only adapters with verified archive provenance may produce installable drafts.
"""
import argparse
import hashlib
from html.parser import HTMLParser
import io
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
from urllib.parse import quote, urlparse
from urllib.request import Request, urlopen

LIMIT = 512 * 1024 * 1024
IDENTITY = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._+-]{0,119}$")
SHA256 = re.compile(r"^[0-9a-fA-F]{64}$")
NATIVE_ADAPTERS = {"gnu-ftp", "pypi", "crates-io", "homebrew-core"}
BUILD_FILES = ("configure", "CMakeLists.txt", "meson.build", "Cargo.toml", "Makefile")
SCRIPT_DIR = Path(__file__).resolve().parent


def default_catalog():
    env = os.environ.get("THREEPM_SOURCES")
    if env:
        return Path(env)
    for path in (SCRIPT_DIR.parent / "registry" / "sources.tsv",
                 SCRIPT_DIR / "sources.tsv",
                 Path("/usr/share/3pm/sources.tsv")):
        if path.is_file():
            return path
    return SCRIPT_DIR.parent / "registry" / "sources.tsv"


DEFAULT_CATALOG = default_catalog()


class Links(HTMLParser):
    def __init__(self):
        super().__init__()
        self.links = []

    def handle_starttag(self, tag, attrs):
        if tag == "a":
            target = dict(attrs).get("href")
            if target:
                self.links.append(target)


def catalog(path):
    sources = {}
    with path.open(encoding="utf-8") as source:
        for line in source:
            if not line.strip() or line.startswith("#"):
                continue
            fields = line.rstrip("\r\n").split("\t")
            if len(fields) != 7 or fields[0] in sources:
                raise ValueError("invalid or duplicate source catalog entry")
            sources[fields[0]] = {"platform": fields[1], "kind": fields[2],
                                  "origin": fields[3], "format": fields[4],
                                  "state": fields[5], "live": fields[6]}
    return sources


def https_url(url):
    parsed = urlparse(url)
    return parsed.scheme == "https" and bool(parsed.hostname) and not parsed.username and not parsed.password


def fetch(url, limit=8_000_000):
    if not https_url(url):
        raise ValueError("non-HTTPS source rejected")
    with urlopen(Request(url, headers={"User-Agent": "3PM-metadata/0.3"}), timeout=30) as response:
        if not https_url(response.geturl()):
            raise ValueError("insecure metadata redirect")
        payload = response.read(limit + 1)
    if len(payload) > limit:
        raise ValueError("metadata size limit exceeded")
    return payload


def gnu_source(name):
    origin = f"https://ftp.gnu.org/gnu/{quote(name)}/"
    links = Links()
    links.feed(fetch(origin).decode("utf-8", errors="replace"))
    releases = []
    pat = re.compile(rf"^{re.escape(name)}-(\d+(?:\.\d+)+)\.tar\.gz$")
    for link in links.links:
        m = pat.fullmatch(link)
        if m:
            releases.append((tuple(map(int, m.group(1).split("."))), m.group(1), link))
    if not releases:
        raise ValueError("no stable GNU .tar.gz archive found")
    _, version, archive = max(releases)
    return {"name": name, "version": version, "origin": origin,
            "archive": origin + quote(archive), "sha256": None, "source": "gnu-ftp",
            "source_dependencies": [], "metadata_status": "partial"}


def pypi_source(name):
    d = json.loads(fetch(f"https://pypi.org/pypi/{quote(name)}/json", 10_000_000))
    version = str(d["info"]["version"])
    files = [v for v in d.get("urls", []) if v.get("packagetype") == "sdist"
             and str(v.get("filename", "")).endswith(".tar.gz")]
    if not files:
        raise ValueError("PyPI has no source .tar.gz for this release")
    source = files[0]
    return {"name": name, "version": version,
            "origin": f"https://pypi.org/project/{quote(name)}/",
            "archive": source["url"], "sha256": source["digests"]["sha256"],
            "source": "pypi",
            "source_dependencies": d.get("info", {}).get("requires_dist") or [],
            "metadata_status": "partial"}


def crates_source(name):
    data = json.loads(fetch(f"https://crates.io/api/v1/crates/{quote(name)}"))
    version = str(data["crate"]["newest_version"])
    dep_endpoint = f"https://crates.io/api/v1/crates/{quote(name)}/{quote(version)}/dependencies"
    dependencies = json.loads(fetch(dep_endpoint)).get("dependencies", [])
    archive = f"https://static.crates.io/crates/{quote(name)}/{quote(name)}-{quote(version)}.crate"
    selected = next((v for v in data.get("versions", []) if v.get("num") == version), {})
    return {"name": name, "version": version, "origin": f"https://crates.io/crates/{quote(name)}",
            "archive": archive, "sha256": selected.get("checksum"), "source": "crates-io",
            "source_dependencies": [
                {"name": d.get("crate_id"), "requirement": d.get("req"),
                 "kind": d.get("kind"), "optional": d.get("optional"),
                 "target": d.get("target")}
                for d in dependencies], "metadata_status": "partial"}


def homebrew_source(name):
    data = json.loads(fetch(f"https://formulae.brew.sh/api/formula/{quote(name)}.json"))
    stable = data.get("urls", {}).get("stable", {})
    url = stable.get("url")
    digest = stable.get("checksum")
    if not url or not digest or not SHA256.fullmatch(digest):
        raise ValueError("Homebrew formula has no pinned stable source tarball")
    if not url.endswith((".tar.gz", ".tgz")):
        raise ValueError("Homebrew archive format not yet supported")
    return {"name": name, "version": str(data["versions"]["stable"]),
            "origin": data.get("homepage") or f"https://formulae.brew.sh/formula/{quote(name)}",
            "archive": url, "sha256": digest, "source": "homebrew-core",
            "source_dependencies": data.get("dependencies", []),
            "build_dependencies": data.get("build_dependencies", []),
            "metadata_status": "partial"}


ADAPTERS = {"gnu-ftp": gnu_source, "pypi": pypi_source,
            "crates-io": crates_source, "homebrew-core": homebrew_source}


def download(url, destination, expected):
    if not https_url(url):
        raise ValueError("source URL must be HTTPS")
    if expected is not None and not SHA256.fullmatch(expected):
        raise ValueError("invalid upstream source SHA-256")
    dest_dir = destination.parent
    dest_dir.mkdir(parents=True, exist_ok=True)
    digest = hashlib.sha256()
    count = 0
    with tempfile.NamedTemporaryFile(dir=dest_dir, prefix=".threepm-", delete=False) as temp:
        temp_path = Path(temp.name)
        try:
            with urlopen(Request(url, headers={"User-Agent": "3PM-metadata/0.3"}),
                         timeout=60) as response:
                if not https_url(response.geturl()):
                    raise ValueError("insecure archive redirect")
                while True:
                    chunk = response.read(65536)
                    if not chunk:
                        break
                    count += len(chunk)
                    if count > LIMIT:
                        raise ValueError("archive larger than 512 MiB")
                    digest.update(chunk)
                    temp.write(chunk)
            checksum = digest.hexdigest()
            if expected is not None and checksum != expected.lower():
                raise ValueError("upstream checksum mismatch")
            if destination.exists():
                raise FileExistsError(f"refusing to overwrite: {destination}")
            temp_path.replace(destination)
            return checksum
        finally:
            temp_path.unlink(missing_ok=True)


def inspect(archive):
    """Static inspection, with no tar extraction or execution."""
    candidates = {}
    indicators = []
    with tarfile.open(archive, "r:gz") as tar:
        for index, member in enumerate(tar):
            if index >= 100000:
                raise ValueError("archive has too many entries")
            raw = member.name.removeprefix("./")
            parts = raw.split("/")
            if member.issym() or member.islnk() or member.isdev():
                raise ValueError("unsupported link or device inside source archive")
            if raw.startswith("/") or any(p in (".", "..") for p in parts):
                raise ValueError("unsafe source archive member")
            if not member.isfile() or len(parts) != 2:
                continue
            filename = parts[1]
            if filename in BUILD_FILES + ("configure.ac", "configure.in", "pyproject.toml", "Cargo.lock"):
                if member.size > 2_000_000:
                    raise ValueError("build metadata exceeds inspection limit")
                stream = tar.extractfile(member)
                if stream:
                    candidates[filename] = stream.read(2_000_001).decode("utf-8", errors="replace")
    system = "manual"
    for filename, engine in (("configure", "autotools"), ("CMakeLists.txt", "cmake"),
                             ("meson.build", "meson"), ("Cargo.toml", "cargo"),
                             ("Makefile", "make")):
        if filename in candidates:
            system = engine
            break
    if "configure.ac" in candidates or "configure.in" in candidates:
        src = candidates.get("configure.ac", candidates.get("configure.in", ""))
        indicators += [f"pkg-config: {m}" for m in re.findall(
            r"PKG_CHECK_MODULES\(\s*\[?([A-Za-z0-9_]+)", src)]
        indicators += [f"library check: {m}" for m in re.findall(
            r"AC_CHECK_LIB\(\s*\[?([A-Za-z0-9_-]+)", src)]
        indicators += [f"program check: {m}" for m in re.findall(
            r"AC_PATH_PROG\(\s*\[?([A-Za-z0-9_-]+)", src)]
    if "CMakeLists.txt" in candidates:
        src = candidates["CMakeLists.txt"]
        indicators += [f"CMake find_package: {m}" for m in re.findall(
            r"find_package\(\s*([A-Za-z0-9_+-]+)", src, flags=re.I)]
    if "meson.build" in candidates:
        src = candidates["meson.build"]
        indicators += [f"Meson dependency: {m}" for m in re.findall(
            r"dependency\(\s*['\"]([^'\"]+)", src)]
    if "Cargo.toml" in candidates:
        src = candidates["Cargo.toml"]
        indicators += [f"Cargo dependency: {m}" for m in re.findall(
            r"(?m)^\s*([A-Za-z0-9_-]+)\s*=", src.split("[dependencies]", 1)[-1].split("\n[", 1)[0])]
    commands = {
        "autotools": ["./configure --prefix=$PREFIX", "make", "make install DESTDIR=$STAGE"],
        "make": ["make", "make install PREFIX=$PREFIX DESTDIR=$STAGE"],
        "cmake": ["cmake -S . -B build -DCMAKE_INSTALL_PREFIX=$PREFIX",
                  "cmake --build build", "DESTDIR=$STAGE cmake --install build"],
        "meson": ["meson setup build --prefix $PREFIX", "meson compile -C build",
                  "DESTDIR=$STAGE meson install -C build"],
        "cargo": ["cargo build --release --locked", "cargo install --path . --locked --root $PREFIX"],
        "manual": []
    }[system]
    if system == "cargo" and "Cargo.lock" not in candidates:
        indicators.append("Cargo.lock absent (current --locked installer may fail)")
    toolchain = []
    autotools = candidates.get("configure.ac", candidates.get("configure.in", ""))
    cmake = candidates.get("CMakeLists.txt", "")
    meson = candidates.get("meson.build", "")
    if "AC_PROG_CC" in autotools or system == "autotools":
        toolchain.append("C compiler (CC)")
    if "AC_PROG_CXX" in autotools or "CXX" in cmake:
        toolchain.append("C++ compiler (CXX)")
    if system == "cmake" and not toolchain:
        toolchain.append("CMake-selected compiler (language unknown)")
    if system == "meson":
        for language in ("c", "cpp", "rust", "fortran"):
            if ("\'" + language + "\'") in meson or ('"' + language + '"') in meson:
                toolchain.append(f"Meson {language} compiler")
    if system == "cargo":
        toolchain.append("Rust compiler (rustc/cargo)")
    if system == "make" and not toolchain:
        toolchain.append("Makefile-selected toolchain (not statically verified)")
    return {"system": system, "build_files": sorted(candidates),
            "toolchain": toolchain,
            "dependency_indicators": sorted(set(indicators)),
            "commands": commands}


def render(d, info, status):
    def q(x):
        return json.dumps(x, ensure_ascii=True)
    return "\n".join([
        "# GENERATED 3PM DRAFT. Unresolved dependencies are NOT empty dependencies.",
        f"# Discovery: {status}; see matching .analysis.json before installing.",
        "[package]",
        f"name = {q(d['name'])}",
        f"version = {q(d['version'])}",
        "[recipe]",
        'repository = "3pm-generated-draft"',
        "revision = 1",
        "reviewed = false",
        "[source]",
        f"repository = {q(d['source'])}",
        f"origin = {q(d['origin'])}",
        f"archive = {q(d['archive'])}",
        f"sha256 = {q(d['sha256'])}",
        "[dependencies]",
        "runtime = []",
        "build = []",
        "[build]",
        f"system = {q(info['system'])}",
        ""
    ])


def upstream_graph(root, max_nodes=10):
    """Bounded direct-dependency graph for APIs exposing machine-readable edges.

    These are upstream ecosystem edges, NOT a validated native 3PM DAG.
    Optional/conditional dependencies remain explicitly unresolved.
    """
    source = root["source"]
    if source not in ("homebrew-core", "crates-io"):
        return {"status": "unavailable", "nodes": [], "truncated": False,
                "notes": ["source does not expose a compatible native dependency graph"]}
    seeds = []
    if source == "homebrew-core":
        for name in root.get("source_dependencies", []):
            seeds.append({"name": name, "kind": "runtime"})
        for name in root.get("build_dependencies", []):
            seeds.append({"name": name, "kind": "build"})
    else:
        for dependency in root.get("source_dependencies", []):
            name = dependency.get("name")
            if name:
                seeds.append({"name": name,
                              "kind": dependency.get("kind") or "normal",
                              "requirement": dependency.get("requirement"),
                              "optional": bool(dependency.get("optional")),
                              "target": dependency.get("target")})
    nodes = []
    seen = set()
    truncated = False
    for edge in seeds:
        name = edge["name"]
        if name in seen:
            continue
        seen.add(name)
        if len(nodes) >= max_nodes:
            truncated = True
            break
        item = {"name": name, "edge": edge, "status": "unresolved"}
        if not IDENTITY.fullmatch(name):
            item["error"] = "unsupported upstream dependency identity"
        else:
            try:
                child = ADAPTERS[source](name)
                item["version_reported"] = child["version"]
                item["source"] = child["source"]
                item["status"] = "upstream metadata found; native mapping unverified"
            except (OSError, ValueError, KeyError, TypeError, TimeoutError) as exc:
                item["error"] = str(exc)[:240]
        nodes.append(item)
    return {"status": "partial", "nodes": nodes, "truncated": truncated,
            "notes": ["version ranges, features, targets and native mapping are not resolved",
                      "this graph must not drive 3PM native installation automatically"]}


def metadata_only(source, name, output, sources_path):
    """Bridge other registered sources through 3PM's existing 50 query adapters.

    Metadata-only means no source archive, dependency closure or build plan.
    """
    executable = os.environ.get("THREEPM_EXECUTABLE") or shutil.which("3pm")
    if not executable:
        local = Path.cwd() / "3pm"
        if local.is_file():
            executable = str(local)
    if not executable:
        raise ValueError("metadata-only resolver requires the compiled 3pm executable")
    command = [executable, "--sources", str(sources_path), "query", source, name]
    result = subprocess.run(command, capture_output=True, text=True, timeout=90, check=False)
    if result.returncode != 0:
        raise ValueError(f"upstream query failed: {result.stderr.strip()[:300]}")
    fields = {}
    for line in result.stdout.splitlines():
        if ": " in line:
            key, value = line.split(": ", 1)
            fields[key] = value
    if fields.get("Source") != source or fields.get("Package") != name:
        raise ValueError("source adapter returned mismatched metadata")
    output.mkdir(parents=True, exist_ok=True)
    report_path = output / (name + ".analysis.json")
    if report_path.exists():
        raise FileExistsError(f"refusing to overwrite: {report_path}")
    report = {
        "source": source, "name": name, "mode": "metadata-only",
        "upstream_result": fields, "archive": None, "sha256": None,
        "source_inspection": None, "review_required": True,
        "native_dependency_resolution": "unresolved",
        "unresolved": ["adapter did not provide verified source archive",
                       "build-system and dependencies unavailable"],
        "may_auto_install": False,
    }
    report_path.write_text(json.dumps(report, indent=2, sort_keys=True) + "\n",
                           encoding="utf-8")
    print(f"[3PM] METADATA   {report_path}")
    print("[3PM] LIMITED    version-only adapter; no executable recipe generated")
    return report


def produce(source, name, output, sources_path):
    sources = catalog(sources_path)
    if source not in sources:
        raise ValueError(f"{source} does not exist in the source registry")
    if not IDENTITY.fullmatch(name):
        raise ValueError("invalid package name")
    if source not in ADAPTERS:
        return metadata_only(source, name, output, sources_path)
    result = ADAPTERS[source](name)
    if not IDENTITY.fullmatch(result["version"]):
        raise ValueError("unsupported upstream version identifier")
    if not https_url(result["origin"]):
        raise ValueError("insecure upstream origin")
    output.mkdir(parents=True, exist_ok=True)
    recipe = output / f"{name}.toml"
    analysis = output / f"{name}.analysis.json"
    archive = output / "archives" / f"{name}-{result['version']}.tar.gz"
    if any(p.exists() for p in (recipe, analysis, archive)):
        raise FileExistsError("output already exists; refusing to overwrite")
    result["sha256"] = download(result["archive"], archive, result["sha256"])
    inspection = inspect(archive)
    graph = upstream_graph(result)
    # These upstream dependencies are evidence, not automatically compatible 3PM recipes.
    # The native resolver requires exact package identities and a validated DAG.
    native_resolved = False
    missing = ["Dependency identities/versions are not validated against 3PM's native catalog"]
    if result["source"] == "pypi":
        missing.append("Python build backend is not implemented by 3PM")
    if result["source"] == "crates-io":
        missing.append("Cargo dependency graph and Cargo.lock are not verified by 3PM")
    if inspection["system"] == "manual":
        missing.append("No supported native build system identified")
    report = {
        "source": source, "name": name, "version": result["version"],
        "archive": result["archive"], "sha256": result["sha256"],
        "upstream_sha256_provided": source in ("pypi", "homebrew-core", "crates-io"),
        "upstream_dependencies": result.get("source_dependencies", []),
        "upstream_build_dependencies": result.get("build_dependencies", []),
        "upstream_dependency_graph": graph,
        "source_inspection": inspection,
        "native_dependency_resolution": "unresolved" if not native_resolved else "resolved",
        "unresolved": missing + inspection["dependency_indicators"],
        "review_required": True,
        "may_auto_install": False
    }
    recipe.write_text(render(result, inspection, "unresolved dependencies"), encoding="utf-8")
    analysis.write_text(json.dumps(report, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    print(f"[3PM] DRAFT      {recipe}")
    print(f"[3PM] ANALYSIS   {analysis}")
    print(f"[3PM] SOURCE     {archive}")
    print(f"[3PM] ENGINE     {inspection['system']} (static inference)")
    print("[3PM] REVIEW     upstream requirements remain unresolved; no automatic install")
    return report


def self_test():
    sources = catalog(DEFAULT_CATALOG)
    assert len(sources) == 50
    assert all(s in sources for s in ADAPTERS)
    assert not https_url("http://example.test/archive.tar.gz")
    data = io.BytesIO()
    with tarfile.open(fileobj=data, mode="w:gz") as tar:
        for name, value in [("hello-1.0/configure", "#!/bin/sh\n"),
                            ("hello-1.0/configure.ac", "AC_CHECK_LIB([m], [cos])\n")]:
            payload = value.encode()
            item = tarfile.TarInfo(name)
            item.size = len(payload)
            tar.addfile(item, io.BytesIO(payload))
    with tempfile.TemporaryDirectory() as td:
        path = Path(td) / "hello.tar.gz"
        path.write_bytes(data.getvalue())
        info = inspect(path)
        assert info["system"] == "autotools"
        assert "library check: m" in info["dependency_indicators"]
    draft = render({"name":"hello","version":"1.0","source":"gnu-ftp",
                    "origin":"https://ftp.gnu.org/gnu/hello/",
                    "archive":"https://ftp.gnu.org/gnu/hello/hello-1.0.tar.gz",
                    "sha256":"a"*64}, info, "unresolved dependencies")
    assert 'system = "autotools"' in draft and "unresolved dependencies" in draft

    # Exercise the real discovery->download->inspect->draft pipeline offline.
    # No upstream code is executed and no remote network is required.
    from unittest.mock import patch

    class FakeResponse:
        def __init__(self, url, payload):
            self.url = url
            self.stream = io.BytesIO(payload)

        def __enter__(self):
            return self

        def __exit__(self, *_):
            self.stream.close()

        def geturl(self):
            return self.url

        def read(self, n=-1):
            return self.stream.read(n)

    payload = data.getvalue()
    fixture = {
        "https://ftp.gnu.org/gnu/hello/":
            b'<a href="hello-1.0.tar.gz">release</a>',
        "https://ftp.gnu.org/gnu/hello/hello-1.0.tar.gz": payload,
    }

    def mock_urlopen(request, timeout=None):
        url = request.full_url
        if url not in fixture:
            raise ValueError(f"unexpected network request: {url}")
        return FakeResponse(url, fixture[url])

    with tempfile.TemporaryDirectory() as td:
        with patch(__name__ + ".urlopen", side_effect=mock_urlopen):
            report = produce("gnu-ftp", "hello", Path(td), DEFAULT_CATALOG)
        recipe = (Path(td) / "hello.toml").read_text()
        analysis = json.loads((Path(td) / "hello.analysis.json").read_text())
        assert report["native_dependency_resolution"] == "unresolved"
        assert 'reviewed = false' in recipe
        assert analysis["source_inspection"]["system"] == "autotools"
        assert analysis["sha256"] == hashlib.sha256(payload).hexdigest()
        assert (Path(td) / "archives" / "hello-1.0.tar.gz").read_bytes() == payload
        try:
            produce("unsupported-source", "hello", Path(td), DEFAULT_CATALOG)
        except ValueError:
            pass
        else:
            raise AssertionError("unknown source was accepted")


    # Exercise upstream dependency expansion with fixture metadata and caps.
    with patch.dict(ADAPTERS, {"homebrew-core": lambda package: {
        "source": "homebrew-core", "name": package, "version": "1.2.3"
    }}):
        graph = upstream_graph({
            "source": "homebrew-core",
            "source_dependencies": ["libevent", "ncurses"],
            "build_dependencies": ["make"]
        }, max_nodes=2)
        assert len(graph["nodes"]) == 2 and graph["truncated"]
        assert all("version_reported" in n for n in graph["nodes"])
        assert graph["status"] == "partial"

    print("3PM metadata/recipe inspection tests: passed")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", nargs="?")
    parser.add_argument("package", nargs="?")
    parser.add_argument("--output-dir", default="generated")
    parser.add_argument("--sources", default=str(DEFAULT_CATALOG))
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        self_test()
        return 0
    if not args.source or not args.package:
        parser.error("SOURCE and PACKAGE are required")
    produce(args.source, args.package, Path(args.output_dir), Path(args.sources))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, KeyError, TypeError, tarfile.TarError) as exc:
        print(f"3pm draft: {exc}", file=sys.stderr)
        sys.exit(1)
