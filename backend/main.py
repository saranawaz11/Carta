import logging

from fastapi import FastAPI, Response
from fastapi.middleware.cors import CORSMiddleware
from sqlalchemy import text

from core import config
from core.db import get_engine
from routes import (
    capture,
    chat,
    folders,
    me,
    note_summaries,
    notes,
    tags,
    tasks,
    transcription,
)

app = FastAPI()
logger = logging.getLogger(__name__)

app.add_middleware(
    CORSMiddleware,
    allow_origins=config.FRONTEND_ORIGINS,
    allow_methods=["GET", "POST", "PUT", "PATCH", "DELETE"],
    allow_headers=["Authorization", "Content-Type"],
)

app.include_router(me.router)
app.include_router(notes.router)
app.include_router(folders.router)
app.include_router(note_summaries.router)
app.include_router(tags.router)
app.include_router(chat.router)
app.include_router(tasks.router)
app.include_router(capture.router)
app.include_router(transcription.router)

@app.get("/ready")
def ready(response: Response):
    try:
        with get_engine().connect() as conn:
            conn.execute(text("SELECT 1"))
    except Exception:
        logger.warning("CARTA_DATABASE_ERROR readiness check failed")
        response.status_code = 503
        return {"status": "not ready"}
    return {"status": "ready"}


@app.get("/test")
def root():
    return {"message": "Hello from FastAPI"}
