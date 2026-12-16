# 3PM: C11 package manager; optional ./configure-generated config.mk
-include config.mk
.DEFAULT_GOAL := all
PREFIX ?= /usr
BINDIR ?= $(PREFIX)/bin
DATADIR ?= $(PREFIX)/share
PROGRAM_PREFIX ?=
PROGRAM_SUFFIX ?=
CC ?= cc
CFLAGS ?= -O2 -std=c11 -Wall -Wextra -Wpedantic
CPPFLAGS ?= -D_POSIX_C_SOURCE=200809L
LDFLAGS ?=
LDLIBS ?=
ENABLE_TESTS ?= yes
INSTALL_STRIP ?= no
INSTALL ?= install
STRIP ?= strip
PROGRAM := $(PROGRAM_PREFIX)3pm$(PROGRAM_SUFFIX)
SOURCES := src/threepm.c src/sha256.c src/registry.c src/remote.c
HEADERS := src/sha256.h src/registry.h src/remote.h
CPPFLAGS += -DTHREEPM_DEFAULT_SOURCES=\"$(DATADIR)/3pm/sources.tsv\"

.PHONY: all build test check install install-strip uninstall clean distclean rebuild print-config help
all: build
build: 3pm
3pm: $(SOURCES) $(HEADERS) $(wildcard config.mk) Makefile
	$(CC) $(CPPFLAGS) $(CFLAGS) -o $@ $(SOURCES) $(LDFLAGS) $(LDLIBS)
test check: 3pm
ifeq ($(ENABLE_TESTS),yes)
	sh tests/test.sh
else
	@echo 'Tests disabled by configure'
endif
install: 3pm
	mkdir -p "$(DESTDIR)$(BINDIR)" "$(DESTDIR)$(DATADIR)/3pm"
	$(INSTALL) -m 755 3pm "$(DESTDIR)$(BINDIR)/$(PROGRAM)"
	$(INSTALL) -m 644 registry/sources.tsv "$(DESTDIR)$(DATADIR)/3pm/sources.tsv"
ifeq ($(INSTALL_STRIP),yes)
	$(STRIP) "$(DESTDIR)$(BINDIR)/$(PROGRAM)"
endif
install-strip: 3pm
	$(MAKE) install INSTALL_STRIP=yes
uninstall:
	rm -f "$(DESTDIR)$(BINDIR)/$(PROGRAM)" "$(DESTDIR)$(DATADIR)/3pm/sources.tsv"
clean:
	rm -f 3pm
distclean: clean
	rm -f config.mk
rebuild: clean all
print-config:
	@echo "Binary: $(DESTDIR)$(BINDIR)/$(PROGRAM)"
	@echo "Registry: $(DESTDIR)$(DATADIR)/3pm/sources.tsv"
	@echo "CC=$(CC) CFLAGS=$(CFLAGS) TESTS=$(ENABLE_TESTS)"
help:
	@echo 'Targets: all build test check install install-strip uninstall clean distclean rebuild print-config help'
	@echo 'Overrides: PREFIX=/usr BINDIR=/usr/bin DATADIR=/usr/share DESTDIR=/tmp/stage'
	@echo 'Run ./configure --help for compiler, debug, hardening, LTO, sanitizer and other settings'
