# Data Model: Carta AI Folder Awareness

## Existing persisted entities

- **Folder**: `id`, owner, trimmed name (1–60 characters; case-insensitive uniqueness per owner), `created_at`, `updated_at`. `updated_at` changes on rename or membership changes.
- **Note**: `id`, owner, nullable `folder_id`, title/content, `updated_at`, `archived_at`, `deleted_at`. A note belongs to at most one folder. Delete-folder's existing foreign-key behavior sets every associated `folder_id` to null, including archived and trashed notes.
- **Status**: trashed when `deleted_at` is set; otherwise archived when `archived_at` is set; otherwise active. Default note counts include active and archived; explicit status counts use these mutually exclusive groups.

## Conversation scope

- **State**: `folder` with an owned folder ID, `all` after an explicit clear, or `inherit` when no scope has yet been established. A folder-view entry establishes its folder; an explicit named folder changes it; an explicit clear suppresses the folder-view scope until another folder is named or entered.
- **Lifecycle**: retain authoritative scope in a separate owner-bound Redis conversation record and reset it only when the conversation is reset or the user changes/clears it. Requests inheriting an existing scope identify that record; an unavailable or missing record is reported, not converted to `all`. A missing, deleted, inaccessible, or ambiguous folder is an error/clarification state, never `all`.
- **History**: retain the existing visible history, and record scope-bound model turns and their source IDs on the server. For scoped model calls use only server-recorded turns whose sources still belong to the owner and scope and remain eligible; do not trust scope or provenance submitted by the client. Existing legacy messages lacking verifiable scope remain visible but are excluded from scoped model context. Keep current unscoped history behavior; report unavailable scoped context instead of falling back to unsafe history.

## Pending folder action

- **Proposal**: opaque ID, owner, action kind, source/destination folder IDs as applicable, explicit target note IDs, expected folder timestamp and membership/status snapshot, scope, creation and expiration. Store in Redis with a bounded lifetime.
- **Transitions**: proposed → confirmed/executing → completed, or proposed → cancelled/expired. Resolve against the stored proposal, not client-edited target fields. Use an atomic Redis compare-and-set or equivalent claim to allow at most one execution per proposal; report an expired, consumed or stale proposal without mutation. Redis failure must be explicit, not treated as an empty proposal. If the execution outcome is uncertain after a failure, report it and require state refresh rather than replaying automatically.
- **Snapshot**: enough owned identifiers, membership and status/version data to identify precisely what the user confirmed, including archived and trashed notes affected by folder deletion. Do not retain note content in the proposal.

## Bulk removal

- **Input**: nonempty, deduplicated IDs explicitly selected from one owned folder and the observed source folder version.
- **Invariant**: all selected notes still belong to that folder, belong to the user, and are not trashed. The source folder and membership snapshot must be unchanged since confirmation.
- **Transition**: in one database transaction set every selected `folder_id` to null, preserve note content/status/version, update the folder timestamp, and commit only if all validations pass. Any conflict or failure rolls back every selected change.
- **Concurrency**: membership mutations and folder deletion must use a consistent folder-then-note lock order, or an equivalent database-enforced serialization, so a change between validation and commit cannot invalidate the confirmed snapshot.

## Aggregate results

- Return exact integer totals, grouped counts including zero values, folder identity or unfiled state, and the statuses and scope included. Never aggregate another user's rows or leak note content outside the active scope.
