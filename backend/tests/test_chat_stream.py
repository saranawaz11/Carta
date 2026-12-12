import multiprocessing
import queue
import unittest
from unittest.mock import patch

from langchain_core.messages import AIMessage, ToolMessage
from langchain_core.runnables import RunnableLambda

import llm


def _run_chat_stream(result_queue, use_tool):
    binding_options = {}

    class FakeChatModel:
        def __init__(self, **kwargs):
            pass

        def bind_tools(self, tools, **kwargs):
            binding_options.update(kwargs)
            def respond(messages):
                if use_tool and not any(isinstance(item, ToolMessage) for item in messages):
                    return AIMessage(
                        content="",
                        tool_calls=[{
                            "name": "count_folders_and_notes",
                            "args": {},
                            "id": "test-call",
                        }],
                    )
                return AIMessage(content="Hello!")

            return RunnableLambda(respond)

    try:
        with patch.object(llm, "ChatOpenAI", FakeChatModel):
            events = list(llm.stream_chat_graph(
                "hello",
                [],
                {"user_id": "test-user", "count_folders_and_notes": lambda _: {"total": 0}},
            ))
        result_queue.put(("ok", events[-1]["done"]["answer"], binding_options))
    except Exception as error:
        result_queue.put(("error", repr(error), binding_options))


class ChatStreamTests(unittest.TestCase):
    def assert_stream_finishes(self, use_tool):
        context = multiprocessing.get_context("spawn")
        results = context.Queue()
        process = context.Process(target=_run_chat_stream, args=(results, use_tool))
        process.start()
        try:
            process.join(20)
            self.assertFalse(process.is_alive(), "Chat stream did not finish")
            try:
                status, result, binding_options = results.get(timeout=2)
            except queue.Empty:
                self.fail(f"Chat worker exited without a result: {process.exitcode}")
            self.assertEqual(status, "ok", result)
            self.assertEqual(result, "Hello!")
            self.assertIs(binding_options.get("parallel_tool_calls"), False)
        finally:
            if process.is_alive():
                process.terminate()
                process.join()
            results.close()

    def test_chat_stream_finishes(self):
        self.assert_stream_finishes(False)

    def test_chat_stream_finishes_after_tool_call(self):
        self.assert_stream_finishes(True)


if __name__ == "__main__":
    unittest.main()
