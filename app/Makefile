# Build Pastry without Xcode. We compile directly with `swiftc` rather than
# `swift build`: this machine's Command Line Tools ship a mismatched SwiftPM
# ManifestAPI, so `swift build` can't even link its own manifest. A direct
# compile has no external dependencies (only system frameworks) and sidesteps
# that entirely. We then hand-assemble the .app bundle and ad-hoc sign it so the
# Accessibility (TCC) grant sticks across rebuilds.

APP      := Pastry
BUNDLE   := $(APP).app
CONTENTS := $(BUNDLE)/Contents
RES      := $(CONTENTS)/Resources
BUILD    := .build
BIN      := $(BUILD)/$(APP)
SOURCES  := $(wildcard Sources/Pastry/*.swift)
SDK      := $(shell xcrun --sdk macosx --show-sdk-path)
TARGET   := $(shell uname -m)-apple-macosx14.0

# --- bundling inputs (the `bundle` target) ----------------------------------
# The engine's interpreter is the relocatable python-build-standalone that the
# project .venv is built on; reusing it guarantees the bundled deps' ABI matches.
PROJ      := ..
VENV_PY   := $(PROJ)/.venv/bin/python3
PYSTD     := $(shell $(VENV_PY) -c 'import sys; print(sys.base_prefix)' 2>/dev/null)
# Chroma's default embedder caches the model here; we ship a copy in the app.
MODEL     := $(HOME)/.cache/chroma/onnx_models/all-MiniLM-L6-v2/onnx
# Runtime deps (mirror pyproject; the dev `pytest` extra is intentionally omitted).
DEPS      := chromadb>=0.5 pyobjc-framework-Cocoa>=10

.PHONY: build app run release bundle dmg clean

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

# Thin app zip (no engine inside) — only useful to someone who has the repo and
# its .venv beside the app. The bundled DMG below is the real end-user artifact.
release: app
	ditto -c -k --keepParent $(BUNDLE) Pastry-macOS.zip
	@echo "release artifact: app/Pastry-macOS.zip"

# --- bundle: a fully self-contained Pastry.app ------------------------------
# Embeds a Python interpreter, the engine + its dependencies, and the embedding
# model into Contents/Resources, so the app runs with no uv, no virtualenv, no
# network, and no Command Line Tools on the end user's machine. EngineProcess
# detects this layout and launches the bundled interpreter instead of a .venv.
bundle: app
	@test -n "$(PYSTD)" || { echo "  ✗ no standalone Python found — run 'uv sync' in the repo root first" >&2; exit 1; }
	rm -rf $(RES)
	mkdir -p $(RES)
	@echo "==> embedding Python interpreter ($(PYSTD))"
	# ditto, not cp: the standalone Python carries a com.apple.provenance xattr
	# that cp -R cannot replicate (EPERM); ditto copies bundles cleanly.
	ditto "$(PYSTD)" $(RES)/python
	@echo "==> installing engine dependencies into Resources/site-packages"
	uv pip install --python $(RES)/python/bin/python3 --target $(RES)/site-packages --no-cache $(DEPS)
	@echo "==> copying engine source"
	ditto $(PROJ)/engine $(RES)/engine
	@echo "==> bundling the embedding model"
	@if [ ! -f "$(MODEL)/model.onnx" ]; then \
	  echo "    model not cached yet — downloading once via the bundled interpreter…"; \
	  PYTHONPATH=$(RES)/site-packages $(RES)/python/bin/python3 -c \
	    "from chromadb.utils.embedding_functions import ONNXMiniLM_L6_V2; ONNXMiniLM_L6_V2()(['warm up'])"; \
	fi
	mkdir -p $(RES)/model
	ditto "$(MODEL)" $(RES)/model/onnx
	$(MAKE) prune-bundle
	$(MAKE) sign-bundle
	@echo "==> bundled Pastry.app is self-contained ($$(du -sh $(BUNDLE) | cut -f1))"

# Drop weight the embedded engine never uses: bytecode caches, in-package test
# suites, and packages only chromadb's server/k8s/remote paths pull in (we use
# the embedded PersistentClient exclusively).
.PHONY: prune-bundle sign-bundle
prune-bundle:
	find $(RES) -name '__pycache__' -type d -prune -exec rm -rf {} + 2>/dev/null || true
	find $(RES) -name '*.pyc' -delete 2>/dev/null || true
	find $(RES)/site-packages -type d \( -name tests -o -name test \) -prune -exec rm -rf {} + 2>/dev/null || true
	rm -rf $(RES)/site-packages/PyObjCTest \
	       $(RES)/site-packages/kubernetes $(RES)/site-packages/kubernetes-*.dist-info \
	       $(RES)/site-packages/hf_xet $(RES)/site-packages/hf_xet-*.dist-info

# Ad-hoc sign every embedded Mach-O (arm64 requires a valid signature to load),
# then the bundle as a whole. --deep skips code under Resources/, so the native
# extensions and the interpreter are signed explicitly first.
sign-bundle:
	find $(RES) \( -name '*.so' -o -name '*.dylib' \) -exec codesign --force --sign - {} + 2>/dev/null || true
	find $(RES)/python/bin -type f -perm -u+x -exec codesign --force --sign - {} + 2>/dev/null || true
	codesign --force --deep --sign - $(BUNDLE)

# --- dmg: drag-to-Applications installer ------------------------------------
# The end-user artifact: double-click the .dmg, drag Pastry into Applications.
# (Ad-hoc signed, so the very first launch is right-click → Open once.)
dmg: bundle
	rm -rf $(BUILD)/dmg && mkdir -p $(BUILD)/dmg
	ditto $(BUNDLE) $(BUILD)/dmg/$(BUNDLE)
	ln -s /Applications $(BUILD)/dmg/Applications
	rm -f Pastry.dmg
	hdiutil create -volname "$(APP)" -srcfolder $(BUILD)/dmg -ov -format UDZO Pastry.dmg
	rm -rf $(BUILD)/dmg
	@echo "release artifact: app/Pastry.dmg ($$(du -sh Pastry.dmg | cut -f1))"

clean:
	rm -rf $(BUILD) $(BUNDLE) Pastry-macOS.zip Pastry.dmg
