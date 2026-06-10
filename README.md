# Pastry

A Spotlight-style clipboard manager for macOS: press ⌘⇧V, search everything
you've ever copied — by meaning, not just words — and paste it back.

The Swift menu-bar app lives in `app/`; the Python engine is a small background
daemon that:

- watches the macOS clipboard and silently stores everything you copy — text
  **and images/screenshots** (saved as PNGs, deduped by content, with the
  source app recorded),
- indexes each clip for **hybrid** search — exact substring matches first (ids,
  hashes, partial URLs), then **semantic** matches (so "that postgres query"
  finds the SQL you copied an hour ago), and
- answers the Swift UI over a local Unix socket.

Everything stays on your Mac. There are no network calls.

## Install (one command)

```sh
./install.sh
```

The installer installs `uv` if needed, sets up the Python engine, runs the
test suite, pre-downloads the embedding model (~80 MB), and launches the app.

If `app/Pastry.app` is already present (a release download, or a previous
build) it is used as-is and **no build tools are required**. Only when
compiling from source does the installer ask for the Xcode Command Line Tools.
Flags: `--no-model` (skip the model download), `--no-launch` (set up only),
`--rebuild` (force a recompile).

Maintainers: `make -C app release` produces `app/Pastry-macOS.zip` — attach it
to a GitHub Release so end users get the no-build-tools path. (Without an
Apple Developer ID the app is ad-hoc signed; the installer clears the
quarantine flag that macOS puts on downloads, which is why downloaded users
should run `./install.sh` rather than double-clicking the app directly.)

## How it fits together

```
        ┌──────────────┐   poll changeCount   ┌────────────────────┐
        │  macOS        │◀────────────────────│  watcher           │
        │  clipboard    │   set on "copy"      └─────────┬──────────┘
        └──────────────┘                                 │ save_clip
                                                          ▼
   Swift UI ──unix socket──▶ server ──▶ engine ──▶ store (SQLite, truth)
            ◀──JSON lines───                  └──▶ index (ChromaDB, search)
```

- **store** (`engine/store.py`) — SQLite, the source of truth. Holds full clip
  history; dedups by content hash; bumps re-copied clips to the top.
- **index** (`engine/index.py`) — ChromaDB with the built-in ONNX
  `all-MiniLM-L6-v2` embedder (no PyTorch). Disposable: it can be rebuilt from
  the store at any time.
- **engine** (`engine/engine.py`) — the facade that ties them together and runs
  the embedding work off the event loop.
- **watcher** / **server** — the two things that run in the daemon's asyncio loop.

## Requirements

- macOS 14+ (the clipboard layer uses NSPasteboard via pyobjc; the app is SwiftUI)
- Python 3.11+ (managed automatically by `uv`)

### Manual install

```sh
uv sync                      # or: pip install -e ".[dev]"
make -C app app              # build the menu-bar app
open app/Pastry.app
```

The first search downloads the embedding model (~80 MB) into the ChromaDB cache.

## Run

```sh
python -m engine run         # start the daemon by hand (Ctrl+C to stop)
```

(The app launches and supervises the daemon itself; running it by hand is only
needed for development.) Copy some text in any app; it is captured
automatically. Clips that password managers mark as concealed/transient are
skipped.

### Terminal helpers

Useful for poking at history without the UI (run these when the daemon is *not*
running, since they open the database directly):

```sh
python -m engine recent              # list recently copied clips
python -m engine search "sql query"  # semantic search
python -m engine ping                # check a running daemon answers
```

## IPC protocol

Transport: Unix domain socket at `~/.pastry/engine.sock`, carrying
newline-delimited JSON — one object per line in each direction.

Request:
```json
{"command": "search", "params": {"query": "sql", "limit": 20}}
```

Response:
```json
{"ok": true,  "result": {"clips": [ ... ]}}
{"ok": false, "error": "unknown command: frobnicate"}
```

| Command  | Params                     | Result                          |
|----------|----------------------------|---------------------------------|
| `ping`   | —                          | `{"pong": true}`                |
| `search` | `query`, `limit?`, `kind?` | `{"clips": [clip, ...]}`        |
| `recent` | `limit?`, `kind?`          | `{"clips": [clip, ...]}`        |
| `copy`   | `id`                       | `{"clip": clip}` (sets clipboard) |
| `delete` | `id`                       | `{"deleted": true|false}`       |
| `clear`  | —                          | `{"cleared": n}` (unpinned only)|
| `pin`    | `id`, `pinned?`            | `{"pinned": bool}`              |

A `clip` is `{id, content, preview, kind, created_at, copied_at, pinned,
source_app, source_bundle_id}`, where `kind` is one of
`text | url | email | color | code | image`. The source fields name the app
that was frontmost when the clip was captured (null when unknown). The optional
`kind` param on `search`/`recent` narrows results to that category (the UI's
filter chips); an unknown kind is ignored rather than rejected.

For `image` clips, `content` is the path of the stored PNG under
`~/.pastry/images/` (named by content hash, so re-copying the same image dedups
into the same row). `copy` puts the PNG itself back on the clipboard. Images
are captured only when the pasteboard holds no text (so spreadsheet copies that
include a TIFF rendering stay text), skipped above `max_image_bytes` (20 MB
default), and never semantically indexed. The `image_max_age_days` config key
gives images their own, usually shorter, retention cap.

`search` is hybrid: clips containing the query as a literal substring come
first (newest first), then semantic matches fill the remainder, deduplicated
and capped at `limit`. Image clips never match text queries.

## Data location

Everything lives under `~/.pastry/`:

```
~/.pastry/
├── clips.sqlite3    # history (source of truth)
├── chroma/          # vector index
├── images/          # PNGs for image clips, named by content hash
└── engine.sock      # IPC socket (created while the daemon runs)
```

Delete the folder to wipe all history.

## Tests

```sh
pytest
```

The store/models/protocol/engine tests are pure Python — no clipboard, network,
or embedding model required.

## License

MIT — see [LICENSE](LICENSE).
