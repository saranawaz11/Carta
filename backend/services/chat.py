from collections.abc import Iterator
from datetime import datetime
import re
from typing import Any
from uuid import UUID, uuid4

from fastapi import BackgroundTasks, HTTPException, status
from sqlalchemy.orm import Session

import llm
from repositories import note_chunks as chunks_repository
from repositories import notes as notes_repository
from repositories import folders as folders_repository
from schemas import (
    AllNotesScope,
    ChatRequest,
    FolderActionInput,
    FolderScope,
    InheritScope,
    NoteUpdate,
)
from services import (
    embedding,
    folders as folders_service,
    notes as notes_service,
    redis_service,
    tasks as tasks_service,
)

SYNC_BATCH = 5

_YES = {
    "yes", "y", "yeah", "yep", "yup", "ok", "okay", "sure", "confirm",
    "go ahead", "do it", "proceed", "yes please", "please do", "confirmed",
}
_NO = {
    "no", "n", "nope", "cancel", "stop", "dont", "do not", "never mind",
    "nevermind", "no thanks",
}


def set_scope(
    db: Session, user_id: str, scope: FolderScope | AllNotesScope
) -> UUID:
    if isinstance(scope, FolderScope):
        folders_service.get_owned_folder(db, scope.folder_id, user_id)
    conversation_id = uuid4()
    redis_service.create_scoped_conversation(
        user_id,
        conversation_id,
        redis_service.ScopedConversation(owner_id=user_id, scope=scope),
    )
    return conversation_id


def _quick_decision(text: str) -> str | None:
    cleaned = "".join(c for c in text.lower() if c.isalnum() or c == " ")
    cleaned = " ".join(cleaned.split())
    if cleaned in _YES:
        return "confirm"
    if cleaned in _NO:
        return "cancel"
    return None


def _folder_decision(text: str) -> str | None:
    decision = _quick_decision(text)
    if decision:
        return decision
    cleaned = " ".join(
        "".join(c for c in text.lower() if c.isalnum() or c == " ").split()
    )
    if re.fullmatch(
        r"(?:yes|sure|confirm|i confirm|go ahead)(?: please)?"
        r"(?: (?:delete|remove|move|create|rename|do)(?: (?:it|them|the folder|the notes|the action))?)?",
        cleaned,
    ):
        return "confirm"
    if re.fullmatch(
        r"(?:no|cancel|stop|do not|dont)(?: please)?"
        r"(?: (?:delete|remove|move|create|rename|the action|it|them))?",
        cleaned,
    ):
        return "cancel"
    return None


def _resolve_scope(
    db: Session, user_id: str, request: ChatRequest
) -> tuple[
    FolderScope | AllNotesScope | None,
    UUID | None,
    redis_service.ScopedConversation | None,
]:
    folder_names = folders_repository.list_folder_names(db, user_id)
    decision_only = bool(
        (request.pending_folder_action_id and _folder_decision(request.question))
        or (request.pending_action and _quick_decision(request.question))
    )
    if decision_only:
        intent = llm.FolderScopeIntent(kind="unchanged")
    else:
        intent = llm.resolve_folder_scope(request.question, folder_names)
    conversation_id = None
    conversation = None
    scope: FolderScope | AllNotesScope | None = None
    if isinstance(request.scope, InheritScope):
        conversation_id = request.scope.conversation_id
        conversation = redis_service.get_scoped_conversation(user_id, conversation_id)
        scope = conversation.scope
    elif isinstance(request.scope, (FolderScope, AllNotesScope)):
        scope = request.scope
    mentions = [] if decision_only else [
        (match.start(), name)
        for name in folder_names
        if (match := re.search(r"(?<!\w)" + re.escape(name) + r"(?!\w)", request.question, re.IGNORECASE))
    ]
    mentions.sort()
    has_folder_reference = bool(re.search(r"\bfolders?\b", request.question, re.IGNORECASE))
    general_folder_creation = bool(re.match(
        r"^\s*(?:please\s+)?(?:create|make|add)\s+(?:a\s+)?(?:new\s+)?folder\b",
        request.question,
        re.IGNORECASE,
    )) and not re.search(r"\b(?:and|then|also)\b", request.question, re.IGNORECASE)
    general_folder_counts = bool(re.search(
        r"\bhow\s+many\s+folders\b|\b(?:each|all|per)\s+folders?\b|\bfolder\s+count\b",
        request.question,
        re.IGNORECASE,
    )) and not re.search(
        r"\b(?:in|inside|from|within)\s+(?:the\s+)?(?!each\b|all\b)[^?.,!]*\bfolder\b",
        request.question,
        re.IGNORECASE,
    )
    has_scoped_phrase = any(
        re.search(r"\b(?:in|inside|within|from)\s+(?:the\s+)?$", request.question[max(0, position - 30):position], re.IGNORECASE)
        for position, _ in mentions
    )
    if intent.kind == "clear" and not re.search(
        r"\b(?:search|use|check|include|across)\s+(?:all|every)\s+(?:my\s+)?notes\b"
        r"|\b(?:clear|remove|reset)\s+(?:the\s+)?(?:folder\s+)?scope\b",
        request.question,
        re.IGNORECASE,
    ):
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail="Please confirm whether you want to search all notes.",
        )
    if intent.kind == "clear" and has_folder_reference and not re.search(
        r"\b(?:clear|remove|reset)\s+(?:the\s+)?folder\s+scope\b",
        request.question,
        re.IGNORECASE,
    ):
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail="Please confirm whether you want to search all notes.",
        )
    if intent.kind == "clear" and mentions and not re.search(
        r"\b(?:clear|remove|reset)\s+(?:the\s+)?(?:folder\s+)?scope\b",
        request.question,
        re.IGNORECASE,
    ):
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail="Please confirm whether you want to search all notes.",
        )
    if intent.kind not in {"named", "clear"} and mentions and not general_folder_creation:
        retained = scope.folder_id if isinstance(scope, FolderScope) else None
        if retained is None or any(
            (folder := folders_repository.find_folder_by_name(db, user_id, name)) is None
            or folder.id != retained
            for _, name in mentions
        ):
            raise HTTPException(
                status_code=status.HTTP_409_CONFLICT,
                detail="Please clarify whether you mean the named folder.",
            )
    if intent.kind == "unchanged" and (
        has_scoped_phrase
        or (
            has_folder_reference and request.scope is None
            and not general_folder_counts and not general_folder_creation
        )
    ):
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail="Please identify the folder you mean.",
        )
    if intent.kind == "ambiguous":
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail="Please identify the folder you mean.",
        )

    if intent.kind == "named":
        if not intent.folder_name or not intent.folder_name.strip():
            raise HTTPException(
                status_code=status.HTTP_409_CONFLICT,
                detail="Please identify the folder you mean.",
            )
        if not re.search(
            r"(?<!\w)" + re.escape(intent.folder_name.strip()) + r"(?!\w)",
            request.question,
            re.IGNORECASE,
        ):
            raise HTTPException(
                status_code=status.HTTP_409_CONFLICT,
                detail="Please identify the folder you mean.",
            )
        if len(mentions) > 1:
            first_position, first_name = mentions[0]
            between = request.question[first_position + len(first_name):mentions[1][0]]
            if (
                first_name.casefold() != intent.folder_name.strip().casefold()
                or not re.search(r"\bfrom\b", request.question[:first_position], re.IGNORECASE)
                or not re.search(r"\bto\b", between, re.IGNORECASE)
            ):
                raise HTTPException(
                    status_code=status.HTTP_409_CONFLICT,
                    detail="Please identify one folder or the source folder.",
                )
        folder = folders_repository.find_folder_by_name(
            db, user_id, intent.folder_name.strip()
        )
        if folder is None:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="The requested folder is unavailable.",
            )
        scope = FolderScope(mode="folder", folder_id=folder.id)
    elif intent.kind == "clear":
        scope = AllNotesScope(mode="all")

    if isinstance(scope, FolderScope):
        folders_service.get_owned_folder(db, scope.folder_id, user_id)
    if scope is None:
        return None, None, None
    if conversation is None:
        conversation_id = uuid4()
        conversation = redis_service.ScopedConversation(owner_id=user_id, scope=scope)
        redis_service.create_scoped_conversation(user_id, conversation_id, conversation)
    elif conversation.scope != scope:
        conversation = conversation.model_copy(update={"scope": scope, "turns": []})
        conversation = redis_service.save_scoped_conversation(
            user_id, conversation_id, conversation, activate=True
        )
    return scope, conversation_id, conversation


def _scoped_history(
    db: Session,
    user_id: str,
    folder_id: UUID,
    conversation: redis_service.ScopedConversation,
) -> tuple[list[dict[str, str]], dict[UUID, redis_service.NoteSnapshot]]:
    history = []
    sources: dict[UUID, redis_service.NoteSnapshot] = {}
    for turn in conversation.turns:
        if turn.role == "assistant":
            if turn.source_snapshots is None:
                continue
            valid = True
            for snapshot in turn.source_snapshots:
                current = notes_repository.get_note_status_snapshot(
                    db, snapshot.note_id, user_id, folder_id
                )
                if (
                    current is None
                    or current != (snapshot.updated_at, snapshot.status)
                ):
                    valid = False
                    break
            if not valid:
                continue
            sources.update({snapshot.note_id: snapshot for snapshot in turn.source_snapshots})
        history.append({"role": turn.role, "content": turn.content})
    return history, sources


def _sync_scoped_note(
    db: Session, user_id: str, folder_id: UUID, note_id: UUID
) -> None:
    if not folders_repository.lock_owned_folders(db, {folder_id}, user_id):
        db.rollback()
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="The requested folder is unavailable.",
        )
    notes = folders_repository.lock_scoped_notes(db, {note_id}, user_id, folder_id)
    if not notes:
        db.rollback()
        return
    embedding.sync_note(db, note_id)
    db.commit()


def ask(
    db: Session,
    clerk_user_id: str,
    request: ChatRequest,
    background: BackgroundTasks,
) -> Iterator[dict[str, Any]]:
    scope, conversation_id, conversation = _resolve_scope(db, clerk_user_id, request)
    folder_id = scope.folder_id if isinstance(scope, FolderScope) else None
    if scope is not None and conversation_id is not None:
        yield {
            "token": "",
            "scope": scope.model_dump(mode="json"),
            "conversation_id": str(conversation_id),
        }
    history = [message.model_dump() for message in request.history[-6:]]
    snapshots: dict[UUID, redis_service.NoteSnapshot] = {}
    explicit_note_ids: set[UUID] = set()
    explicit_note_titles: dict[UUID, str] = {}
    scope_externally_identified = False
    folder_action_attempted = False
    if folder_id is not None and conversation is not None:
        history, snapshots = _scoped_history(db, clerk_user_id, folder_id, conversation)
    synced = False

    def search(vector: list[float], limit: int, user_id: str) -> list[dict]:
        nonlocal synced
        if not synced:
            for note_id in chunks_repository.notes_needing_sync(
                db, clerk_user_id, SYNC_BATCH, folder_id
            ):
                if folder_id is None:
                    embedding.sync_note(db, note_id)
                else:
                    _sync_scoped_note(db, clerk_user_id, folder_id, note_id)
            synced = True
        chunks = chunks_repository.similar_chunks(db, user_id, vector, limit, folder_id)
        if folder_id is not None:
            for chunk in chunks:
                remember(redis_service.NoteSnapshot(
                    note_id=chunk["note_id"],
                    updated_at=chunk["updated_at"],
                    status="archived" if chunk["archived_at"] is not None else "active",
                ))
        return chunks

    def remember(snapshot: redis_service.NoteSnapshot) -> None:
        previous = snapshots.get(snapshot.note_id)
        if previous is not None and previous != snapshot:
            raise HTTPException(
                status_code=status.HTTP_409_CONFLICT,
                detail="Folder contents changed. Please ask again.",
            )
        snapshots[snapshot.note_id] = snapshot

    def create(title: str, content: str, user_id: str):
        return notes_service.create_note(
            db, user_id, background, title=title, content=content
        )

    def create_task(title: str, due_at, due_has_time: bool, user_id: str):
        return tasks_service.create_task(db, user_id, title, due_at, due_has_time)

    def get_note(note_id: UUID, user_id: str):
        note = notes_repository.get_chat_note(db, note_id, user_id, folder_id)
        if folder_id is not None and note is not None:
            remember(redis_service.NoteSnapshot(
                note_id=note.id,
                updated_at=note.updated_at,
                status="archived" if note.archived_at is not None else "active",
            ))
        return note

    def counts(user_id: str) -> dict:
        return {
            "scope": scope.model_dump(mode="json") if scope else {"mode": "all"},
            "notes": notes_repository.note_status_counts(db, user_id, folder_id),
            **folders_repository.folder_status_counts(db, user_id, folder_id),
        }

    def memberships(title: str, user_id: str) -> list[dict]:
        results = notes_repository.find_note_memberships(db, user_id, title, folder_id)
        for result in results:
            updated_at = result.pop("updated_at")
            if folder_id is not None:
                remember(redis_service.NoteSnapshot(
                    note_id=UUID(result["note_id"]),
                    updated_at=updated_at,
                    status=result["status"],
                ))
        return results

    def explicit_membership(title: str, user_id: str) -> list[dict]:
        nonlocal scope_externally_identified
        title = title.strip()
        if not re.search(r"\b(?:move|add|put|file|place|assign)\b", request.question, re.IGNORECASE):
            raise HTTPException(status_code=409, detail="Identify the note in a request to move it.")
        if not title or not re.search(
            r"(?<!\w)" + re.escape(title) + r"(?!\w)", request.question, re.IGNORECASE
        ):
            raise HTTPException(status_code=409, detail="Identify the note explicitly by its exact title.")
        results = notes_repository.find_note_memberships(db, user_id, title)
        for result in results:
            result.pop("updated_at")
            if folder_id is not None and result["folder_id"] != str(folder_id):
                scope_externally_identified = True
        if len(results) == 1:
            note_id = UUID(results[0]["note_id"])
            explicit_note_ids.add(note_id)
            explicit_note_titles[note_id] = title
        return results

    def folder_notes_for_action(target_id: UUID, user_id: str) -> list[dict]:
        if folder_id is not None and target_id != folder_id:
            raise HTTPException(status_code=409, detail="The folder is outside the current scope.")
        folders_service.get_owned_folder(db, target_id, user_id)
        results = folders_repository.list_movable_note_metadata(db, user_id, target_id)
        for result in results:
            updated_at = result.pop("updated_at")
            if folder_id is not None:
                remember(redis_service.NoteSnapshot(
                    note_id=UUID(result["note_id"]),
                    updated_at=updated_at,
                    status=result["status"],
                ))
        return results

    def manage_folder(action: FolderActionInput, user_id: str) -> dict:
        nonlocal folder_action_attempted
        if folder_action_attempted:
            return {"error": "Only one folder action can be processed per request."}
        folder_action_attempted = True
        identified = explicit_note_ids | {
            note_id for note_id in action.note_ids
            if str(note_id).lower() in request.question.lower()
        }
        stored = folders_service.propose_action(
            db, user_id, action, scope or AllNotesScope(mode="all"), identified
        )
        name_prefix = (
            r"\bfolder\s+(?:(?:named|called)\s+)?"
            if action.kind == "create_folder"
            else r"\b(?:to|as)\s+"
        )
        named = bool(action.name and re.search(
            name_prefix + r"[\"']?" + re.escape(action.name.strip()) + r"(?!\w)",
            request.question, re.IGNORECASE,
        ))
        immediate = action.kind == "create_folder" and named
        if action.kind == "rename_folder" and named and action.folder_id is not None:
            target = folders_repository.get_folder(db, action.folder_id, user_id)
            immediate = bool(
                target
                and (
                    folder_id == target.id
                    or re.search(
                        r"(?<!\w)" + re.escape(target.name) + r"(?!\w)",
                        request.question,
                        re.IGNORECASE,
                    )
                )
            )
        if action.kind == "add_notes" and len(action.note_ids) == 1:
            note_id = action.note_ids[0]
            immediate = str(note_id).lower() in request.question.lower()
            note_title = explicit_note_titles.get(note_id)
            unique_title = note_title is not None
            if not immediate:
                if note_title is None:
                    note = notes_repository.get_chat_note(db, note_id, user_id, folder_id)
                    note_title = note.title if note is not None else None
                if note_title and not unique_title:
                    matches = notes_repository.find_note_memberships(
                        db, user_id, note_title, folder_id
                    )
                    unique_title = len(matches) == 1 and matches[0]["note_id"] == str(note_id)
                if note_title and unique_title:
                    immediate = bool(re.search(
                        r"\bnote\s+(?:(?:named|called|titled)\s+)?[\"']?"
                        + re.escape(note_title) + r"(?!\w)",
                        request.question,
                        re.IGNORECASE,
                    ))
        if (
            re.search(
                r"\b(?:and|then|also|all|both|multiple|several)\b|[,;]",
                request.question,
                re.IGNORECASE,
            )
            or len(re.findall(
                r"\b(?:create|make|rename|delete|remove|move|add|put|file)\b",
                request.question,
                re.IGNORECASE,
            )) > 1
        ):
            immediate = False
        imperative = {
            "create_folder": r"create|make|add",
            "rename_folder": r"rename",
            "add_notes": r"move|add|put|file|place|assign",
        }.get(action.kind)
        if immediate and (
            imperative is None
            or not re.match(
                r"^\s*(?:please\s+)?(?:" + imperative + r")\b",
                request.question,
                re.IGNORECASE,
            )
        ):
            immediate = False
        if immediate:
            result = folders_service.resolve_action(db, user_id, stored.proposal.id, "confirm")
            return {"folder_result": result.model_dump(mode="json")}
        return {"folder_action": stored.proposal.model_dump(mode="json")}

    pending = request.pending_action
    if pending and request.pending_folder_action_id:
        raise HTTPException(
            status_code=409,
            detail="Resolve the pending note and folder actions separately.",
        )
    if pending and folder_id is not None:
        pending_note = get_note(pending.note_id, clerk_user_id)
        if pending_note is None:
            raise HTTPException(
                status_code=status.HTTP_409_CONFLICT,
                detail="The pending note is unavailable in this folder.",
            )
        pending = pending.model_copy(
            update={"note_title": pending_note.title or "Untitled"}
        )

    def resolve(decision: str) -> dict[str, Any]:
        if pending is None or decision != "confirm":
            return {
                "decision": "cancel",
                "executed": False,
                "message": "Okay, I left the note unchanged.",
            }
        try:
            if folder_id is not None:
                folders = folders_repository.lock_owned_folders(
                    db, {folder_id}, clerk_user_id
                )
                if not folders:
                    db.rollback()
                    return {
                        "decision": "confirm",
                        "executed": False,
                        "message": "The folder is no longer available.",
                    }
                notes = folders_repository.lock_scoped_notes(
                    db, {pending.note_id}, clerk_user_id, folder_id
                )
                if not notes:
                    db.rollback()
                    return {
                        "decision": "confirm",
                        "executed": False,
                        "message": "The pending note is no longer available in this folder.",
                    }
            result = confirm(
                db,
                clerk_user_id,
                pending.action,
                pending.note_id,
                pending.expected_updated_at,
                pending.changes,
                background,
            )
        except HTTPException as error:
            db.rollback()
            return {
                "decision": "confirm",
                "executed": False,
                "message": f"Could not apply the action: {error.detail}",
            }
        return {
            "decision": "confirm",
            "executed": True,
            "message": result["message"],
        }

    decision = (
        _folder_decision(request.question)
        if request.pending_folder_action_id
        else _quick_decision(request.question) if pending else None
    )
    if decision and request.pending_folder_action_id:
        stored = redis_service.get_folder_action(clerk_user_id, request.pending_folder_action_id)
        if stored.scope != (scope or AllNotesScope(mode="all")):
            raise HTTPException(status_code=409, detail="The pending folder action belongs to a different scope.")
        result = folders_service.resolve_action(
            db, clerk_user_id, request.pending_folder_action_id, decision
        )
        yield {"token": result.message}
        yield {
            "done": {
                "answer": result.message,
                "sources": [],
                "pending_action": None,
                "folder_action": None,
                "folder_result": result.model_dump(mode="json"),
                "created_note": None,
                "scope": scope.model_dump(mode="json") if scope else None,
                "conversation_id": str(conversation_id) if conversation_id else None,
            }
        }
        return
    if decision:
        outcome = resolve(decision)
        yield {"token": outcome["message"]}
        yield {
            "done": {
                "answer": outcome["message"],
                "sources": [],
                "pending_action": None,
                "created_note": None,
                "resolved": outcome,
                "scope": scope.model_dump(mode="json") if scope else None,
                "conversation_id": str(conversation_id) if conversation_id else None,
            }
        }
        return

    configurable = {
        "user_id": clerk_user_id,
        "similar_chunks": search,
        "create_note": create,
        "create_task": create_task,
        "get_note": get_note,
        "count_folders_and_notes": counts,
        "find_note_memberships": memberships,
        "find_explicit_note_for_move": explicit_membership,
        "list_folder_notes_for_action": folder_notes_for_action,
        "list_folder_metadata": lambda user_id: folders_repository.list_folder_metadata(db, user_id),
        "manage_folder": manage_folder,
        "resolve_action": resolve,
        "pending_action": pending.model_dump(mode="json") if pending else None,
    }
    for event in llm.stream_chat_graph(
        request.question,
        history,
        configurable,
    ):
        done = event.get("done")
        if isinstance(done, dict):
            resolved = done.get("resolved")
            changed_data = bool(done.get("created_note")) or (
                isinstance(resolved, dict) and resolved.get("executed") is True
            ) or bool(done.get("folder_result"))
            if folder_id is not None and conversation is not None and not changed_data:
                source_ids = {UUID(source["note_id"]) for source in done["sources"]}
                if any(
                    notes_repository.get_note_status_snapshot(
                        db, snapshot.note_id, clerk_user_id, folder_id
                    ) != (snapshot.updated_at, snapshot.status)
                    for snapshot in snapshots.values()
                ) or not source_ids.issubset(snapshots):
                    raise HTTPException(
                        status_code=status.HTTP_409_CONFLICT,
                        detail="Folder contents changed. Please ask again.",
                    )
                if any(
                    get_note(note_id, clerk_user_id) is None for note_id in source_ids
                ):
                    raise HTTPException(
                        status_code=status.HTTP_409_CONFLICT,
                        detail="Folder contents changed. Please ask again.",
                    )
                if not scope_externally_identified:
                    turns = [
                        *conversation.turns,
                        redis_service.ScopedTurn(role="user", content=request.question),
                        redis_service.ScopedTurn(
                            role="assistant",
                            content=done["answer"],
                            source_snapshots=list(snapshots.values()),
                        ),
                    ][-6:]
                    if conversation_id is None:
                        raise RuntimeError("Scoped conversation ID is missing")
                    conversation = conversation.model_copy(update={"turns": turns})
                    redis_service.save_scoped_conversation(
                        clerk_user_id, conversation_id, conversation
                    )
            done["scope"] = scope.model_dump(mode="json") if scope else None
            done["conversation_id"] = str(conversation_id) if conversation_id else None
        yield event


def confirm(
    db: Session,
    user_id: str,
    action: str,
    note_id: UUID,
    expected_updated_at: datetime,
    changes: dict[str, str],
    background: BackgroundTasks,
) -> dict[str, Any]:
    if action not in {"update", "archive", "delete"}:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Unknown note action",
        )

    note = notes_service.get_note(db, note_id, user_id)
    if note.updated_at != expected_updated_at:
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail="Note changed since this action was proposed. Review it and try again.",
        )
    if action == "update":
        note = notes_service.update_note(
            db,
            note_id,
            user_id,
            NoteUpdate.model_validate(changes),
            background,
            expected_updated_at,
        )
        message = "Note updated."
    elif action == "archive":
        note = notes_service.archive_note(
            db, note_id, user_id, expected_updated_at
        )
        message = "Note archived."
    else:
        note = notes_service.delete_note(
            db, note_id, user_id, expected_updated_at
        )
        message = "Note deleted."
    return {"message": message, "note": note}


def generate_title_suggestion(current_content: str, avoid: str | None = None) -> str:
    return llm.suggest_note_title(current_content, avoid)
