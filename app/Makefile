# Build Pastry without Xcode. We compile directly with `swiftc` rather than
# `swift build`: this machine's Command Line Tools ship a mismatched SwiftPM
# ManifestAPI, so `swift build` can't even link its own manifest. A direct
# compile has no external dependencies (only system frameworks) and sidesteps
# that entirely. We then hand-assemble the .app bundle and ad-hoc sign it so the
# Accessibility (TCC) grant sticks across rebuilds.

APP      := Pastry
BUNDLE   := $(APP).app
CONTENTS := $(BUNDLE)/Contents
BUILD    := .build
BIN      := $(BUILD)/$(APP)
SOURCES  := $(wildcard Sources/Pastry/*.swift)
SDK      := $(shell xcrun --sdk macosx --show-sdk-path)
TARGET   := $(shell uname -m)-apple-macosx14.0

.PHONY: build app run clean

build:
	@mkdir -p $(BUILD)
	swiftc -O -swift-version 5 -target $(TARGET) -sdk "$(SDK)" $(SOURCES) -o $(BIN)

app: build
	rm -rf $(BUNDLE)
	mkdir -p $(CONTENTS)/MacOS
	cp Info.plist $(CONTENTS)/Info.plist
	cp $(BIN) $(CONTENTS)/MacOS/$(APP)
	codesign --force --deep --sign - $(BUNDLE)

run: app
	open $(BUNDLE)

# Distributable zip for a GitHub Release: users who download it never need
# the Command Line Tools (install.sh skips the build when the app is present).
# ditto preserves the bundle structure and signature better than plain zip.
release: app
	ditto -c -k --keepParent $(BUNDLE) Pastry-macOS.zip
	@echo "release artifact: app/Pastry-macOS.zip"

clean:
	rm -rf $(BUILD) $(BUNDLE) Pastry-macOS.zip
