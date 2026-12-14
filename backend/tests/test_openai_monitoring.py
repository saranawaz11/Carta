import json
from unittest import IsolatedAsyncioTestCase, TestCase
from unittest.mock import MagicMock, patch

from openai import APIError

from routes import chat
from services import capture


def api_error():
    return APIError("private upstream detail", request=MagicMock(), body=None)


class OpenAIChatMonitoringTests(IsolatedAsyncioTestCase):
    async def test_stream_error_is_logged_without_upstream_details(self):
        def events():
            raise api_error()
            yield

        with patch.object(chat.chat_service, "ask", return_value=events()), \
                self.assertLogs(chat.logger, level="WARNING") as logs:
            response = chat.chat(MagicMock(), MagicMock(), "user", MagicMock())
            body = [item async for item in response.body_iterator]

        self.assertEqual(json.loads(body[0]), {"error": "The assistant failed. Please try again."})
        self.assertIn("CARTA_OPENAI_ERROR", logs.output[0])
        self.assertNotIn("private upstream detail", logs.output[0])


class OpenAICaptureMonitoringTests(TestCase):
    def test_capture_error_is_logged_without_upstream_details(self):
        with patch.object(capture.chunks_repository, "notes_needing_sync", return_value=[]), \
                patch.object(capture.llm, "extract_capture", side_effect=api_error()), \
                self.assertLogs(capture.logger, level="WARNING") as logs:
            result = capture.capture(MagicMock(), "user", MagicMock(), MagicMock())

        self.assertEqual(result["outcome"], "message")
        self.assertIn("CARTA_OPENAI_ERROR", logs.output[0])
        self.assertNotIn("private upstream detail", logs.output[0])
