AUTOMAKE_OPTIONS = foreign subdir-objects
bin_PROGRAMS = 3pm
3pm_SOURCES = src/threepm.c src/install.c src/install.h src/sha256.c src/sha256.h src/registry.c src/registry.h src/remote.c src/remote.h
AM_CPPFLAGS = -D_POSIX_C_SOURCE=200809L -DTHREEPM_DEFAULT_SOURCES=\"$(datadir)/3pm/sources.tsv\"
AM_CFLAGS = -Wall -Wextra -Wpedantic
threepmdir = $(datadir)/3pm
threepm_DATA = registry/sources.tsv
EXTRA_DIST = tests/test.sh $(wildcard examples/*.toml) README.md

if RUN_TESTS
check-local:
	sh $(srcdir)/tests/test.sh
endif

.PHONY: test build rebuild print-config
test: check
build: all
rebuild:
	$(MAKE) clean
	$(MAKE) all
print-config:
	@echo "Executable: $(bindir)/3pm"
	@echo "Registry: $(threepmdir)/sources.tsv"
	@echo "Compiler: $(CC)"
	@echo "CFLAGS: $(CFLAGS)"
