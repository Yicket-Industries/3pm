AUTOMAKE_OPTIONS = foreign subdir-objects
bin_PROGRAMS = 3pm
3pm_SOURCES = src/threepm.c src/install.c src/install.h src/pkgdb.c src/pkgdb.h src/sha256.c src/sha256.h src/registry.c src/registry.h src/remote.c src/remote.h
AM_CPPFLAGS = -D_POSIX_C_SOURCE=200809L -DTHREEPM_DEFAULT_SOURCES=\"$(datadir)/3pm/sources.tsv\"
AM_CPPFLAGS += -DTHREEPM_DEFAULT_RECIPES=\"$(datadir)/3pm/recipes\"
AM_CPPFLAGS += -DTHREEPM_BUILD_VERSION=\"$(PACKAGE_VERSION).$(THREEPM_BRANCH)\"
AM_CPPFLAGS += -DTHREEPM_DRAFT_SCRIPT=\"$(datadir)/3pm/auto-recipe.py\"
AM_CFLAGS = -Wall -Wextra -Wpedantic
threepmdir = $(datadir)/3pm
threepm_DATA = registry/sources.tsv tools/auto-recipe.py
threepmrecipesdir = $(datadir)/3pm/recipes
threepmrecipes_DATA = examples/tmux.toml examples/libevent.toml examples/make.toml examples/ncurses.toml
EXTRA_DIST = tests/test.sh README.md docs/VERSIONING.md tools/bump-version.py

if RUN_TESTS
check-local:
	sh $(srcdir)/tests/test.sh
	python3 $(srcdir)/tools/auto-recipe.py --self-test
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
