# Build & test report: V0.1.0

These are real results from GitHub Actions runs `48607696053` and `48611652021` (all jobs green) on commit `claude/vibrant-pascal-ldti5p`, and from the development container. Nothing in this report is estimated.

| Job | Environment | Result |
|---|---|---|
| .NET tests + live Wikidata (`WT_LIVE_TESTS=1`) | ubuntu-24.04, .NET 10 | **56/56 passed**. The live test fetched real Wikidata entities (Q9682 → father Q280856; Ada Lovelace Q7259 → father Lord Byron Q5679). |
| .NET tests | windows-2025 | **56/56 passed**, using the real DPAPI secret store |
| Publish exe | windows-2025 | `WorldFamilyTree.exe`: PE32+ GUI x86-64, self-contained single file, about 83 MB |
| Smoke test | windows-2025 | **PASSED**. Headquarters started, the TLS API came up, the 20-person GEDCOM fixture was imported, and all 18 pages rendered (Dashboard … Settings). |
| AI worker | ubuntu-24.04, Python 3.12 | **PASSED**. OCR read all 4 lines of the synthetic certificate. The PDF text was extracted. faster-whisper (base.en) transcribed espeak speech as *"My grand father was born in Ohio in 1920."* |
| iOS IPA | macos-15-intel, Xcode 16 | **ARCHIVE SUCCEEDED** on the first compile. `WorldFamilyTree-0.1.0-unsigned.ipa` contains `Payload/WorldFamilyTree.app` with a Mach-O 64-bit **arm64** executable (1.18 MB), Assets.car and icons. It is unsigned because no signing secrets are configured. (The arm64 macOS runner pool was cancelled twice for lack of capacity, so the job moved to the Intel image; the app is still built for arm64 iPhones.) |

## Development container (Linux) results
- `dotnet test`: 56/56 passed. Without `WT_LIVE_TESTS=1`, the live-source test returns without contacting Wikidata, and it still counts as passed.
- The PocketSphinx fallback produced a non-empty but **inaccurate** transcript on synthetic speech (see KNOWN_LIMITATIONS.md).
- The iOS Swift sources cannot be compiled on Linux. They are compiled only by the macOS job, which succeeded.

## Test coverage (xUnit, synthetic fixtures)
- **GEDCOM:** 5.5.1 and 7 import, round-trip export, a malformed file, and persistence after restart.
- **Relationships:** 20 kinship label cases, cousins and removals, half, adoptive, in-law and step relationships, double cousins, disputed and mythological exclusion. Also checked: changing perspective leaves the database unchanged.
- **FameLines:** depth beyond 40 generations ("38th cousin once removed"), famous ancestors, half relations, couples, the nearest-ancestor rule and the mythological layer.
- **Research:** end-to-end FameLines run (fake Wikidata), interruption and resume, retry on transient errors, and Guardian blocks.
- **Identity:** duplicate scan, merge, and exact reversal. **VERITAS:** promotion of corroborated findings and contradictions.
- **Social and media:** Instagram import (mutual follows are not friends), statement extraction, and leads that stay proposed and require permission.
- **Sandbox:** templates, install and rollback, static escapes, and runtime escapes (builtins `__import__`, `io.open` writes, timeout).
- **Server:** pairing, single-use codes, 401 and 403 responses, viewer privacy, Guardian, relationship and perspective endpoints, FameLines, revocation, and the WebSocket live event. **Backup:** JSON restore.
