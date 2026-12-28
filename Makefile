# The commands that CI (.github/workflows/test.yml) runs, one target each.
# Works with the GNU Make 3.81 that macOS ships.
#
#   make test                       everything below except coverage
#   make unit LUA=lua5.1            one interpreter; default: those installed
#   make unit SEED=42               another seed for the property tests
#   make integration JOBS=2         at most 2 test classes at a time
#   make integration REX_BIN=...    a Rex you have, instead of downloading one

REX_VERSION := 1.1.0-preview.3
LUA ?= $(shell for l in lua5.1 luajit; do command -v $$l; done)

# Only when unset. A REX_BIN that is set but empty is a failed install, and
# must not turn into a run against another version.
ifeq ($(origin REX_BIN),undefined)
REX_BIN := .rex/$(REX_VERSION)/rex
integration: $(REX_BIN)
endif

.PHONY: test lint unit install-test integration coverage
.DELETE_ON_ERROR:

test: lint unit install-test integration

lint:
	shellcheck install.sh tests/test_install.sh tests/ci/install-rex.sh tests/unit/coverage.sh tests/fakes/curl tests/fakes/rex tests/fakes/bin/ssh

unit:
	@test -n "$(strip $(LUA))" || { echo "make unit: needs lua5.1 or luajit" >&2; exit 1; }
	@set -e; for l in $(LUA); do \
	  echo "$$l tests/unit/run.lua"; $$l tests/unit/run.lua; \
	  echo "$$l tests/unit/properties.lua $(SEED)"; $$l tests/unit/properties.lua $(SEED); \
	done

install-test:
	sh tests/test_install.sh

integration:
	REX_BIN="$(REX_BIN)" python3 tests/integration/parallel.py $(JOBS)

.rex/$(REX_VERSION)/rex:
	tests/ci/install-rex.sh $(REX_VERSION) $(@D)

# Not part of test: the first run downloads luacov.
coverage:
	sh tests/unit/coverage.sh
