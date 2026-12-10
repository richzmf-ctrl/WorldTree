# Development log: V0.1.0

1. **Core engine.**
   - SQLite schema with five migrations and FTS5 search.
   - GEDCOM 5.5, 5.5.1 and 7 parser, importer and exporter.
   - Graph snapshot, exact kinship labels, LCA relationship calculator, PathFinder (BFS plus Yen's k-shortest paths).
2. **FameLines** (requested during development).
   - The "ThruLines for famous people" feature, with no generation limit.
   - Nearest-ancestor assignment, so labels are exact.
   - A frontier, plus an unlimited-depth research mode that traces famous descendants with Wikidata SPARQL (`(P22|P25)+`).
3. **Research and review.**
   - Persistent task queue that recovers after restarts and retries.
   - Wikidata adapter. VERITAS rules on independent sources. Contradiction detection.
   - Identity matching with reversible merges.
4. **Security and API.**
   - DPAPI secret store, self-signed TLS, pairing codes, hashed device tokens.
   - Three access levels with server-side privacy filtering. Guardian research eligibility.
5. **Media, social and evolution.**
   - Python worker for OCR, PDF, ASR and video.
   - Statement extraction into proposed leads.
   - Instagram export import (mutual follows are not friends).
   - Sandboxed skill lab.
6. **Windows headquarters.** WPF app with 18 pages, tray and background mode, schedule, keep-awake, benchmark, and a smoke test.
7. **iPhone app.** SwiftUI with eight tabs, certificate pinning, Keychain storage, offline cache, live WebSocket, notifications and background refresh.
8. **CI.**
   - Linux tests including live Wikidata.
   - Worker tests with faster-whisper.
   - Windows publish and smoke test.
   - macOS IPA build.

## Bugs found and fixed during development
- The relationship chain builder walked the wrong direction on the descent side and threw KeyNotFound. Fixed; 7 tests went from red to green.
- The sandbox static check rejected the conventional `input` parameter name. Removed `input` from the banned list (`input()` is still harmless because no stdin is attached).
- The "Rumor" hedge was missing from the statement extractor. The regex was fixed.
- **CI found two issues:**
  - Wikidata returned `maxlag` for the whole retry window. `maxlag` is meant for editing bots; our read-only requests no longer send it, and any maxlag reply is still retried after Retry-After.
  - A new PyAV release broke faster-whisper's file decoding. The worker now decodes the 16 kHz WAV itself and passes samples directly.
