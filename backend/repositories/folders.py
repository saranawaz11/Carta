from datetime import datetime
from uuid import UUID

from sqlalchemy import and_, delete, func, select, update
from sqlalchemy.orm import Session

from models import Folder, Note


class FolderMembershipChanged(Exception):
    pass


def lock_owned_folders(
    db: Session, folder_ids: set[UUID], clerk_user_id: str
) -> list[Folder]:
    if not folder_ids:
        return []
    return list(
        db.scalars(
            select(Folder)
            .where(Folder.id.in_(folder_ids), Folder.clerk_user_id == clerk_user_id)
            .order_by(Folder.id)
            .with_for_update()
            .execution_options(populate_existing=True)
        )
    )


def lock_folder_notes(
    db: Session, folder_id: UUID, clerk_user_id: str
) -> list[Note]:
    return list(
        db.scalars(
            select(Note)
            .where(Note.folder_id == folder_id, Note.clerk_user_id == clerk_user_id)
            .order_by(Note.id)
            .with_for_update()
            .execution_options(populate_existing=True)
        )
    )


def lock_selected_notes(
    db: Session, note_ids: set[UUID], clerk_user_id: str
) -> list[Note]:
    return list(
        db.scalars(
            select(Note)
            .where(Note.id.in_(note_ids), Note.clerk_user_id == clerk_user_id)
            .order_by(Note.id)
            .with_for_update()
            .execution_options(populate_existing=True)
        )
    )


def lock_scoped_notes(
    db: Session, note_ids: set[UUID], clerk_user_id: str, folder_id: UUID
) -> list[Note]:
    return list(
        db.scalars(
            select(Note)
            .where(
                Note.id.in_(note_ids),
                Note.clerk_user_id == clerk_user_id,
                Note.folder_id == folder_id,
                Note.deleted_at.is_(None),
            )
            .order_by(Note.id)
            .with_for_update()
            .execution_options(populate_existing=True)
        )
    )


def note_locations(
    db: Session, note_ids: set[UUID], clerk_user_id: str
) -> dict[UUID, UUID | None]:
    return dict(
        db.execute(
            select(Note.id, Note.folder_id).where(
                Note.id.in_(note_ids), Note.clerk_user_id == clerk_user_id
            )
        ).all()
    )


def lock_note_metadata(
    db: Session,
    clerk_user_id: str,
    *,
    note_ids: set[UUID] | None = None,
    folder_id: UUID | None = None,
    in_folder: bool = False,
) -> list[tuple[UUID, str, UUID | None, datetime, datetime | None, datetime | None]]:
    statement = select(
        Note.id,
        Note.title,
        Note.folder_id,
        Note.updated_at,
        Note.archived_at,
        Note.deleted_at,
    ).where(Note.clerk_user_id == clerk_user_id)
    if note_ids is not None:
        statement = statement.where(Note.id.in_(note_ids))
    if in_folder:
        statement = statement.where(Note.folder_id == folder_id)
    return list(db.execute(statement.order_by(Note.id).with_for_update()).all())


def _note_count_subquery(clerk_user_id: str):
    return (
        select(func.count(Note.id))
        .where(
            Note.folder_id == Folder.id,
            Note.clerk_user_id == clerk_user_id,
            Note.deleted_at.is_(None),
        )
        .correlate(Folder)
        .scalar_subquery()
    )


def get_folder(db: Session, folder_id: UUID, clerk_user_id: str) -> Folder | None:
    return db.scalar(
        select(Folder).where(
            Folder.id == folder_id,
            Folder.clerk_user_id == clerk_user_id,
        )
    )


def find_folder_by_name(
    db: Session, clerk_user_id: str, name: str, exclude_id: UUID | None = None
) -> Folder | None:
    statement = select(Folder).where(
        Folder.clerk_user_id == clerk_user_id,
        func.lower(Folder.name) == func.lower(name),
    )
    if exclude_id is not None:
        statement = statement.where(Folder.id != exclude_id)
    return db.scalar(statement)


def list_folder_names(db: Session, clerk_user_id: str) -> list[str]:
    return list(
        db.scalars(
            select(Folder.name)
            .where(Folder.clerk_user_id == clerk_user_id)
            .order_by(Folder.name)
        )
    )


def list_folder_metadata(db: Session, clerk_user_id: str) -> list[dict[str, str]]:
    rows = db.execute(
        select(Folder.id, Folder.name)
        .where(Folder.clerk_user_id == clerk_user_id)
        .order_by(Folder.name)
    )
    return [{"id": str(folder_id), "name": name} for folder_id, name in rows]


def list_movable_note_metadata(
    db: Session, clerk_user_id: str, folder_id: UUID
) -> list[dict]:
    rows = db.execute(
        select(Note.id, Note.title, Note.archived_at, Note.updated_at)
        .where(
            Note.clerk_user_id == clerk_user_id,
            Note.folder_id == folder_id,
            Note.deleted_at.is_(None),
        )
        .order_by(Note.id)
    )
    return [
        {
            "note_id": str(note_id),
            "title": title or "Untitled",
            "status": "archived" if archived_at is not None else "active",
            "updated_at": updated_at,
        }
        for note_id, title, archived_at, updated_at in rows
    ]


def folder_status_counts(
    db: Session, clerk_user_id: str, folder_id: UUID | None = None
) -> dict:
    total_folders = db.scalar(
        select(func.count(Folder.id)).where(Folder.clerk_user_id == clerk_user_id)
    )
    statement = (
        select(
            Folder.id,
            Folder.name,
            func.count(Note.id).filter(Note.deleted_at.is_(None), Note.archived_at.is_(None)),
            func.count(Note.id).filter(Note.deleted_at.is_(None), Note.archived_at.is_not(None)),
            func.count(Note.id).filter(Note.deleted_at.is_not(None)),
        )
        .outerjoin(
            Note,
            and_(Note.folder_id == Folder.id, Note.clerk_user_id == clerk_user_id),
        )
        .where(Folder.clerk_user_id == clerk_user_id)
        .group_by(Folder.id, Folder.name)
        .order_by(Folder.name)
    )
    if folder_id is not None:
        statement = statement.where(Folder.id == folder_id)
    folders = [
        {
            "folder_id": str(fid),
            "folder_name": name,
            "active": active,
            "archived": archived,
            "trashed": trashed,
            "total": active + archived,
        }
        for fid, name, active, archived, trashed in db.execute(statement)
    ]
    unfiled = None
    if folder_id is None:
        active, archived, trashed = db.execute(
            select(
                func.count(Note.id).filter(Note.deleted_at.is_(None), Note.archived_at.is_(None)),
                func.count(Note.id).filter(Note.deleted_at.is_(None), Note.archived_at.is_not(None)),
                func.count(Note.id).filter(Note.deleted_at.is_not(None)),
            ).where(Note.clerk_user_id == clerk_user_id, Note.folder_id.is_(None))
        ).one()
        unfiled = {
            "active": active,
            "archived": archived,
            "trashed": trashed,
            "total": active + archived,
        }
    return {"total_folders": total_folders, "folders": folders, "unfiled": unfiled}


def list_folders_with_counts(
    db: Session, clerk_user_id: str
) -> list[tuple[Folder, int]]:
    statement = (
        select(Folder, _note_count_subquery(clerk_user_id))
        .where(Folder.clerk_user_id == clerk_user_id)
        .order_by(Folder.updated_at.desc())
    )
    return [(folder, count) for folder, count in db.execute(statement).all()]


def count_folder_notes(db: Session, folder_id: UUID, clerk_user_id: str) -> int:
    return db.scalar(
        select(func.count(Note.id)).where(
            Note.folder_id == folder_id,
            Note.clerk_user_id == clerk_user_id,
            Note.deleted_at.is_(None),
        )
    )


def list_folder_notes(
    db: Session,
    folder_id: UUID,
    clerk_user_id: str,
    limit: int | None = None,
    offset: int = 0,
) -> list[Note]:
    statement = (
        select(Note)
        .where(
            Note.folder_id == folder_id,
            Note.clerk_user_id == clerk_user_id,
            Note.deleted_at.is_(None),
        )
        .order_by(Note.updated_at.desc())
        .offset(offset)
    )
    if limit is not None:
        statement = statement.limit(limit)
    return list(db.scalars(statement))


def create_folder(db: Session, clerk_user_id: str, name: str) -> Folder:
    folder = Folder(clerk_user_id=clerk_user_id, name=name)
    db.add(folder)
    db.commit()
    db.refresh(folder)
    return folder


def rename_folder(db: Session, folder: Folder, name: str) -> Folder:
    folder.name = name
    db.commit()
    db.refresh(folder)
    return folder


def delete_folder(db: Session, folder_id: UUID, clerk_user_id: str) -> bool:
    if not lock_owned_folders(db, {folder_id}, clerk_user_id):
        db.rollback()
        return False
    foreign_note = db.scalar(
        select(Note.id)
        .where(Note.folder_id == folder_id, Note.clerk_user_id != clerk_user_id)
        .limit(1)
    )
    if foreign_note is not None:
        db.rollback()
        raise FolderMembershipChanged("Folder contains an unavailable note")
    lock_folder_notes(db, folder_id, clerk_user_id)
    result = db.execute(
        delete(Folder).where(
            Folder.id == folder_id,
            Folder.clerk_user_id == clerk_user_id,
        )
    )
    db.commit()
    return result.rowcount == 1


def set_note_folder(
    db: Session, note_id: UUID, clerk_user_id: str, folder_id: UUID | None
) -> Note | None:
    note = db.scalar(
        select(Note).where(Note.id == note_id, Note.clerk_user_id == clerk_user_id)
    )
    if note is None:
        return None
    previous_folder_id = note.folder_id
    touched = {fid for fid in (previous_folder_id, folder_id) if fid is not None}
    if len(lock_owned_folders(db, touched, clerk_user_id)) != len(touched):
        db.rollback()
        raise FolderMembershipChanged("Folder changed while moving the note")
    locked_notes = lock_selected_notes(db, {note_id}, clerk_user_id)
    if (
        not locked_notes
        or locked_notes[0].folder_id != previous_folder_id
        or locked_notes[0].deleted_at is not None
    ):
        db.rollback()
        raise FolderMembershipChanged("Note changed while moving it")
    note = locked_notes[0]
    # Keep the note's own updated_at: moving it must not reorder notes or change its version
    db.execute(
        update(Note)
        .where(Note.id == note_id)
        .values(folder_id=folder_id, updated_at=Note.updated_at)
    )
    if touched:
        db.execute(
            update(Folder)
            .where(Folder.id.in_(touched), Folder.clerk_user_id == clerk_user_id)
            .values(updated_at=func.now())
        )
    db.commit()
    db.refresh(note)
    return note
