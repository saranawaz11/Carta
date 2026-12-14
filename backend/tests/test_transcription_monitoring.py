import asyncio
from unittest import IsolatedAsyncioTestCase
from unittest.mock import AsyncMock, MagicMock, patch

from fastapi import WebSocketDisconnect

from routes import transcription
from services.transcription import _notify


class TranscriptionMonitoringTests(IsolatedAsyncioTestCase):
    async def test_invalid_auth_logs_4401_without_token(self):
        websocket = MagicMock()
        websocket.accept = AsyncMock()
        websocket.receive_text = AsyncMock(return_value='{"type":"invalid","token":"private"}')
        websocket.close = AsyncMock()

        with self.assertLogs(transcription.logger, level="WARNING") as logs:
            await transcription.transcribe(websocket)

        websocket.close.assert_awaited_once_with(code=4401)
        self.assertIn("CARTA_TRANSCRIPTION_ERROR", logs.output[0])
        self.assertNotIn("private", logs.output[0])

    async def test_disconnect_before_auth_is_not_reported_as_auth_failure(self):
        websocket = MagicMock()
        websocket.accept = AsyncMock()
        websocket.receive_text = AsyncMock(side_effect=WebSocketDisconnect())
        websocket.close = AsyncMock()

        with patch.object(transcription.logger, "warning") as warning:
            await transcription.transcribe(websocket)

        websocket.close.assert_awaited_once_with(code=4401)
        warning.assert_not_called()

    async def test_auth_timeout_is_reported(self):
        websocket = MagicMock()
        websocket.accept = AsyncMock()
        websocket.receive_text = AsyncMock(side_effect=asyncio.TimeoutError())
        websocket.close = AsyncMock()

        with self.assertLogs(transcription.logger, level="WARNING") as logs:
            await transcription.transcribe(websocket)

        websocket.close.assert_awaited_once_with(code=4401)
        self.assertIn("4401", logs.output[0])

    async def test_relay_error_is_reported_without_message(self):
        websocket = MagicMock()
        websocket.send_json = AsyncMock()

        with self.assertLogs("services.transcription", level="WARNING") as logs:
            await _notify(websocket, "private content")

        websocket.send_json.assert_awaited_once_with({"type": "error", "message": "private content"})
        self.assertIn("CARTA_TRANSCRIPTION_ERROR", logs.output[0])
        self.assertNotIn("private content", logs.output[0])
