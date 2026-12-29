NAME            := Nimb
BUILD_DIR       := $(CURDIR)/.build
PACKAGE_DIR     := $(BUILD_DIR)/package
# Apart from Debug's DerivedData: a Debug build in shared build folders makes the
# next Release build recompile every package. SYMROOT and OBJROOT too, since a custom
# build location in Xcode's workspace settings overrides -derivedDataPath.
RELEASE_DERIVED_DATA := $(BUILD_DIR)/DerivedData-Release
GENERATED_DIR   := $(CURDIR)/Sources/NimbNeovim/Generated
EXPORT_OPTIONS  := $(CURDIR)/ExportOptions.plist
INSTALL_DIR     := /Applications
ARCHIVE         := $(BUILD_DIR)/$(NAME).xcarchive
ARCHIVE_DERIVED_DATA := $(BUILD_DIR)/DerivedData-Archive
EXPORT_DIR      := $(BUILD_DIR)/export
APPCAST_DIR     := $(BUILD_DIR)/appcast
SPARKLE_BIN     := $(ARCHIVE_DERIVED_DATA)/SourcePackages/artifacts/sparkle/Sparkle/bin
RELEASES_URL    := https://github.com/foxacid7cd/Nimb/releases
UPDATE_FEED_URL := $(RELEASES_URL)/latest/download/appcast.xml
RELEASE_APP     := $(RELEASE_DERIVED_DATA)/Build/Products/Release/$(NAME).app
NVIM_BIN        := $(PACKAGE_DIR)/bin/nvim
GENERATE_STAMP  := $(BUILD_DIR)/.generate.stamp
VERSION         := $(shell sed -n 's/.*"MARKETING_VERSION": "\(.*\)".*/\1/p' Project.swift)
BUILD_NUMBER    := $(shell git rev-list --count HEAD 2>/dev/null || echo 1)
TUIST_MANIFESTS := Project.swift Tuist.swift \
                   $(wildcard Tuist/ProjectDescriptionHelpers/*.swift)
# Named after the manifests and the list of source files, which the project spells out.
PROJECT_HASH    := $(shell { cat $(TUIST_MANIFESTS); \
                     find Nimb Sources -name '*.swift' -not -path '*/Generated/*' | sort; } \
                     | shasum | cut -c1-12)
PROJECT_STAMP   := $(BUILD_DIR)/.project-$(PROJECT_HASH).stamp
GENERATOR       := generate/generate.lua

NATIVE_ARCH     := $(shell uname -m)
# What Neovim and `make archive` build for. "arm64 x86_64" builds universal
# binaries, which needs Rosetta for the Intel half of Neovim's build.
ARCHITECTURES   ?= $(NATIVE_ARCH)
ARCH_LABEL      := $(if $(word 2,$(ARCHITECTURES)),universal,$(strip $(ARCHITECTURES)))
# Named after what Neovim is built from: modification times would rebuild a cached one on CI.
NEOVIM_HASH     := $(shell { git -C Third-Party/neovim rev-parse HEAD; cat Scripts/build-neovim.sh; } \
                     | shasum | cut -c1-12)
NEOVIM_STAMP    := $(BUILD_DIR)/neovim/.built-$(subst $(eval) ,-,$(strip $(ARCHITECTURES)))-$(NEOVIM_HASH)

# Signed with a self-signed local certificate when one is present, so TCC
# grants survive a rebuild. Falls back to ad-hoc on a clean machine.
SIGN_IDENTITY   := $(shell security find-identity -p codesigning 2>/dev/null \
                     | grep -q "Nimb Local Signing" && echo "Nimb Local Signing" || echo "-")

MISE            := mise
TUIST           := $(MISE) exec -- tuist
SWIFTFORMAT     := $(MISE) exec -- swiftformat

export MACOSX_DEPLOYMENT_TARGET := 15.6

.PHONY: all bootstrap project neovim generate format test-lua app archive appcast \
        install version clean clean-neovim

all: app

## Install the pinned toolchain (tuist, swiftformat).
bootstrap:
	$(MISE) install

## Generate Nimb.xcodeproj / Nimb.xcworkspace from Project.swift.
project: $(PROJECT_STAMP)

$(PROJECT_STAMP): | bootstrap
	$(TUIST) generate --no-open
	@mkdir -p "$(BUILD_DIR)"
	rm -f "$(BUILD_DIR)"/.project*.stamp
	@touch $@

## Build Neovim for $(ARCHITECTURES) and install it into .build/package.
neovim: $(NEOVIM_STAMP)

# Not cleaned first: rebuilding Neovim is the longest step by far, and its own
# build system tracks what changed. `make clean-neovim` forces it.
$(NEOVIM_STAMP):
	@echo "Building Neovim for $(ARCHITECTURES)..."
	Scripts/build-neovim.sh "$(PACKAGE_DIR)" $(ARCHITECTURES)
	rm -f "$(BUILD_DIR)"/neovim/.built-*
	@touch $@

## Generate the Swift Neovim API bindings from Neovim's API metadata.
generate: project $(GENERATE_STAMP)

# The bindings depend on the Neovim binary they are read out of and on the
# generator itself, so an unchanged pair regenerates nothing.
$(GENERATE_STAMP): $(NEOVIM_STAMP) $(GENERATOR)
	@echo "Generating Swift Neovim API code..."
	VIMRUNTIME="$(PACKAGE_DIR)/share/nvim/runtime" "$(NVIM_BIN)" --clean \
		-l $(GENERATOR) "$(GENERATED_DIR)"
	@mkdir -p "$(BUILD_DIR)"
	@touch $@

## Run the nimb-gui Lua specs against the Neovim from `make neovim`.
test-lua: $(NEOVIM_STAMP)
	VIMRUNTIME="$(PACKAGE_DIR)/share/nvim/runtime" "$(NVIM_BIN)" --clean \
		-l NeovimRuntime/test/run.lua NeovimRuntime/test/*_spec.lua

format:
	@echo "Formatting Swift files..."
	@# Tuist manifests are deliberately excluded: the acronyms rule rewrites
	@# API labels such as bundleId: into bundleID:, which does not compile.
	$(SWIFTFORMAT) --config .swiftformat Nimb/ Sources/

## Build Release into .build/DerivedData-Release.
#
# A plain build into persistent derived data rather than archive-and-export:
# the archive action rebuilds every target every time, where this reuses what
# the last build compiled. The exported app was adhoc signed exactly as this
# one is, so nothing is lost by copying the product straight across.
app: neovim generate
	xcodebuild build -workspace "$(NAME).xcworkspace" -scheme "$(NAME)" \
		-configuration Release -destination "platform=macOS,arch=$(NATIVE_ARCH)" \
		-derivedDataPath "$(RELEASE_DERIVED_DATA)" \
		SYMROOT="$(RELEASE_DERIVED_DATA)/Build/Products" \
		OBJROOT="$(RELEASE_DERIVED_DATA)/Build/Intermediates.noindex" \
		NIMB_CODE_SIGN_IDENTITY="$(SIGN_IDENTITY)" \
		ONLY_ACTIVE_ARCH=YES ARCHS="$(NATIVE_ARCH)"

## Build Release and install it into /Applications.
install: app
	rm -rf "$(INSTALL_DIR)/$(NAME).app"
	ditto "$(RELEASE_APP)" "$(INSTALL_DIR)/$(NAME).app"

## Archive a release and zip it into .build/export.
archive: neovim generate
	xcodebuild archive -workspace "$(NAME).xcworkspace" -scheme "$(NAME)" \
		-configuration Release -destination "generic/platform=macOS" \
		-archivePath "$(ARCHIVE)" -derivedDataPath "$(ARCHIVE_DERIVED_DATA)" \
		NIMB_CODE_SIGN_IDENTITY="$(SIGN_IDENTITY)" ARCHS="$(ARCHITECTURES)" \
		MARKETING_VERSION="$(VERSION)" CURRENT_PROJECT_VERSION="$(BUILD_NUMBER)" \
		NIMB_UPDATE_FEED_URL="$(UPDATE_FEED_URL)"
	rm -rf "$(EXPORT_DIR)"
	xcodebuild -exportArchive -archivePath "$(ARCHIVE)" \
		-exportOptionsPlist "$(EXPORT_OPTIONS)" -exportPath "$(EXPORT_DIR)"
	ditto -c -k --keepParent "$(EXPORT_DIR)/$(NAME).app" \
		"$(EXPORT_DIR)/$(NAME)-$(VERSION)-$(ARCH_LABEL).zip"

## Sign the archived zip for Sparkle and write its appcast into .build/appcast.
#
# The EdDSA key comes from SPARKLE_PRIVATE_KEY, or else from the keychain.
appcast:
	rm -rf "$(APPCAST_DIR)"
	mkdir -p "$(APPCAST_DIR)"
	cp "$(EXPORT_DIR)/$(NAME)-$(VERSION)-$(ARCH_LABEL).zip" "$(APPCAST_DIR)/"
	Scripts/release-notes.sh "$(VERSION)" > "$(APPCAST_DIR)/$(NAME)-$(VERSION)-$(ARCH_LABEL).md"
	if [ -n "$$SPARKLE_PRIVATE_KEY" ]; then key="--ed-key-file -"; else key="--account Nimb"; fi; \
	printenv SPARKLE_PRIVATE_KEY | "$(SPARKLE_BIN)/generate_appcast" $$key \
		--download-url-prefix "$(RELEASES_URL)/download/v$(VERSION)/" \
		--link "$(RELEASES_URL)" --embed-release-notes --maximum-deltas 0 "$(APPCAST_DIR)"
	@# generate_appcast only warns when the key does not match SUPublicEDKey.
	@grep -q 'sparkle:edSignature=' "$(APPCAST_DIR)/appcast.xml" || \
		{ echo "The appcast is unsigned: the key does not match SUPublicEDKey" >&2; exit 1; }

## Print the version Project.swift sets.
version:
	@echo $(VERSION)

clean-neovim:
	rm -rf "$(BUILD_DIR)/neovim" "$(PACKAGE_DIR)"

clean: clean-neovim
	$(TUIST) clean
	rm -rf "$(BUILD_DIR)" Derived "$(NAME).xcodeproj" "$(NAME).xcworkspace"
