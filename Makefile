SHELL := /bin/bash

# Toolchain notes:
# - This project builds with the classic SwiftPM backend ("--build-system native")
SWIFT ?= swift
BUILD_FLAGS ?= --build-system native
CONFIG ?= debug

# SwiftUI macros (@State, ...) live in Xcode's platform plugin directory. When
# the active toolchain is Command Line Tools only, the compiler cannot find the
# plugin; point it at Xcode's copy when available.
XCODE_SELECTED_APP := $(patsubst %/Contents/Developer,%,$(shell xcode-select -p 2>/dev/null))
XCODE_SELECTED_PLUGIN_DIR := $(XCODE_SELECTED_APP)/Contents/Developer/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins
XCODE_APP := $(if $(wildcard $(XCODE_SELECTED_PLUGIN_DIR)),$(XCODE_SELECTED_APP),$(shell ls -d /Applications/Xcode*.app 2>/dev/null | sort -V | tail -1))
SWIFTUI_PLUGIN_DIR := $(XCODE_APP)/Contents/Developer/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins
PLUGIN_FLAGS := $(if $(wildcard $(SWIFTUI_PLUGIN_DIR)),-Xswiftc -plugin-path -Xswiftc $(SWIFTUI_PLUGIN_DIR),)

APP_DIR := build/Knot.app

.PHONY: all build test bench app run clean

SCALE ?= small

all: build

build:
	$(SWIFT) build $(BUILD_FLAGS) $(PLUGIN_FLAGS) -c $(CONFIG)

test:
	$(SWIFT) build $(BUILD_FLAGS) $(PLUGIN_FLAGS) -c $(CONFIG) --product KnotSelfTests
	.build/$(CONFIG)/KnotSelfTests

bench:
	$(SWIFT) build $(BUILD_FLAGS) $(PLUGIN_FLAGS) -c $(CONFIG) --product KnotBenchmarks
	.build/$(CONFIG)/KnotBenchmarks --scale $(SCALE)

app:
	./scripts/build-app.sh $(CONFIG)

run: app
	open $(APP_DIR)

clean:
	rm -rf .build build
