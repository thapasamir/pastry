# Releasing Pastry

How to cut a release end users can install by double-clicking — no Python, no
terminal, no Xcode on their machine.

## What ships

`Pastry.dmg` contains a **self-contained `Pastry.app`**. Everything the engine
needs is bundled inside `Pastry.app/Contents/Resources`:

```
Resources/
├── python/         # a relocatable Python interpreter (python-build-standalone)
├── site-packages/  # the engine's deps (chromadb, onnxruntime, pyobjc…)
├── engine/         # the engine source itself
└── model/onnx/     # the all-MiniLM-L6-v2 embedding model (~80 MB)
```

At launch, [`EngineProcess`](../app/Sources/Pastry/EngineProcess.swift) detects
this layout and runs the bundled interpreter (`-m engine run`) with
`PYTHONPATH` pointing at the bundled code and `PASTRY_BUNDLED_MODEL` pointing at
the model. The engine
([`bundled_model.py`](../engine/bundled_model.py)) copies the model into
ChromaDB's cache on first launch, so the first search needs **no network**.

Running from a source checkout instead (no `Resources/python`), the app falls
back to the repo's `.venv` — so the dev workflow is unchanged.

## Build the DMG

```sh
make -C app dmg
```

One command recompiles the Swift app, re-bundles Python + deps + engine + model,
ad-hoc signs everything, and writes `app/Pastry.dmg` (~210 MB). Your changes are
always picked up: Swift is recompiled, the `engine/` source is copied in fresh.

- **New Python dependency?** Add it to the `DEPS` line in
  [`app/Makefile`](../app/Makefile) (keep it in sync with `pyproject.toml`).
- **No model cached yet?** The build downloads it once via the bundled
  interpreter, then bundles it. After that it's reused from
  `~/.cache/chroma/onnx_models/`.

The build needs the Xcode Command Line Tools (to compile Swift) and `uv` (to
install the bundled deps) — both already present in a dev setup.

## Cut a release

```sh
# 1. commit, so the tag points at real code
git add -A && git commit -m "…"

# 2. bump app/Info.plist → CFBundleShortVersionString  (skip for the first release)

# 3. build
make -C app dmg

# 4. tag + push
git tag -a v0.1.1 -m "Pastry v0.1.1" && git push origin v0.1.1
```

Then publish a GitHub Release and attach `app/Pastry.dmg`:

- **Web UI:** https://github.com/thapasamir/pastry/releases/new → choose the
  tag → drag in `Pastry.dmg` → Publish.
- **CLI** (needs `gh`): `gh release create v0.1.1 app/Pastry.dmg --title "Pastry v0.1.1" --notes "…"`

## Signing & the first-launch warning

The app is **ad-hoc signed** (no paid Apple Developer ID). A downloaded,
un-notarized app is blocked by Gatekeeper on first open, so tell users:

> **First launch only:** right-click Pastry → **Open** → **Open**. Every launch
> after is a normal double-click.

To remove that step entirely you'd need an Apple Developer ID ($99/yr) and a
notarization step in the build — not currently set up.

## Limitations

- **Apple Silicon only** (the bundle is arm64), macOS 14+. Intel users should
  install from source via `./install.sh`. A universal build would require
  adding `x86_64` and `lipo`-ing the binaries + native wheels.

## Verify a build

```sh
# the bundled interpreter runs the engine fully offline (clean env, no uv/.venv):
APP=app/Pastry.app/Contents/Resources
env -i HOME=/tmp/pcheck PATH=/usr/bin:/bin PASTRY_DATA_DIR=/tmp/pcheck-data \
  PYTHONPATH="$APP/site-packages:$APP" PASTRY_BUNDLED_MODEL="$APP/model/onnx" \
  "$APP/python/bin/python3" -m engine run     # → "engine ready" + a listening socket

codesign --verify --deep --strict app/Pastry.app   # → exits 0 (valid ad-hoc signature)
```
