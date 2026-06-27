# Pastry — the semantic clipboard for macOS that work locally

**Your clipboard, searchable by meaning.** Every clipboard manager can find
the word you typed; Pastry finds the *thing you meant*. Press ⌘⇧V and type
"that postgres query", "the api key from this morning", or "mike's address" —
Pastry runs your words through a local embedding model and surfaces the clip
you're thinking of, even when it shares no words with your search.

![Searching "postgres query" surfaces a SQL clip that shares no words with the query — matched purely by meaning](docs/screenshot-semantic-search.jpg)

*Typing "postgres query" finds `SELECT * FROM users WHERE …` — the clip and
the search share no words; the embedding model matches them by meaning.*

![The recent-clips view: filter chips for each content kind, image clips with thumbnails, source-app icons, and keyboard hints in the footer](docs/screenshot-recent-clips.jpg)

*Everything you copy in one place: filter chips (Tab cycles them), screenshot
thumbnails with dimensions and size, per-clip source apps, and keyboard-first
actions in the footer.*

## Features

**Search that understands you**
- **Semantic search** — describe a clip in your own words; a local
  `all-MiniLM-L6-v2` embedding model (via ChromaDB) matches by meaning.
- **Hybrid ranking** — exact substring hits (ids, hashes, partial URLs) rank
  first, semantic matches fill in behind, so literal lookups never get lost.
- **Filter chips** — narrow to Text / Links / Email / Colors / Code / Images
  with a click, or cycle them with Tab while typing.

**Captures everything, quietly**
- **Text and images** — screenshots and copied pictures are stored as PNGs,
  deduplicated by content, shown as thumbnails.
- **Source tracking** — every clip remembers which app it was copied from,
  shown as the app's icon in the list.
- **Smart kinds** — URLs, emails, hex colors (with a live color swatch), and
  code (rendered monospaced) are detected automatically.
- **Privacy-aware** — content that password managers mark concealed/transient
  is never stored.

**Fast to use**
- **Spotlight-style panel** — ⌘⇧V anywhere (the shortcut is configurable);
  arrow keys + Enter to copy, ⌘1–⌘9 to grab a result instantly.
- **Pin, preview, drag** — pin keepers to the top (⌘P), preview full content
  with metadata, drag clips straight into other apps (images drag as files).
- **Re-copy bumps, never duplicates** — copying the same thing again just
  floats it back to the top.

**Yours to control**
- **100% local** — no network calls, no accounts; the model runs on your Mac
  and all data lives in `~/.pastry` (delete the folder to wipe everything).
- **Retention rules** — cap history by count or age, with a separate (usually
  shorter) age limit for disk-hungry images. Pinned clips are never pruned.
- **Starts at login** — optional, one toggle in Settings.

Under the hood it's a Swift menu-bar app (`app/`) talking over a local Unix
socket to a small Python daemon (`engine/`) that watches the clipboard and
owns storage + search.

## Install

### Download (recommended — nothing to build)

1. Download **`Pastry.dmg`** from the [latest release](https://github.com/thapasamir/pastry/releases/latest).
2. Open it and drag **Pastry** into **Applications**.
3. **First launch only:** right-click Pastry → **Open** → **Open** (this clears
   macOS Gatekeeper once; every launch after is a normal double-click).

That's it — no Python, no terminal, no Xcode. The app ships its own Python
engine and the embedding model inside it, so search works offline immediately.

> The app is ad-hoc signed (no paid Apple Developer ID), which is why macOS
> needs the one-time right-click → Open. It's currently **Apple Silicon only**
> (M1 or newer), macOS 14+.

### From source (one command)

```sh
./install.sh
```

For developers and Intel Macs. The installer installs `uv` if needed, sets up
the Python engine, runs the test suite, pre-downloads the embedding model
(~80 MB), and launches the app — building `Pastry.app` from source, which is
the only path that needs the Xcode Command Line Tools. Flags: `--no-model`,
`--no-launch` (set up only), `--rebuild` (force a recompile).

Maintainers: `make -C app dmg` produces the self-contained `app/Pastry.dmg`
(~210 MB) to attach to a GitHub Release — that's the download path above. See
[docs/RELEASING.md](docs/RELEASING.md) for the full release process and how the
bundled app works. (`make -C app release` still produces the thin
`Pastry-macOS.zip`, which has no engine inside and only works beside a source
checkout's `.venv`.)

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
