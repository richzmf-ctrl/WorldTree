# Changelog

## 0.1.0 "The Discovery of Humanity" (first development release)

### Added
- **WorldTreeKit engine:** a Swift package that builds for iOS, macOS and Linux.
  - Storage: the SQLite schema v1, with 28 tables.
  - Trees: a family graph with identity merges, and a lowest-common-ancestor relationship engine with half/double/removed/in-law relationships and "half/full undetermined" labels.
  - GEDCOM: import (5.5, 5.5.1, 7, GEDZIP) and export (5.5.1, 7, GEDZIP).
  - Evidence: EvidenceLock, IdentityMatcher with an approval queue and undoable merges, and CandidateReview.
  - DNA: raw-file parsing (AncestryDNA, 23andMe, MyHeritage, FTDNA), kit comparison, a Monte Carlo shared-DNA model with an on-disk cache, match/segment/shared-match CSV import, clustering and maternal/paternal side inference.
  - Discovery engines: ThruLines AI, and FameLines with six engines and Wikidata indexing.
  - Research: missions across 25 departments with persisted cursors, and a research HTTP layer with consent, rate limits, a cache, an outbound log and living-person redaction.
  - Sources: Wikidata, Wikipedia, WikiTree, Library of Congress/Chronicling America, Internet Archive and NARA (with a key). FamilySearch is gated on authorization.
  - J.A.R.V.I.S. router with persistent memory, plus Time Machine, Migration Atlas, fact extraction, and fictional demonstration data.
- **SwiftUI app:** five tabs (Home, Family Tree, J.A.R.V.I.S., Discover, Library) leading to the screens below.
  - Tree and people: onboarding, zoomable tree canvas, person profile and editor, relationship calculator.
  - DNA: DNA Center, match detail, clusters, ThruLines, chromosome browser.
  - Discovery: FameLines and the per-engine screens, biological family view, Ancestor Recovery, Discovery Center and missions.
  - History and records: Time Machine, Migration Atlas, Family Vault (Vision OCR), Evidence Center, research history, import/export.
  - App and privacy: Model Manager, Settings, Face ID lock, encrypted vault and DNA files, notifications only for stored discoveries, and BGTaskScheduler research windows.
- **CI:** `.github/workflows/worldfamilytree-dna.yml` runs validation, Linux engine tests with a live Wikidata check, performance measurement, the macOS engine tests, the simulator build, the UI test, the device archive and the unsigned IPA. It also supports an optional signed IPA and releases on `wftdna-v*` tags.

### Known issues
See [docs/KNOWN_LIMITATIONS.md](docs/KNOWN_LIMITATIONS.md).
