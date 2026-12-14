# WorldFamilyTree DNA — V0.1.0 "The Discovery of Humanity"

**ZMF Technologies** · Founder: Zachary Froelicher · Bundle id `com.zmftechnologies.worldfamilytreedna`

WorldFamilyTree DNA is a native iPhone genealogy app written in Swift and SwiftUI. It keeps your family tree, your DNA data and your documents on the device, and it explains every conclusion it reaches from records you can inspect.

> **Status:** this is the first development release (0.1.0).
> - The engine is tested automatically on Linux and macOS.
> - The app is compiled and UI-tested on the iOS simulator by GitHub Actions.
> - It has **not** yet been run on a physical iPhone by us.
> - The IPA built by CI is **unsigned**. It must be signed before iOS will install it; see [docs/INSTALL.md](docs/INSTALL.md).

## What it does

| Area | What is implemented |
|---|---|
| **WorldTree engine** | <ul><li>Trees: biological, adoptive and combined.</li><li>Any person can be the root.</li><li>Ancestors and descendants across unlimited generations, with no fixed limit.</li><li>Pedigree collapse: a repeated ancestor is drawn once and marked "↺ repeated ancestor".</li><li>Circular-ancestry protection.</li><li>A zoomable canvas with viewport culling.</li></ul> |
| **Relationship calculator** | <ul><li>Lowest-common-ancestor kinship: cousins with removal, half relations, double relations, direct lines, in-law and step relations.</li><li>"Half/full undetermined" when the records cannot tell which.</li><li>Every path step is listed, with whether it is biological, adoptive or documented.</li></ul> |
| **GEDCOM** | <ul><li>Import of 5.5, 5.5.1 and 7, plus GEDZIP.</li><li>Export to 5.5.1, 7 and GEDZIP: the whole database, one tree, an ancestor or descendant scope, or with living people excluded.</li><li>Duplicates are merged automatically only when the evidence is strong. Uncertain matches go to an approval queue.</li></ul> |
| **EvidenceLock** | <ul><li>Each relationship has an evidence status: verified, strong, partial, unverified, conflicting, insufficient or disproven.</li><li>Checks for impossible dates, parent-age conflicts, duplicates and circular ancestry.</li><li>An AI or hypothesis claim can never cite itself as evidence.</li></ul> |
| **DNA intelligence** (local only) | <ul><li>Raw-file import for AncestryDNA, 23andMe, MyHeritage and FTDNA, including ZIP files.</li><li>Validation, genome build detection and an encrypted copy of the file.</li><li>Kit-to-kit comparison.</li><li>Match lists, shared matches and segment CSV import.</li><li>Relationship estimates from a Monte Carlo inheritance model. The model's assumptions are shown; no percentages are invented.</li><li>Clusters and maternal/paternal sides.</li><li>A chromosome browser.</li></ul> |
| **ThruLines AI** | <ul><li>Suggests common ancestors only when both your tree and the match's tree are documented down to them.</li><li>Flags DNA amounts that are inconsistent with the paper relationship.</li></ul> |
| **FameLines** | <ul><li>RoyalLines, HollywoodLines, PresidentLines, AncientLines, BiblicalLines and DynastyLines.</li><li>A famous-person index built from Wikidata (CC0), with honest coverage statistics.</li><li>Discovery cards that show the evidence status of every step.</li><li>Ancient, biblical and mythological lines are kept in their own layers and are never called proven biological ancestry.</li></ul> |
| **J.A.R.V.I.S.** | <ul><li>A genealogist assistant that answers from database queries. Every answer lists the records it used.</li><li>It remembers what you confirm.</li><li>Voice input uses on-device speech recognition only.</li><li>On iOS 26 devices with Apple Intelligence it can use Apple's on-device Foundation Models to rephrase answers, without adding facts.</li></ul> |
| **Discovery Center** | <ul><li>25 research departments.</li><li>Missions that can be paused, resumed and cancelled, and continue after restarts.</li><li>Rate-limited, consent-gated access to Wikidata, Wikipedia, WikiTree, the Library of Congress, the Internet Archive and NARA (with your API key).</li><li>FamilySearch is offered only through its official authorized access.</li><li>Background work runs only when iOS grants BGTaskScheduler time.</li></ul> |
| **Ancestor Recovery and adoption** | <ul><li>Walks the frontier of missing parents and proposes record leads as candidates for you to review. Nothing is added without your approval.</li><li>A biological-family view for adoptees. It never contacts anyone.</li></ul> |
| **History** | <ul><li>Time Machine: the family alive in any chosen year.</li><li>Migration Atlas: places and routes on a map, geocoded only with your consent.</li></ul> |
| **Family Vault** | <ul><li>Photos and documents are encrypted with AES-GCM using a Keychain key.</li><li>Vision OCR runs on device.</li><li>Extracted dates and names become candidates for review.</li></ul> |
| **Privacy** | <ul><li>Face ID lock.</li><li>iOS Data Protection, with Keychain storage for keys.</li><li>Online research is off until you turn it on.</li><li>An outbound request log you can inspect.</li><li>Living people are redacted from outgoing queries.</li><li>Delete-all.</li><li>Notifications are sent only for real stored discoveries.</li></ul> |

## Layout

```
WorldFamilyTreeDNA/
  Package.swift              WorldTreeKit engine (Swift package, iOS 17 / macOS 14 / Linux)
  Sources/WorldTreeKit/      database, graph, GEDCOM, DNA, evidence, FameLines, missions, J.A.R.V.I.S.
  Tests/WorldTreeKitTests/   60 XCTest tests; all fixtures are synthetic demonstration data
  project.yml                XcodeGen spec for the iOS app and UI tests
  App/                       SwiftUI app (Core/, Screens/, Resources/)
  AppUITests/                simulator UI test (onboarding → demo tree → J.A.R.V.I.S.)
  ExportOptions.plist        template for optional signed export (no credentials)
  docs/                      architecture, install, limitations, changelog, reports
```

## Build

```sh
cd WorldFamilyTreeDNA
swift test                         # engine tests (macOS, or Linux with libsqlite3-dev)
brew install xcodegen && xcodegen generate
open WorldFamilyTreeDNA.xcodeproj   # run on an iPhone 16 Pro simulator or a device with your team
```

CI: `.github/workflows/worldfamilytree-dna.yml` validates the repository, runs the engine tests and performance tests on Linux, then on macOS runs the engine tests, the simulator build, the UI tests and the device archive. It produces the artifact **`WorldFamilyTreeDNA-V0.1.0-unsigned-ipa`**, which contains `WorldFamilyTreeDNA-V0.1.0.ipa`, `SIGNING-REQUIRED.txt` and `SHA256.txt`.

## Documentation

- [Architecture](docs/ARCHITECTURE.md)
- [Database schema](docs/SCHEMA.md)
- [Install and signing](docs/INSTALL.md)
- [Known limitations](docs/KNOWN_LIMITATIONS.md)
- [Acceptance test mapping](docs/ACCEPTANCE.md)
- [Build and performance report](docs/BUILD_REPORT.md)
- [Changelog](CHANGELOG.md)

## Demonstration data

"Explore demonstration data" loads a small **fictional** family: Alex Sample, Thomas Sample, Rosalind Demonstra and others. It also loads fictional DNA matches and famous figures. Every demo record is tagged DEMO, can be removed from Settings, and must never be read as real genealogy.
