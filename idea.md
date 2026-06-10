Core Features:

Spotlight-style UI — hit ⌘+Shift+V, floating window appears center screen
Semantic search — type "that postgres query" or "the API key I copied" and it finds it
Auto-saves everything you copy silently in background
Preview on hover — see full content before pasting
One click paste — hit Enter, it pastes directly into your current app
Menu bar icon — shows Pastry is running, click to open
100% local — nothing leaves your Mac, no internet needed


What it looks like:
[Menu bar icon]  →  ⌘+Shift+V

┌─────────────────────────────────┐
│  🔍 that sql query...           │
├─────────────────────────────────┤
│  SELECT * FROM users WHERE...   │
│  DROP TABLE IF EXISTS...        │
│  INSERT INTO orders VALUES...   │
└─────────────────────────────────┘

Your Full Stack:
LayerTechMenu bar + Spotlight UISwift + SwiftUIHotkey listenerSwiftEmbeddingsPython (sentence-transformers)Vector searchChromaDBStorageSQLiteSwift ↔ PythonLocal socket

Project Structure:
pastry/
├── PastryApp/          # Swift — UI, menu bar, hotkey
│   ├── SpotlightView.swift
│   ├── MenuBarController.swift
│   └── SearchController.swift
├── pastry_engine/      # Python — AI brain
│   ├── watcher.py      # watches clipboard
│   ├── embeddings.py   # sentence-transformers
│   ├── search.py       # ChromaDB queries
│   └── server.py       # local socket server
└── README.md

3 Milestones to ship it:
 Core

Clipboard watcher saves everything to SQLite
Basic search working in terminal

 — AI

Embeddings + ChromaDB semantic search
Swift ↔ Python socket connection

 — UI

SwiftUI Spotlight window
Menu bar icon
Polish + open source on GitHub
