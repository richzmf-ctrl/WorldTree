# Architecture

```
┌──────────────────────────── iOS app (App/) ────────────────────────────┐
│ SwiftUI screens ── NavigationStack + Route enum ── 5-tab TabView        │
│ AppModel (@MainActor) ── background<T>() for heavy engine work          │
│ Platform services:                                                      │
│   Keychain, CryptoKit (AES-GCM vault/DNA files), LocalAuthentication    │
│   Vision OCR, NaturalLanguage, Speech (on-device only), AVSpeech        │
│   MapKit, CLGeocoder (consent), BGTaskScheduler, UserNotifications      │
│   FoundationModels (iOS 26, optional)                                   │
└───────────────────────────────┬─────────────────────────────────────────┘
                                │  same process, synchronous API
┌───────────────────────────────▼──── WorldTreeKit (Swift package) ───────┐
│ Database: SQLite wrapper, Schema migrations, WorldStore (+Evidence,     │
│           +Fame)                                                        │
│ Graph:    FamilyGraph (in-memory adjacency over all trees, union-find    │
│           identity merges), RelationshipEngine (LCA kinship)           │
│ GEDCOM:   Parser (5.5/5.5.1/7), Importer (merge + approval queue),       │
│           Exporter, GedZip                                              │
│ Evidence: EvidenceLock (rules), IdentityMatcher, CandidateReview        │
│ DNA:      RawDNA (vendor parsers, build detection, kit compare),        │
│           SharedDNAModel (Monte Carlo), DNAMatches (CSV, clusters,      │
│           sides)                                                        │
│ ThruLines, FameLines (engine + Wikidata indexing), Missions (25         │
│           departments, persisted cursors, resource policy)              │
│ Research: ResearchHTTP (consent, per-host rate limit, cache, outbound   │
│           log, privacy redaction), Wikidata, RecordSources              │
│ Jarvis (intent router over real queries), TimeMachine/Atlas,            │
│           FactExtractor, DemoDataset                                    │
└─────────────────────────────────────────────────────────────────────────┘
```

## Principles enforced in code

- **Facts come from records.**
  - J.A.R.V.I.S. answers are built from `WorldStore` and `FamilyGraph` queries, and each answer carries `facts` (record references) and `links`.
  - The optional on-device language model only *rephrases* a finished answer. It is instructed not to add facts, and the original answer with its references is always shown.
- **AI output is never evidence.**
  - Hypotheses (`fame_hypotheses`, Jarvis memory) can cite records, but EvidenceLock refuses to count a hypothesis or AI-origin source as support for itself.
- **No invented ancestors.**
  - Missing parents are drawn as empty "unknown" slots.
  - Ancestor Recovery produces *candidates* (record leads, possible parent links) that change the tree only after the user accepts them in `CandidateReview`, which also re-runs the circular-ancestry check.
- **Merges need approval when uncertain.**
  - `IdentityMatcher` scores name, birth surname, date, place and parent names. High scores with no conflicts merge automatically; anything uncertain becomes a `merge` candidate.
  - Every merge is logged with a snapshot so it can be undone.
- **Layers stay separate.**
  - Textual (for example biblical), mythological, legendary and traditional lines keep their layer all the way through FameLines and the relationship calculator, so they are never described as documented biological ancestry.
- **DNA stays local.**
  - Raw files are parsed on device. Only summary statistics go into SQLite, and the optional saved copy is AES-GCM encrypted with a Keychain key.
  - No DNA data is sent to any network host.
  - Relationship estimates come from `SharedDNAModel`, a seeded Monte Carlo simulation of recombination using real chromosome lengths (cM). Its output is a ranked list of relationships compatible with the shared cM, with "consistent / inconsistent" wording instead of made-up probabilities.
- **Background work within iOS rules.**
  - Missions run in the foreground and in `BGProcessingTask`/`BGAppRefreshTask` windows that iOS grants. Each step saves its cursor, so a killed app resumes.
  - Low Power Mode and offline state pause network departments.

## Performance design

- **The graph is held in memory** as arrays of `Int32` indices. Ancestor and descendant walks are iterative breadth-first searches with visited sets, so pedigree collapse and cycles cannot loop.
- **The tree canvas** (`TreeLayout`) builds Ahnentafel slots for ancestors and a capped descendant layout. Only items inside the visible viewport are drawn, and at low zoom levels nodes are drawn as simple shapes.
- **Duplicate detection** buckets people by Soundex and birth decade, caches normalized keys, and loads all parent names in one query.
- **Raw DNA parsing** works on bytes rather than `String` splitting.

Measured numbers are in [BUILD_REPORT.md](BUILD_REPORT.md).
