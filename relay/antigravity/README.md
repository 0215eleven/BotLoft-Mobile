# Antigravity relay for BotLoft iOS

A small Python 3.10+ service running **as the Linux user already signed in to `agy`**. No Google or Antigravity credentials are copied to iOS or the relay. The service accepts only a caller with `RELAY_TOKEN`; bind it to localhost and expose it only through HTTPS via Caddy. It does not ship an address or token.

## Protocol

- `GET /v1/health`: `{"status":"ok"}` (no secret or user data).
- `POST /v1/chat`: `Authorization: Bearer <RELAY_TOKEN>`, JSON `{"id":"client-unique-turn-id","conversation_id":"client-uuid","message":"hello","agent":"optional"}`. `id` and `agent` are optional, but iOS always supplies a unique turn ID to allow readback. Returns `text/event-stream`: `start` includes the turn/conversation IDs, `delta` includes the next stdout chunk in `text`, `done` includes full accumulated `text`, and `error` includes `status` (`failed`, `timeout`, or `cancelled`). A repeated ID returns HTTP 409, never sends again. Different turns in the same conversation wait for the prior turn; other conversations can run concurrently. A disconnected HTTP client does **not** cancel the process.
- `GET /v1/chat/{id}`: bearer-authenticated readback, JSON `{id, conversation_id, status, text}`. `status`: `queued`, `running`, `done`, `error`, `cancelled`, or `interrupted` after relay restart. Poll this on an interrupted SSE stream rather than resending the turn.
- `DELETE /v1/chat/{id}`: bearer-authenticated cancellation of the queued/running turn and its process group; idempotent for terminal turns.

`agy -p <prompt>` is invoked with an argument array, never a shell. No `agy` continuation flag is assumed: the installed CLI's `--help` has not been verified in this environment. Completed turns in the same `conversation_id` supply the last `RELAY_HISTORY_TURNS` user/assistant pairs to the next prompt (clamped to 0–20); an optional `agent` is a prompt hint, not an unverified CLI switch. Each prior message/reply is bounded to prevent oversized arguments. The relay keeps local plaintext history in `RELAY_STATE_DIR/turns.json` with directory mode 0700 and file mode 0600; do not expose or back it up unencrypted. Tokens, cookies, and raw prompts are not logged. SSE output can contain the CLI's own stdout, so keep HTTPS and the bearer secret private.

## Deployment (on the user's VM, by its operator)

1. Confirm `agy -p 'hello'` works non-interactively **as `agy2430`**, and locate that user's `agy` executable with `command -v agy`. This repo cannot access or validate that VM; configure `AGY_BINARY` to the executable's absolute path if systemd's `PATH` differs. Do not run a second process as root or reuse the doorbell service's secrets.
2. Copy `server.py` into `/opt/botloft-antigravity/server.py`, readable by `agy2430`; copy `botloft-antigravity.service` into `/etc/systemd/system/`. Set the private environment file `/etc/botloft-antigravity.env` (mode 0600, readable by systemd) to `RELAY_TOKEN=<new random ASCII token>`, `RELAY_STATE_DIR=/home/agy2430/.local/state/botloft-antigravity`, and optionally `AGY_BINARY=/absolute/path/to/agy`, `AGY_TIMEOUT_SECONDS=180`, `RELAY_HISTORY_TURNS=6`. Do not put the token in the repository, unit, or Caddy config.
3. Reload systemd and enable/start `botloft-antigravity.service`. Check `curl http://127.0.0.1:8765/v1/health` locally. The service binds **only** `127.0.0.1:8765`; never expose this port on a firewall or configure `--host 0.0.0.0`.
4. In the existing HTTPS Caddy site for an operator-chosen domain, route to `reverse_proxy 127.0.0.1:8765` and disable proxy response buffering for streaming (`flush_interval -1`). Use a valid domain and automatic TLS. In BotLoft Settings, enter that HTTPS base URL and the same `RELAY_TOKEN`. If the reverse proxy adds its own auth, it must pass the `Authorization` header through unchanged.

Run `python3 -m unittest discover -s relay/antigravity -p 'test_*.py' -v` from the repo root. Tests use a fake `agy` executable and a loopback HTTP server; no Google account, VM, network access, or extra Python dependencies are required.
