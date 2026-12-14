# V0.1.0 acceptance test mapping

How each item in the assignment's acceptance test (section 27) is demonstrated:
- **Engine** items are proven by tests in `Tests/WorldTreeKitTests`, which run on Linux and macOS in CI.
- **App** items are proven by the simulator UI test in `AppUITests`, or by the CI build steps.
- All fixtures are synthetic demonstration data (fictional people such as "Alex Sample" and "Rosalind Demonstra").

| # | Requirement | Evidence | Status |
|---|---|---|---|
| 1 | Launch as a genuine native iOS application | `WorldFamilyTreeDNAUITests.testOnboardingDemoTreeAndJarvis` launches the SwiftUI app on an iPhone simulator | ✅ passed in CI (iPhone 16 Pro simulator, iOS 26.2) |
| 2 | Create a new family tree | Onboarding "Create my tree"; `WorldStore.createTree`, used throughout the tests (e.g. `RelationshipTests`) | ✅ engine · app flow not UI-tested |
| 3 | Import a valid GEDCOM file | `GedcomTests.testImport551PreservesEverything`, `testImportGedcom7`, `testGedZipRoundTrip` | ✅ |
| 4 | Display imported ancestors and descendants | Engine traversal: `RelationshipTests.testDeepGenerationsNoLimit`. Display: the UI test finds the root person drawn on the tree canvas | ✅ engine · ✅ UI test |
| 5 | Edit and save family relationships | `PersonEditorView` → `WorldStore.addParent/addPartner`; persistence checked in `RelationshipTests.testAdoptiveStepAndMarriage` and `testChangingRootDoesNotChangeData` | ✅ engine · app flow not UI-tested |
| 6 | Export a valid GEDCOM file | `GedcomTests.testExportRoundTripBothVersions` (5.5.1 and 7 re-imported), `testExportScopesAndLivingRedaction` | ✅ |
| 7 | Import a supported raw DNA format | `RawDNATests.testParsesVendorFormats` (AncestryDNA, 23andMe, MyHeritage, FTDNA synthetic files), `testValidationReportsProblems` | ✅ |
| 8 | Import or manually record DNA match information | `MatchImportTests.testCSVImportsAndClustering`, `testCSVQuotes`; manual entry via `WorldStore.insert(DNAMatch)` (ManualMatchView, origin "manual") | ✅ |
| 9 | Calculate a known cousin relationship | `RelationshipTests.testCousinsSiblingsHalfAndDirect`, `GenealogyDateTests.testKinshipLabels`; the UI test asks J.A.R.V.I.S. and expects "cousin" (passes in CI) | ✅ |
| 10 | Calculate a shared common ancestor | `RelationshipTests.testPedigreeCollapseAndDoubleCousins`, `ThruLinesTests.testSuggestsCommonAncestorFromMatchTree` | ✅ |
| 11 | Search a legitimate external historical source | `ResearchTests.testLiveWikidata` runs against the real Wikidata API in the Linux CI job (`WFT_LIVE_TESTS=1`). Offline tests cover the Internet Archive and Wikidata clients with recorded responses | ✅ (live in CI) |
| 12 | Save a research result with a valid source reference | `ResearchTests.testExpandsAncestryFromWikidataWithCitations` (source with URL, Q-id and licence, plus citations on the person and the relationship) | ✅ |
| 13 | Build a FameLines relationship from a controlled dataset | `FameLinesTests.testDemoVerdictsAreHonest` (Rosalind → related, with path and label), `testConfirmingTheLinkUpgradesPotential` | ✅ |
| 14 | Identify an unsupported famous-relative hypothesis | `testDemoVerdictsAreHonest`: Victor → *potential* (identity link not confirmed); Fabricius → *none*; Aurel → *non-historical layer*, never presented as ancestry | ✅ |
| 15 | Working ThruLines-style suggestion from test data | `ThruLinesTests` (3 tests), `MissionTests.testDNAMatchReviewMissionFindsDemoCommonAncestor` | ✅ |
| 16 | Save and resume a research mission | `MissionTests.testFamousAncestryMissionResumesAfterRestart` (file database reopened), `testPauseResumeCancelAndOfflineWaiting` | ✅ |
| 17 | Detect an impossible family relationship | `EvidenceLockTests.testDetectsImpossibleRelationships` (parent born after child, born after parent's death, death before birth, implausible lifespan, three biological parents, anachronistic place) | ✅ |
| 18 | Reject circular ancestry | `RelationshipTests.testCircularAncestryRejected`, `EvidenceLockTests.testFlagsCircularAncestryInsertedBehindTheEngine` | ✅ |
| 19 | Protect sensitive data | `ResearchTests.testLivingPeopleAreNeverSearched`, `testConsentGateAndOfflineCache`, `testExportScopesAndLivingRedaction`, `EvidenceLockTests.testAIGeneratedEvidenceIsRejected`. App code: Keychain, AES-GCM, Data Protection, Face ID (`App/Core/Security.swift`) | ✅ engine · app crypto not hardware-tested |
| 20 | Compile the iOS device target in GitHub Actions | Workflow step "Device build (Release archive, signing disabled)" | ✅ Release archive for `generic/platform=iOS` (arm64), Xcode 26.3 |
| 21 | Produce an IPA artifact | Artifact `WorldFamilyTreeDNA-V0.1.0-unsigned-ipa`; **unsigned, requires signing before installation** | ✅ produced (≈1.5 MB). Unsigned; not installable until signed |

All statuses above come from GitHub Actions run 49232743783 (branch `claude/worldfamilytree-dna-ios-e5j4fw`) and the local test runs described in BUILD_REPORT.md.
