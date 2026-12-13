#!/usr/bin/env python3
"""Stand-in OpenClaw Gateway (Protocol v4) for unit and UI tests.
Loopback only, invented demo data (otto, wren). Pure Python stdlib (no external deps).

Supports:
  GET /healthz             -> 200 {"ok":true,"status":"live"}
  WS  /                    -> OpenClaw Protocol v4:
      connect.challenge    -> validates connect req (minProtocol/maxProtocol, token, device signature presence)
      agents.list          -> demo agents (otto, wren)
      agents.update, agent.identity.get -> store and read the chosen agent's avatar
      sessions.list        -> recents, cron, and messaging sessions
      sessions.create      -> creates a grouped or individual chat
      sessions.patch       -> updates session metadata and preferences
      sessions.delete      -> removes session
      chat.history         -> returns transcript with text, thinking, toolCall, toolResult blocks
      chat.send            -> streams agent tool events + chat delta/final (or exec.approval.requested when message contains "APPROVE_ME")
      chat.abort           -> aborts active run with state:"aborted"
      exec.approval.resolve-> resolves pending approval and emits exec.approval.resolved
      models.list, cron.list, skills.status, config.get
  --progress-card <mode>   -> Otto's Main chat has saved progress. Refresh moves idle or pending to active,
                              then active to completed and emits progressCard.changed.
  --pages                  -> also every read the OpenClaw tool and settings pages make (models.snapshot, plugins.list,
                              workboard.cards.list …), answered from scripts/fixtures/openclaw_pages_data.py with
                              invented data (otto, herald, ivy, wren, juno); writes answer {"ok": true} and change nothing
  --log <file>             -> one line per request: the method, then its params (which reads a page makes; "?" marks
                              a method the stand-in does not know)

Usage:
  python3 scripts/fixtures/openclaw-gateway.py --port 9981 --token demo-token-123
"""
import argparse, base64, hashlib, importlib.util, json, pathlib, socket, struct, threading, time, uuid


DEMO_TOKEN = "demo-token-123"
DEMO_BOOTSTRAP_TOKEN = "demo-bootstrap-456"
WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
PROGRESS_KEY = "agent:otto:main"
PROGRESS_METHODS = ("progressCard.get", "progressCard.refresh")


BUILT_IN = {"agents.list", "agents.update", "agent.identity.get",
            "sessions.list", "sessions.create", "sessions.patch", "sessions.patchMany", "sessions.reset", "sessions.delete", "chat.history", "chat.send",
            "chat.abort", "exec.approval.resolve", "models.list", "cron.list", "skills.status", "config.get"}


class FixtureState:
    def __init__(self, token: str, bootstrap_token: str = DEMO_BOOTSTRAP_TOKEN, require_pairing: bool = False):
        self.lock = threading.Lock()
        self.token = token
        self.bootstrap_token = bootstrap_token
        self.require_pairing = require_pairing
        self.approved_devices: set[str] = set()
        now_ms = int(time.time() * 1000)
        self.agents = [
            {
                "id": "otto",
                "name": "Otto",
                "identity": {"name": "Otto", "theme": "Helpful OpenClaw assistant"},
                "model": {"primary": "anthropic/claude-sonnet-4"},
            },
            {
                "id": "wren",
                "name": "Wren",
                "identity": {"name": "Wren", "theme": "Code reviewer"},
                "model": {"primary": "openai/gpt-5"},
            },
        ]
        self.sessions = {
            "agent:otto:main": {
                "key": "agent:otto:main",
                "agentId": "otto",
                "kind": "direct",
                "label": "Bot Chat",
                "lastMessagePreview": "Ready to help.",
                "createdAt": now_ms - 600_000,
                "updatedAt": now_ms - 5_000,
                "lastInteractionAt": now_ms - 5_000,
                "messageCount": 2,
                "model": "anthropic/claude-sonnet-4",
            },
            "agent:otto:hq-demo1": {
                "key": "agent:otto:hq-demo1",
                "agentId": "otto",
                "kind": "direct",
                "label": "Release Checklist",
                "lastMessagePreview": "All checks look green.",
                "createdAt": now_ms - 300_000,
                "updatedAt": now_ms - 2_000,
                "lastInteractionAt": now_ms - 2_000,
                "messageCount": 2,
            },
            "agent:wren:cron:nightly": {
                "key": "agent:wren:cron:nightly",
                "agentId": "wren",
                "kind": "cron",
                "label": "Nightly Audit",
                "createdAt": now_ms - 900_000,
                "updatedAt": now_ms - 60_000,
                "messageCount": 1,
            },
        }
        self.history = {
            "agent:otto:main": [
                {
                    "role": "user",
                    "content": "Check repo status",
                    "timestamp": now_ms - 10_000,
                },
                {
                    "role": "assistant",
                    "content": [
                        {"type": "thinking", "thinking": "Let me inspect git status."},
                        {"type": "toolCall", "id": "call-1", "name": "exec", "arguments": {"command": "git status"}},
                        {"type": "text", "text": "Ready to help."},
                    ],
                    "timestamp": now_ms - 5_000,
                },
                {
                    "role": "toolResult",
                    "toolCallId": "call-1",
                    "toolName": "exec",
                    "content": "On branch main",
                    "timestamp": now_ms - 6_000,
                },
            ],
        }
        self.aborted_runs: set[str] = set()
        self.progress = None    # --progress-card
        self.pages = None       # --pages: scripts/fixtures/openclaw_pages_data.py
        self.log_path = None    # --log
        self.resolved_approvals: dict[str, str] = {}


def ws_send_text(conn: socket.socket, text: str, lock: threading.Lock):
    payload = text.encode("utf-8")
    header = bytearray([0x81])
    length = len(payload)
    if length < 126:
        header.append(length)
    elif length < 65536:
        header.append(126)
        header.extend(struct.pack("!H", length))
    else:
        header.append(127)
        header.extend(struct.pack("!Q", length))
    with lock:
        conn.sendall(bytes(header) + payload)


def recv_exact(conn: socket.socket, n: int) -> bytes:
    buf = bytearray()
    while len(buf) < n:
        chunk = conn.recv(n - len(buf))
        if not chunk:
            raise EOFError("socket closed")
        buf.extend(chunk)
    return bytes(buf)


def ws_recv_frame(conn: socket.socket):
    b1, b2 = recv_exact(conn, 2)
    opcode = b1 & 0x0F
    masked = (b2 & 0x80) != 0
    length = b2 & 0x7F
    if length == 126:
        length = struct.unpack("!H", recv_exact(conn, 2))[0]
    elif length == 127:
        length = struct.unpack("!Q", recv_exact(conn, 8))[0]
    mask = recv_exact(conn, 4) if masked else b""
    data = recv_exact(conn, length)
    if masked:
        data = bytes(b ^ mask[i % 4] for i, b in enumerate(data))
    return opcode, data


def handle_client(conn: socket.socket, state: FixtureState):
    try:
        raw = b""
        while b"\r\n\r\n" not in raw and len(raw) < 65536:
            chunk = conn.recv(4096)
            if not chunk:
                return
            raw += chunk
        head = raw.split(b"\r\n\r\n", 1)[0].decode("latin1")
        lines = head.split("\r\n")
        if not lines:
            return
        parts = lines[0].split(" ")
        method = parts[0] if len(parts) > 0 else "GET"
        path = parts[1] if len(parts) > 1 else "/"
        headers = {}
        for line in lines[1:]:
            if ":" in line:
                k, v = line.split(":", 1)
                headers[k.strip().lower()] = v.strip()

        if headers.get("upgrade", "").lower() != "websocket":
            if method == "GET" and path.split("?")[0] == "/healthz":
                body = json.dumps({"ok": True, "status": "live"}).encode()
                resp = (
                    b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n"
                    + f"Content-Length: {len(body)}\r\nConnection: close\r\n\r\n".encode()
                    + body
                )
                conn.sendall(resp)
                return
            body = b'{"error":"not found"}'
            conn.sendall(
                b"HTTP/1.1 404 Not Found\r\nContent-Type: application/json\r\n"
                + f"Content-Length: {len(body)}\r\nConnection: close\r\n\r\n".encode()
                + body
            )
            return

        key = headers.get("sec-websocket-key", "")
        accept = base64.b64encode(hashlib.sha1((key + WS_GUID).encode()).digest()).decode()
        conn.sendall(
            (
                "HTTP/1.1 101 Switching Protocols\r\n"
                "Upgrade: websocket\r\n"
                "Connection: Upgrade\r\n"
                f"Sec-WebSocket-Accept: {accept}\r\n\r\n"
            ).encode()
        )

        send_lock = threading.Lock()
        nonce = str(uuid.uuid4())
        ts = int(time.time() * 1000)
        ws_send_text(
            conn,
            json.dumps({"type": "event", "event": "connect.challenge", "payload": {"nonce": nonce, "ts": ts}}),
            send_lock,
        )

        authed = False
        while True:
            opcode, data = ws_recv_frame(conn)
            if opcode == 0x8:  # close
                break
            if opcode == 0x9:  # ping -> pong
                with send_lock:
                    conn.sendall(bytes([0x8A, len(data)]) + data)
                continue
            if opcode not in (0x1, 0x2):
                continue

            frame = json.loads(data.decode("utf-8"))
            if frame.get("type") != "req":
                continue
            req_id = str(frame.get("id", ""))
            rpc_method = frame.get("method", "")
            params = frame.get("params") or {}

            def reply_ok(payload):
                ws_send_text(conn, json.dumps({"type": "res", "id": req_id, "ok": True, "payload": payload}), send_lock)

            def reply_err(code, message, details=None):
                err = {"code": code, "message": message}
                if details is not None:
                    err["details"] = details
                ws_send_text(conn, json.dumps({"type": "res", "id": req_id, "ok": False, "error": err}), send_lock)

            if rpc_method == "connect":
                auth = params.get("auth") or {}
                device = params.get("device") or {}
                given_bootstrap = auth.get("bootstrapToken") or ""
                given_token = auth.get("token") or auth.get("deviceToken") or auth.get("password") or ""
                used_bootstrap = False
                if given_bootstrap:
                    if state.bootstrap_token and given_bootstrap != state.bootstrap_token:
                        reply_err("UNAUTHORIZED", "bootstrap token invalid or expired", {"code": "AUTH_BOOTSTRAP_TOKEN_INVALID"})
                        break
                    used_bootstrap = True
                elif state.token and given_token != state.token and not given_token.startswith("dt-"):
                    reply_err("UNAUTHORIZED", "invalid gateway token", {"code": "AUTH_TOKEN_MISMATCH"})
                    break
                if device.get("nonce") != nonce or not device.get("signature") or not device.get("id"):
                    reply_err("UNAUTHORIZED", "invalid device signature", {"code": "DEVICE_AUTH_SIGNATURE_INVALID"})
                    break
                dev_id = device["id"]
                if state.require_pairing and not used_bootstrap and dev_id not in state.approved_devices:
                    reply_err("NOT_PAIRED", "device pairing required", {"code": "PAIRING_REQUIRED", "requestId": "pair-demo-42"})
                    break
                authed = True
                issued_device_token = f"dt-{dev_id[:8]}"
                auth_reply = (
                    {
                        "method": "bootstrapToken",
                        "deviceTokens": [
                            {"role": "operator", "deviceToken": issued_device_token, "scopes": ["operator.read", "operator.write"]}
                        ],
                    }
                    if used_bootstrap
                    else {"method": "token", "deviceToken": issued_device_token}
                )
                extra_methods = state.pages.methods() if state.pages else ["agents.update", "agent.identity.get"]
                events = ["chat", "agent", "exec.approval.requested", "exec.approval.resolved", "sessions.changed"]
                if state.pages:
                    auth_reply.update(role="operator", scopes=state.pages.SCOPES)
                if state.progress:
                    extra_methods.extend(method for method in PROGRESS_METHODS if method not in extra_methods)
                    events.append("progressCard.changed")
                    if not state.pages:
                        auth_reply.update(role="operator", scopes=["operator.read", "operator.write"])
                reply_ok(
                    {
                        "type": "hello-ok",
                        "protocol": 4,
                        "server": {"version": "2026.10.2-fixture", "connId": f"conn-{uuid.uuid4().hex[:8]}"},
                        "features": {
                            "methods": ["agents.list", "sessions.list", "sessions.patch", "sessions.create", "chat.history", "chat.send", "chat.abort", "exec.approval.resolve"]
                                       + extra_methods,
                            "events": events,
                        },
                        "auth": auth_reply,
                    }
                )
                continue

            if not authed:
                reply_err("UNAUTHORIZED", "must connect first", {"code": "AUTH_REQUIRED"})
                break

            # The pages fixture has a canned identity. A request by agent ID must see that agent's actual avatar.
            paged = state.pages.answer(rpc_method, params) if state.pages else None
            if rpc_method == "agent.identity.get" and "agentId" in params:
                paged = None
            if rpc_method == "exec.approval.list" and getattr(state, "pending_approvals", None):
                paged = {"approvals": state.pending_approvals}
            progress = state.progress if rpc_method in PROGRESS_METHODS else None
            if state.log_path:
                known = progress is not None or paged is not None or rpc_method in BUILT_IN or (
                    rpc_method == "sessions.groups.list" and getattr(state, "organized", False))
                image_keys = {"data"} if rpc_method == "profiles.set_asset" else {"avatar", "avatarBase64"}
                logged = {key: "<redacted>" if key in image_keys else value for key, value in params.items()}
                with state.lock, open(state.log_path, "a") as log:
                    log.write(f"{'' if known else '? '}{rpc_method} {json.dumps(logged, sort_keys=True)}\n")
            if progress and params.get("sessionKey") == PROGRESS_KEY:
                if rpc_method == "progressCard.get":
                    with state.lock:
                        card = progress.card
                    reply_ok({"card": card})
                elif not params.get("idempotencyKey"):
                    reply_err("INVALID_REQUEST", "Refresh requires an idempotency key.")
                else:
                    with state.lock:
                        ack, change = progress.refresh(params["idempotencyKey"])
                    reply_ok(ack)
                    if change:
                        ws_send_text(conn, json.dumps({"type": "event", "event": "progressCard.changed",
                                                       "payload": change}), send_lock)
            elif paged is not None:
                if isinstance(paged, dict) and "__error__" in paged:
                    reply_err(*paged["__error__"])
                else:
                    reply_ok(paged)
            elif progress:
                if rpc_method == "progressCard.get":
                    reply_ok({"card": None})
                else:
                    reply_err("INVALID_REQUEST", "No saved progress for this session.")
            elif rpc_method == "sessions.groups.list" and getattr(state, "organized", False):
                reply_ok({"groups": [{"name": "Work", "position": 0}, {"name": "Trips", "position": 1},
                                     {"name": "Home", "position": 2}], "sectionOrder": []})
            elif rpc_method == "agents.list":
                reply_ok({"defaultId": "otto", "mainKey": "main", "scope": "per-sender", "agents": state.agents})
            elif rpc_method in ("agents.update", "agent.identity.get"):
                agent = next((a for a in state.agents if a["id"] == params.get("agentId")), None)
                if agent is None:
                    reply_err("INVALID_REQUEST", "unknown agent")
                    continue
                if rpc_method == "agents.update":
                    avatar = params.get("avatar")
                    if not isinstance(avatar, str):
                        reply_err("INVALID_REQUEST", "expected an avatar string")
                        continue
                    # OpenClaw ignores blank identity fields, including an empty avatar.
                    if avatar := avatar.strip():
                        with state.lock:
                            identity = dict(agent["identity"], avatar=avatar)
                            identity.pop("avatarUrl", None)
                            if avatar.startswith("data:image/"):
                                identity["avatarUrl"] = avatar
                            agent["identity"] = identity
                    reply_ok({"ok": True, "agentId": agent["id"]})
                else:
                    identity = agent["identity"]
                    avatar = identity.get("avatar") or identity.get("emoji") or identity["name"][0]
                    reply_ok({"agentId": agent["id"], "name": identity["name"], "avatar": avatar})
            elif rpc_method == "sessions.list":
                with state.lock:
                    rows = list(state.sessions.values())
                if params.get("archived") != "all":
                    rows = [r for r in rows if bool(r.get("archived")) == (params.get("archived") is True)]
                if params.get("agentId"):
                    agent = params["agentId"]
                    rows = [r for r in rows if r.get("agentId") == agent or r["key"].startswith(f"agent:{agent}:")]
                if "hasBoard" in params:
                    boards = state.pages.DASHBOARDS if state.pages else {}
                    rows = [row for row in rows if (row["key"] in boards) == params["hasBoard"]]
                    if params["hasBoard"] and state.pages:
                        rows = [state.pages.dashboard_row(row, params) for row in rows]
                        rows.sort(key=lambda row: row["updatedAt"], reverse=True)
                offset = params.get("offset", 0)
                limit = params.get("limit", len(rows))
                more = offset + limit < len(rows)
                result = {"sessions": rows[offset:offset + limit], "total": len(rows), "hasMore": more}
                if "hasBoard" in params:
                    result.update({"count": len(result["sessions"]), "totalCount": len(rows), "limitApplied": limit,
                                   "nextOffset": offset + limit if more else None})
                reply_ok(result)
            elif rpc_method == "sessions.create":
                key = params.get("key") or f"agent:{params.get('agentId', 'otto')}:hq-{uuid.uuid4()}"
                with state.lock:
                    row = state.sessions.setdefault(key, {
                        **{k: v for k, v in params.items() if k in ("category", "agentId", "model", "cwd", "displayName")},
                        "key": key, "sessionId": str(uuid.uuid4()), "kind": "direct", "updatedAt": int(time.time() * 1000),
                    })
                reply_ok({"key": key, "sessionId": row.get("sessionId")})
            elif rpc_method == "sessions.patchMany":
                outcomes = []
                with state.lock:
                    for target in params["targets"]:
                        key = target["key"]
                        row = state.sessions.get(key)
                        if not row or target.get("expectedSessionId", row.get("sessionId")) != row.get("sessionId"):
                            outcomes.append({"key": key, "ok": False, "error": {"code": "INVALID_REQUEST", "message": "The session changed."}})
                        else:
                            row.update(params["patch"])
                            outcomes.append({"key": key, "ok": True})
                reply_ok({"outcomes": outcomes})
            elif rpc_method == "sessions.patch":
                key = params.get("key", "")
                with state.lock:
                    row = state.sessions.get(key)
                    if params.get("expectedSessionId") and (not row or params["expectedSessionId"] != row.get("sessionId")):
                        reply_err("INVALID_REQUEST", "The session changed.")
                        continue
                    if row:
                        for field in ("label", "model", "thinkingLevel", "fastMode", "verboseLevel", "reasoningLevel",
                                      "responseUsage", "category", "pinned", "archived", "snoozedUntil"):
                            if field in params:
                                if params[field] is None:
                                    row.pop(field, None)
                                else:
                                    row[field] = params[field]
                reply_ok({"ok": True})
            elif rpc_method == "sessions.reset":
                key = params.get("key", "")
                with state.lock:
                    state.history[key] = []
                    if key in state.sessions:
                        state.sessions[key]["messageCount"] = 0
                        state.sessions[key]["lastMessagePreview"] = ""
                reply_ok({"ok": True})
            elif rpc_method == "sessions.delete":
                key = params.get("key", "")
                with state.lock:
                    state.sessions.pop(key, None)
                reply_ok({"ok": True})
            elif rpc_method == "chat.history":
                key = params.get("sessionKey", "")
                with state.lock:
                    msgs = list(state.history.get(key, []))
                reply_ok({"messages": msgs, "hasMore": False})
            elif rpc_method == "chat.send":
                key = params.get("sessionKey", "agent:otto:main")
                message = params.get("message", "")
                run_id = f"run-{uuid.uuid4().hex[:8]}"
                reply_ok({"runId": run_id, "status": "started"})

                def stream_turn():
                    time.sleep(0.03)
                    if "APPROVE_ME" in message:
                        ws_send_text(
                            conn,
                            json.dumps(
                                {
                                    "type": "event",
                                    "event": "exec.approval.requested",
                                    "payload": {
                                        "id": "appr-1",
                                        "sessionKey": key,
                                        "request": {"command": "rm -rf /tmp/demo", "cwd": "/Users/me", "description": "Clean demo temp folder"},
                                        "expiresAtMs": int((time.time() + 120) * 1000),
                                    },
                                }
                            ),
                            send_lock,
                        )
                    ws_send_text(
                        conn,
                        json.dumps(
                            {
                                "type": "event",
                                "event": "agent",
                                "payload": {
                                    "runId": run_id,
                                    "seq": 1,
                                    "stream": "tool",
                                    "ts": int(time.time() * 1000),
                                    "data": {"phase": "start", "sessionKey": key, "toolCallId": "t1", "name": "exec", "args": {"command": "echo hi"}},
                                },
                            }
                        ),
                        send_lock,
                    )
                    time.sleep(0.02)
                    ws_send_text(
                        conn,
                        json.dumps(
                            {
                                "type": "event",
                                "event": "agent",
                                "payload": {
                                    "runId": run_id,
                                    "seq": 2,
                                    "stream": "tool",
                                    "ts": int(time.time() * 1000),
                                    "data": {"phase": "result", "sessionKey": key, "toolCallId": "t1", "name": "exec", "result": "hi"},
                                },
                            }
                        ),
                        send_lock,
                    )
                    time.sleep(0.02)
                    if run_id in state.aborted_runs:
                        ws_send_text(
                            conn,
                            json.dumps({"type": "event", "event": "chat", "payload": {"runId": run_id, "sessionKey": key, "seq": 3, "state": "aborted"}}),
                            send_lock,
                        )
                        return
                    for idx, chunk in enumerate(["Hello ", f"from OpenClaw: {message}"]):
                        ws_send_text(
                            conn,
                            json.dumps(
                                {
                                    "type": "event",
                                    "event": "chat",
                                    "payload": {"runId": run_id, "sessionKey": key, "seq": 3 + idx, "state": "delta", "deltaText": chunk},
                                }
                            ),
                            send_lock,
                        )
                        time.sleep(0.01)
                    full = f"Hello from OpenClaw: {message}"
                    with state.lock:
                        state.history.setdefault(key, []).extend(
                            [
                                {"role": "user", "content": message, "timestamp": int(time.time() * 1000)},
                                {"role": "assistant", "content": full, "timestamp": int(time.time() * 1000)},
                            ]
                        )
                    ws_send_text(
                        conn,
                        json.dumps(
                            {
                                "type": "event",
                                "event": "chat",
                                "payload": {
                                    "runId": run_id,
                                    "sessionKey": key,
                                    "seq": 10,
                                    "state": "final",
                                    "message": {"role": "assistant", "content": full},
                                },
                            }
                        ),
                        send_lock,
                    )

                threading.Thread(target=stream_turn, daemon=True).start()
            elif rpc_method == "chat.abort":
                run_id = params.get("runId")
                if run_id:
                    state.aborted_runs.add(run_id)
                reply_ok({"ok": True})
            elif rpc_method == "exec.approval.resolve":
                aid = params.get("id", "")
                decision = params.get("decision", "deny")
                state.resolved_approvals[aid] = decision
                reply_ok({"ok": True})
                ws_send_text(
                    conn,
                    json.dumps({"type": "event", "event": "exec.approval.resolved", "payload": {"id": aid, "decision": decision}}),
                    send_lock,
                )
            elif rpc_method == "models.list":
                reply_ok({"models": [{"id": "anthropic/claude-sonnet-4", "name": "Claude Sonnet 4", "provider": "anthropic"}]})
            elif rpc_method == "cron.list":
                reply_ok({"jobs": [{"id": "cron-1", "name": "Nightly Audit", "enabled": True, "schedule": {"expr": "0 3 * * *"}, "agentId": "wren"}]})
            elif rpc_method == "skills.status":
                reply_ok({"skills": [{"name": "git-helper", "description": "Git utilities", "disabled": False, "eligible": True}]})
            elif rpc_method == "config.get":
                reply_ok({"gateway": {"port": 18789}})
            else:
                reply_err("UNKNOWN_METHOD", f"unknown method: {rpc_method}")
    except Exception:
        pass
    finally:
        try:
            conn.close()
        except Exception:
            pass


def add_side_chats(state: FixtureState):
    """[openclaw-from] Invented demo rows: no real names, numbers or chats."""
    now_ms = int(time.time() * 1000)
    rows = [
        {"key": "agent:otto:subagent:research-1", "agentId": "otto", "kind": "direct", "classification": "subagent",
         "spawnedBy": "agent:otto:main", "hasActiveRun": True, "label": "Compare flights", "updatedAt": now_ms - 3_000},
        {"key": "agent:otto:subagent:research-2", "agentId": "otto", "kind": "direct", "classification": "subagent",
         "spawnedBy": "agent:otto:main", "hasActiveRun": True, "label": "Hotel shortlist", "updatedAt": now_ms - 4_000},
        {"key": "agent:otto:hq-trip", "agentId": "otto", "kind": "direct", "label": "Lisbon trip plan",
         "parentSessionKey": "agent:otto:main", "lastMessagePreview": "Three neighbourhoods worth a look.",
         "updatedAt": now_ms - 60_000, "messageCount": 6},
        {"key": "agent:otto:hq-trip-fork", "agentId": "otto", "kind": "direct", "label": "Lisbon on a budget",
         "forkedFrom": "agent:otto:hq-trip", "lastMessagePreview": "Cheaper picks for the same dates.",
         "updatedAt": now_ms - 240_000, "messageCount": 4},
        {"key": "agent:otto:telegram:direct:5550101", "agentId": "otto", "kind": "direct", "channel": "telegram",
         "displayName": "Sam Rivera (@samr) id:5550101", "lastMessagePreview": "Can you send the agenda?",
         "updatedAt": now_ms - 900_000, "messageCount": 3},
        {"key": "agent:otto:whatsapp:direct:5550102", "agentId": "otto", "kind": "direct", "channel": "whatsapp",
         "displayName": "Jo Park", "lastMessagePreview": "Thanks, see you Friday.",
         "updatedAt": now_ms - 3_600_000, "messageCount": 5},
        {"key": "agent:otto:hq-woke", "agentId": "otto", "kind": "direct", "label": "Renew passport",
         "snoozedUntil": now_ms - 120_000, "lastMessagePreview": "Reminder: the form needs a photo.",
         "updatedAt": now_ms - 86_400_000, "messageCount": 2},
        {"key": "agent:otto:hq-later", "agentId": "otto", "kind": "direct", "label": "Quarterly taxes",
         "snoozedUntil": now_ms + 86_400_000, "updatedAt": now_ms - 7_200_000, "messageCount": 2},
    ]
    with state.lock:
        for row in rows:
            state.sessions[row["key"]] = row
        main = state.sessions.get("agent:otto:main")
        if main:
            main["lastMessagePreview"] = "Two helpers are checking flights and hotels."
        state.history["agent:otto:hq-trip"] = [
            {"role": "user", "content": "Plan three days in Lisbon in May.", "timestamp": now_ms - 120_000},
            {"role": "assistant", "content": "Three neighbourhoods worth a look: Alfama, Chiado and Belém.",
             "timestamp": now_ms - 60_000},
        ]


def add_organized_chats(state: FixtureState):
    """[openclaw-chats] The owner's own order on the Chats list: pinned chats, chats in the gateway's groups (Work, Trips
    and Home from --pages' sessions.groups.list; without --pages this adds that read too) and archived chats for the
    Active | Archived switch. Invented rows only."""
    now_ms = int(time.time() * 1000)
    hour, day = 3_600_000, 86_400_000
    rows = [
        {"key": "agent:otto:hq-release", "label": "Add-on 0.9.90 release", "pinned": True, "category": "Work",
         "lastMessagePreview": "Leak check: done, 2 images to look at.", "updatedAt": now_ms - 30 * 60_000},
        {"key": "agent:wren:hq-leak-rules", "agentId": "wren", "label": "Leak check rules", "pinned": True,
         "lastMessagePreview": "The leak check reads text only.", "updatedAt": now_ms - 2 * day},
        {"key": "agent:otto:hq-cards-note", "label": "Cards note wording", "category": "Work",
         "lastMessagePreview": "Shorter, and the example goes first.", "updatedAt": now_ms - 3 * day},
        {"key": "agent:wren:hq-wide-table", "agentId": "wren", "label": "Wide table fix", "category": "Work",
         "lastMessagePreview": "Columns wrap to fit now.", "updatedAt": now_ms - 9 * day},
        {"key": "agent:otto:hq-garden", "label": "Garden plan", "category": "Home",
         "lastMessagePreview": "Tomatoes go in after the last frost.", "updatedAt": now_ms - 5 * day},
        {"key": "agent:otto:hq-old-privacy", "label": "Site privacy page", "archived": True,
         "lastMessagePreview": "No leaks in the page copy.", "updatedAt": now_ms - 18 * day},
        {"key": "agent:wren:hq-old-review", "agentId": "wren", "label": "Review the 0.9.80 diff", "archived": True,
         "lastMessagePreview": "Approved with two small notes.", "updatedAt": now_ms - 25 * day},
        {"key": "agent:otto:hq-old-trip", "label": "Weekend in Porto", "archived": True, "category": "Trips",
         "lastMessagePreview": "Booked: two nights by the river.", "updatedAt": now_ms - 40 * day},
    ]
    with state.lock:
        for row in rows:
            row.setdefault("agentId", "otto")
            row.setdefault("kind", "direct")
            row.setdefault("messageCount", 4)
            state.sessions[row["key"]] = row
        # The trip chats from --side-chats go in Trips.
        for key in ("agent:otto:hq-trip", "agent:otto:hq-trip-fork"):
            if key in state.sessions:
                state.sessions[key]["category"] = "Trips"
        for index, row in enumerate(state.sessions.values()):
            row.setdefault("sessionId", f"demo-{index}")
            row.setdefault("model", "demo-chat")
            row.setdefault("totalTokens", (index + 1) * 1876)
            row.setdefault("contextTokens", 128000)
        state.organized = True


def add_chat_story(state: FixtureState, approval: bool = False):
    """[openclaw-chat] otto's Main chat as the chat mockups draw it: a turn with tool counts and a table, two messages
    that came in on Telegram, and two replies that each answer one of them (so "Replying to" shows). `approval` also
    leaves a command waiting for an OK. Invented words only."""
    now_ms = int(time.time() * 1000)
    t = now_ms - 600_000

    def tool(i, name, args):
        return {"type": "toolCall", "id": f"story-{i}", "name": name, "arguments": args}

    def result(i, name, text, at):
        return {"role": "toolResult", "toolCallId": f"story-{i}", "toolName": name, "content": text, "timestamp": at}

    tg = {"provenance": {"sourceChannel": "telegram"}, "senderLabel": "Owner"}
    history = [
        {"role": "user", "content": "Run the leak checks on the add-on before the release.", "timestamp": t},
        {"role": "assistant", "content": [
            tool(1, "exec", {"command": "python3 scripts/leak-check.py"}),
            tool(2, "exec", {"command": "python3 scripts/lint-check.py"}),
            tool(3, "exec", {"command": "git status --short"}),
            tool(4, "read", {"path": "docs/release-checklist.md"}),
        ], "timestamp": t + 20_000},
        result(1, "exec", "clean", t + 21_000), result(2, "exec", "ok", t + 22_000),
        result(3, "exec", "", t + 23_000), result(4, "read", "# Release checklist", t + 24_000),
        {"role": "assistant", "content": "The text checks are **clean**. Two new images need a look before I publish.\n\n"
         "| Check | Result | Time |\n|---|---|---|\n| Names and handles | Clean | 11 s |\n| Images | 2 to look at | 22 s |",
         "timestamp": t + 42_000},
        {"role": "user", "id": "story-u1", "content": "Is the add-on release ready to publish?", "timestamp": t + 120_000, **tg},
        {"role": "user", "id": "story-u2", "content": "Also, when does the Mac download build start?", "timestamp": t + 130_000, **tg},
        {"role": "assistant", "content": [
            tool(5, "read", {"path": "docs/release-checklist.md"}),
            tool(6, "read", {"path": "build/status.json"}),
        ], "timestamp": t + 140_000},
        result(5, "read", "# Release checklist", t + 141_000), result(6, "read", "{}", t + 142_000),
        {"role": "assistant", "content": "[[reply_to: story-u1]] Almost. Three of five steps are done. The "
         "[release checklist](https://example.com/release-checklist) has the rest.", "timestamp": t + 148_000},
        {"role": "assistant", "content": "[[reply_to: story-u2]] It starts once the images are approved.",
         "timestamp": t + 150_000},
    ]
    with state.lock:
        state.history["agent:otto:main"] = history
        main = state.sessions.get("agent:otto:main")
        if main:
            main["lastMessagePreview"] = "It starts once the images are approved."
            main["messageCount"] = len(history)
        if approval:
            state.pending_approvals = [{
                "id": "story-approval", "sessionKey": "agent:otto:main",
                "request": {"command": "npm run build:mac -- --sign", "cwd": "/Users/me/addon",
                            "description": "Build and sign the Mac download", "sessionKey": "agent:otto:main"},
                "createdAtMs": now_ms - 20_000, "expiresAtMs": now_ms + 30 * 60_000,
            }]


class ProgressFixture:
    """A saved note or a five-step plan matching the optional --chat-story transcript."""
    notes = {
        "idle": "No active task. The last release is ready to download.",
        "pending": "The release checks are queued.",
        "active": "I’m checking both screenshots for private details before I package the Mac app.",
        "completed": "Both screenshots passed review. The Mac download is ready.",
    }
    steps = ("Check the release notes", "Scan for private data", "Run the code checks",
             "Review both screenshots", "Build the Mac download")

    def __init__(self, mode):
        self.acks = {}
        self.set_card(mode, 1)

    def set_card(self, mode, revision):
        self.mode = mode
        statuses = {"idle": [], "pending": ["pending"] * 5, "completed": ["completed"] * 5,
                    "active": ["completed"] * 3 + ["in_progress", "pending"]}
        self.card = {"sessionKey": PROGRESS_KEY, "agentId": "otto", "revision": revision,
                     "updatedAt": int(time.time() * 1000), "markdown": self.notes[mode],
                     "steps": [{"step": step, "status": status} for step, status in zip(self.steps, statuses[mode])]}

    def refresh(self, request_id):
        if request_id in self.acks:
            return self.acks[request_id], None
        revision = self.card["revision"]
        ack = {"runId": f"refresh-{revision}", "status": "accepted", "revision": revision}
        self.acks[request_id] = ack
        self.set_card("active" if self.mode in ("idle", "pending") else "completed", revision + 1)
        return ack, {"sessionKey": PROGRESS_KEY, "agentId": "otto", "revision": revision + 1}

    def install_chat(self, state):
        """Short conversations for screenshots without the tool and reply rows in --chat-story."""
        if self.mode == "idle":
            lines = ["How did the Mac build go?", "It passed every check. The download is ready.",
                     "Thanks for checking.", "You’re welcome!", "Hi Otto!", "Hi! What’s on your mind?"]
        else:
            lines = ["What’s left for the Mac release?", "I need to check the code and screenshots, then build the download.",
                     "Go ahead. Keep the release private.", "I’ll prepare the download and leave publishing to you."]
            if self.mode != "pending":
                lines += ["How’s it going?", "The code checks passed. I’m reviewing the two screenshots now."
                          if self.mode == "active" else self.notes["completed"]]
        now = self.card["updatedAt"]
        state.history[PROGRESS_KEY] = [{"role": "user" if i % 2 == 0 else "assistant", "content": text,
                                       "timestamp": now - (len(lines) - i) * 30_000} for i, text in enumerate(lines)]
        state.sessions[PROGRESS_KEY].update(lastMessagePreview=lines[-1], messageCount=len(lines),
                                            lastInteractionAt=now, updatedAt=now)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=9981)
    parser.add_argument("--token", default=DEMO_TOKEN)
    parser.add_argument("--require-pairing", action="store_true")
    parser.add_argument("--side-chats", action="store_true",
                        help="screenshots: Main chat with helpers at work, side chats that came from it, a fork, "
                             "chats with people on Telegram and WhatsApp, and a snooze that has ended")
    parser.add_argument("--chat-story", action="store_true",
                        help="screenshots: otto's Main chat with tool counts, Telegram messages and replies to them")
    parser.add_argument("--progress-card", choices=ProgressFixture.notes,
                        help="Main chat progress. Refresh advances from idle or pending to active, then completed.")
    parser.add_argument("--approval", action="store_true", help="with --chat-story: a command waits for an OK")
    parser.add_argument("--organized", action="store_true",
                        help="screenshots: pinned chats, chats in the gateway's groups, and archived chats")
    parser.add_argument("--pages", action="store_true", help="answer the tool and settings pages' reads with invented data")
    parser.add_argument("--log", help="write one line per request to this file")
    args = parser.parse_args()

    state = FixtureState(token=args.token, require_pairing=args.require_pairing)
    if args.side_chats:
        add_side_chats(state)
    if args.progress_card:
        state.progress = ProgressFixture(args.progress_card)
        if not args.chat_story:
            state.progress.install_chat(state)
    if args.chat_story:
        add_chat_story(state, approval=args.approval)
    if args.organized:
        add_organized_chats(state)
    state.log_path = args.log
    if args.pages:
        spec = importlib.util.spec_from_file_location("openclaw_pages_data", pathlib.Path(__file__).with_name("openclaw_pages_data.py"))
        state.pages = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(state.pages)
        state.pages.install(state)
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("127.0.0.1", args.port))
    srv.listen(32)
    print(f"openclaw-fixture listening on 127.0.0.1:{args.port}", flush=True)
    while True:
        conn, _ = srv.accept()
        threading.Thread(target=handle_client, args=(conn, state), daemon=True).start()


if __name__ == "__main__":
    main()
