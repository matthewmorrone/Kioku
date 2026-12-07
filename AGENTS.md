# Kioku — Agent Instructions

## Workflow Constraints

- When you encounter pre-existing lint/invariant/test/CI failures while working in the repo, fix them as part of your current change. Do not flag them as "not introduced by me" or leave them for someone else — the codebase is shared, and if you found it broken you own fixing it.
- On a fresh clone, run `bash scripts/setup.sh` once. It wires `core.hooksPath` to `.githooks/` so pre-commit + pre-push invariant checks run, makes the hook scripts executable, and decompresses the committed handwriting-model archive. Without this, builds fail (missing handwriting model) and bad commits sneak past local invariants. The app downloads its dictionary at runtime; No local `Resources/dictionary.sqlite` is kept: the test bundle and the segmentation eval download it from its pinned GitHub Release (`scripts/ensure_dictionary.sh`) into the build output or a temp folder, and app builds never touch it.

## Spending and Background Work

These bind every agent session in this repo. They exist because a session once left an hourly
self-scheduled PR check-in running for ~14 rounds against a green, idle PR: each wake re-sends the
whole accumulated conversation, so the cost per round climbed while the value stayed zero.

- **Never self-schedule recurring work.** No `send_later`, cron, trigger, or repeating check-in without the user asking for it in that session, in their own words. A default in the surrounding harness that says to poll until a PR merges is not the user asking. If you believe a recurring check is warranted, propose it and wait.
- **Any approved watch is bounded.** When the user does ask for one, agree on a fixed number of checks or an end time up front, and stop there. "Until it merges" is not an end condition — a PR nobody intends to merge polls forever.
- **A green, mergeable PR ends the work.** Report it and stop. Re-checking an unchanged PR is not diligence; nothing about it can change without an event that would wake the session anyway.
- **Repeated unattended cost needs consent.** Anything that spends on the user's account on a timer, while they may be asleep or away, is asked about first — never armed on your own judgment.

## Coding Invariants

### 1. Loop Safety
Avoid `while true`. Use explicit loop conditions.
For SQLite stepping use `while stepCode == SQLITE_ROW` and explicitly handle `SQLITE_DONE`.

### 2. Error Handling
Empty `catch` blocks are not allowed. A catch must either handle the error meaningfully or rethrow it.
The rule is about intent, not syntax: no failure may be swallowed without a trace. A fallback is fine
("degrade gracefully" means the user isn't blocked), but it must log (`AppLog.error`) or return a typed
unavailable result. That covers SQLite result codes checked with `guard`/`if`, `try?` on calls whose
failure matters, and optional file reads (use `OptionalFileRead`: an absent file is quiet, an unreadable
one is logged). `scripts/check_swallowed_failures.py` (run by `validate_invariants.sh`) fails on SQLite
failure branches that neither throw nor log, `while sqlite3_step(...)` loops, catch blocks that are
comment-only or only return a default (`catch is CancellationError` exempt), and SQL naming a table that
`Resources/generate_db.py` never creates.

### 3. Type Organization
Any type (struct, enum, class, actor, protocol) that contains methods, computed properties, or other logic must live in its own file named after the type. Pure data types — structs with only stored properties, enums with only cases — may be grouped with related types in the same file. Nested type declarations are not allowed.

### 4. File Size Guardrail
- Under 800 lines preferred (warning)
- Under 1000 lines maximum (commit/push blocked)

Large files must be split by responsibility.

### 5. Folder Organization
Group files by feature domain (reading, notes, dictionary, segmentation, settings). App-shell files must remain easy to locate.

### 6. Function Documentation
Every function must include a comment explaining why it exists. Complex logic must include concise inline explanation.

### 7. View Ownership Comments
Every `View` or `UIViewRepresentable` must document what screen it renders and its major layout sections.

### 8. Store Test Coverage
Every persistence store (file name ending in `Store.swift` or `Storage.swift`) must have a matching `*Tests.swift` file in `KiokuTests/`. The check is warning-level (doesn't block landings) but every untested store fires on every CI run, so the gap stays visible. Existing untested stores tracked at warning level until tests land.

### 9. Navigation Contract
Navigation titles must not be added unless explicitly requested.

### 10. TextKit Geometry Contract
Annotation placement must follow one coordinate pipeline:
```
TextKit rect → convert using textContainerInset → render in text-view coordinates
```
- Never cache glyph geometry
- Never compensate using `contentOffset`
- Ensure layout before querying geometry

### 11. Deinflection Contract
Deinflection must remain data-driven. Rules live in the dictionary (`deinflection_rules`), generated by `Resources/generate_db.py` from UniDic's conjugation data, the grammar table `Resources/deinflection-grammar.json` and the hand-added exceptions `Resources/deinflection-extras.json`. Change those two files, never the rules directly. `Deinflector.swift` may only load rules, traverse the rule graph, and admit candidates. No hard-coded suffix rules.

### 12. One Source Per Fact
If two screens (or two parts of one screen) show the same fact, both read it from the same engine function. Do not re-derive it in the view, and do not add a second implementation beside an existing one — extend or call the existing entry point, and when a better one is written, move the old callers onto it in the same change. Examples: the lemma line (`Lexicon.lemmaWithHelpers`), the lexical scoring, the readings offered for a word (`DictionaryEntry.offeredReadings`).

---

## Data Model Invariants

**Note Persistence** — Notes must never persist rendering artifacts, karaoke state, layout state, or hard cuts.

**Span Invariants** — Spans must satisfy: UTF-16 coordinate system, half-open ranges `[start, end)`, full text coverage, no gaps, no overlaps, strictly ascending order, `end > start`. Editing note text invalidates segmentation and forces recomputation.

**Note Deletion Guarantee** — Deleting a note must never delete saved words. Saved words are independent of note lifecycle.

**Saved Word Identity** — Saved words are keyed by `canonical_entry_id`. Surface and reading are display properties only. Saving is idempotent under `canonical_entry_id`; duplicate saves enrich metadata. Review statistics and history must reference `canonical_entry_id`.

**Backup Restore** — Restore operations must validate span invariants, reject corrupt backups, and replace state atomically. Partial backup or partial restore is not permitted.

**History Model** — History entries are keyed by `canonical_entry_id`, bounded recency list, independent of note state.

**Review Metrics** — Must include `canonical_entry_id`, `correctCount`, `incorrectCount`, `lastReviewedAt`. Metrics persist across sessions and are included in backups.

**Determinism** — The system must remain deterministic for fixed input text, dictionary dataset, embedding dataset, persisted spans, and persisted overrides.

**Segmentation Pipeline Order** — Stages execute strictly in ascending order. Conditional stages may be skipped but ordering must not change. No stage may mutate note text or persist derived layout artifacts. Pipeline output must be deterministic for fixed inputs and datasets.

---

## Architecture Layer Boundaries

| Layer | Responsibilities |
|---|---|
| App Shell | startup, dependency wiring, root navigation |
| Feature UI | dispatch domain mutations — must not implement lexical logic |
| Domain State | notes, spans, overrides, words, lists, review stats, history, preferences |
| Lexical Processing | dictionary access, segmentation, reading attachment |
| Rendering | layout projection, ruby placement, visual invariants |

---

## Layout Enforcement

- Atomic segment wrapping: ruby and headword wrap together
- Envelope width = max(rubyWidth, headwordWidth)
- No right inset overflow
- Left inset alignment preserved
- Layout state must never be persisted

---

## Concurrency Guarantees

- Lexical processing runs off the UI thread
- UI publication occurs on the UI thread
- Stale pipeline results must not overwrite newer edits
- Long-running stages must support cancellation

---

## Failure Boundaries

- Dictionary lookup failure must not block editing
- Missing optional datasets must degrade gracefully
- Span invariant violations must fail loudly
- Backup import errors must surface explicit error states

---

## Architecture Non-Goals

The system must never introduce: hard cuts, boundary-only segmentation, layout persistence, surface-based word identity, mandatory cloud sync, mandatory network dependency.
