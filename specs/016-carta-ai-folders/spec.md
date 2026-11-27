# Feature Specification: Carta AI Folder Awareness

**Feature Branch**: `main` (existing branch; no branch created)

**Created**: 2026-11-24

**Status**: Draft

**Input**: Folder-aware Carta AI, folder operations, and folder interface improvements.

## Clarifications

### Session 2026-11-24

- Q: After asking about a folder, what should happen when the next question refers to the same topic without naming the folder? → A: Keep the folder scope for follow-ups until the user changes or clears it.
- Q: If one selected note can no longer be removed when a confirmed bulk removal runs, what should happen to the other selected notes? → A: Remove none; report the problem and ask the user to retry.
- Q: When a user asks the assistant to move a note from one named folder to another, which folder may the assistant read note content from? → A: Read note content only from the source folder.
- Q: How should a user start a folder-scoped conversation from a folder view? → A: Add an Ask AI action in each folder view.

## User Scenarios & Testing

### User Story 1 - Ask within a folder (Priority: P1)

A signed-in user asks about a named folder or asks from within a folder and receives an answer based only on eligible notes in that folder.

**Why this priority**: Folder boundaries are essential for trustworthy answers.

**Independent Test**: Ask the same question with notes in two folders, then without a folder scope; check the cited sources and answers.

**Acceptance Scenarios**:

1. **Given** relevant notes in folders A and B, **When** the user asks about A or asks from within A, **Then** the assistant reads and cites only eligible notes in A.
2. **Given** the user is in A, **When** they explicitly ask about B, **Then** B is the scope and no notes outside B are read.
3. **Given** no folder is named, in the current view, or retained from the conversation, **When** the user asks about notes, **Then** existing all-notes search behavior is preserved.
4. **Given** an empty folder or no relevant eligible notes in it, **When** the user asks a question, **Then** the assistant says it cannot answer from that folder and does not search elsewhere.
5. **Given** an ambiguous, missing, or inaccessible folder, **When** the user asks about it, **Then** the assistant requests clarification or reports it unavailable without searching other folders.
6. **Given** a folder-scoped question, including one that named a different folder from the current view, **When** the user asks a follow-up without naming a folder, **Then** the same folder remains in scope until the user changes or clears it.
7. **Given** the user is viewing a folder, **When** they select its Ask AI action, **Then** Ask AI opens with that folder as the conversation scope.

### User Story 2 - Understand note and folder counts (Priority: P1)

A user asks for folder membership or exact note and folder counts, including counts by status, without supplying note titles or search keywords.

**Why this priority**: Counts and membership are basic folder awareness, not approximate search results.

**Independent Test**: Compare answers with a known set of filed, unfiled, active, archived, and trashed notes.

**Acceptance Scenarios**:

1. **Given** known folders and notes, **When** the user asks for total folders, total notes, or notes per folder, **Then** the assistant reports exact counts and identifies the scope and included statuses.
2. **Given** a note in a folder and an unfiled note, **When** the user asks where each belongs, **Then** the assistant reports the folder name or that the note is unfiled.
3. **Given** active, archived, and trashed notes, **When** the user asks for counts by status, **Then** each requested status is counted exactly, including zero counts.
4. **Given** an active folder scope, **When** the user asks for a note count, **Then** the count concerns only that folder; a request for the user's total folder count does not require reading notes elsewhere.

### User Story 3 - Manage folders through Carta AI (Priority: P2)

A user asks the assistant to create, rename, or delete a folder, or add or remove notes from a folder, with confirmation before destructive or bulk changes.

**Why this priority**: Conversational organization builds on reliable folder identification and ownership.

**Independent Test**: Create and rename a folder, move a note into it, then confirm and cancel removal and deletion requests.

**Acceptance Scenarios**:

1. **Given** a valid unused folder name, **When** the user asks to create or rename a folder, **Then** the assistant performs the requested change and reports the result.
2. **Given** a note and destination are unambiguously identified, **When** the user asks to add the note to the folder, **Then** the note is assigned there without changing its content or status.
3. **Given** a removal, folder deletion, or change affecting multiple notes, **When** requested, **Then** the assistant identifies the action and affected items and waits for explicit confirmation before changing anything.
4. **Given** a pending confirmation, **When** the user cancels or does not confirm, **Then** nothing changes; after confirmation, the assistant reports the actual outcome.
5. **Given** a folder containing active, archived, and trashed notes, **When** its deletion is confirmed, **Then** the folder is deleted and all its notes remain intact and become unfiled.
6. **Given** a duplicate name or an ambiguous or missing folder or note, **When** an operation is requested, **Then** no unintended change occurs and the assistant explains the problem or asks the user to identify the target.
7. **Given** a request to move a note from named folder A to named folder B, **When** the assistant identifies and moves it, **Then** it reads note content only from A and uses only the destination details needed for the move.

### User Story 4 - Manage folders in the interface (Priority: P2)

A user creates or deletes a folder using improved dialogs, or selects several notes inside a folder and removes them from the folder without deleting them.

**Why this priority**: Clear dialogs and bulk removal make everyday organization safer.

**Independent Test**: Use the dialogs in light and dark themes at narrow and wide screen sizes, then select and remove multiple folder notes.

**Acceptance Scenarios**:

1. **Given** the user opens the redesigned create-folder dialog, **When** they enter a valid name and submit, **Then** the folder is created; invalid or duplicate names are explained without creating one.
2. **Given** the user opens the delete-folder dialog in either theme or on a narrow screen, **When** it is displayed, **Then** its controls and text remain readable and usable and it clearly states that notes are not deleted.
3. **Given** a folder with multiple visible notes, **When** the user enters select mode, **Then** each note has a checkbox and the user can choose notes for a separate “Remove from folder” action.
4. **Given** selected notes, **When** the user confirms bulk removal, **Then** only the selected notes become unfiled and their content and status remain unchanged; cancelling changes nothing.
5. **Given** the currently open folder is deleted, **When** deletion succeeds, **Then** the user is taken to the main notes view and is not left in a stale folder view.
6. **Given** one selected note can no longer be removed, **When** confirmed bulk removal is attempted, **Then** none of the selected notes are removed and the user is told to retry.

### Edge Cases

- Folder names are trimmed and compared case-insensitively; duplicate names are rejected for the same user.
- If a name or reference has multiple plausible matches, ask the user to choose before reading note content or changing data.
- An empty folder yields zero counts and no fallback to other folders.
- Archived notes remain eligible for folder-scoped search and may be moved without changing their status; trashed notes are excluded from search and cannot be moved.
- A trashed note retains its folder association until the folder is deleted or the note is restored; deleting the folder makes it unfiled without restoring it.
- If a target or membership changes before confirmation, do not apply the stale action; report the change and require a fresh request.
- Bulk removal is all-or-nothing: if any selected note cannot be removed, none are removed and the user is told to retry.
- Failures are reported without claiming success; any partial outcome for other bulk actions identifies which notes changed and which did not.
- Another user's folders and notes are never disclosed, counted, or changed.

## Requirements

### Functional Requirements

- **FR-001**: The assistant MUST scope note-content reads and cited sources to the explicitly named folder, otherwise to the retained scope, otherwise to the current folder context unless that scope was explicitly cleared. A folder scope remains in effect for follow-ups until the user changes or clears it. For a move between two named folders, the source folder is the note-content scope.
- **FR-002**: With no named, current, or retained folder scope, the assistant MUST preserve existing all-notes search behavior, including archived-note inclusion and trashed-note exclusion. Explicitly clearing the scope restores all-notes search until the user names another folder or starts a conversation from a folder view.
- **FR-003**: The assistant MUST resolve references to existing folders within the signed-in user's folders; if a reference is missing, inaccessible, or ambiguous, it MUST explain or request clarification and MUST NOT fall back to another folder or all notes. A proposed name for a new folder is not a reference to an existing folder.
- **FR-004**: The assistant MUST identify a note's folder or unfiled state and answer exact total, per-folder, and status-based note counts and total folder counts without requiring note names or keywords.
- **FR-005**: Unless the user requests a status explicitly, note counts MUST include active and archived notes and exclude trashed notes. Status counts MUST distinguish active, archived, and trashed notes; a trashed note counts only as trashed even if it was previously archived. Answers MUST state the included statuses and scope.
- **FR-006**: Within a folder-scoped conversation, note counts and note membership answers MUST concern that folder only; a request for the user's total number of folders may be answered without reading note contents outside the scope.
- **FR-007**: The assistant MUST support creating, renaming, and deleting owned folders and adding or removing owned notes from folders. Notes have at most one folder; adding a note already filed elsewhere moves it rather than copying it.
- **FR-008**: Folder names MUST be non-empty after trimming, no longer than 60 characters, and unique per user without regard to case; invalid or duplicate names MUST be reported without changing data.
- **FR-009**: The assistant MUST request explicit confirmation identifying the action and affected folders or notes before deleting a folder, removing notes from a folder, or performing any operation affecting multiple notes. Cancellation or absence of confirmation MUST leave data unchanged.
- **FR-010**: The assistant MUST NOT read note contents outside the resolved folder when carrying out folder operations. For a move between two named folders, it MUST use only destination details needed for the move. If an add operation refers to a note outside the resolved scope, the user MUST explicitly identify it; only the information needed to identify and move it may be used.
- **FR-011**: Deleting a folder MUST leave every associated note, including archived and trashed notes, intact and unfiled, with content and status unchanged.
- **FR-012**: The redesigned create-folder dialog MUST present a clear heading, labeled name field, and distinct create and cancel controls, support existing folder name validation, and communicate errors. The delete-folder dialog MUST be usable at narrow and wide screen sizes in light and dark themes and clearly state that its notes are not deleted.
- **FR-013**: A folder view MUST provide a select mode with note checkboxes and a bulk “Remove from folder” action distinct from note deletion. The action MUST identify the selection and require confirmation. Bulk removal through either the interface or assistant MUST remove all selected notes or none; if any selected note cannot be removed, it MUST report the problem and request a retry.
- **FR-014**: After deletion of the currently open folder, the user MUST be taken to the main notes view; an unavailable folder MUST NOT remain presented as an active folder.
- **FR-015**: Archived notes MUST remain searchable and movable without status change; trashed notes MUST remain excluded from search and ineligible for moves or removal, except that deleting their folder unfiles them.
- **FR-016**: Every read, count, and change MUST be limited to the signed-in user's data. Missing, inaccessible, stale, or failed operations MUST be reported without an incorrect success claim; partial outcomes for bulk actions other than removal MUST identify successes and failures.
- **FR-017**: Existing note creation, viewing, editing, and deletion; archive and trash flows; drag-and-drop; unscoped AI search; and navbar per-route search and counts MUST remain unchanged.
- **FR-018**: Each folder view MUST provide an Ask AI action that opens Ask AI with that folder as the conversation scope.

### Key Entities

- **Folder**: A named collection owned by one user, with a unique normalized name.
- **Note**: An owned item that is unfiled or belongs to one folder and has an active, archived, or trashed status.
- **Folder context**: The one folder that limits the assistant's note-content reads for a request.
- **Pending confirmation**: The specific proposed destructive or bulk action and its affected items, awaiting user approval.

## Success Criteria

### Measurable Outcomes

- **SC-001**: In all folder-scoped acceptance cases, 100% of note-content sources belong to the resolved folder and signed-in user; no missing or ambiguous folder causes an all-notes fallback.
- **SC-002**: For an account containing at least two folders, unfiled notes, and all three statuses, 100% of requested total, per-folder, and status counts match the known data, including zero values.
- **SC-003**: In all tested cancellation and unconfirmed-action cases, zero affected folders or notes change; confirmed folder deletion preserves 100% of associated notes and their statuses.
- **SC-004**: At least 90% of representative users can create a folder and remove two selected notes from it within two minutes without deleting either note.
- **SC-005**: At narrow and wide viewport sizes in both themes, 100% of the create and delete dialog controls and deletion warning remain visible, readable, and operable.
- **SC-006**: Existing all-notes search, note CRUD, archive/trash, drag-and-drop, and navbar search and count acceptance cases retain their prior outcomes.

## Assumptions

- Existing signed-in user identity and folder ownership govern every interaction.
- An explicitly named folder overrides the folder from which the user asks; its scope persists for follow-ups in the current conversation until changed or cleared. Existing conversation reset behavior remains unchanged.
- “Total notes” defaults to non-trashed notes, including archived notes; users may explicitly request trashed counts.
- If a request cannot identify one folder or note safely, clarification takes precedence over guessing.
- Existing folder naming, note status, and single-folder membership rules remain in force.
- Dialog redesign includes clear, accessible controls; no specific visual style beyond the requested theme and responsive behavior is prescribed.
