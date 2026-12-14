from unittest import TestCase
from unittest.mock import MagicMock, patch

from fastapi import Response
from fastapi.testclient import TestClient

import main


class ReadinessTests(TestCase):
    def test_ready_returns_ready_when_database_connection_succeeds(self):
        connection = MagicMock()
        engine = MagicMock()
        engine.connect.return_value.__enter__.return_value = connection

        with patch.object(main, "get_engine", return_value=engine):
            response = Response()

            result = main.ready(response)

        self.assertEqual(result, {"status": "ready"})
        self.assertEqual(response.status_code, 200)
        connection.execute.assert_called_once()

    def test_public_readiness_response_contains_health_check_marker(self):
        engine = MagicMock()

        with patch.object(main, "get_engine", return_value=engine):
            response = TestClient(main.app).get("/ready")

        self.assertEqual(response.status_code, 200)
        self.assertIn('"status":"ready"', response.text)

    def test_ready_returns_503_when_database_connection_fails(self):
        with patch.object(main, "get_engine", side_effect=RuntimeError("private database detail")), \
                self.assertLogs(main.logger, level="WARNING") as logs:
            response = Response()

            result = main.ready(response)

        self.assertEqual(result, {"status": "not ready"})
        self.assertEqual(response.status_code, 503)
        self.assertIn("CARTA_DATABASE_ERROR", logs.output[0])
        self.assertNotIn("private database detail", logs.output[0])
