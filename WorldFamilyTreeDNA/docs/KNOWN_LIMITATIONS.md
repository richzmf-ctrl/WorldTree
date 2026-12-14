# Known limitations: V0.1.0

This page separates what is **complete**, what is **experimental**, and what is **not done**, and names the exact blocker for each gap.

## Blockers outside the code

| Blocker | Effect | How to resolve |
|---|---|---|
| No Apple signing certificate or provisioning profile is configured in the repository | CI produces an **unsigned** `WorldFamilyTreeDNA-V0.1.0.ipa`. It cannot be installed until it is signed. | Add the `IOS_*` secrets (see INSTALL.md), or build from Xcode with your own team. |
| No physical iPhone was available during development | The app was compiled and UI-tested only on the iOS **simulator** in CI. Face ID, on-device speech, camera, BGTaskScheduler timing and real-device performance are **unverified on hardware**. | Run on a device; the BGTask debugging commands are listed in Apple's documentation. |
| FamilySearch API access requires an approved developer integration | The FamilySearch source shows "requires authorized access" and never scrapes the site. | Apply at the FamilySearch developer program, then add OAuth. |
| NARA Catalog API requires a key | NARA searches run only after you enter your own key in Settings. The key is stored in the Keychain. | Request a key from NARA. |
| The repository is `richzmf-ctrl/WorldTree`, not `WorldFamilyTree-DNA` | The app lives in `WorldFamilyTreeDNA/` inside the existing repository. | Create a `WorldFamilyTree-DNA` repository and move the folder into it if you want it separate. |

## Complete (implemented and covered by automated tests)

- **GEDCOM**
  - Import of 5.5, 5.5.1 and 7, plus GEDZIP.
  - Export to 5.5.1, 7 and GEDZIP.
  - Merging that asks for approval when a match is uncertain.
  - Undoable merges.
- **Trees and relationships**
  - Unlimited-generation ancestor and descendant traversal.
  - Pedigree collapse and cycle detection.
  - Biological, adoptive and combined views.
  - The relationship calculator, including half, double, removed and in-law relationships, and "half/full undetermined".
- **EvidenceLock rules**
  - Impossible dates, parent-age conflicts, duplicates, circular ancestry.
  - AI-generated sources are never counted as support.
- **DNA**
  - Raw DNA parsing for AncestryDNA, 23andMe, MyHeritage and FTDNA formats (tested with synthetic files).
  - Validation and build detection.
  - Kit-to-kit comparison.
  - Match, shared-match and segment CSV import.
  - The Monte Carlo relationship model and clustering.
- **Research and discovery**
  - ThruLines (paper trails in both trees).
  - FameLines verdicts with evidence status, and Wikidata indexing with honest coverage counts.
  - Missions: pause, resume, cancel, and resume after a restart. Offline mode and Low Power Mode pause network work.
  - Rate-limited, consent-gated HTTP with a cache, an outbound log and living-person redaction.
- **Assistant, history and documents**
  - The J.A.R.V.I.S. intent router, with record references in every answer.
  - Time Machine and Migration Atlas data.
  - Fact extraction from OCR text.
  - Ancestor Recovery candidates and review.

## Experimental (implemented, needs real-world validation)

- **SwiftUI app**
  - All screens compile, and the main flow is exercised by one UI test.
  - Most screens have **no automated UI tests**, and none have been used on a device.
- **Kit-to-kit comparison**
  - Uses a uniform base-pair→cM conversion per chromosome (GRCh37 lengths), not a fine-scale genetic map.
  - Segment lengths are approximations and are labelled as such.
- **Relationship estimates from shared cM**
  - Come from a simulation of a simplified inheritance model (no crossover interference, sex-averaged maps, a 7 cM detection threshold).
  - They show which relationships are *compatible* with the shared cM, ranked by the simulated frequency of that amount.
  - They are not vendor-calibrated probabilities.
- **Cluster detection** groups matches by shared-match links. Its quality depends on how complete your imported shared-match lists are.
- **J.A.R.V.I.S. language understanding**
  - A deterministic pattern router with about 20 intents, not a general language model.
  - On iOS 26 with Apple Intelligence, Foundation Models only rephrase answers. This code path compiles under `#if canImport(FoundationModels)` and has not been run on hardware.
- **Background research**
  - Uses BGProcessingTask and BGAppRefreshTask.
  - iOS decides when, and whether, these run (typically while charging and idle). There is **no** continuous 24/7 background processing on iOS.
- **Vision OCR quality** depends on scan quality. Extracted facts are always candidates for you to review, never automatic facts.
- **Geocoding** uses Apple's CLGeocoder (only after consent, spaced 1.2 s apart). Historical place names may fail to resolve.

## Not done in 0.1.0

- No server-side match database. The app cannot discover DNA matches from other people unless you import them. Raw DNA alone does not reveal relatives.
- No ethnicity or ancestry-composition estimates and no ancient-DNA comparison. These are deliberately omitted rather than invented.
- No Y-DNA or mtDNA haplogroup calling.
- No integration with the WikiTree family-tree editing API: profiles are read as **leads**, not imported as proof.
- No iCloud sync or multi-device sharing.
- No localization beyond English.
- No Core ML model ships with the app. The Model Manager screen lists the on-device capabilities actually used (Vision, NaturalLanguage, Speech, Foundation Models) and their availability.
- Coverage of the famous-person index is only what has been indexed from Wikidata on your device. The app reports the counts and never claims complete coverage.

## Data protection notes

- The SQLite database is protected by iOS Data Protection (`completeUntilFirstUserAuthentication`) so background tasks can open it. It is **not** additionally encrypted with an app key.
- Raw DNA copies and Vault files are AES-GCM encrypted with a key held in the Keychain (`AfterFirstUnlockThisDeviceOnly`), and stored with `completeFileProtection`.
- Face ID locks the UI. It does not encrypt the database.
