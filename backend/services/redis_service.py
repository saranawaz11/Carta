"""Redis-backed storage for each user's Ask Carta AI conversation."""

import json
import logging
from datetime import datetime, timezone
from typing import Any, Literal
from uuid import UUID

import redis
from pydantic import BaseModel, Field, ValidationError

from core import config
from schemas import AllNotesScope, FolderActionProposal, FolderScope

logger = logging.getLogger(__name__)

HISTORY_TTL_SECONDS = 7 * 24 * 60 * 60
PROPOSAL_TTL_SECONDS = 15 * 60

_client: redis.Redis | None = None


def _get_client() -> redis.Redis | None:
    global _client
    if _client is not None:
        return _client
    client = redis.from_url(
        config.REDIS_URL,
        decode_responses=True,
        socket_connect_timeout=1,
        socket_timeout=2,
        health_check_interval=30,
    )
    try:
        client.ping()
    except redis.RedisError:
        logger.warning("CARTA_REDIS_ERROR Redis is unavailable")
        return None
    _client = client
    return _client


def _history_key(user_id: str) -> str:
    return f"chat_history:{user_id}"


def get_chat_history(user_id: str) -> list[dict[str, Any]]:
    client = _get_client()
    if client is None:
        return []
    try:
        raw = client.get(_history_key(user_id))
    except redis.RedisError:
        logger.warning("CARTA_REDIS_ERROR Failed to read chat history")
        return []
    if not raw:
        return []
    try:
        messages = json.loads(raw)
    except json.JSONDecodeError:
        logger.warning("Stored chat history for user is not valid JSON")
        return []
    return messages if isinstance(messages, list) else []


def save_chat_history(user_id: str, messages: list[dict[str, Any]]) -> bool:
    client = _get_client()
    if client is None:
        return False
    try:
        client.set(
            _history_key(user_id),
            json.dumps(messages, ensure_ascii=False, default=str),
            ex=HISTORY_TTL_SECONDS,
        )
    except redis.RedisError:
        logger.warning("CARTA_REDIS_ERROR Failed to save chat history")
        return False
    return True


class NoteSnapshot(BaseModel):
    note_id: UUID
    updated_at: datetime
    status: Literal["active", "archived", "trashed"]
    folder_id: UUID | None = None


class ScopedTurn(BaseModel):
    role: Literal["user", "assistant"]
    content: str
    source_snapshots: list[NoteSnapshot] | None = None


class ScopedConversation(BaseModel):
    owner_id: str
    scope: FolderScope | AllNotesScope
    turns: list[ScopedTurn] = Field(default_factory=list, max_length=6)
    version: int = Field(default=0, ge=0)


class FolderSnapshot(BaseModel):
    folder_id: UUID
    updated_at: datetime
    notes: list[NoteSnapshot] = Field(default_factory=list)


class StoredFolderAction(BaseModel):
    owner_id: str
    proposal: FolderActionProposal
    scope: FolderScope | AllNotesScope
    created_at: datetime
    source_folder_id: UUID | None = None
    destination_folder_id: UUID | None = None
    name: str | None = None
    snapshots: list[FolderSnapshot] = Field(default_factory=list)
    selected_notes: list[NoteSnapshot] = Field(default_factory=list)
    state: Literal["proposed", "claimed", "cancelled", "completed"] = "proposed"


class ScopedStorageError(RuntimeError):
    pass


class ScopedStorageConflict(ScopedStorageError):
    pass


def _redis_storage_error(message: str) -> ScopedStorageError:
    logger.warning("CARTA_REDIS_ERROR %s", message)
    return ScopedStorageError(message)


def _strict_client() -> redis.Redis:
    client = _get_client()
    if client is None:
        raise ScopedStorageError("Scoped conversation storage is unavailable")
    return client


def _scoped_key(user_id: str, conversation_id: UUID) -> str:
    return f"chat_scope:{user_id}:{conversation_id}"


def _active_scope_key(user_id: str) -> str:
    return f"chat_active_scope:{user_id}"


def _proposal_key(user_id: str, proposal_id: UUID) -> str:
    return f"folder_action:{user_id}:{proposal_id}"


def get_chat_history_strict(user_id: str) -> list[dict[str, Any]]:
    try:
        raw = _strict_client().get(_history_key(user_id))
    except redis.RedisError as error:
        raise _redis_storage_error("Failed to read chat history") from error
    if raw is None:
        return []
    try:
        messages = json.loads(raw)
    except json.JSONDecodeError as error:
        raise ScopedStorageError("Stored chat history is invalid") from error
    if not isinstance(messages, list) or not all(isinstance(item, dict) for item in messages):
        raise ScopedStorageError("Stored chat history is invalid")
    return messages


def get_active_conversation_id(user_id: str) -> UUID | None:
    try:
        raw = _strict_client().get(_active_scope_key(user_id))
    except redis.RedisError as error:
        raise _redis_storage_error("Failed to read active conversation") from error
    if raw is None:
        return None
    try:
        conversation_id = UUID(raw)
    except (ValueError, TypeError) as error:
        raise ScopedStorageError("Stored active conversation is invalid") from error
    get_scoped_conversation(user_id, conversation_id)
    return conversation_id


_CREATE_CONVERSATION = """
if redis.call('EXISTS', KEYS[1]) ~= 0 then return 0 end
redis.call('SET', KEYS[1], ARGV[1], 'EX', ARGV[2])
redis.call('SET', KEYS[2], ARGV[3], 'EX', ARGV[2])
return 1
"""


def create_scoped_conversation(
    user_id: str, conversation_id: UUID, conversation: ScopedConversation
) -> None:
    if conversation.owner_id != user_id or conversation.version != 0:
        raise ValueError("Invalid conversation owner or initial version")
    try:
        created = _strict_client().eval(
            _CREATE_CONVERSATION,
            2,
            _scoped_key(user_id, conversation_id),
            _active_scope_key(user_id),
            conversation.model_dump_json(),
            HISTORY_TTL_SECONDS,
            str(conversation_id),
        )
    except redis.RedisError as error:
        raise _redis_storage_error("Failed to create scoped conversation") from error
    if not created:
        raise ScopedStorageConflict("Conversation already exists")


def get_scoped_conversation(user_id: str, conversation_id: UUID) -> ScopedConversation:
    try:
        raw = _strict_client().get(_scoped_key(user_id, conversation_id))
    except redis.RedisError as error:
        raise _redis_storage_error("Failed to read scoped conversation") from error
    if raw is None:
        raise ScopedStorageError("Scoped conversation is unavailable")
    try:
        conversation = ScopedConversation.model_validate_json(raw)
    except ValidationError as error:
        raise ScopedStorageError("Stored scoped conversation is invalid") from error
    if conversation.owner_id != user_id:
        raise ScopedStorageError("Scoped conversation is unavailable")
    return conversation


_REPLACE_CONVERSATION = """
local raw = redis.call('GET', KEYS[1])
if not raw then return 0 end
local current = cjson.decode(raw)
if current.version ~= tonumber(ARGV[1]) then return -1 end
redis.call('SET', KEYS[1], ARGV[2], 'EX', ARGV[3])
if ARGV[4] == '1' then
    redis.call('SET', KEYS[2], ARGV[5], 'EX', ARGV[3])
elseif redis.call('GET', KEYS[2]) == ARGV[5] then
    redis.call('EXPIRE', KEYS[2], ARGV[3])
end
return 1
"""


def save_scoped_conversation(
    user_id: str, conversation_id: UUID, conversation: ScopedConversation,
    activate: bool = False,
) -> ScopedConversation:
    if conversation.owner_id != user_id:
        raise ValueError("Invalid conversation owner")
    updated = conversation.model_copy(update={"version": conversation.version + 1})
    try:
        result = _strict_client().eval(
            _REPLACE_CONVERSATION,
            2,
            _scoped_key(user_id, conversation_id),
            _active_scope_key(user_id),
            conversation.version,
            updated.model_dump_json(),
            HISTORY_TTL_SECONDS,
            "1" if activate else "0",
            str(conversation_id),
        )
    except redis.RedisError as error:
        raise _redis_storage_error("Failed to save scoped conversation") from error
    if result == 0:
        raise ScopedStorageError("Scoped conversation is unavailable")
    if result != 1:
        raise ScopedStorageConflict("Scoped conversation changed")
    return updated


_CREATE_ACTION = """
if redis.call('EXISTS', KEYS[1]) ~= 0 or redis.call('EXISTS', KEYS[2]) ~= 0 then
    return 0
end
redis.call('SET', KEYS[1], ARGV[1], 'EX', ARGV[2])
redis.call('SET', KEYS[2], 'proposed', 'EX', ARGV[2])
return 1
"""


def create_folder_action(user_id: str, action: StoredFolderAction) -> None:
    if action.owner_id != user_id or action.state != "proposed":
        raise ValueError("Invalid folder action owner or state")
    if action.proposal.expires_at.utcoffset() is None:
        raise ValueError("Folder action expiration must include a timezone offset")
    ttl = int((action.proposal.expires_at - datetime.now(timezone.utc)).total_seconds())
    if ttl <= 0 or ttl > PROPOSAL_TTL_SECONDS:
        raise ValueError("Invalid folder action expiration")
    try:
        key = _proposal_key(user_id, action.proposal.id)
        created = _strict_client().eval(
            _CREATE_ACTION,
            2,
            key,
            f"{key}:state",
            action.model_dump_json(),
            ttl,
        )
    except redis.RedisError as error:
        raise _redis_storage_error("Failed to store folder action") from error
    if not created:
        raise ScopedStorageConflict("Folder action already exists")


def get_folder_action(user_id: str, proposal_id: UUID) -> StoredFolderAction:
    try:
        key = _proposal_key(user_id, proposal_id)
        raw, state = _strict_client().mget(key, f"{key}:state")
    except redis.RedisError as error:
        raise _redis_storage_error("Failed to read folder action") from error
    if raw is None or state is None:
        raise ScopedStorageError("Folder action is unavailable or expired")
    try:
        data = json.loads(raw)
        data["state"] = state
        action = StoredFolderAction.model_validate(data)
    except (ValidationError, json.JSONDecodeError, TypeError) as error:
        raise ScopedStorageError("Stored folder action is invalid") from error
    if action.owner_id != user_id or action.proposal.id != proposal_id:
        raise ScopedStorageError("Folder action is unavailable or expired")
    return action


_TRANSITION_ACTION = """
local state = redis.call('GET', KEYS[1])
if not state then return 0 end
if state ~= ARGV[1] then return -1 end
local ttl = redis.call('PTTL', KEYS[1])
if ttl <= 0 then return 0 end
redis.call('SET', KEYS[1], ARGV[2], 'PX', ttl)
return 1
"""


def transition_folder_action(
    user_id: str,
    proposal_id: UUID,
    state: Literal["claimed", "cancelled", "completed"],
) -> StoredFolderAction:
    action = get_folder_action(user_id, proposal_id)
    expected_state = "claimed" if state == "completed" else "proposed"
    try:
        result = _strict_client().eval(
            _TRANSITION_ACTION,
            1,
            f"{_proposal_key(user_id, proposal_id)}:state",
            expected_state,
            state,
        )
    except redis.RedisError as error:
        raise _redis_storage_error("Failed to update folder action") from error
    if result == 0:
        raise ScopedStorageError("Folder action is unavailable or expired")
    if result != 1:
        raise ScopedStorageConflict("Folder action was already resolved")
    return action.model_copy(update={"state": state})
