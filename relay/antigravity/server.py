#!/usr/bin/env python3
"""Authenticated localhost SSE bridge to the user's already-signed-in agy CLI."""

import argparse
import hmac
import json
import os
import re
import signal
import subprocess
import threading
import time
import uuid
from dataclasses import dataclass, field
from functools import partial
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlsplit

IDENTIFIER = re.compile(r"^[a-zA-Z0-9._:-]{1,128}$")
MAX_BODY = 64 * 1024
MAX_REPLY = 4 * 1024 * 1024
EFFORTS = {"none", "low", "medium", "high", "xhigh", "max"}
MODEL_ID = re.compile(r"^[a-zA-Z0-9][a-zA-Z0-9._-]{0,79}$")


@dataclass
class Turn:
    id: str
    conversation_id: str
    message: str
    agent: str
    model: str = ""
    effort: str = ""
    native_conversation_id: str = ""
    created_at: float = field(default_factory=time.time)
    status: str = "queued"
    text: str = ""
    events: list = field(default_factory=list)
    process: subprocess.Popen | None = None
    timed_out: bool = False
    subscribers: int = 0
    last_saved_at: float = 0

    def stored(self):
        return {key: getattr(self, key) for key in
                ("id", "conversation_id", "message", "agent", "model", "effort", "native_conversation_id", "created_at", "status", "text")}


class Relay:
    def __init__(self, token, state_dir, binary="agy", history_limit=6, timeout=180):
        if not token or not token.isascii() or any(char.isspace() for char in token):
            raise ValueError("RELAY_TOKEN must be nonempty ASCII without whitespace")
        self.token = token
        self.binary = binary
        self.history_limit = max(0, min(int(history_limit), 20))
        self.timeout = max(1, int(timeout))
        self.state_dir = Path(state_dir).expanduser()
        self.state_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
        self.state_dir.chmod(0o700)
        self.state_file = self.state_dir / "turns.json"
        self.cv = threading.Condition(threading.RLock())
        self.conversation_locks = {}
        self.turns = {}
        self.models_cache = (0, [])
        self.models_lock = threading.Lock()
        if self.state_file.exists():
            for item in json.loads(self.state_file.read_text(encoding="utf-8")):
                turn = Turn(**{key: item[key] for key in
                              ("id", "conversation_id", "message", "agent", "created_at", "status", "text")},
                            model=item.get("model", ""), effort=item.get("effort", ""),
                            native_conversation_id=item.get("native_conversation_id", ""))
                if turn.status in ("queued", "running"):
                    turn.status = "interrupted"
                self.turns[turn.id] = turn
            self._save_locked()

    def _save_locked(self):
        records = sorted(self.turns.values(), key=lambda item: item.created_at)[-1_000:]
        temporary = self.state_dir / (".turns-" + uuid.uuid4().hex)
        try:
            descriptor = os.open(temporary, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
            with os.fdopen(descriptor, "w", encoding="utf-8") as output:
                json.dump([turn.stored() for turn in records], output, ensure_ascii=False)
                output.flush()
                os.fsync(output.fileno())
            os.replace(temporary, self.state_file)
        finally:
            temporary.unlink(missing_ok=True)

    def submit(self, turn):
        with self.cv:
            if turn.id in self.turns:
                raise ValueError("Turn ID already exists; read back instead of resending")
            self.turns[turn.id] = turn
            lock = self.conversation_locks.setdefault(turn.conversation_id, threading.Lock())
            self._save_locked()
        threading.Thread(target=self._run, args=(turn, lock), daemon=True).start()

    def _append(self, turn, kind, payload):
        with self.cv:
            turn.events.append((kind, payload))
            self.cv.notify_all()

    def _terminate(self, process):
        if process and process.poll() is None:
            try:
                os.killpg(process.pid, signal.SIGTERM)
            except ProcessLookupError:
                return
            def force_kill():
                if process.poll() is None:
                    try:
                        os.killpg(process.pid, signal.SIGKILL)
                    except ProcessLookupError:
                        pass
            timer = threading.Timer(2, force_kill)
            timer.daemon = True
            timer.start()

    def cancel(self, id):
        with self.cv:
            turn = self.turns.get(id)
            if turn is None:
                return None
            if turn.status in ("queued", "running"):
                turn.status = "cancelled"
                self._terminate(turn.process)
                turn.events.append(("error", {"id": id, "status": "cancelled"}))
                self._save_locked()
                self.cv.notify_all()
            return turn

    def _cli(self, *args):
        return subprocess.run([self.binary, *args], stdin=subprocess.DEVNULL,
                              stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                              timeout=12, check=True, text=True,
                              env={key: value for key, value in os.environ.items() if key != "RELAY_TOKEN"}).stdout

    def models(self):
        with self.models_lock:
            expires, cached = self.models_cache
            if time.monotonic() < expires:
                return cached
            models = []
            for line in self._cli("models").splitlines():
                if "\t" not in line:
                    continue
                id, name = line.split("\t", 1)
                if MODEL_ID.fullmatch(id) and name.strip():
                    models.append({"id": id, "name": name.strip()[:120]})
            if not models:
                raise ValueError("agy models returned no usable models")
            self.models_cache = (time.monotonic() + 600, models)
            return models

    def usage(self):
        rows = []
        for line in self._cli("usage").splitlines():
            fields = line.split("\t", 3)
            if len(fields) == 4 and re.fullmatch(r"[0-9]+(?:\.[0-9]+)?%", fields[2].strip()):
                rows.append({"category": fields[0].strip()[:80], "name": fields[1].strip()[:120],
                             "percent": fields[2].strip(), "reset_at": fields[3].strip()[:120]})
        return rows

    def _previous(self, turn):
        with self.cv:
            previous = [item for item in self.turns.values()
                        if item.conversation_id == turn.conversation_id
                        and item.id != turn.id and item.status == "done"
                        and item.created_at <= turn.created_at]
        previous.sort(key=lambda item: item.created_at)
        return previous

    def _prompt(self, turn, previous=None):
        previous = self._previous(turn) if previous is None else previous
        recent = previous[-self.history_limit:] if self.history_limit else []
        if not recent:
            return turn.message
        parts = []
        for item in recent:
            parts.extend(("User: " + item.message[-2_000:], "Assistant: " + item.text[-4_000:]))
        parts.append("User: " + turn.message)
        return "\n\n".join(parts)

    def _stream_item(self, turn, line):
        if not line:
            return ""
        try:
            item = json.loads(line)
        except ValueError:
            # Legacy CLI output remains supported if --output-format is ignored.
            return line + "\n"
        if not isinstance(item, dict):
            return ""
        for source in (item, item.get("data"), item.get("event")):
            if not isinstance(source, dict):
                continue
            nested = source.get("conversation") or source.get("session")
            sid = (source.get("conversation_id") or source.get("conversationId")
                   or source.get("session_id") or source.get("sessionId")
                   or (nested.get("id") if isinstance(nested, dict) else None))
            if isinstance(sid, str) and IDENTIFIER.fullmatch(sid):
                turn.native_conversation_id = sid
        # Antigravity CLI (agy) stream-json: {"event":"init"|"step_update"|"result", ...}
        agy_event = item.get("event")
        if isinstance(agy_event, str):
            if agy_event == "step_update":
                su = item.get("step_update") or {}
                sid = su.get("conversation_id")
                if isinstance(sid, str) and IDENTIFIER.fullmatch(sid):
                    turn.native_conversation_id = sid
                if su.get("step_type") == "agent_response" and isinstance(su.get("text_delta"), str):
                    return su["text_delta"]
                return ""
            if agy_event == "result":
                res = item.get("result") or {}
                sid = res.get("conversation_id")
                if isinstance(sid, str) and IDENTIFIER.fullmatch(sid):
                    turn.native_conversation_id = sid
                if not turn.text and isinstance(res.get("response"), str):
                    return res["response"]
                return ""
            if agy_event == "init":
                return ""
        kind = item.get("type")
        event = item.get("event")
        if kind == "stream_event" and isinstance(event, dict):
            item = event
            kind = event.get("type")
        if kind in ("content_block_delta", "message_delta"):
            delta = item.get("delta")
            if isinstance(delta, dict) and delta.get("type") in (None, "text_delta"):
                return delta.get("text", "") if isinstance(delta.get("text"), str) else ""
        if kind in ("delta", "text_delta", "assistant_delta", "text"):
            delta = item.get("delta")
            value = delta.get("text") if isinstance(delta, dict) else item.get("text")
            return value if isinstance(value, str) else ""
        if kind in ("assistant", "message", "result", "final", "done"):
            if kind == "message" and item.get("role") not in (None, "assistant"):
                return ""
            message = item.get("message") if isinstance(item.get("message"), dict) else item
            content = message.get("content")
            if isinstance(content, list):
                value = "".join(block.get("text", "") for block in content
                                if isinstance(block, dict) and block.get("type") == "text"
                                and isinstance(block.get("text"), str))
            else:
                value = content if isinstance(content, str) else item.get("result") or item.get("text")
            if isinstance(value, str) and value.startswith(turn.text):
                return value[len(turn.text):]
        return ""

    def _run(self, turn, lock):
        with lock:
            with self.cv:
                if turn.status == "cancelled":
                    return
            previous = self._previous(turn)
            native = previous[-1].native_conversation_id if previous else ""
            args = [self.binary, "-p", turn.message if native else self._prompt(turn, previous),
                    "--output-format", "stream-json"]
            if native:
                args.extend(("--conversation", native))
                turn.native_conversation_id = native
            if turn.model:
                args.extend(("--model", turn.model))
            if turn.effort:
                args.extend(("--effort", turn.effort))
            if turn.agent:
                args.extend(("--agent", turn.agent))
            try:
                process = subprocess.Popen(
                    args, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                    bufsize=0, start_new_session=True,
                    env={key: value for key, value in os.environ.items() if key != "RELAY_TOKEN"},
                )
            except OSError:
                self._finish(turn, "error")
                return
            with self.cv:
                turn.process = process
                if turn.status == "cancelled":
                    self._terminate(process)
                else:
                    turn.status = "running"
                    self._save_locked()
                    self.cv.notify_all()

            def expire():
                with self.cv:
                    if turn.status == "running":
                        turn.timed_out = True
                        self._terminate(process)

            watchdog = threading.Timer(self.timeout, expire)
            watchdog.daemon = True
            watchdog.start()
            try:
                while True:
                    line = process.stdout.readline(MAX_BODY + 1)
                    if not line:
                        break
                    with self.cv:
                        if turn.status != "running":
                            continue
                        if len(line) > MAX_BODY:
                            turn.timed_out = True
                            self._terminate(process)
                            continue
                        delta = self._stream_item(turn, line.decode("utf-8", "replace").rstrip("\r\n"))
                        if delta:
                            if len(turn.text.encode("utf-8")) + len(delta.encode("utf-8")) > MAX_REPLY:
                                turn.timed_out = True
                                self._terminate(process)
                                continue
                            turn.text += delta
                            turn.events.append(("delta", {"id": turn.id, "text": delta}))
                        if time.monotonic() - turn.last_saved_at >= 1:
                            self._save_locked()
                            turn.last_saved_at = time.monotonic()
                        self.cv.notify_all()
                code = process.wait()
                self._finish(turn, "done" if code == 0 and not turn.timed_out else "error")
            finally:
                watchdog.cancel()
                process.stdout.close()

    def _finish(self, turn, status):
        with self.cv:
            if turn.status == "cancelled":
                return
            turn.status = status
            turn.events.append(("done", {"id": turn.id, "text": turn.text}) if status == "done" else
                               ("error", {"id": turn.id, "status": "timeout" if turn.timed_out else "failed"}))
            self._save_locked()
            self.cv.notify_all()


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def __init__(self, *args, relay, **kwargs):
        self.relay = relay
        super().__init__(*args, **kwargs)

    def log_message(self, *_args):
        pass  # Never log bearer headers, prompts, identifiers, or replies.

    def _json(self, status, value):
        data = json.dumps(value, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def _authorized(self):
        provided = self.headers.get("Authorization", "")
        if hmac.compare_digest(provided.encode("utf-8"), ("Bearer " + self.relay.token).encode("utf-8")):
            return True
        self._json(401, {"error": "unauthorized"})
        return False

    def do_GET(self):
        path = urlsplit(self.path).path
        if path == "/v1/health":
            return self._json(200, {"status": "ok"})
        if not self._authorized():
            return
        if path in ("/v1/models", "/v1/usage"):
            try:
                return self._json(200, {"models": self.relay.models()} if path == "/v1/models"
                                  else {"usage": self.relay.usage()})
            except (OSError, subprocess.SubprocessError, ValueError):
                return self._json(502, {"error": "agy command failed"})
        if path.startswith("/v1/chat/"):
            id = path[len("/v1/chat/"):]
            if not IDENTIFIER.fullmatch(id):
                return self._json(400, {"error": "invalid id"})
            with self.relay.cv:
                turn = self.relay.turns.get(id)
                if turn is None:
                    return self._json(404, {"error": "not found"})
                result = {"id": id, "conversation_id": turn.conversation_id,
                          "status": turn.status, "text": turn.text}
            return self._json(200, result)
        self._json(404, {"error": "not found"})

    def do_DELETE(self):
        if not self._authorized():
            return
        path = urlsplit(self.path).path
        if not path.startswith("/v1/chat/") or not IDENTIFIER.fullmatch(path[len("/v1/chat/"):]):
            return self._json(404, {"error": "not found"})
        turn = self.relay.cancel(path[len("/v1/chat/"):])
        self._json(200 if turn else 404, {"status": turn.status} if turn else {"error": "not found"})

    def do_POST(self):
        if not self._authorized():
            return
        if urlsplit(self.path).path != "/v1/chat":
            return self._json(404, {"error": "not found"})
        try:
            size = int(self.headers.get("Content-Length", "-1"))
            if size < 0 or size > MAX_BODY:
                return self._json(413, {"error": "request too large"})
            body = json.loads(self.rfile.read(size))
            id = body.get("id") or uuid.uuid4().hex
            conversation_id = body.get("conversation_id")
            message = body.get("message")
            agent = body.get("agent") or ""
            model = body.get("model") or ""
            effort = body.get("effort") or ""
            if not isinstance(id, str) or not IDENTIFIER.fullmatch(id) or not isinstance(conversation_id, str) or not IDENTIFIER.fullmatch(conversation_id):
                raise ValueError("invalid id")
            if not isinstance(message, str) or not message.strip() or len(message) > 20_000 or not isinstance(agent, str) or len(agent) > 80:
                raise ValueError("invalid message or agent")
            if not isinstance(model, str) or (model and not MODEL_ID.fullmatch(model)):
                raise ValueError("invalid model")
            if not isinstance(effort, str) or (effort and effort not in EFFORTS):
                raise ValueError("invalid effort")
        except (ValueError, TypeError, AttributeError, json.JSONDecodeError):
            return self._json(400, {"error": "invalid request"})
        if model:
            try:
                if model not in {entry["id"] for entry in self.relay.models()}:
                    return self._json(400, {"error": "unknown model"})
            except (OSError, subprocess.SubprocessError, ValueError):
                return self._json(502, {"error": "agy models unavailable"})
        turn = Turn(id=id, conversation_id=conversation_id, message=message, agent=agent,
                    model=model, effort=effort, subscribers=1)
        try:
            self.relay.submit(turn)
        except ValueError:
            return self._json(409, {"error": "turn already exists; read back by id"})
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream; charset=utf-8")
        self.send_header("Cache-Control", "no-cache, no-transform")
        self.send_header("X-Accel-Buffering", "no")
        self.send_header("Connection", "close")
        self.end_headers()
        try:
            self._event("start", {"id": id, "conversation_id": conversation_id})
            cursor = 0
            while True:
                with self.relay.cv:
                    self.relay.cv.wait_for(lambda: len(turn.events) > cursor or turn.status in ("done", "error", "cancelled"), timeout=15)
                    events = turn.events[cursor:]
                    cursor += len(events)
                    done = turn.status in ("done", "error", "cancelled")
                for kind, value in events:
                    self._event(kind, value)
                if done:
                    break
                if not events:
                    self.wfile.write(b": keepalive\n\n")
                    self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError):
            pass  # The process keeps running; GET /v1/chat/{id} reconciles after disconnect.
        finally:
            with self.relay.cv:
                turn.subscribers -= 1
                if turn.subscribers == 0:
                    turn.events.clear()
            self.close_connection = True

    def _event(self, kind, value):
        self.wfile.write(("event: " + kind + "\ndata: " + json.dumps(value, ensure_ascii=False) + "\n\n").encode("utf-8"))
        self.wfile.flush()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=int(os.environ.get("PORT", "8765")))
    args = parser.parse_args()
    if args.host != "127.0.0.1":
        parser.error("Bind localhost only; expose TLS through Caddy")
    relay = Relay(token=os.environ.get("RELAY_TOKEN", ""),
                  state_dir=os.environ.get("RELAY_STATE_DIR", "~/.local/state/botloft-antigravity"),
                  binary=os.environ.get("AGY_BINARY", "agy"),
                  history_limit=os.environ.get("RELAY_HISTORY_TURNS", "6"),
                  timeout=os.environ.get("AGY_TIMEOUT_SECONDS", "180"))
    server = ThreadingHTTPServer((args.host, args.port), partial(Handler, relay=relay))
    server.daemon_threads = True
    server.serve_forever()


if __name__ == "__main__":
    main()
