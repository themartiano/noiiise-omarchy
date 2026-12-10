# Noiiise for the desktop. `make help` lists the targets.
PLUGIN_ID := martiano.noiiise
PLUGIN_DIR := $(HOME)/.config/omarchy/plugins/$(PLUGIN_ID)
ARCH := $(shell uname -m)
CFLAGS ?= -O2
CORE := core/src/noiiise.c
WARN := -std=c11 -ffp-contract=off -Wall -Wextra -Icore/include

.PHONY: help build check test engine install uninstall site site-build clean

help:
	@echo "make build      rebuild bin/, shaders/*.qsb and site/noiiise.wasm (Docker, reproducible)"
	@echo "make check      fail if a generated file is out of date with its source"
	@echo "make test       DSP tests (any OS); engine protocol tests too on Linux"
	@echo "make engine     build bin/noiiise-engine-\$$(uname -m) with the local C compiler"
	@echo "make install    copy the plugin into $(PLUGIN_DIR) and enable it"
	@echo "make uninstall  disable and remove it"
	@echo "make site       serve the website on http://localhost:8040"

build:
	scripts/build.sh

check:
	scripts/build.sh --check

test:
	@mkdir -p tests/out
	$(CC) $(CFLAGS) $(WARN) -o tests/out/dsp_test tests/dsp_test.c $(CORE) -lm
	tests/out/dsp_test
	tests/constants.sh
	@if [ "$$(uname -s)" = Linux ]; then \
	  $(CC) $(CFLAGS) $(WARN) -o tests/out/noiiise-engine engine/noiiise-engine.c engine/mpris.c $(CORE) -lm && \
	  tests/engine.sh tests/out/noiiise-engine && \
	  tests/mpris.sh tests/out/noiiise-engine; \
	fi

# For a machine the bundled engines don't cover: builds the one the plugin looks for.
engine:
	$(CC) $(CFLAGS) $(WARN) -o bin/noiiise-engine-$(ARCH) engine/noiiise-engine.c engine/mpris.c $(CORE) -lm

install:
	mkdir -p "$(PLUGIN_DIR)"
	rsync -a --delete --exclude .git --exclude site --exclude core --exclude engine \
	  --exclude tests --exclude scripts --exclude shaders/generated ./ "$(PLUGIN_DIR)/"
	omarchy-shell -q shell rescanPlugins || true
	omarchy plugin enable $(PLUGIN_ID)

uninstall:
	omarchy plugin remove $(PLUGIN_ID)

site:
	cd site && python3 -m http.server 8040

clean:
	rm -r -f tests/out shaders/generated
