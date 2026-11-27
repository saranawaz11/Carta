# Validation Guide: Carta AI Folder Awareness

## Prerequisites

- Start with configured local backend and frontend environment files; see [backend setup](../../backend/README.md) and [frontend setup](../../frontend/README.md). Use a development database, Redis, Clerk accounts, and an available AI provider; do not put credentials in this document.
- Use two separate signed-in accounts. In the first, create folders `Work`, `Home`, and `Empty`, and several notes with distinct content, including unfiled, archived, and trashed notes. Place a uniquely identifiable answer only in `Home`; create at least one note in the second account.

## Run

In separate PowerShell terminals from the repository root:

```powershell
Set-Location .\backend
uv run fastapi dev
```

```powershell
npm --prefix frontend run dev
```

Open the frontend at `http://localhost:3000` and sign in. For existing frontend checks, run `npm --prefix frontend run lint` and `npm --prefix frontend run build` from the repository root.

## Scenarios and expected outcomes

1. Open `Work`, use its Ask AI action, and ask about content found only in `Home`. The response and sources contain no `Home` or second-account notes; `Empty` never falls back to another folder. Ask about `Home` explicitly, then a follow-up without naming it: the follow-up remains in `Home`. Clear scope and confirm existing all-notes search works.
2. Switch from an unscoped or different-folder conversation to `Work` and ask a follow-up. Prior out-of-scope answer content must not influence the answer or appear in sources. Rename or delete the scoped folder and retry: stale or inaccessible context must not fall back to all notes.
3. Ask for total folder and note counts, per-folder counts, and each status count. Compare with the known data, including zero and unfiled counts; default note counts include archived but exclude trashed notes. Repeat as the second account and verify isolation.
4. Ask AI to create and rename a folder, add a note, then request removal and deletion. Cancel each destructive action and confirm nothing changes; confirm them and check the reported result. Delete a folder containing active, archived, and trashed notes: all remain unfiled with their original status and content.
5. From a populated folder select multiple notes and confirm removal. The chosen notes alone become unfiled. Repeat with one selection moved or deleted in another session before confirmation: no selected note is removed and the failure is reported.
6. Attempt duplicate names, missing and ambiguous references, and a cross-folder move. Names remain case-insensitively unique, ambiguous targets require clarification, and a move reads note content only from its source folder.
7. Check create and delete dialogs on narrow and wide screens in both themes; controls and warning are readable and usable. Deleting the open folder returns to the main notes view. Verify note CRUD, archive/trash, drag-and-drop, and navbar route-specific search and counts still behave as before.

See [interface contracts](./contracts/folder-ai.md) and [data model](./data-model.md) for precise behavior.
