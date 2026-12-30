import json
import tempfile
import time
import unittest
from functools import partial
from http.server import ThreadingHTTPServer
from pathlib import Path
from threading import Thread
from urllib.error import HTTPError
from urllib.request import Request, urlopen

from server import Handler, Relay


class RelayTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        root = Path(self.temp.name)
        binary = root / "agy"
        binary.write_text("#!/usr/bin/env python3\n"
                          "import sys, time\n"
                          "prompt = sys.argv[2]\n"
                          "print('part', flush=True)\n"
                          "if prompt.endswith('slow'): time.sleep(2)\n"
                          "print('reply:' + prompt[-300:], flush=True)\n")
        binary.chmod(0o700)
        self.relay = Relay("test-token", root / "state", binary=str(binary), timeout=5)
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), partial(Handler, relay=self.relay))
        self.server.daemon_threads = True
        self.thread = Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
        self.base = f"http://127.0.0.1:{self.server.server_address[1]}"

    def tearDown(self):
        for turn in list(self.relay.turns.values()):
            self.relay.cancel(turn.id)
        self.server.shutdown()
        self.server.server_close()
        self.thread.join(timeout=2)
        self.temp.cleanup()

    def request(self, method, path, body=None, authenticated=True):
        data = json.dumps(body).encode() if body is not None else None
        headers = {"Authorization": "Bearer test-token"} if authenticated else {}
        if data is not None:
            headers["Content-Type"] = "application/json"
        return urlopen(Request(self.base + path, data=data, headers=headers, method=method), timeout=5)

    def readback(self, id, terminal=True):
        limit = time.monotonic() + 4
        while True:
            with self.request("GET", "/v1/chat/" + id) as response:
                result = json.load(response)
            if not terminal or result["status"] not in ("queued", "running"):
                return result
            if time.monotonic() >= limit:
                self.fail("turn did not complete")
            time.sleep(0.02)

    def test_authentication_sse_and_reconnect_readback(self):
        with self.request("GET", "/v1/health", authenticated=False) as response:
            self.assertEqual(json.load(response), {"status": "ok"})
        with self.assertRaises(HTTPError) as failure:
            self.request("GET", "/v1/chat/missing", authenticated=False)
        self.assertEqual(failure.exception.code, 401)
        with self.request("POST", "/v1/chat", {"id": "t1", "conversation_id": "conv", "message": "hello"}) as response:
            sse = response.read().decode()
        self.assertIn("event: start", sse)
        self.assertIn('event: delta', sse)
        self.assertIn('event: done', sse)
        self.assertEqual(self.readback("t1")["text"], "part\nreply:hello\n")
        with self.assertRaises(HTTPError) as failure:
            self.request("POST", "/v1/chat", {"id": "t1", "conversation_id": "conv", "message": "hello"})
        self.assertEqual(failure.exception.code, 409)
        with self.request("POST", "/v1/chat", {"id": "t2", "conversation_id": "conv", "message": "again"}) as response:
            response.close()  # Client disconnect does not cancel server work.
        self.assertIn("Assistant: part", self.readback("t2")["text"])
        restarted = Relay("test-token", Path(self.temp.name) / "state", binary="unused")
        self.assertEqual(restarted.turns["t2"].status, "done")

    def test_prompt_limits_saved_history_before_invoking_cli(self):
        from server import Turn
        previous = Turn(id="old", conversation_id="conv", message="U" * 20_000,
                        agent="", status="done", text="A" * 100_000)
        current = Turn(id="new", conversation_id="conv", message="follow up", agent="")
        with self.relay.cv:
            self.relay.turns[previous.id] = previous
        prompt = self.relay._prompt(current)
        self.assertIn("User: " + "U" * 2_000, prompt)
        self.assertIn("Assistant: " + "A" * 4_000, prompt)
        self.assertTrue(prompt.endswith("User: follow up"))

    def test_cancel_terminates_process_and_preserves_partial(self):
        with self.request("POST", "/v1/chat", {"id": "cancel", "conversation_id": "conv", "message": "slow"}) as response:
            self.assertIn(b"event: start", response.readline())
            response.close()
        limit = time.monotonic() + 2
        while self.readback("cancel", terminal=False)["status"] == "queued" and time.monotonic() < limit:
            time.sleep(0.02)
        with self.request("DELETE", "/v1/chat/cancel") as response:
            self.assertEqual(json.load(response)["status"], "cancelled")
        self.assertEqual(self.readback("cancel")["status"], "cancelled")
        with self.relay.cv:
            process = self.relay.turns["cancel"].process
        if process is not None:
            process.wait(timeout=3)
            self.assertIsNotNone(process.returncode)

    def test_same_conversation_is_serial(self):
        first = self.request("POST", "/v1/chat", {"id": "first", "conversation_id": "conv", "message": "slow"})
        first.readline()
        second = self.request("POST", "/v1/chat", {"id": "second", "conversation_id": "conv", "message": "next"})
        second.readline()
        self.assertEqual(self.readback("second", terminal=False)["status"], "queued")
        self.assertEqual(self.readback("first")["status"], "done")
        self.assertEqual(self.readback("second")["status"], "done")
        first.close()
        second.close()


if __name__ == "__main__":
    unittest.main()
