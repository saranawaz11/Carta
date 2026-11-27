# Tasks: Carta AI Folder Awareness

**Input**: [spec.md](./spec.md), [plan.md](./plan.md), [research.md](./research.md), [data-model.md](./data-model.md), and [contracts](./contracts/folder-ai.md).

**Ownership**: The developer performs all styling, CSS, and UI interaction tasks marked **manual**. Automated implementation may provide backend logic and basic frontend wiring. No new test files or testing tasks are planned.

## Phase 1: Setup

- [X] T001 Confirm existing authenticated local development prerequisites and scripts in `backend/README.md`, `backend/pyproject.toml`, `frontend/README.md`, and `frontend/package.json`; reuse existing dependencies and configuration.

## Phase 2: Foundational

- [X] T002 [P] Extend `backend/schemas.py` additively for chat scope, conversation ID, folder-action proposals, and atomic removal while preserving existing request/stream shapes; define conversation state as "`folder` with an owned folder ID, `all` after an explicit clear, or `inherit` when no scope has yet been established"; require an existing conversation ID for an inherit request and reject invalid combinations.
- [X] T003 [P] Add strict owner-bound conversation/scope and proposal storage in `backend/services/redis_service.py`: proposal fields are "opaque ID, owner, action kind, source/destination folder IDs as applicable, explicit target note IDs, expected folder timestamp and membership/status snapshot, scope, creation and expiration"; use bounded lifetime and atomic claim/cancel, surface missing state and Redis errors, and leave existing visible-history behavior intact.
- [X] T004 [P] Add coordinated folder-then-note locking and stale-state snapshot primitives in `backend/repositories/folders.py`, including existing move/delete paths; preserve note timestamps, folder ordering, ownership, and current drag-and-drop semantics.
- [X] T005 Implement a shared all-or-nothing removal service in `backend/services/folders.py` using T004: input is "nonempty, deduplicated IDs explicitly selected from one owned folder and the observed source folder version" plus each selected note's observed status/version; ensure every note is owned, unchanged, still in that folder, and not trashed; preserve content/status/version and commit all removals or none.

## Phase 3: User Story 1 — Ask within a folder (P1, MVP)

**Goal**: Scope Ask AI by explicit folder or folder view and retain scope safely across follow-ups.

**Independent acceptance**: Ask from two distinct folders, an empty folder, and an unscoped conversation; verify sources, follow-up scope, explicit clear, inaccessible folders, and other-user isolation.

- [X] T006 [P] [US1] Extend `backend/repositories/note_chunks.py` to filter by the resolved owned folder before vector retrieval while preserving archived inclusion, trashed exclusion, and unchanged unscoped search.
- [X] T007 [P] [US1] Extend `backend/repositories/notes.py` with scope-aware owned note reads and source validation; prevent read-by-ID and proposal lookups from accessing out-of-scope or trashed note content.
- [ ] T008 [P] [US1] **Manual developer UI**: add an Ask AI entry to `frontend/app/(app)/folders/[id]/page.tsx` that opens Ask with the current folder ID, without altering the folder list or drag-and-drop.
- [X] T009 [US1] Resolve named, current, retained, and explicitly cleared scopes in `backend/services/chat.py` using owned folder metadata and the current request before model content access; fail closed on missing, inaccessible, or ambiguous references and use the named source folder for cross-folder moves.
- [X] T010 [US1] Extend `backend/llm.py` to apply the resolved scope to every content-bearing search, read, and note-action proposal callback and source list; never send unverified or differently scoped history into a scoped model call.
- [X] T011 [US1] Integrate T003, T006, T007, T009, and T010 in `backend/services/chat.py`: persist trusted scope-bound turns separately from editable history, revalidate source owner/folder/status, retain scope for follow-ups, and report missing scope or Redis state without falling back to all notes.
- [X] T012 [US1] Extend `backend/routes/chat.py` and `backend/schemas.py` so `POST /api/chat` accepts additive scope modes and returns effective scope/conversation ID in the existing stream while legacy requests remain unscoped.
- [X] T013 [US1] Wire folder entry, scope state, stream results, and history compatibility in `frontend/app/(app)/ask/page.tsx` and `frontend/lib/chat-history.ts`, preserving visible history and unscoped search.
- [ ] T031 [US1] **Manual developer UI**: add scope display and clear interactions to `frontend/app/(app)/ask/page.tsx`.

## Phase 4: User Story 2 — Understand note and folder counts (P1)

**Goal**: Answer exact owned counts and folder membership without search keywords.

**Independent acceptance**: Compare total and per-folder counts, unfiled membership, all three statuses, and zero counts against known data for two users.

- [X] T014 [P] [US2] Add exact owner-scoped note aggregates and membership lookup in `backend/repositories/notes.py`; status is "trashed when `deleted_at` is set; otherwise archived when `archived_at` is set; otherwise active" and default counts include active and archived only.
- [X] T015 [P] [US2] Add owner-scoped total-folder and per-folder aggregation support in `backend/repositories/folders.py`, including empty folders and unfiled notes, without changing navbar count behavior.
- [X] T016 [US2] Add aggregate and membership callbacks in `backend/services/chat.py` that apply the active note scope and allow total folder counts without outside note content.
- [X] T017 [US2] Add exact-count and folder/unfiled tools in `backend/llm.py` using T016; report scope and statuses without requiring titles or keywords for counts or using paginated/search result lengths.

## Phase 5: User Story 3 — Manage folders through Carta AI (P2)

**Goal**: Create, rename, delete, and organize owned folders through AI with safe confirmations.

**Independent acceptance**: Create/rename a folder, add a note, cancel and confirm removals/deletion, and verify cross-folder moves, stale actions, and preservation of active, archived, and trashed notes.

- [X] T018 [US3] Extend `backend/repositories/folders.py` to capture and revalidate owned folder membership/status snapshots, including trashed notes, under the T004 locking protocol for proposed actions and folder deletion.
- [X] T019 [US3] Extend `backend/services/folders.py` to execute scoped create/rename/delete/add/remove actions through existing validation and T005; enforce "trimmed name (1–60 characters; case-insensitive uniqueness per owner)", reject trashed moves, and unfile all notes on folder deletion without changing their status.
- [X] T020 [US3] Add folder-operation tools in `backend/llm.py` and callbacks in `backend/services/chat.py` for unambiguous owned targets, source-only content reads on cross-folder moves, and explicit identification of notes outside scope.
- [X] T021 [US3] Implement owner-bound proposals and confirm/cancel execution in `backend/services/chat.py` using T003 and T018–T020; require confirmation for deletion, removal, and every bulk action, atomically claim once, reject stale/expired state, and report actual or uncertain outcomes without replay.
- [X] T022 [US3] Add folder proposal fields and authenticated confirm/cancel routes in `backend/schemas.py` and `backend/routes/chat.py`; support textual confirmation against the same stored proposal and preserve existing note-action confirmation.
- [ ] T023 [P] [US3] **Manual developer UI**: extend proposal display and confirm/cancel interactions in `frontend/app/(app)/ask/page.tsx` and `frontend/components/action-card.tsx`; show affected items, report errors, and refresh folder/note caches after actual changes.

## Phase 6: User Story 4 — Manage folders in the interface (P2)

**Goal**: Improve folder dialogs and safely remove selected notes without deleting them.

**Independent acceptance**: Use both themes and narrow/wide screens; cancel and confirm selected removal, force a stale selection, and delete the open folder without deleting its notes.

- [X] T024 [US4] Expose authenticated `POST /api/folders/{folder_id}/notes/remove` in `backend/routes/folders.py` and `backend/schemas.py` using T005; require the folder timestamp plus each selected note's observed version/status so status-only changes are detected, and update the request shape in `specs/016-carta-ai-folders/contracts/folder-ai.md`.
- [X] T025 [US4] Add the atomic removal request and relevant folder/note cache refresh in `frontend/lib/folders.ts`, carrying the confirmed folder and note snapshots and surfacing conflicts without optimistic partial removal.
- [ ] T026 [P] [US4] **Manual developer UI**: redesign `frontend/components/folder-dialog.tsx` with a clear heading, labeled field, create/cancel controls, and existing name validation/errors; preserve rename behavior and support both themes and screen sizes.
- [ ] T027 [P] [US4] **Manual developer UI**: update the folder-specific delete dialog and open-folder navigation in `frontend/components/folders-nav.tsx` so the warning states notes are not deleted, light/dark and narrow layouts work, and unrelated note-delete and drag-and-drop behavior stays unchanged.
- [ ] T028 [US4] **Manual developer UI**: add folder-only select mode, per-note checkboxes, selected-item confirmation, and a distinct “Remove from folder” action in `frontend/components/note-list.tsx`; use T025, preserve normal note navigation/dragging, and remove no notes on a stale or failed selection.

## Phase 7: Polish & Cross-Cutting Concerns

- [X] T029 [P] Document any added scope, confirmation, and atomic-removal behavior and unchanged environment requirements in `backend/README.md`.
- [X] T030 [P] Document folder-scoped Ask and developer-owned folder UI behavior in `frontend/README.md` without exposing credentials or changing setup conventions.

## Dependencies & Execution Order

- **Setup → Foundation**: T001 precedes T002–T005. T002, T003, and T004 are independent; T005 follows T004.
- **US1**: follows Foundation; T006, T007, and T008 are independent. T009 precedes T010–T012; T011 requires T003, T006, T007, T009, and T010; T013 follows the chat contract.
- **US2**: follows Foundation and the US1 chat integration; T014 and T015 are independent after prior edits to their respective files. T016–T017 follow those aggregates.
- **US3**: follows Foundation and US1 scope/chat integration; T018 → T019 → T020 → T021 → T022. T023 can proceed after US1 and T002, independently of T018–T022 using the documented proposal contract.
- **US4**: follows Foundation and can proceed independently of US2/US3. T024 → T025 → T028; T026 and T027 are independent of each other and of T024.
- **Polish**: T029 and T030 follow the corresponding completed backend/frontend work and can run in parallel.
- Avoid concurrent edits to the same file across stories, especially `backend/services/chat.py`, `backend/llm.py`, `backend/schemas.py`, and `backend/repositories/folders.py`; serialize T022 and T024.

## Parallel Examples

- **US1**: T006, T007, and manual T008 touch separate files.
- **US2**: T014 and T015 touch separate repository files after US1/foundation edits are complete.
- **US3**: manual T023 can proceed alongside T018–T022 once US1 and T002 are complete.
- **US4**: manual T026 and T027 can proceed alongside T024 on separate files.

## Implementation Strategy

1. Complete setup and shared safety foundations.
2. Deliver US1 as the MVP and check its independent acceptance scenario.
3. Add US2 counts, then US3 operations; US4 may progress independently after the foundation.
4. Complete developer-owned UI work and cross-cutting documentation, then use [quickstart.md](./quickstart.md) for end-to-end acceptance.
