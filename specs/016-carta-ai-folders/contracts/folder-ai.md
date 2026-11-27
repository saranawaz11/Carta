# Interface Contracts: Folder-Aware AI

All interfaces require the existing authenticated user. IDs from another user are treated as unavailable; no response exposes another user's data.

## Chat stream

`POST /api/chat` retains its existing question, history, pending note action and newline-delimited token/error/done events. Add an optional scope input: `{ mode: "folder", folder_id }`, `{ mode: "all" }` for explicit clear, or `{ mode: "inherit", conversation_id }` for an existing server-owned scope. A folder-view entry supplies its folder ID; explicit folder names and named move sources are resolved by the backend. The `done` event additively returns the effective scope, conversation ID and any folder action proposal. Existing requests with no scope remain compatible with current unscoped behavior.

- Resolve and authorize scope using the current request and permitted folder metadata before retrieval, read-by-ID, history supplied to a model, and source construction. Scope resolution must not receive unverified prior note content. Count queries never require note content. In-scope empty results do not fall back.
- The server records the active conversation pointer, trusted scope-bound model turns, and source provenance separately from editable visible history, and revalidates source ownership, folder and status before reuse. `GET /api/chat/history` returns `messages`, `active_conversation_id`, and `active_scope`; `POST /api/chat/scope` establishes an owned folder scope or clears it to all notes. Legacy or otherwise unverifiable assistant content is not forwarded into scoped model context. Missing inherited state, invalid history, or Redis failures are explicit errors, never an empty/unscoped fallback; explicit clearing restores unscoped search.
- Unknown, ambiguous, stale or inaccessible references produce an explanation or clarification and no unintended reads or changes. Search excludes trashed notes and retains archived notes.
- Exact count answers include the scope and included statuses; grouped results use owned rows and include requested zero counts. Default is active plus archived; trashed is a separate status.

## Folder action proposals

The chat response may contain `folder_action: { id, kind, summary, folder_ids, note_ids, expires_at }` or `folder_result: { proposal_id, executed, message, folder_ids, note_ids }`. Destructive actions and actions affecting multiple notes or folders require confirmation. The stored server-side proposal, not these display fields, is authoritative. `POST /api/chat/folder-actions/{id}/confirm` confirms the specific owned proposal; `POST /api/chat/folder-actions/{id}/cancel` cancels it. For textual confirmation, send the pending proposal ID as `pending_folder_action_id` in the next chat request; the server resolves the same stored proposal and cannot accept replacement targets. Expired, cancelled, consumed, stale or unavailable proposals return an explicit failure without applying the action. Successful responses identify the actual outcome; partial outcomes of non-removal bulk actions identify successes and failures. If the outcome is uncertain after a failure, require a state refresh instead of automatic replay.

Create and rename reuse existing name and ownership validation. Folder deletion preserves all associated note rows and statuses, unfiling them. For all actions, revalidate the captured target state at execution; prevent concurrent confirmations from executing twice.

## Atomic folder removal

`POST /api/folders/{folder_id}/notes/remove` accepts `{ expected_folder_updated_at: timestamp, notes: [{ note_id: UUID, expected_updated_at: timestamp, expected_status: "active" | "archived" }, ...] }` after the user confirms the displayed selection. Timestamps must include timezone offsets; require at least one distinct note ID. On success return `{ removed_note_ids: [UUID, ...], folder: FolderOut }`. Unknown/unowned folder or notes are unavailable; stale membership, trashed notes, changed folder or note state, or an incomplete selection produce a conflict and **no removals**. The server validates and updates all notes in one transaction.

The same atomic service is used by confirmed AI bulk removal. Existing single-note `PUT /api/notes/{id}/folder`, folder endpoints, drag-and-drop and navbar count/search behavior remain unchanged. After a successful change, refresh relevant folder and note caches; if the currently open folder was deleted, navigate to the main notes view.

## Folder-view interaction

The folder view offers Ask AI, select mode with note checkboxes, and a separate confirmed “Remove from folder” action. Create-folder and delete-folder dialogs preserve existing validation; the latter clearly says notes are not deleted and works in both themes and on narrow screens.
