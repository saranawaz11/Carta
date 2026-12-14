import json
import logging
from collections.abc import Iterator
from typing import Any
from uuid import UUID

from fastapi import APIRouter, BackgroundTasks, Depends, HTTPException, status
from fastapi.responses import StreamingResponse
from openai import APIError
from sqlalchemy.orm import Session

from core.auth import get_current_user_id
from core.db import get_db
from schemas import (
    AllNotesScope,
    ChatHistoryIn,
    ChatRequest,
    ConfirmRequest,
    ConfirmResponse,
    FolderActionResult,
    FolderScope,
    TitleSuggestionRequest,
    TitleSuggestionResponse,
)
from services import chat as chat_service
from services import folders as folders_service
from services import redis_service

logger = logging.getLogger(__name__)

router = APIRouter(prefix="/api/chat", tags=["chat"])


@router.post("")
def chat(
    request: ChatRequest,
    background: BackgroundTasks,
    clerk_user_id: str = Depends(get_current_user_id),
    db: Session = Depends(get_db),
) -> StreamingResponse:
    events = chat_service.ask(db, clerk_user_id, request, background)

    def ndjson() -> Iterator[str]:
        try:
            for event in events:
                yield json.dumps(event, ensure_ascii=False) + "\n"
        except HTTPException as error:
            yield json.dumps({"error": str(error.detail)}) + "\n"
        except redis_service.ScopedStorageError as error:
            logger.warning("Scoped chat storage failed: %s", error)
            yield json.dumps({"error": str(error)}) + "\n"
        except APIError as error:
            logger.warning("CARTA_OPENAI_ERROR %s", type(error).__name__)
            yield json.dumps({"error": "The assistant failed. Please try again."}) + "\n"
        except Exception:
            logger.exception("Chat stream failed")
            yield json.dumps({"error": "The assistant failed. Please try again."}) + "\n"

    return StreamingResponse(ndjson(), media_type="application/x-ndjson")


@router.post("/confirm", response_model=ConfirmResponse)
def confirm(
    request: ConfirmRequest,
    background: BackgroundTasks,
    clerk_user_id: str = Depends(get_current_user_id),
    db: Session = Depends(get_db),
) -> dict:
    return chat_service.confirm(
        db,
        clerk_user_id,
        request.action,
        request.note_id,
        request.expected_updated_at,
        request.changes,
        background,
    )


@router.post("/folder-actions/{proposal_id}/confirm", response_model=FolderActionResult)
def confirm_folder_action(
    proposal_id: UUID,
    clerk_user_id: str = Depends(get_current_user_id),
    db: Session = Depends(get_db),
) -> FolderActionResult:
    return _resolve_folder_action(db, clerk_user_id, proposal_id, "confirm")


@router.post("/folder-actions/{proposal_id}/cancel", response_model=FolderActionResult)
def cancel_folder_action(
    proposal_id: UUID,
    clerk_user_id: str = Depends(get_current_user_id),
    db: Session = Depends(get_db),
) -> FolderActionResult:
    return _resolve_folder_action(db, clerk_user_id, proposal_id, "cancel")


def _resolve_folder_action(
    db: Session, user_id: str, proposal_id: UUID, decision: str
) -> FolderActionResult:
    try:
        return folders_service.resolve_action(db, user_id, proposal_id, decision)
    except redis_service.ScopedStorageConflict as error:
        raise HTTPException(status_code=409, detail=str(error)) from error
    except redis_service.ScopedStorageError as error:
        raise HTTPException(status_code=503, detail=str(error)) from error


@router.post("/suggest-title", response_model=TitleSuggestionResponse)
def suggest_title(
    request: TitleSuggestionRequest,
    _clerk_user_id: str = Depends(get_current_user_id),
) -> dict[str, str]:
    return {"title": chat_service.generate_title_suggestion(request.content, request.avoid)}


@router.get("/history")
def get_chat_history(
    clerk_user_id: str = Depends(get_current_user_id),
) -> dict[str, Any]:
    try:
        active_id = redis_service.get_active_conversation_id(clerk_user_id)
        return {
            "messages": redis_service.get_chat_history_strict(clerk_user_id),
            "active_conversation_id": active_id,
            "active_scope": (
                redis_service.get_scoped_conversation(clerk_user_id, active_id).scope
                if active_id else None
            ),
        }
    except redis_service.ScopedStorageError as error:
        raise HTTPException(status_code=503, detail=str(error)) from error


@router.post("/scope")
def set_chat_scope(
    scope: FolderScope | AllNotesScope,
    clerk_user_id: str = Depends(get_current_user_id),
    db: Session = Depends(get_db),
) -> dict[str, Any]:
    try:
        conversation_id = chat_service.set_scope(db, clerk_user_id, scope)
        return {"conversation_id": conversation_id, "scope": scope}
    except redis_service.ScopedStorageError as error:
        raise HTTPException(status_code=503, detail=str(error)) from error


@router.put("/history", status_code=status.HTTP_204_NO_CONTENT)
def save_chat_history(
    request: ChatHistoryIn,
    clerk_user_id: str = Depends(get_current_user_id),
) -> None:
    if not redis_service.save_chat_history(clerk_user_id, request.messages):
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Chat history storage is unavailable",
        )
