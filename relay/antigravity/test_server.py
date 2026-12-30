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

from server import Handler, Relay, Turn


class RelayTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        root = Path(self.temp.name)
        binary = root / "agy"
        binary.write_text("""#!/usr/bin/env python3
import json, sys, time
args = sys.argv[1:]
if args == ['models']:
    print('Fetching available models...')
    print('gemini-4-neon-high\tGemini Neon High')
    print('claude-opus-5-5-high\tClaude Opus High')
    sys.exit(0)
if args == ['usage']:
    print('Gemini\t5 hours\t90%\t2027-01-01')
    print('Claude\tWeekly\t75%\t2027-01-07')
    sys.exit(0)
prompt = args[args.index('-p') + 1]
session = args[args.index('--conversation') + 1] if '--conversation' in args else 'native-session-1'
print(json.dumps({'type': 'system', 'subtype': 'init', 'session_id': session}), flush=True)
print(json.dumps({'type': 'stream_event', 'event': {'type': 'content_block_delta',
    'delta': {'type': 'text_delta', 'text': 'part\\n'}}}), flush=True)
if prompt.endswith('slow'): time.sleep(2)
reply = 'part\\nreply:' + prompt[-300:] + '\\n'
if '--model' in args: reply += 'model:' + args[args.index('--model') + 1] + '\\n'
if '--effort' in args: reply += 'effort:' + args[args.index('--effort') + 1] + '\\n'
print(json.dumps({'type': 'result', 'result': reply, 'session_id': session}), flush=True)
""")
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
        self.assertEqual(self.readback("t2")["text"], "part\nreply:again\n")
        self.assertEqual(self.relay.turns["t2"].native_conversation_id, "native-session-1")
        restarted = Relay("test-token", Path(self.temp.name) / "state", binary="unused")
        self.assertEqual(restarted.turns["t2"].status, "done")

    def test_models_usage_cache_and_model_effort_validation(self):
        with self.request("GET", "/v1/models") as response:
            models = json.load(response)["models"]
        self.assertEqual([m["id"] for m in models], ["gemini-4-neon-high", "claude-opus-5-5-high"])
        with self.request("GET", "/v1/usage") as response:
            usage = json.load(response)["usage"]
        self.assertEqual([item["percent"] for item in usage], ["90%", "75%"])
        with self.relay.models_lock:
            self.assertGreater(self.relay.models_cache[0], time.monotonic() + 590)
        for field, value in (("model", "--evil"), ("model", "not-listed"), ("effort", "ultra")):
            with self.assertRaises(HTTPError) as failure:
                self.request("POST", "/v1/chat", {"id": "invalid", "conversation_id": "conv", "message": "hi", field: value})
            self.assertEqual(failure.exception.code, 400)
        with self.request("POST", "/v1/chat", {"id": "model", "conversation_id": "conv", "message": "hi",
                                              "model": "gemini-4-neon-high", "effort": "xhigh"}) as response:
            self.assertIn(b"event: done", response.read())
        self.assertIn("model:gemini-4-neon-high\neffort:xhigh", self.readback("model")["text"])
        self.assertEqual(self.relay.turns["model"].model, "gemini-4-neon-high")
        self.assertEqual(self.relay.turns["model"].native_conversation_id, "native-session-1")

    def test_native_session_persists_across_restart_and_fallback_without_id(self):
        with self.request("POST", "/v1/chat", {"id": "native", "conversation_id": "conv", "message": "first"}) as response:
            response.read()
        restarted = Relay("test-token", Path(self.temp.name) / "state", binary="unused")
        self.assertEqual(restarted.turns["native"].native_conversation_id, "native-session-1")
        no_id = Turn(id="missing-native", conversation_id="legacy", message="prior", agent="",
                     status="done", text="answer")
        current = Turn(id="fallback", conversation_id="legacy", message="followup", agent="")
        with self.relay.cv:
            self.relay.turns[no_id.id] = no_id
        self.assertIn("Assistant: answer", self.relay._prompt(current))
        self.assertEqual(self.relay._stream_item(current, json.dumps({"type": "result", "result": "whole"})), "whole")
        current.text = "whole"
        self.assertEqual(self.relay._stream_item(current, json.dumps({"type": "assistant", "message":
            {"content": [{"type": "text", "text": "whole"}]}})), "")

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
