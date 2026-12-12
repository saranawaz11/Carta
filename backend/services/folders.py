from datetime import datetime, timedelta, timezone
from uuid import UUID, uuid4

from fastapi import HTTPException, status
from sqlalchemy import func, update
from sqlalchemy.exc import IntegrityError, SQLAlchemyError
from sqlalchemy.orm import Session

from models import Folder, Note
from repositories import folders as folders_repository
from repositories import notes as notes_repository
from schemas import (
    AllNotesScope,
    FolderActionInput,
    FolderActionProposal,
    FolderActionResult,
    FolderNotesRemove,
    FolderOut,
    FolderScope,
    SelectedFolderNote,
)
from services import redis_service

MAX_FOLDER_NAME_LENGTH = 60

_DUPLICATE_NAME_DETAIL = "A folder with this name already exists"


def normalize_name(name: str) -> str:
    cleaned = name.strip()
    if not cleaned:
        raise HTTPException(
            status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
            detail="Folder name cannot be empty",
        )
    if len(cleaned) > MAX_FOLDER_NAME_LENGTH:
        raise HTTPException(
            status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
            detail=f"Folder name must be {MAX_FOLDER_NAME_LENGTH} characters or fewer",
        )
    return cleaned


def ensure_unique_name(
    db: Session, clerk_user_id: str, name: str, exclude_id: UUID | None = None
) -> None:
    if folders_repository.find_folder_by_name(db, clerk_user_id, name, exclude_id):
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT, detail=_DUPLICATE_NAME_DETAIL
        )


def get_owned_folder(db: Session, folder_id: UUID, clerk_user_id: str) -> Folder:
    folder = folders_repository.get_folder(db, folder_id, clerk_user_id)
    if folder is None:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND, detail="Folder not found"
        )
    return folder


def _to_out(folder: Folder, note_count: int) -> FolderOut:
    return FolderOut(
        id=folder.id,
        name=folder.name,
        note_count=note_count,
        created_at=folder.created_at,
        updated_at=folder.updated_at,
    )


def list_folders(db: Session, clerk_user_id: str) -> list[FolderOut]:
    return [
        _to_out(folder, count)
        for folder, count in folders_repository.list_folders_with_counts(
            db, clerk_user_id
        )
    ]


def create_folder(db: Session, clerk_user_id: str, name: str) -> FolderOut:
    cleaned = normalize_name(name)
    ensure_unique_name(db, clerk_user_id, cleaned)
    try:
        folder = folders_repository.create_folder(db, clerk_user_id, cleaned)
    except IntegrityError:
        db.rollback()
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT, detail=_DUPLICATE_NAME_DETAIL
        )
    return _to_out(folder, 0)


def rename_folder(
    db: Session, folder_id: UUID, clerk_user_id: str, name: str
) -> FolderOut:
    folder = get_owned_folder(db, folder_id, clerk_user_id)
    cleaned = normalize_name(name)
    ensure_unique_name(db, clerk_user_id, cleaned, exclude_id=folder.id)
    try:
        folder = folders_repository.rename_folder(db, folder, cleaned)
    except IntegrityError:
        db.rollback()
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT, detail=_DUPLICATE_NAME_DETAIL
        )
    count = folders_repository.count_folder_notes(db, folder.id, clerk_user_id)
    return _to_out(folder, count)


def delete_folder(db: Session, folder_id: UUID, clerk_user_id: str) -> None:
    get_owned_folder(db, folder_id, clerk_user_id)
    try:
        deleted = folders_repository.delete_folder(db, folder_id, clerk_user_id)
    except folders_repository.FolderMembershipChanged as error:
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail="Folder contents are unavailable. Refresh and try again.",
        ) from error
    if not deleted:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND, detail="Folder not found"
        )


def list_folder_notes(
    db: Session,
    folder_id: UUID,
    clerk_user_id: str,
    limit: int,
    offset: int,
) -> list[Note]:
    get_owned_folder(db, folder_id, clerk_user_id)
    return folders_repository.list_folder_notes(
        db, folder_id, clerk_user_id, limit=limit, offset=offset
    )


def get_folder_context_notes(
    db: Session, folder_id: UUID, clerk_user_id: str
) -> list[Note]:
    get_owned_folder(db, folder_id, clerk_user_id)
    return folders_repository.list_folder_notes(db, folder_id, clerk_user_id)


def remove_folder_notes(
    db: Session,
    folder_id: UUID,
    clerk_user_id: str,
    selection: FolderNotesRemove,
) -> tuple[list[UUID], FolderOut]:
    try:
        folders = folders_repository.lock_owned_folders(db, {folder_id}, clerk_user_id)
        if not folders:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND, detail="Folder not found"
            )
        folder = folders[0]
        if folder.updated_at != selection.expected_folder_updated_at:
            raise HTTPException(
                status_code=status.HTTP_409_CONFLICT,
                detail="Folder changed. Review the selection and try again.",
            )
        expected = {item.note_id: item for item in selection.notes}
        notes = folders_repository.lock_scoped_notes(
            db, set(expected), clerk_user_id, folder_id
        )
        if len(notes) != len(expected):
            raise HTTPException(
                status_code=status.HTTP_409_CONFLICT,
                detail="A selected note is unavailable. Review the selection and try again.",
            )
        for note in notes:
            item = expected[note.id]
            actual_status = "archived" if note.archived_at is not None else "active"
            if (
                note.folder_id != folder_id
                or note.deleted_at is not None
                or note.updated_at != item.expected_updated_at
                or actual_status != item.expected_status
            ):
                raise HTTPException(
                    status_code=status.HTTP_409_CONFLICT,
                    detail="A selected note changed. Review the selection and try again.",
                )
        result = db.execute(
            update(Note)
            .where(
                Note.id.in_(expected),
                Note.clerk_user_id == clerk_user_id,
                Note.folder_id == folder_id,
                Note.deleted_at.is_(None),
            )
            .values(folder_id=None, updated_at=Note.updated_at)
            .execution_options(synchronize_session=False)
        )
        if result.rowcount != len(expected):
            raise HTTPException(
                status_code=status.HTTP_409_CONFLICT,
                detail="The selection changed. Please try again.",
            )
        folder_updated_at = db.execute(
            update(Folder)
            .where(Folder.id == folder_id, Folder.clerk_user_id == clerk_user_id)
            .values(updated_at=func.now())
            .returning(Folder.updated_at)
            .execution_options(synchronize_session=False)
        ).scalar_one()
        count = folders_repository.count_folder_notes(db, folder_id, clerk_user_id)
        result_folder = FolderOut(
            id=folder.id,
            name=folder.name,
            note_count=count,
            created_at=folder.created_at,
            updated_at=folder_updated_at,
        )
        db.commit()
        return list(expected), result_folder
    except (HTTPException, SQLAlchemyError):
        db.rollback()
        raise


def move_note(
    db: Session, note_id: UUID, clerk_user_id: str, folder_id: UUID | None
) -> Note:
    note = notes_repository.get_note(db, note_id, clerk_user_id)
    if note is None:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND, detail="Note not found"
        )
    if note.deleted_at is not None:
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail="Deleted notes cannot be moved",
        )
    if folder_id is not None:
        get_owned_folder(db, folder_id, clerk_user_id)
    try:
        moved = folders_repository.set_note_folder(db, note_id, clerk_user_id, folder_id)
    except folders_repository.FolderMembershipChanged as error:
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail="The note or folder changed. Please try again.",
        ) from error
    if moved is None:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND, detail="Note not found"
        )
    return moved


def _snapshots(rows) -> list[redis_service.NoteSnapshot]:
    return [
        redis_service.NoteSnapshot(
            note_id=note_id,
            folder_id=folder_id,
            updated_at=updated_at,
            status=(
                "trashed" if deleted_at is not None
                else "archived" if archived_at is not None
                else "active"
            ),
        )
        for note_id, _, folder_id, updated_at, archived_at, deleted_at in rows
    ]


def propose_action(
    db: Session,
    user_id: str,
    action: FolderActionInput,
    scope: FolderScope | AllNotesScope,
    explicit_note_ids: set[UUID],
) -> redis_service.StoredFolderAction:
    selected_ids = set(action.note_ids)
    locations = folders_repository.note_locations(db, selected_ids, user_id)
    if len(locations) != len(selected_ids):
        raise HTTPException(status_code=409, detail="A selected note is unavailable.")
    if isinstance(scope, FolderScope):
        if action.folder_id is not None and action.folder_id != scope.folder_id:
            raise HTTPException(status_code=409, detail="The folder is outside the current scope.")
        if any(
            folder_id != scope.folder_id and note_id not in explicit_note_ids
            for note_id, folder_id in locations.items()
        ):
            raise HTTPException(
                status_code=409,
                detail="Identify notes outside the current folder explicitly by ID.",
            )
    touched = {folder_id for folder_id in locations.values() if folder_id is not None}
    touched.update(
        folder_id for folder_id in (action.folder_id, action.destination_folder_id)
        if folder_id is not None
    )
    try:
        locked = folders_repository.lock_owned_folders(db, touched, user_id)
        if len(locked) != len(touched):
            raise HTTPException(status_code=404, detail="A folder is unavailable.")
        name = normalize_name(action.name) if action.name is not None else None
        if action.kind in {"create_folder", "rename_folder"}:
            if name is None:
                raise HTTPException(status_code=422, detail="A folder name is required.")
            ensure_unique_name(db, user_id, name, exclude_id=action.folder_id)
        if action.kind == "remove_notes" and any(
            folder_id != action.folder_id for folder_id in locations.values()
        ):
            raise HTTPException(status_code=409, detail="A selected note is not in this folder.")
        if action.kind == "add_notes" and any(
            folder_id == action.destination_folder_id for folder_id in locations.values()
        ):
            raise HTTPException(status_code=409, detail="A selected note is already in the destination.")
        rows = folders_repository.lock_note_metadata(db, user_id, note_ids=selected_ids)
        if len(rows) != len(selected_ids) or any(
            locations[note_id] != folder_id or deleted_at is not None
            for note_id, _, folder_id, _, _, deleted_at in rows
        ):
            raise HTTPException(status_code=409, detail="A selected note changed or cannot be moved.")
        selected = _snapshots(rows)
        snapshots = [
            redis_service.FolderSnapshot(folder_id=folder.id, updated_at=folder.updated_at)
            for folder in locked
        ]
        if action.kind in {"delete_folder", "rename_folder"}:
            for snapshot in snapshots:
                if snapshot.folder_id == action.folder_id:
                    folder_rows = folders_repository.lock_note_metadata(
                        db, user_id, folder_id=snapshot.folder_id, in_folder=True
                    )
                    snapshot.notes = _snapshots(folder_rows)
        names = {folder.id: folder.name for folder in locked}
        items = ", ".join(f"{title or 'Untitled'} ({note_id})" for note_id, title, *_ in rows)
        if action.kind == "create_folder":
            summary = f"Create folder “{name}”."
        elif action.kind == "rename_folder":
            summary = f"Rename folder “{names[action.folder_id]}” to “{name}”."
        elif action.kind == "delete_folder":
            snapshot = next(item for item in snapshots if item.folder_id == action.folder_id)
            summary = (
                f"Delete folder “{names[action.folder_id]}” and unfile its "
                f"{len(snapshot.notes)} notes, including archived and trashed notes. "
                "The notes will not be deleted."
            )
        elif action.kind == "remove_notes":
            summary = f"Remove {items} from folder “{names[action.folder_id]}”; the notes will not be deleted."
        else:
            summary = f"Move {items} to folder “{names[action.destination_folder_id]}”."
        created_at = datetime.now(timezone.utc)
        proposal = FolderActionProposal(
            id=uuid4(),
            kind=action.kind,
            summary=summary,
            folder_ids=sorted(touched),
            note_ids=action.note_ids,
            expires_at=created_at + timedelta(seconds=redis_service.PROPOSAL_TTL_SECONDS),
        )
        stored = redis_service.StoredFolderAction(
            owner_id=user_id,
            proposal=proposal,
            scope=scope,
            created_at=created_at,
            source_folder_id=action.folder_id,
            destination_folder_id=action.destination_folder_id,
            name=name,
            snapshots=snapshots,
            selected_notes=selected,
        )
        db.rollback()
        redis_service.create_folder_action(user_id, stored)
        return stored
    except (HTTPException, SQLAlchemyError):
        db.rollback()
        raise


def resolve_action(
    db: Session, user_id: str, proposal_id: UUID, decision: str
) -> FolderActionResult:
    if decision == "cancel":
        cancelled = redis_service.transition_folder_action(user_id, proposal_id, "cancelled")
        return FolderActionResult(
            proposal_id=proposal_id, executed=False, message="Folder action cancelled.",
            folder_ids=cancelled.proposal.folder_ids, note_ids=cancelled.proposal.note_ids,
        )
    if decision != "confirm":
        raise ValueError("Invalid folder action decision")
    action = redis_service.transition_folder_action(user_id, proposal_id, "claimed")
    try:
        _execute_action(db, user_id, action)
    except HTTPException:
        db.rollback()
        raise
    except (SQLAlchemyError, ValueError, RuntimeError) as error:
        db.rollback()
        raise HTTPException(
            status_code=503,
            detail="The action outcome is uncertain. Refresh before requesting it again.",
        ) from error
    try:
        redis_service.transition_folder_action(user_id, proposal_id, "completed")
    except redis_service.ScopedStorageError as error:
        raise HTTPException(
            status_code=503,
            detail="The action completed, but its confirmation state could not be saved. Refresh before continuing.",
        ) from error
    return FolderActionResult(
        proposal_id=proposal_id, executed=True, message=f"Completed: {action.proposal.summary}",
        folder_ids=action.proposal.folder_ids, note_ids=action.proposal.note_ids,
    )


def _execute_action(
    db: Session, user_id: str, action: redis_service.StoredFolderAction
) -> None:
    expected_folders = {item.folder_id: item for item in action.snapshots}
    locked = folders_repository.lock_owned_folders(db, set(expected_folders), user_id)
    if len(locked) != len(expected_folders) or any(
        folder.updated_at != expected_folders[folder.id].updated_at for folder in locked
    ):
        raise HTTPException(status_code=409, detail="A folder changed. Request the action again.")
    kind = action.proposal.kind
    if kind in {"rename_folder", "delete_folder"}:
        if action.source_folder_id is None:
            raise RuntimeError("Stored folder action has no target")
        rows = folders_repository.lock_note_metadata(
            db, user_id, folder_id=action.source_folder_id, in_folder=True
        )
        if _snapshots(rows) != expected_folders[action.source_folder_id].notes:
            raise HTTPException(status_code=409, detail="Folder contents changed. Request the action again.")
    if action.selected_notes:
        rows = folders_repository.lock_note_metadata(
            db, user_id, note_ids={item.note_id for item in action.selected_notes}
        )
        if _snapshots(rows) != action.selected_notes:
            raise HTTPException(status_code=409, detail="Selected notes changed. Request the action again.")
    if kind == "create_folder":
        if action.name is None:
            raise RuntimeError("Stored folder action has no name")
        create_folder(db, user_id, action.name)
    elif kind == "rename_folder":
        if action.source_folder_id is None or action.name is None:
            raise RuntimeError("Stored folder action has no target or name")
        rename_folder(db, action.source_folder_id, user_id, action.name)
    elif kind == "delete_folder":
        if action.source_folder_id is None:
            raise RuntimeError("Stored folder action has no target")
        delete_folder(db, action.source_folder_id, user_id)
    elif kind == "remove_notes":
        if action.source_folder_id is None:
            raise RuntimeError("Stored folder action has no source")
        snapshot = expected_folders[action.source_folder_id]
        selection = FolderNotesRemove(
            expected_folder_updated_at=snapshot.updated_at,
            notes=[
                SelectedFolderNote(
                    note_id=note.note_id,
                    expected_updated_at=note.updated_at,
                    expected_status=note.status,
                )
                for note in action.selected_notes
            ],
        )
        remove_folder_notes(db, action.source_folder_id, user_id, selection)
    elif kind == "add_notes":
        if action.destination_folder_id is None:
            raise RuntimeError("Stored folder action has no destination")
        result = db.execute(
            update(Note)
            .where(Note.id.in_([item.note_id for item in action.selected_notes]), Note.clerk_user_id == user_id)
            .values(folder_id=action.destination_folder_id, updated_at=Note.updated_at)
            .execution_options(synchronize_session=False)
        )
        if result.rowcount != len(action.selected_notes):
            raise HTTPException(status_code=409, detail="Selected notes changed. Request the action again.")
        db.execute(
            update(Folder)
            .where(Folder.id.in_(expected_folders), Folder.clerk_user_id == user_id)
            .values(updated_at=func.now())
        )
        db.commit()
    else:
        raise RuntimeError("Unknown stored folder action")
