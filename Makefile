# tinyeyebreak: build and install.
SWIFT ?= swiftc
PREFIX ?= $(HOME)/.local
BINDIR := $(PREFIX)/bin

.PHONY: all clean install lint test uninstall

all: tinyeyebreak

tinyeyebreak: tinyeyebreak.swift
	$(SWIFT) -O $< -o $@

install: all
	install -d "$(BINDIR)"
	install -m 0755 tinyeyebreak "$(BINDIR)"

uninstall:
	rm -f "$(BINDIR)/tinyeyebreak"

lint:
	@set -e; bin=$$(mktemp -t tinyeyebreak-lint); trap 'rm -f "$$bin"' EXIT; \
	$(SWIFT) -O -warnings-as-errors tinyeyebreak.swift -o "$$bin"; \
	$(SWIFT) -swift-version 6 -O -warnings-as-errors tinyeyebreak.swift -o "$$bin"
	@awk 'length > 100 { print FILENAME ":" FNR ": over 100 cols"; e = 1 } END { exit e }' \
		tinyeyebreak.swift tests/TinyEyeBreakTests.swift
	@echo "lint: clean (werror in both modes + column check)"

test: tinyeyebreak.swift tests/TinyEyeBreakTests.swift
	@set -e; bin=$$(mktemp -t tinyeyebreak-tests); trap 'rm -f "$$bin"' EXIT; \
	$(SWIFT) -swift-version 6 -warnings-as-errors -D TESTING $^ -o "$$bin"; \
	"$$bin"

clean:
	rm -f tinyeyebreak
