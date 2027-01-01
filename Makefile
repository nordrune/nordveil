# SPDX-License-Identifier: AGPL-3.0-only
SHELL        := /usr/bin/env bash
PROJECT      := Nordveil.xcodeproj
SCHEME       := Nordveil
SIM_DEVICE   ?= iPhone 18 Pro Max
CONFIG       ?= Release
DEVICE_ID    ?=
PYTHON       ?= python3
OS           := $(shell uname -s)
SWIFT_DIRS   := Sources CoreBridge Packages
WITH_CORE    := $(if $(wildcard Vendor/UpstreamCore.xcframework/Info.plist),YES,NO)
WITH_OTA     ?= NO
# XcodeGen finds SettingPresets relative to its own path, so resolve a Nix profile symlink first.
XCODEGEN     := $(shell p="$$(command -v xcodegen)"; [ -n "$$p" ] && readlink -f "$$p" || echo xcodegen)

ifeq ($(OS),Darwin)
SWIFT        := swift
SWIFT_FORMAT := xcrun swift-format
else
SWIFT        := nix shell nixpkgs\#swift nixpkgs\#swiftpm nixpkgs\#stdenv.cc -c swift
SWIFT_FORMAT := nix shell nixpkgs\#swift-format -c swift-format
endif

.PHONY: help preflight release-gate test-preflight lint format test-bridge test-shell test-fast check core verify-pin gen build device ota testflight clean

help:
	@echo "make check         preflight, its tests, lint, and package tests, plus the Simulator build on macOS"
	@echo "make preflight     static guard: no custom crypto, layout tokens, project.yml, pin, branding"
	@echo "make release-gate  preflight, and fail while identity placeholders remain"
	@echo "make verify-pin    confirm the upstream tag still points at the pinned commit (network)"
	@echo "make core          build the untouched upstream core into Vendor/ (Apple Silicon Mac)"
	@echo "make gen           generate $(PROJECT), linking the core when Vendor/ has it (macOS)"
	@echo "make build         Simulator build on $(SIM_DEVICE) (macOS)"
	@echo "make device        Release build on the paired iPhone, with a 4 second liveness check (macOS)"
	@echo "make ota           signed Release IPA to an optional self-hosted OTA target (macOS)"
	@echo "make testflight    signed Release build of main to App Store Connect (macOS)"

preflight:
	$(PYTHON) scripts/preflight.py

release-gate:
	$(PYTHON) scripts/preflight.py --release

test-preflight:
	$(PYTHON) -m unittest discover -s scripts -p 'test_*.py'

lint:
	$(SWIFT_FORMAT) lint --strict --parallel --configuration .swift-format --recursive $(SWIFT_DIRS)

format:
	$(SWIFT_FORMAT) format --in-place --parallel --configuration .swift-format --recursive $(SWIFT_DIRS)

test-bridge:
	$(SWIFT) test --package-path CoreBridge --scratch-path build/spm-bridge

test-shell:
	$(SWIFT) test --package-path Packages/GlassShell --scratch-path build/spm-shell

test-fast:
	$(MAKE) --no-print-directory -j2 test-bridge test-shell

check:
	$(MAKE) --no-print-directory -j5 preflight test-preflight lint test-bridge test-shell
ifeq ($(OS),Darwin)
	$(MAKE) --no-print-directory build
endif

core:
	scripts/sync-upstream-core.sh build

verify-pin:
	scripts/sync-upstream-core.sh verify-pin

gen:
	WITH_CORE=$(WITH_CORE) WITH_OTA=$(WITH_OTA) $(XCODEGEN) generate

build: gen
	xcodebuild build -project $(PROJECT) -scheme $(SCHEME) \
		-destination 'platform=iOS Simulator,name=$(SIM_DEVICE)' \
		-derivedDataPath build/DerivedData \
		CODE_SIGN_IDENTITY="-" CODE_SIGNING_REQUIRED=NO

device:
	CONFIG=$(CONFIG) DEVICE_ID=$(DEVICE_ID) scripts/mac-device.sh

ota:
	scripts/mac-ota.sh

testflight:
	scripts/mac-testflight.sh

clean:
	rm -rf build $(PROJECT)
