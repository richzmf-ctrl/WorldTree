# World Tree ThruLines

ThruLines-style lines from you, through your father and your mother, back to the oldest ancestor in your tree, for example Adam and Eve. There is no generation limit. It shows every cousin, aunt, uncle, niece and nephew at any degree and any number of times removed, plus step, adoptive and in-law relationships. Blood relationships come first.

Where it runs:

| Where | How |
|---|---|
| **Claude** | The page is published as a private Claude artifact ("World Tree ThruLines"). JARVIS uses Claude there, with web search where the account allows it. |
| **iPhone** | The **THRULINES** tab of the WorldFamilyTree app. It works without the Windows headquarters, and the page is bundled inside the app. JARVIS uses Wikidata there. |
| **Any browser** | `WorldTree-ThruLines.html` from the `ios-latest` release. It is one file you open from disk. |

The same code runs in all three: `web/thrulines/engine.js` and `web/thrulines/index.html`.

## What it shows
- **ThruLines.** Every ancestor, grouped by generation and filtered by side (father or mother) and by evidence. Open an ancestor to see your line to them and every relative who descends from them, each with the exact relationship to you.
- **Line to the first ancestor.** The whole line, generation by generation, with a ribbon showing which stretch rests on which evidence.
- **All relatives.** Blood, step, adoptive and in-law relatives, with search and sorting.
- **Relationship finder.** Any two people. It reports every separate blood line (double cousins, pedigree collapse) with both paths and the common ancestors. Half relationships are detected. Step, adoptive and in-law relationships are never labelled as blood.
- **Descendants.** All descendants of any ancestor (for example Adam), with each one's relationship to you and a count per generation.
- **JARVIS.**
  - *Find anyone and connect them:* researches a named person's ancestry upward until it reaches someone in your tree, then adds that line as research.
  - *Ask about your tree:* answers questions from your tree, using the engine as its tools.
  - *Research parents and children:* available on any person, to grow the tree further.
- **My data.** Import a GEDCOM, choose your perspective, export the tree with research as GEDCOM, and remove research additions.

## Evidence layers
Each person gets a layer from the tags in their name (`[SCRIPTURAL]`, `[LEGEND]`, `[MYTH]`) and from their notes ("LEGEND ONLY", "SCRIPTURAL TRADITION", "not proved", "conditional", "provisional", "candidate" and similar). A line lists every layer it passes through, and its *weakest link* is the least certain of them:

Documented → Unproved link → Researched (unverified) → Scripture → Legend → Mythology.

Research additions from JARVIS are never marked documented. Wikidata people take Wikidata's own class (biblical figure, mythical character, legendary or fictional figure). Everyone else is marked *researched, unverified*.

## Engine facts
- Each walk is iterative and breadth first, with no recursion and no depth limit. The tests cover 150 and 20,000 generations.
- Kinship names follow the headquarters engine (`Kinship.cs`). Examples: "146th great-grandfather", "third cousin 146 times removed", "148th great-uncle".
- Multiple `FAMC` records are merged, as in Ancestry exports. `PEDI`, `_FREL` and `_MREL` with values adopted, step, foster or guardian mark a link as non-biological.
- Personal data stays on the device. The page keeps the imported GEDCOM in this browser's or app's IndexedDB. JARVIS's online research sends only the name you typed plus your tree's historical, legendary and scriptural ancestors, never living relatives.

## Tests
`node web/test/thrulines.test.js` uses synthetic people only. It covers parsing and layers, a 150-generation line to Adam, sibling, half-sibling, aunt and uncle, cousin and removal cases, double cousins, step, adoptive and in-law relationships, ThruLines grouping, descendants, search, GEDCOM round trip, the Wikidata connection (with a fake Wikidata) and a 20,000-generation line.

## Installing the iPhone app
The `ios-latest` pre-release on GitHub is replaced on every push and holds `WorldFamilyTree-unsigned.ipa`. iOS installs only signed apps, so sign it with your Apple ID using AltStore, Sideloadly or Xcode (see [INSTALL.md](INSTALL.md)). If you add the signing secrets described in [BUILD.md](BUILD.md), CI also publishes `WorldFamilyTree-signed.ipa`.
