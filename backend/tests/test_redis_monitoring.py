from unittest import TestCase
from unittest.mock import MagicMock, patch

import redis

from services import redis_service


class RedisMonitoringTests(TestCase):
    def test_strict_read_logs_connection_failure_without_details(self):
        client = MagicMock()
        client.get.side_effect = redis.ConnectionError("private connection detail")

        with patch.object(redis_service, "_strict_client", return_value=client), \
                self.assertLogs(redis_service.logger, level="WARNING") as logs:
            with self.assertRaises(redis_service.ScopedStorageError):
                redis_service.get_chat_history_strict("user")

        self.assertIn("CARTA_REDIS_ERROR", logs.output[0])
        self.assertNotIn("private connection detail", logs.output[0])

    def test_initial_connection_failure_does_not_log_details(self):
        client = MagicMock()
        client.ping.side_effect = redis.ConnectionError("private connection detail")

        with patch.object(redis_service, "_client", None), \
                patch.object(redis_service.redis, "from_url", return_value=client), \
                self.assertLogs(redis_service.logger, level="WARNING") as logs:
            result = redis_service.get_chat_history("user")

        self.assertEqual(result, [])
        self.assertIn("CARTA_REDIS_ERROR", logs.output[0])
        self.assertNotIn("private connection detail", logs.output[0])
