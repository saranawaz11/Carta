from datetime import datetime, timedelta, timezone
from uuid import UUID

from sqlalchemy import and_, case, delete, func, or_, select, update
from sqlalchemy.orm import Session

from models import Folder, Note


def create_note(
    db: Session, clerk_user_id: str, title: str = "", content: str = ""
) -> Note:
    note = Note(clerk_user_id=clerk_user_id, title=title, content=content)
    db.add(note)
    db.flush()
    note_id = note.id
    db.commit()
    created = get_note(db, note_id, clerk_user_id)
    if created is None:
        raise RuntimeError("Created note could not be retrieved")
    return created


def get_note(db: Session, note_id: UUID, clerk_user_id: str) -> Note | None:
    return db.scalar(
        select(Note).where(
            Note.id == note_id,
            Note.clerk_user_id == clerk_user_id,
        )
    )


def get_chat_note(
    db: Session, note_id: UUID, clerk_user_id: str, folder_id: UUID | None = None
) -> Note | None:
    statement = select(Note).where(
        Note.id == note_id,
        Note.clerk_user_id == clerk_user_id,
        Note.deleted_at.is_(None),
    )
    if folder_id is not None:
        statement = statement.where(Note.folder_id == folder_id)
    return db.scalar(statement.execution_options(populate_existing=True))


def get_note_status_snapshot(
    db: Session, note_id: UUID, clerk_user_id: str, folder_id: UUID
) -> tuple[datetime, str] | None:
    statement = select(Note.updated_at, Note.archived_at, Note.deleted_at).where(
        Note.id == note_id,
        Note.clerk_user_id == clerk_user_id,
        Note.folder_id == folder_id,
    )
    row = db.execute(statement).one_or_none()
    if row is None:
        return None
    updated_at, archived_at, deleted_at = row
    note_status = (
        "trashed" if deleted_at is not None
        else "archived" if archived_at is not None
        else "active"
    )
    return updated_at, note_status


def note_status_counts(
    db: Session, clerk_user_id: str, folder_id: UUID | None = None
) -> dict[str, int]:
    statement = select(
        func.count(Note.id).filter(
            Note.deleted_at.is_(None), Note.archived_at.is_(None)
        ),
        func.count(Note.id).filter(
            Note.deleted_at.is_(None), Note.archived_at.is_not(None)
        ),
        func.count(Note.id).filter(Note.deleted_at.is_not(None)),
    ).where(Note.clerk_user_id == clerk_user_id)
    if folder_id is not None:
        statement = statement.where(Note.folder_id == folder_id)
    active, archived, trashed = db.execute(statement).one()
    return {
        "active": active,
        "archived": archived,
        "trashed": trashed,
        "total": active + archived,
    }


def find_note_memberships(
    db: Session, clerk_user_id: str, title: str, folder_id: UUID | None = None
) -> list[dict]:
    note_status = case(
        (Note.deleted_at.is_not(None), "trashed"),
        (Note.archived_at.is_not(None), "archived"),
        else_="active",
    )
    statement = (
        select(Note.id, Note.title, Note.folder_id, Folder.name, note_status, Note.updated_at)
        .outerjoin(
            Folder,
            and_(Folder.id == Note.folder_id, Folder.clerk_user_id == clerk_user_id),
        )
        .where(
            Note.clerk_user_id == clerk_user_id,
            func.lower(Note.title) == func.lower(title.strip()),
        )
    )
    if folder_id is not None:
        statement = statement.where(Note.folder_id == folder_id)
    return [
        {
            "note_id": str(note_id),
            "title": note_title,
            "folder_id": str(note_folder_id) if note_folder_id else None,
            "folder_name": folder_name,
            "status": note_status_value,
            "updated_at": updated_at,
        }
        for note_id, note_title, note_folder_id, folder_name, note_status_value, updated_at
        in db.execute(statement)
    ]


def list_notes(
    db: Session, clerk_user_id: str, status: str, query: str | None
) -> list[Note]:
    statement = select(Note).where(Note.clerk_user_id == clerk_user_id)
    if status == "active":
        statement = statement.where(
            Note.archived_at.is_(None), Note.deleted_at.is_(None)
        )
    elif status == "archived":
        statement = statement.where(
            Note.archived_at.is_not(None), Note.deleted_at.is_(None)
        )
    else:
        statement = statement.where(Note.deleted_at.is_not(None))
    if query:
        escaped_query = (
            query.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")
        )
        pattern = f"%{escaped_query}%"
        statement = statement.where(
            or_(
                Note.title.ilike(pattern, escape="\\"),
                Note.content.ilike(pattern, escape="\\"),
            )
        )
    statement = statement.order_by(Note.updated_at.desc())
    return list(db.scalars(statement))


def list_tags(db: Session, clerk_user_id: str) -> list[str]:
    tags = (
        select(func.unnest(Note.tags).label("tag"))
        .where(Note.clerk_user_id == clerk_user_id, Note.deleted_at.is_(None))
        .subquery()
    )
    return list(db.scalars(select(tags.c.tag).distinct().order_by(tags.c.tag)))


def purge_expired_notes(db: Session, clerk_user_id: str) -> None:
    expired_before = datetime.now(timezone.utc) - timedelta(days=15)
    db.execute(
        delete(Note).where(
            Note.clerk_user_id == clerk_user_id,
            Note.deleted_at.is_not(None),
            Note.deleted_at < expired_before,
        )
    )
    db.commit()


def update_note(
    db: Session,
    note_id: UUID,
    clerk_user_id: str,
    values: dict[str, object],
    expected_state: str,
    expected_updated_at: datetime | None = None,
) -> Note | None:
    statement = update(Note).where(
        Note.id == note_id,
        Note.clerk_user_id == clerk_user_id,
    )
    if expected_state == "active":
        statement = statement.where(
            Note.archived_at.is_(None), Note.deleted_at.is_(None)
        )
    elif expected_state == "archived":
        statement = statement.where(
            Note.archived_at.is_not(None), Note.deleted_at.is_(None)
        )
    elif expected_state == "deleted":
        statement = statement.where(Note.deleted_at.is_not(None))
    elif expected_state == "not_deleted":
        statement = statement.where(Note.deleted_at.is_(None))
    if expected_updated_at is not None:
        statement = statement.where(Note.updated_at == expected_updated_at)
    result = db.execute(statement.values(**values, updated_at=func.now()))
    if result.rowcount != 1:
        db.rollback()
        return None
    db.commit()
    return get_note(db, note_id, clerk_user_id)


def permanently_delete_note(
    db: Session, note_id: UUID, clerk_user_id: str
) -> bool:
    result = db.execute(
        delete(Note).where(
            Note.id == note_id,
            Note.clerk_user_id == clerk_user_id,
            Note.deleted_at.is_not(None),
        )
    )
    db.commit()
    return result.rowcount == 1


def get_note_by_id(db: Session, note_id: UUID) -> Note | None:
    return db.get(Note, note_id)
