CC ?= cc
CFLAGS ?= -O2 -std=c11 -Wall -Wextra -Wpedantic
CPPFLAGS ?= -D_POSIX_C_SOURCE=200809L
LDFLAGS ?=
PREFIX ?= /usr/local

3pm: src/threepm.c src/sha256.c src/sha256.h src/registry.c src/registry.h src/remote.c src/remote.h
	$(CC) $(CPPFLAGS) $(CFLAGS) -o $@ src/threepm.c src/sha256.c src/registry.c src/remote.c $(LDFLAGS)

install: 3pm
	install -d $(DESTDIR)$(PREFIX)/bin
	install -m 755 3pm $(DESTDIR)$(PREFIX)/bin/3pm
	install -d $(DESTDIR)$(PREFIX)/share/3pm
	install -m 644 registry/sources.tsv $(DESTDIR)$(PREFIX)/share/3pm/sources.tsv

uninstall:
	rm -f $(DESTDIR)$(PREFIX)/bin/3pm $(DESTDIR)$(PREFIX)/share/3pm/sources.tsv

test: 3pm
	sh tests/test.sh

clean:
	rm -f 3pm

.PHONY: install uninstall test clean
