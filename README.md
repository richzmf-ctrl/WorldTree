# WorldFamilyTree — J.A.R.V.I.S. Intelligence

**V0.1.0 "The Beginning of the World Tree"** · ZMF Technologies · Founder: Zachary Froelicher

WorldFamilyTree is a private genealogy and relationship-intelligence system made of two apps:

| Part | What it is |
|---|---|
| **Windows headquarters** (`WorldFamilyTree.exe`) | A native WPF app for Windows 10/11 x64. It holds the SQLite database (FTS5 search), the research engine, J.A.R.V.I.S., the media pipeline, the Evolution Lab and a TLS API for the phone. It keeps working from the system tray when the window is closed. |
| **iPhone companion** (`ios/`) | A native SwiftUI app with eight tabs: HOME, WORLD TREE, PEOPLE, CONNECTIONS, JARVIS, LIVE, EVOLUTION and SETTINGS. It pairs with headquarters over your Wi‑Fi or a private VPN, pins the PC's certificate, keeps its token in the Keychain, caches data for offline use and receives live updates over a WebSocket. |

## Highlights
- **World Tree ThruLines** ([docs](docs/THRULINES.md)) shows lines from you, through your father and your mother, back to your oldest ancestor (Adam and Eve, if your tree reaches them), with no generation limit. It lists every cousin, aunt and uncle at any degree and any number of times removed, plus step, adoptive and in-law relatives. Each line is coloured by its evidence: documented, unproved, scripture, legend or mythology. JARVIS researches any named person and connects them to your tree. It runs in Claude (as a published artifact), in the iPhone app's **THRULINES** tab with no PC needed, and as a single HTML file.
- **FameLines.** This works like ThruLines, but for famous people instead of DNA matches. It walks *every* documented ancestor with no generation ceiling, so it does not stop at 5th great‑grandparents or 40th. For each ancestor it shows the famous historical or modern people who descend from that ancestor. It shows both lines: you → ancestor, and ancestor → famous relative. It also gives the exact relationship, for example *"8th cousin 3 times removed"*. The "Extend FameLines" action starts a research run with unlimited depth that keeps pushing the frontier back.
- **Exact relationship calculator.** It finds the lowest common ancestors and labels cousins, removals, half relations, double relations, adoptive, step, in-law and marriage relationships. Perspective mode adds a "CURRENT PERSPECTIVE: X" banner and a **Return to My Perspective** button.
- **PathFinder** finds shortest connection paths (six degrees) by mode: biological, family, social, professional, historical or all.
- **GEDCOM** import and export for 5.5, 5.5.1 and 7. Identity resolution with **reversible** merges.
- **Research engine** with a persistent task queue, boundaries (depth, people, time, daily budget), retry with backoff and recovery after a restart. Its source is Wikidata (CC0). Living private people and minors are never researched.
- **VERITAS** keeps statuses separate: proposed, unverified, verified, disputed and rejected. Two independent sources are needed for automatic verification. Layers are also separate: documented, disputed, traditional, legendary, mythological and fictional.
- **Media pipeline (Project ALLSEEING)** handles OCR (Tesseract with preprocessing and deskew), PDFs, and audio and video transcription (faster‑whisper, whisper.cpp or PocketSphinx). It never identifies people from faces.
- **Connected accounts** report honestly what each platform allows. You can import your own data exports. Mutual follows are never treated as friends, and tokens live in OS credential storage.
- **Evolution Lab** runs Python skills in a sandbox, with tests and owner approval before install, plus rollback.
- **Optimizer** detects your hardware and offers ECO, BALANCED and RESEARCH MAX presets, measured with real benchmarks.

## Getting the apps
- **iPhone app (latest build):** [WorldFamilyTree-unsigned.ipa](https://github.com/richzmf-ctrl/WorldTree/releases/download/ios-latest/WorldFamilyTree-unsigned.ipa) from the rolling [`ios-latest`](https://github.com/richzmf-ctrl/WorldTree/releases/tag/ios-latest) release. It must be signed with your Apple ID before it installs; see the install guide.
- **ThruLines as one file:** [WorldTree-ThruLines.html](https://github.com/richzmf-ctrl/WorldTree/releases/download/ios-latest/WorldTree-ThruLines.html)
- **CI builds:** see the GitHub Actions run *build*, artifacts `WorldFamilyTree-win-x64`, `WorldFamilyTree-iOS` and `WorldTree-ThruLines-web`.
- **Install guide:** [docs/INSTALL.md](docs/INSTALL.md)
- **Build it yourself:** [docs/BUILD.md](docs/BUILD.md)

## Documentation
[ThruLines](docs/THRULINES.md) · [Architecture](docs/ARCHITECTURE.md) · [Install](docs/INSTALL.md) · [Build](docs/BUILD.md) · [Build & test report](docs/BUILD_REPORT.md) · [Known limitations](docs/KNOWN_LIMITATIONS.md) · [Security & privacy](docs/SECURITY.md) · [Development log](docs/DEVELOPMENT_LOG.md)

## Repository layout
```
src/WorldTree.Core      engine: data, graph, genealogy, identity, research, security, media, evolution, JARVIS
src/WorldTree.Server    ASP.NET Core API for the iPhone (TLS, pairing, privacy enforcement, live feed)
src/WorldTree.Desktop   WPF headquarters app (WorldFamilyTree.exe)
workers/jarvis-ai       Python AI worker (OCR, PDF, speech, video) + tests
ios/                    SwiftUI iPhone app (XcodeGen project.yml, ExportOptions.plist)
web/thrulines           World Tree ThruLines page + dependency-free engine (bundled into the iPhone app)
web/test                Node tests for the ThruLines engine
tests/WorldTree.Tests   xUnit tests with synthetic fixtures
```
All test data is synthetic and labelled as such. No real private person appears in the fixtures.
