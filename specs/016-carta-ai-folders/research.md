# Research: Carta AI Folder Awareness

## Scope enforcement and context

- **Decision**: Resolve an explicit, retained, or folder-view scope before note-content access, validate ownership, and enforce it in retrieval, read-by-ID, action identification, and cited sources. Scope a move between two named folders to its source.
- **Rationale**: `backend/repositories/note_chunks.py` currently searches all non-trashed notes of a user; `backend/services/chat.py` supplies owner-scoped but not folder-scoped callbacks. Prompt instructions alone are not a boundary.
- **Alternatives considered**: Post-filtering retrieved results or prompting the model to stay in a folder can expose content before filtering and lose valid matches.

## Conversation history

- **Decision**: Store authoritative scope and scope-bound model turns separately from the editable Redis-backed visible history, including an explicit cleared state. For scoped model calls use server-recorded turns with revalidated sources, not client-supplied provenance; omit legacy or differently scoped assistant answers when safety cannot be proven. Report unavailable context and never silently turn a failed scope into all-notes search.
- **Rationale**: `frontend/app/(app)/ask/page.tsx` persists client-submitted history and currently sends the last six messages; the existing Redis history read can silently return an empty list on failure. Old assistant answers can contain other folders' note content, and editable provenance is not proof of origin. Existing visible history persistence must remain intact.
- **Alternatives considered**: Forwarding the entire thread leaks prior content; clearing the visible thread changes current behavior.

## Exact counts

- **Decision**: Add owner-scoped aggregate queries for total folders and note counts, grouped by folder and mutually exclusive active/archived/trashed status; report the selected scope and statuses.
- **Rationale**: Existing folder counts exclude trashed notes but do not distinguish statuses; retrieval results and paginated lists cannot provide exact totals.
- **Alternatives considered**: Counting embeddings, search hits, or client-loaded pages is incomplete.

## Confirmations and stale state

- **Decision**: Store each proposed AI folder action as a short-lived Redis record bound to its owner, exact action, targets, scope and observed state. Confirm destructive actions and any operation affecting multiple notes or folders. Confirmation/cancellation refers to its opaque ID; atomically claim a proposal and validate ownership and state again before execution, rejecting expired, consumed, changed, or missing proposals.
- **Rationale**: Existing note proposals carry client-submitted fields and an expected note version; Redis history uses plain last-write-wins writes and provides no atomic claim. Folder deletion and bulk actions need stronger binding and membership checks without changing the existing note-confirmation flow.
- **Alternatives considered**: Accepting arbitrary edited action data or trusting a natural-language “yes” alone can confirm a different action; a new database-backed proposal subsystem adds unnecessary schema and lifecycle overhead.

## Atomic membership changes

- **Decision**: Validate and lock the owned source folder and selected note rows in a consistent order, check captured folder membership/state, then remove all selected memberships in one transaction. Coordinate concurrent membership/deletion paths with the same locking protocol; roll back on any mismatch or failure.
- **Rationale**: Existing single-note moves commit individually and do not update a note's own timestamp; a loop cannot satisfy all-or-nothing or detect every membership change. Folder `updated_at` and a captured membership/status snapshot support stale checks.
- **Alternatives considered**: Sequential calls with client-side rollback risk partial changes and race conditions.

## Interface and compatibility

- **Decision**: Add an Ask AI entry to the folder view, extend the existing chat stream and action UI additively, and provide separate selection/removal controls. The developer performs the styling and UI interaction work manually.
- **Rationale**: Existing Ask, folder navigation, folder dialog, shared delete modal and note views already supply the relevant patterns; folder-specific changes avoid regressions to note deletion and drag-and-drop.
- **Alternatives considered**: A new standalone folder manager or global modal restyle would expand scope and disturb existing flows.
