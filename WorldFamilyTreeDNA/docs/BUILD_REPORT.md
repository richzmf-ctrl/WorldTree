# Build and performance report: V0.1.0

Every number here comes from a real run. Nothing is extrapolated.
- The performance figures were measured on Linux x86-64, **not on an iPhone**.
- An A18 Pro is a different machine. Expect different absolute numbers; the scaling trends are what carry over.

## Automated test results

| Suite | Where | Result |
|---|---|---|
| WorldTreeKit, 60 XCTest tests | Linux container (Swift 6.1), this development environment | 60 run, 1 skipped (the live test, which needs network), 0 failures |
| WorldTreeKit, 60 tests, with `WFT_LIVE_TESTS=1` | GitHub Actions `ubuntu-24.04`, `swift:6.1-noble` container | 60 run, 0 failures. `testLiveWikidata` passed against the real Wikidata API |
| WorldTreeKit, `swift test --skip PerformanceTests` | GitHub Actions `macos-15`, Xcode 26.3 | 57 run, 1 skipped (live test), 0 failures |
| iOS app: simulator build, UI test, device archive, IPA | GitHub Actions `macos-15`, Xcode 26.3, iPhone 16 Pro simulator (iOS 26.2) | all passed (run 49232743783); see [CI status](#ci-status-of-the-ios-app) |

## Performance (release build, synthetic people)

**How to reproduce:**
```
WFT_PERF_SIZES=1000,10000,50000,100000 swift test -c release -Xswiftc -enable-testing --filter Performance
```

**Machine:** a 4-core Intel Xeon at 2.3 GHz (cloud VM) running Linux, with the Swift 6.1 release build.

**Synthetic data** (`SyntheticData`, clearly fictional names):
- 25 generations. Every person after the first generation gets a random father and mother from the previous generation, which produces heavy pedigree collapse.
- The newest person's ancestry reaches all 25 generations.
- The GEDCOM benchmark uses a separate generated 5.5.1 file with families.

| Operation | 1,000 | 10,000 | 50,000 | 100,000 |
|---|---:|---:|---:|---:|
| Insert people and parent/partner links (one transaction) | 42 ms | 581 ms | 5.31 s | 9.71 s |
| Load the in-memory family graph | 3.6 ms | 41.5 ms | 253 ms | 661 ms |
| All ancestors of the newest person (every generation) | 0.4 ms | 2.6 ms | 16.4 ms | 34.3 ms |
| Relationship between two people (LCA, label, path) | 0.5 ms | 5.6 ms | 43.8 ms | 103 ms |
| Whole-graph circular-ancestry check | 0.1 ms | 1.3 ms | 6.4 ms | 14.4 ms |
| Name search ("Thomas", 50 results) | 4.3 ms | 7.1 ms | 14.6 ms | 24.9 ms |
| EvidenceLock full check (rules, duplicates, cycles) | 129 ms | 1.20 s | 6.40 s | 15.8 s |
| GEDCOM 5.5.1 import (parse, insert, merge check) | 176 ms | 1.59 s | 9.09 s | 21.2 s |
| GEDCOM export | 146 ms | 1.31 s | 8.28 s | 17.1 s |
| Duplicate-identity scan | 291 ms | 1.57 s | 5.79 s | 11.8 s |
| Database file size | 1.8 MB | 15.0 MB | ≈74 MB ¹ | ≈149 MB ¹ |

¹ For 1k and 10k the database was checkpointed before measuring. The 50k and 100k sizes come from an earlier local run that measured the main file without a forced checkpoint, so they are approximate. The CI runner measured 74.3 MB at 50k with a checkpoint.

| DNA operation | Size | Time |
|---|---|---:|
| Parse a raw file (23andMe format, synthetic) | 660,000 SNPs | 571 ms |
| Kit-to-kit comparison | 660,050 SNPs | 4.7 ms |
| Inheritance model: 33 relationships × 1,500 simulated pairs | once per install; cached on disk afterwards | 5.3 s |

**The same suite on the GitHub `ubuntu-24.04` runner** (run 49232743783, release build, sizes 1k/10k/50k; the `PERF` lines are in the job summary):

| Operation | 10,000 | 50,000 |
|---|---:|---:|
| Insert people and links | 493 ms | 3.31 s |
| Graph load | 34.2 ms | 182 ms |
| Relationship query | 4.0 ms | 19.1 ms |
| EvidenceLock full check | 976 ms | 5.21 s |
| GEDCOM import | 1.35 s | 7.07 s |
| GEDCOM export | 1.14 s | 6.07 s |
| Duplicate scan | 1.12 s | 4.41 s |
| Database size (checkpointed) | 15.0 MB | 74.3 MB |

### Optimizations made during development (before → after, 10,000 people)

| Operation | Before | After | Change |
|---|---:|---:|---|
| EvidenceLock check | 30.3 s | 1.20 s | Cached normalized name keys, ASCII fast path, one bulk query for parent names |
| Duplicate scan | 6.1 s | 1.57 s | Same as above |
| Raw DNA parse (660k SNPs) | 4.66 s | 0.57 s | Byte-level field parsing instead of `String` splitting |
| Synthetic data generation | quadratic | linear | Precomputed parent pools per generation |

### What this means on a phone

- **Interactive queries** (ancestors, relationship, search, cycle check) stay well under the 100 ms needed to feel interactive, up to 100,000 people on the test machine.
- **Bulk operations** at 50k–100k people take seconds to tens of seconds: import, export, EvidenceLock and duplicate scans. The app runs them off the main thread with progress shown.
- The **tree canvas** draws only what is inside the viewport. Descendant layouts are capped at 4,000 nodes per view.
- These are measurements on Linux. **No measurement was taken on an iPhone**, and capacity on an iPhone is not guaranteed.

## CI status of the iOS app

Workflow `.github/workflows/worldfamilytree-dna.yml` on branch `claude/worldfamilytree-dna-ios-e5j4fw`:

| Step | Result |
|---|---|
| Repository validation (no signing material, no real DNA) | passed |
| Linux engine tests and live source test | passed |
| macOS engine tests | passed |
| Simulator build | passed |
| UI test (onboarding → demo → tree → J.A.R.V.I.S. → Discover) | passed: `testOnboardingDemoTreeAndJarvis`, 121 s on the iPhone 16 Pro simulator (iOS 26.2) |
| Device archive (Release, signing disabled) | passed: arm64 Mach-O, app bundle 3.3 MB |
| Unsigned IPA `WorldFamilyTreeDNA-V0.1.0.ipa` | produced: artifact `WorldFamilyTreeDNA-V0.1.0-unsigned-ipa` (≈1.5 MB zipped). **Unsigned; requires signing before installation** |
| Signed IPA | not produced: no signing secrets are configured |
