CC ?= cc
CFLAGS ?= -O2 -std=c11 -Wall -Wextra -Wpedantic
CPPFLAGS ?= -D_POSIX_C_SOURCE=200809L
LDFLAGS ?=
PREFIX ?= /usr/local

3pm: src/threepm.c src/sha256.c src/sha256.h
	$(CC) $(CPPFLAGS) $(CFLAGS) -o $@ src/threepm.c src/sha256.c $(LDFLAGS)

install: 3pm
	install -d $(DESTDIR)$(PREFIX)/bin
	install -m 755 3pm $(DESTDIR)$(PREFIX)/bin/3pm

uninstall:
	rm -f $(DESTDIR)$(PREFIX)/bin/3pm

test: 3pm
	sh tests/test.sh

clean:
	rm -f 3pm

.PHONY: install uninstall test clean
