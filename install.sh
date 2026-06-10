#!/bin/bash
# Pastry installer for macOS.
#
# Sets up everything needed to run Pastry:
#   1. uv                        (Python package manager; installed if missing)
#   2. The Python engine's virtualenv and dependencies  (uv sync)
#   3. The semantic-search embedding model (~80 MB, pre-downloaded so the
#      first search isn't slow; skip with --no-model)
#   4. The Pastry.app bundle — reused as-is when already present (e.g. from a
#      release download; no build tools needed), otherwise compiled from
#      source, which is the only step that needs the Xcode Command Line Tools.
# …then launches the app.
#
# Usage:  ./install.sh [--no-model] [--no-launch] [--rebuild]
set -euo pipefail

cd "$(dirname "$0")"

DOWNLOAD_MODEL=1
LAUNCH=1
REBUILD=0
for arg in "$@"; do
    case "$arg" in
        --no-model)  DOWNLOAD_MODEL=0 ;;
        --no-launch) LAUNCH=0 ;;
        --rebuild)   REBUILD=1 ;;
        *) echo "unknown option: $arg" >&2; exit 2 ;;
    esac
done

bold()  { printf '\033[1m%s\033[0m\n' "$*"; }
step()  { printf '\n\033[1;34m==>\033[0m \033[1m%s\033[0m\n' "$*"; }
ok()    { printf '\033[1;32m  ✓\033[0m %s\n' "$*"; }
fail()  { printf '\033[1;31m  ✗ %s\033[0m\n' "$*" >&2; exit 1; }

[ "$(uname)" = "Darwin" ] || fail "Pastry is a macOS app — this installer only runs on macOS."

bold "Pastry installer"
echo "  Spotlight-style clipboard manager with semantic search. Everything stays on your Mac."

# A prebuilt app (shipped in a release download, or from an earlier run) means
# we never need build tools at all — that's the common end-user path.
NEED_BUILD=1
if [ "$REBUILD" = 0 ] && [ -x "app/Pastry.app/Contents/MacOS/Pastry" ]; then
    NEED_BUILD=0
fi

# --- 1. Xcode Command Line Tools (only when compiling from source) -----------
if [ "$NEED_BUILD" = 1 ]; then
    step "Checking Xcode Command Line Tools (needed to compile the app)"
    if xcode-select -p >/dev/null 2>&1 && xcrun --sdk macosx --show-sdk-path >/dev/null 2>&1; then
        ok "found $(xcode-select -p)"
    else
        echo "  No prebuilt Pastry.app was found, so the Swift app must be compiled"
        echo "  once — that needs the Command Line Tools. macOS will now show an"
        echo "  install dialog: accept it, wait for it to finish, then re-run:"
        echo "      ./install.sh"
        echo "  (Or download a release that ships Pastry.app prebuilt — then no"
        echo "  build tools are needed.)"
        xcode-select --install >/dev/null 2>&1 || true
        exit 1
    fi
fi

# --- 2. uv -------------------------------------------------------------------
step "Checking uv (Python package manager)"
if command -v uv >/dev/null 2>&1; then
    ok "found $(uv --version)"
else
    echo "  Installing uv from astral.sh…"
    curl -LsSf https://astral.sh/uv/install.sh | sh
    # The installer drops uv in ~/.local/bin, which may not be on PATH yet.
    export PATH="$HOME/.local/bin:$PATH"
    command -v uv >/dev/null 2>&1 || fail "uv installed but not on PATH — open a new terminal and re-run ./install.sh"
    ok "installed $(uv --version)"
fi

# --- 3. Python engine --------------------------------------------------------
step "Installing the Python engine (.venv)"
uv sync --extra dev      # dev extra brings pytest for the verification step below
ok "engine dependencies installed"

step "Running the engine test suite"
.venv/bin/pytest tests/ -q
ok "all tests pass"

# --- 4. Embedding model ------------------------------------------------------
if [ "$DOWNLOAD_MODEL" = 1 ]; then
    step "Pre-downloading the embedding model (~80 MB, one time; --no-model skips)"
    .venv/bin/python - <<'PY' || echo "  (model download failed — it will be retried on your first search)"
from chromadb.utils.embedding_functions import ONNXMiniLM_L6_V2
ONNXMiniLM_L6_V2()(["warm up the model cache"])
print("  model cached")
PY
    ok "semantic search ready"
fi

# --- 5. The app bundle -------------------------------------------------------
if [ "$NEED_BUILD" = 1 ]; then
    step "Building Pastry.app from source"
    make -C app app
    ok "built app/Pastry.app"
else
    step "Using the prebuilt Pastry.app (no build tools needed; --rebuild to recompile)"
    # Downloaded apps carry macOS's quarantine flag, which blocks ad-hoc-signed
    # binaries with an "unidentified developer" error. The user explicitly ran
    # this installer, so clearing it here is the intended trust decision.
    xattr -dr com.apple.quarantine app/Pastry.app 2>/dev/null || true
    ok "app ready"
fi

# --- Done --------------------------------------------------------------------
step "Done!"
echo "  • Press ⌘⇧V anywhere to open Pastry (configurable in Settings)"
echo "  • The clipboard icon in the menu bar shows engine status & settings"
echo "  • Enable “Start Pastry at login” in Settings to keep it always on"
echo "  • All data stays in ~/.pastry — delete that folder to wipe history"

if [ "$LAUNCH" = 1 ]; then
    open app/Pastry.app
    echo
    bold "Pastry is running — copy something, then press ⌘⇧V."
fi
