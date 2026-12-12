from datetime import datetime
from zoneinfo import ZoneInfo
from typing import Annotated, Any, Literal
from uuid import UUID

from pydantic import BaseModel, ConfigDict, Field, field_validator, model_validator


class NoteOut(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    id: UUID
    title: str
    content: str
    content_rich: dict | None = None
    tags: list[str]
    folder_id: UUID | None = None
    archived_at: datetime | None
    deleted_at: datetime | None
    created_at: datetime
    updated_at: datetime


class FolderCreate(BaseModel):
    model_config = ConfigDict(extra="forbid")

    name: str


class FolderUpdate(BaseModel):
    model_config = ConfigDict(extra="forbid")

    name: str


class FolderOut(BaseModel):
    id: UUID
    name: str
    note_count: int
    created_at: datetime
    updated_at: datetime


class NoteFolderUpdate(BaseModel):
    model_config = ConfigDict(extra="forbid")

    folder_id: UUID | None


class NoteUpdate(BaseModel):
    model_config = ConfigDict(extra="forbid")

    title: str | None = None
    content: str | None = None
    content_rich: dict | None = None
    tags: list[str] | None = None

    @model_validator(mode="after")
    def validate_update(self) -> "NoteUpdate":
        if not self.model_fields_set or any(
            getattr(self, field) is None for field in self.model_fields_set
        ):
            raise ValueError("At least one non-null field must be provided")
        return self


class ChatMessage(BaseModel):
    role: Literal["user", "assistant"]
    content: str


class PendingAction(BaseModel):
    action: Literal["update", "archive", "delete"]
    note_id: UUID
    note_title: str
    expected_updated_at: datetime
    changes: dict[str, str]
    title_suggested: bool = False


class ChatHistoryIn(BaseModel):
    messages: list[dict[str, Any]] = Field(max_length=200)


class FolderScope(BaseModel):
    model_config = ConfigDict(extra="forbid")

    mode: Literal["folder"]
    folder_id: UUID


class AllNotesScope(BaseModel):
    model_config = ConfigDict(extra="forbid")

    mode: Literal["all"]


class InheritScope(BaseModel):
    model_config = ConfigDict(extra="forbid")

    mode: Literal["inherit"]
    conversation_id: UUID


ChatScope = Annotated[
    FolderScope | AllNotesScope | InheritScope, Field(discriminator="mode")
]


class SelectedFolderNote(BaseModel):
    model_config = ConfigDict(extra="forbid")

    note_id: UUID
    expected_updated_at: datetime
    expected_status: Literal["active", "archived"]

    @field_validator("expected_updated_at")
    @classmethod
    def require_aware_timestamp(cls, value: datetime) -> datetime:
        if value.utcoffset() is None:
            raise ValueError("Note timestamp must include a timezone offset")
        return value


class FolderNotesRemove(BaseModel):
    model_config = ConfigDict(extra="forbid")

    expected_folder_updated_at: datetime
    notes: list[SelectedFolderNote] = Field(min_length=1)

    @model_validator(mode="after")
    def validate_selection(self) -> "FolderNotesRemove":
        if self.expected_folder_updated_at.utcoffset() is None:
            raise ValueError("Folder timestamp must include a timezone offset")
        if len({note.note_id for note in self.notes}) != len(self.notes):
            raise ValueError("Each selected note must be unique")
        return self


class FolderNotesRemoveResult(BaseModel):
    removed_note_ids: list[UUID]
    folder: FolderOut


class FolderActionProposal(BaseModel):
    model_config = ConfigDict(extra="forbid")

    id: UUID
    kind: Literal[
        "create_folder", "rename_folder", "delete_folder", "add_notes", "remove_notes"
    ]
    summary: str
    folder_ids: list[UUID] = Field(default_factory=list)
    note_ids: list[UUID] = Field(default_factory=list)
    expires_at: datetime


class FolderActionInput(BaseModel):
    model_config = ConfigDict(extra="forbid")

    kind: Literal[
        "create_folder", "rename_folder", "delete_folder", "add_notes", "remove_notes"
    ]
    folder_id: UUID | None = Field(
        default=None, description="Target folder for rename, delete, or removal"
    )
    destination_folder_id: UUID | None = Field(
        default=None, description="Destination folder for adding notes"
    )
    name: str | None = Field(default=None, description="New name for create or rename")
    note_ids: list[UUID] = Field(
        default_factory=list, description="Explicitly identified note IDs to move or remove"
    )

    @model_validator(mode="after")
    def validate_targets(self) -> "FolderActionInput":
        if len(set(self.note_ids)) != len(self.note_ids):
            raise ValueError("Each selected note must be unique")
        if self.kind == "create_folder":
            valid = self.name is not None and not self.folder_id and not self.destination_folder_id and not self.note_ids
        elif self.kind == "rename_folder":
            valid = self.folder_id is not None and self.name is not None and not self.destination_folder_id and not self.note_ids
        elif self.kind == "delete_folder":
            valid = self.folder_id is not None and self.name is None and not self.destination_folder_id and not self.note_ids
        elif self.kind == "remove_notes":
            valid = self.folder_id is not None and self.name is None and not self.destination_folder_id and bool(self.note_ids)
        else:
            valid = self.destination_folder_id is not None and self.folder_id is None and self.name is None and bool(self.note_ids)
        if not valid:
            raise ValueError("Invalid folder action targets")
        return self


class ChatRequest(BaseModel):
    question: str = Field(min_length=1)
    history: list[ChatMessage] = Field(default_factory=list, max_length=6)
    pending_action: PendingAction | None = None
    pending_folder_action_id: UUID | None = None
    scope: ChatScope | None = None


class ChatSource(BaseModel):
    note_id: UUID
    title: str


class CreatedNote(BaseModel):
    note_id: UUID
    title: str


class FolderActionResult(BaseModel):
    proposal_id: UUID
    executed: bool
    message: str
    folder_ids: list[UUID] = Field(default_factory=list)
    note_ids: list[UUID] = Field(default_factory=list)


class ChatResponse(BaseModel):
    answer: str
    sources: list[ChatSource]
    pending_action: PendingAction | None = None
    created_note: CreatedNote | None = None
    scope: FolderScope | AllNotesScope | None = None
    conversation_id: UUID | None = None
    folder_action: FolderActionProposal | None = None
    folder_result: FolderActionResult | None = None


class ConfirmRequest(BaseModel):
    action: str
    note_id: UUID
    expected_updated_at: datetime
    changes: dict[str, str] = Field(default_factory=dict)

    @model_validator(mode="after")
    def validate_changes(self) -> "ConfirmRequest":
        if self.action == "update":
            NoteUpdate.model_validate(self.changes)
        return self


class ConfirmResponse(BaseModel):
    message: str
    note: NoteOut


class TitleSuggestionRequest(BaseModel):
    content: str = Field(min_length=1)
    avoid: str | None = Field(default=None, max_length=500)


class TitleSuggestionResponse(BaseModel):
    title: str


class TaskCreate(BaseModel):
    title: str = Field(min_length=1, max_length=500)
    due_at: datetime | None = None
    due_end_at: datetime | None = None
    due_has_time: bool = False
    now: datetime | None = None
    timezone: str | None = None

    @field_validator("timezone")
    @classmethod
    def valid_timezone(cls, value: str | None) -> str | None:
        if value is not None:
            try:
                ZoneInfo(value)
            except Exception as error:
                raise ValueError("Unknown timezone") from error
        return value

    @model_validator(mode="after")
    def validate_date_context(self) -> "TaskCreate":
        if (self.now is None) != (self.timezone is None):
            raise ValueError("now and timezone must be provided together")
        if self.now is not None and self.now.utcoffset() is None:
            raise ValueError("now must include a timezone offset")
        if self.now is not None and (self.due_at is not None or self.due_end_at is not None or self.due_has_time):
            raise ValueError("Natural-language tasks cannot include a resolved due date")
        if self.due_end_at is not None and self.due_at is not None and self.due_end_at < self.due_at:
            raise ValueError("Range end date cannot precede start date")
        if self.due_end_at is not None and self.due_has_time:
            raise ValueError("Timed tasks cannot have an end date")
        return self


class TaskDateResolution(BaseModel):
    title: str = Field(min_length=1, max_length=500)
    date_status: Literal["resolved", "no_date", "clarify"]
    due_at: str | None = None
    due_has_time: bool = False
    message: str | None = None

    @field_validator("title")
    @classmethod
    def strip_title(cls, value: str) -> str:
        value = value.strip()
        if not value:
            raise ValueError("Task title must not be empty")
        return value

    @model_validator(mode="after")
    def validate_resolution(self) -> "TaskDateResolution":
        if self.date_status == "resolved" and self.due_at is None:
            raise ValueError("A resolved date must include due_at")
        if self.date_status == "no_date" and (
            self.due_at is not None or self.due_has_time
        ):
            raise ValueError("An undated task cannot include due date or time")
        if self.date_status == "clarify" and self.due_at is not None:
            raise ValueError("An unresolved date cannot include due_at")
        return self


class TaskUpdate(BaseModel):
    model_config = ConfigDict(extra="forbid")

    completed: bool | None = None
    due_at: datetime | None = None
    due_end_at: datetime | None = None
    due_has_time: bool | None = None

    @model_validator(mode="after")
    def validate_update(self) -> "TaskUpdate":
        if not self.model_fields_set or all(
            getattr(self, field) is None for field in self.model_fields_set
        ):
            raise ValueError("At least one field must be provided")
        if self.due_end_at is not None and self.due_at is not None and self.due_end_at < self.due_at:
            raise ValueError("Range end date cannot precede start date")
        if self.due_end_at is not None and self.due_has_time:
            raise ValueError("Timed tasks cannot have an end date")
        return self


class TaskOut(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    id: UUID
    title: str
    due_at: datetime | None
    due_end_at: datetime | None = None
    due_has_time: bool
    source_text: str | None = None
    completed_at: datetime | None
    created_at: datetime


class CaptureRequest(BaseModel):
    text: str = Field(min_length=1, max_length=500)
    now: datetime
    timezone: str

    @field_validator("now")
    @classmethod
    def timezone_aware_now(cls, value: datetime) -> datetime:
        if value.utcoffset() is None:
            raise ValueError("Current datetime must include a timezone offset")
        return value

    @field_validator("text")
    @classmethod
    def strip_text(cls, value: str) -> str:
        value = value.strip()
        if not value:
            raise ValueError("Text must not be empty")
        return value

    @field_validator("timezone")
    @classmethod
    def valid_timezone(cls, value: str) -> str:
        try:
            ZoneInfo(value)
        except Exception as error:
            raise ValueError("Unknown timezone") from error
        return value


class TaskCandidate(BaseModel):
    title: str = Field(min_length=1, max_length=500)
    source_text: str | None = None
    date_status: Literal["resolved", "no_date", "clarify"]
    due_at: str | None = None
    due_end_at: str | None = None
    due_has_time: bool = False
    message: str | None = None

    @field_validator("title")
    @classmethod
    def strip_title(cls, value: str) -> str:
        value = value.strip()
        if not value:
            raise ValueError("Task title must not be empty")
        return value

    @model_validator(mode="after")
    def validate_resolution(self) -> "TaskCandidate":
        if self.date_status == "resolved" and self.due_at is None:
            raise ValueError("A resolved date must include due_at")
        if self.date_status == "no_date" and (
            self.due_at is not None or self.due_end_at is not None or self.due_has_time
        ):
            raise ValueError("An undated task cannot include due date or time")
        if self.date_status == "clarify" and self.due_at is not None:
            raise ValueError("An unresolved date cannot include due_at")
        if self.due_end_at is not None and self.due_at is not None and self.due_end_at < self.due_at:
            raise ValueError("Range end date cannot precede start date")
        if self.due_end_at is not None and self.due_has_time:
            raise ValueError("Timed tasks cannot have an end date")
        return self


class CaptureExtraction(BaseModel):
    note_title: str | None = None
    note_content: str | None = None
    tasks: list[TaskCandidate] = Field(default_factory=list)
    clarification: str | None = None


class CaptureCreated(BaseModel):
    note: NoteOut | None = None
    tasks: list[TaskOut] = Field(default_factory=list)


class CaptureResponse(BaseModel):
    outcome: Literal["task_created", "note_created", "pending_action", "message", "capture_created"]
    task: TaskOut | None = None
    note: NoteOut | None = None
    capture: CaptureCreated | None = None
    pending_action: PendingAction | None = None
    message: str | None = None


class SummaryRequest(BaseModel):
    now: datetime
    timezone: str

    @field_validator("timezone")
    @classmethod
    def valid_timezone(cls, value: str) -> str:
        try:
            ZoneInfo(value)
        except Exception as error:
            raise ValueError("Unknown timezone") from error
        return value


class DeadlineOut(BaseModel):
    title: str
    due_at: datetime
    due_has_time: bool
    already_in_tasks: bool


class ConnectionOut(BaseModel):
    note_id: UUID
    title: str
    reason: str


class SummaryOut(BaseModel):
    overview: str
    key_points: list[str]
    deadlines: list[DeadlineOut]
    connections: list[ConnectionOut]
    stale: bool
    generated_at: datetime
