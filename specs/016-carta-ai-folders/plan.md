# Implementation Plan: Carta AI Folder Awareness

**Feature**: `016-carta-ai-folders` | **Git branch at planning**: `main` | **Date**: 2026-11-24 | **Spec**: [spec.md](./spec.md)

## Summary

Extend the existing Ask AI stream and folder services with enforced folder scope, exact owned-data counts, confirmed folder operations, and transactional bulk removal. Preserve existing unscoped chat and note flows. The developer implements the specified folder UI interactions and styling manually, with minimal existing-component wiring.

## Technical Context

- **Languages**: Python 3.11+ and TypeScript; React 19 and Next.js 16.
- **Dependencies**: FastAPI, SQLAlchemy, PostgreSQL/pgvector, Redis, Clerk, LangGraph/LangChain; SWR and existing dialog components.
- **Storage**: Existing owned folders and notes; Redis-backed chat history and short-lived action proposals. No schema migration is expected unless design review finds an invariant cannot be preserved with existing fields.
- **Validation**: Existing frontend lint/build and manual end-to-end scenarios in [quickstart.md](./quickstart.md); no new test files or testing tasks under the constitution.
- **Platform**: Authenticated web application with a Python backend; browser-accessible API.
- **Performance and scale**: Exact aggregate counts operate on all matching owned rows, not a search page. Existing folder pages load 50 notes at a time; selections include only explicitly selected loaded notes. No new numerical throughput target is specified.
- **Constraints**: Fail closed for unresolved scopes; enforce ownership and scope below the model; retain archived/trashed semantics, confirmation, and all-or-nothing removal; preserve current route search/counts, drag-and-drop, and chat-history behavior.

## Constitution Check

**Pre-research: PASS with documented workflow exception.**

- Ownership and data access: every query and action uses the authenticated owner; no cross-user disclosure.
- LLM and boundaries: LLM orchestration stays in `backend/llm.py`; routes delegate to services and repositories. Frontend uses the authenticated backend only.
- Schema: reuse the existing folder foreign key and statuses; any necessary schema change requires an Alembic migration.
- Minimal change: reuse folder services, chat stream, SWR and existing dialog patterns; no new dependencies are planned.
- Developer ownership: the developer manually performs styling, CSS and UI interaction work; the plan specifies the required UI and backend integration without delegating that work to automated implementation.
- **Workflow exception**: the constitution requests no extra documents; this explicitly invoked planning workflow requires the four short Phase 0/1 artifacts and contracts below. No testing section, test files, or testing tasks are added.

**Post-design: PASS with the same workflow exception.** The design uses existing services and persistence, identifies the developer-owned UI work, and requires migrations only if needed. No unresolved technical clarification remains.

## Decisions

- Enforce resolved scope in every content access and source lookup; reject prompt-only filtering because it can leak other folders.
- Use server-recorded, scope-bound model history and revalidate source membership; reject trusting editable history provenance or forwarding the whole thread because old answers may contain other folders' content.
- Query exact counts directly with owner and status filters; reject counting retrieved search results or paginated folder lists.
- Reuse existing folder validation and an owner-bound, expiring proposal for confirmation; reject trusting editable client-submitted action contents.
- Use one database transaction for selected removals and coordinated stale checks; reject a loop of single-note moves, which commits individually.
- Retain current chat/history and navbar contracts additively; reject replacing those flows or changing unrelated route counts.
- Use the existing delete-modal conventions and folder-specific UI changes; reject changing shared note-delete behavior.

## Project Structure

### Documentation

```text
specs/016-carta-ai-folders/
├── spec.md
├── plan.md
├── research.md
├── data-model.md
├── contracts/folder-ai.md
└── quickstart.md
```

### Source

```text
backend/
├── llm.py, schemas.py, models.py
├── routes/chat.py, routes/folders.py
├── services/chat.py, services/folders.py, services/redis_service.py
└── repositories/note_chunks.py, repositories/notes.py, repositories/folders.py
frontend/
├── app/(app)/ask/page.tsx, app/(app)/folders/[id]/page.tsx
├── components/note-list.tsx, components/folder-dialog.tsx, components/folders-nav.tsx
└── lib/folders.ts, lib/chat-history.ts
```

**Structure Decision**: Extend existing backend route → service → repository boundaries and frontend folder/Ask components; avoid a new subsystem.
