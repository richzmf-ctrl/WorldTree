# Database schema (v1)

The schema is defined in `Sources/WorldTreeKit/Database/Schema.swift`.
- Storage is one SQLite file per installation: `Application Support/WorldFamilyTreeDNA/world.sqlite`.
- The database runs in WAL mode with foreign keys on.
- Migrations are append-only and recorded in `PRAGMA user_version`.

| Group | Tables | Notes |
|---|---|---|
| Trees | `trees`, `persons`, `relationships`, `events` | <ul><li>`trees.kind` is personal, biological, adoptive, combined, reference, match or demo.</li><li>A relationship is `parent` (with `parent_type` biological, adoptive, step, foster, guardian, sealing or unknown) or `partner`.</li><li>Each relationship carries `status`, the EvidenceLock status (verified, strong, partial, unverified, conflicting, insufficient or disproven).</li><li>It also carries a historicity `layer`: documented, disputed, textual, traditional, legendary or mythological.</li><li>`persons.name_key` and `soundex` support search and duplicate detection.</li></ul> |
| Evidence | `sources`, `citations`, `evidence_flags`, `candidates` | <ul><li>A citation points at a person, relationship or event, and says whether it supports or contradicts it.</li><li>`candidates` holds everything waiting for user review: uncertain merges, parent links, record leads and extracted facts.</li></ul> |
| Identity | `identity_links`, `merge_log` | <ul><li>Cross-tree "same person" links have the state proposed, confirmed or rejected. Proposed links are drawn as "unconfirmed link".</li><li>Each merge stores a JSON snapshot so it can be undone.</li></ul> |
| Media | `media` | <ul><li>Vault items.</li><li>`stored_file` is the name of an AES-GCM encrypted file in `Vault/`.</li><li>`ocr_text` holds text from on-device Vision OCR.</li></ul> |
| DNA | `dna_kits`, `dna_matches`, `dna_shared_matches`, `dna_segments` | <ul><li>A kit stores summary statistics and the SHA-256 of the raw file. The raw file itself is kept only as an encrypted copy, and only if the user chooses.</li><li>Matches record `origin`: csv, manual, kitCompare or demo.</li></ul> |
| FameLines | `famous_people`, `famous_collections`, `famous_collection_members`, `fame_results`, `fame_hypotheses` | <ul><li>Each famous person is also a `persons` row, so their ancestry joins the same graph.</li><li>`fame_results` caches verdicts per root person.</li><li>Hypotheses are evaluated against records. They are never evidence themselves.</li></ul> |
| Research | `missions`, `mission_events`, `research_results`, `http_cache`, `outbound_log` | <ul><li>Mission `cursor` JSON lets work resume after the app is killed.</li><li>Every outbound request is logged with host, purpose and bytes.</li></ul> |
| Assistant | `jarvis_memory`, `notifications`, `settings` | <ul><li>Memory stores confirmed facts and preferences, with references to the records behind them.</li><li>Notifications are created only by stored discoveries.</li></ul> |
