# Known limitations: V0.1.0

These are stated plainly. None of them is hidden behind fake behaviour.

## Distribution
- **The iPhone app must be signed before it can be installed.** CI always produces an unsigned IPA (a genuine `Payload/WorldFamilyTree.app` archive). A signed IPA is produced only when you add your Apple signing certificate and provisioning profile as repository secrets. Apps signed with a free Apple ID expire after 7 days. No signing credentials were available while this version was built.
- **The Windows exe is not code-signed.** SmartScreen will warn on first run.
- The iOS app is compiled and archived in CI, but it has not yet been run on a physical iPhone or a simulator UI test. The first on-device run is still to come.

## Research sources
- Wikidata is the only source with automated research. FamilySearch, WikiTree, Geni and Ancestry need approved API keys or user OAuth, or forbid automation. For those, export a GEDCOM and import it.
- Wikidata covers famous and historical people well. It covers ordinary ancestors poorly. **FameLines can only find famous relatives once your documented tree, through your own GEDCOM plus research, actually reaches an ancestor they share.** It has no generation limit, but it cannot invent missing links, and it does not.
- Wikidata is crowd-sourced. Imported Wikidata relationships are therefore marked *unverified* until there is independent corroboration or you approve them.

## AI and media
- Transcription quality depends on the backend. **faster-whisper** is recommended and is tested in CI. **PocketSphinx**, the offline fallback, is inaccurate: on synthetic speech it produced mostly wrong words in testing.
- OCR works well on clean printed documents (95% mean confidence on the synthetic test certificate). Handwriting and damaged records will often fail.
- Without Ollama, JARVIS answers through its deterministic tools and templates. A local LLM improves only the wording of answers. It never adds facts.
- The GT 1030 has about 2 GB of VRAM. Larger models run on the CPU and are slow. The benchmark reports the real speed.

## Platform behaviour
- Research runs only while the PC is on and awake. The *keep awake* option prevents sleep only while tasks are pending.
- iOS decides when background refresh runs. Live updates arrive in real time only while the app is open.
- Social platforms: only importing your own data exports (Instagram followers/following) is implemented. Live OAuth integrations need developer app registration with each platform, and the platforms' terms restrict friend-list access.

## Scale
- The graph is loaded into memory for each query. That is fine for hundreds of thousands of people on 16 GB of RAM, but trees with tens of millions of people would need a different design.
