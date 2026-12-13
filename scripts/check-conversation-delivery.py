#!/usr/bin/env python3
"""Run an offline conversation test with the real Hermes gateway, model loop and child agent.

Run with Python 3.11+ and an installed Hermes checkout supporting GUI sessions.
Set HERMES_SRC and HERMES_PYTHON to override ~/.hermes/hermes-agent and its
venv/bin/python, then run python3 scripts/check-conversation-delivery.py.

This checks GUI session RPCs and the actual delegation lifecycle. A local scripted
provider makes the routing decisions, so model judgment remains outside this test.
"""
import asyncio
import contextlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
from types import SimpleNamespace
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
START = "Compare the example venues."
QUESTION = "What is thirteen plus eight?"
CHANGE = "Only include indoor venues."
JOB = "Inspect the synthetic venue catalog using read_file."
FIRST = "I started comparing the venues."
ANSWER = "21"
REDIRECT = "Use digits only."
UPDATED = "I sent your update to the researcher."
REPORT = "The indoor choice is the Cedar Room."
FINAL = "Cedar Room is the only indoor venue."
MEMO = 'MEDIA:"/fixture/voice-memo.m4a"\n\nVoice memo transcript: What color is a ripe lemon?'
MEMO_ANSWER = "Yellow."
HOLD = "Spell cedar."
EARLY = "Use uppercase letters."
HELD_ANSWER = "C-E-D-A-R."
QUEUE = "Next, spell room."
QUEUED_ANSWER = "R-O-O-M."
LAST_AUTO = "How many venues matched?"
COUNT = "One."


def launch():
    src = Path(os.environ.get("HERMES_SRC", "~/.hermes/hermes-agent")).expanduser().resolve()
    executable = Path(os.environ.get("HERMES_PYTHON", src / "venv/bin/python")).expanduser().absolute()
    if not (src / "gateway/session_authority.py").exists() or not executable.is_file():
        sys.exit("Set HERMES_SRC and HERMES_PYTHON to a Hermes checkout and its Python environment.")
    if (src / ".env").is_file():
        sys.exit("Use a Hermes checkout without a project .env. Hermes loads it as a fallback.")
    with tempfile.TemporaryDirectory(prefix="hq-conversation-") as tmp:
        # Do not inherit provider or gateway credentials, proxy configuration, or a live profile.
        env = {"PATH": os.environ["PATH"], "HOME": tmp, "USERPROFILE": tmp,
               "HERMES_HOME": str(Path(tmp) / "profile"), "HERMES_DISABLE_LAZY_INSTALLS": "1",
               "PYTHONPATH": str(src), "PYTHONDONTWRITEBYTECODE": "1", "PYTHONUNBUFFERED": "1",
               "TZ": "UTC", "LANG": "C.UTF-8", "PYTHONUTF8": "1"}
        command = "import runpy,sys; runpy.run_path(sys.argv[1], run_name='__isolated__')"
        result = subprocess.run([str(executable), "-c", command, str(Path(__file__).resolve())],
                                cwd=tmp, env=env, stdin=subprocess.DEVNULL, timeout=120)
        return result.returncode


def offline(event, args):
    # Suppress the gateway's optional release checks, git and credential helpers.
    if event in ("subprocess.Popen", "os.system", "os.posix_spawn"):
        raise PermissionError("Shell commands are disabled during this check")
    if event in ("socket.getaddrinfo", "socket.gethostbyname", "socket.gethostbyaddr"):
        if args[0] not in ("127.0.0.1", "::1", "localhost", None):
            raise PermissionError("External DNS is disabled during this check")
    if event in ("socket.connect", "socket.sendto", "socket.bind") and isinstance(args[1], tuple):
        if args[1][0] not in {"127.0.0.1", "::1"}:
            raise PermissionError("Only loopback connections are allowed during this check")


def tool(name, **args):
    return {"role": "assistant", "content": None, "tool_calls": [
        {"id": "call-" + args.get("action", name), "type": "function",
         "function": {"name": name, "arguments": json.dumps(args)}}]}


class Scenario:
    def __init__(self):
        self.working = asyncio.Event()
        self.thinking = asyncio.Event()
        self.redirected = asyncio.Event()
        self.release = asyncio.Event()
        self.reporting = asyncio.Event()
        self.publish = asyncio.Event()
        self.holding = asyncio.Event()
        self.finish = asyncio.Event()
        self.child = None
        self.failure = None
        self.calls = []
        guidance = ROOT / "windows/src/Hermes.Core/Chat/ConversationGuidance.txt"
        self.prompt = guidance.read_text(encoding="utf-8").strip()
        self.tag = self.prompt.splitlines()[0]
        assert self.tag == "[Hermes HQ Auto]"

    async def completion(self, body):
        messages = body["messages"]
        users = [m["content"] for m in messages if m["role"] == "user"]
        last = messages[-1]
        tools = {t["function"]["name"] for t in body.get("tools", [])}
        copies = sum(str(m.get("content")).count(self.prompt) for m in messages)
        if JOB in str(users[0]):
            assert copies == 0, copies
            if not self.working.is_set():
                assert "read_file" in tools, tools
                self.working.set()
                await asyncio.wait_for(self.release.wait(), 45)
                return tool("read_file", path=str(Path.cwd() / "venues.txt"))
            assert str(users).count(CHANGE) == 1, users
            assert any(m["role"] == "tool" and "Cedar Room" in str(m["content"]) for m in messages)
            self.calls.append("worker updated")
            return REPORT
        # Hermes replays the initial api_content in every request, including tool continuations.
        assert copies == 1, copies
        if last["role"] == "tool":
            result = json.loads(last["content"])
            if result.get("status") == "dispatched":
                assert result["mode"] == "background"
                self.child, = result["subagent_ids"]
                return FIRST
            if result.get("action") == "list":
                agent, = result["subagents"]
                assert agent["subagent_id"] == self.child and agent["accepting_steer"], agent
                return tool("delegate_task", action="steer", subagent_id=self.child, message=CHANGE)
            assert result.get("action") == "steer" and result["status"] == "queued", result
            assert result["subagent_id"] == self.child
            self.calls.append("steer")
            return UPDATED
        if REPORT in users[-1]:
            self.calls.append("result")
            self.reporting.set()
            await asyncio.wait_for(self.publish.wait(), 30)
            return FINAL
        if MEMO in users[-1]:
            assert self.publish.is_set()
            assert any(m["role"] == "assistant" and m["content"] == FINAL for m in messages)
            self.calls.append("memo")
            return MEMO_ANSWER
        if REDIRECT in users[-1]:
            assert self.prompt not in users[-1]
            self.calls.append("redirected")
            return ANSWER
        # Automatic routing must depend on this input, even with a previous Auto note in history.
        current = users[-1]
        query = current.removeprefix(self.prompt + "\n\n").removeprefix(self.tag + "\n\n").split("\n\n")[0]
        assert current.startswith(self.tag) == (query in (START, CHANGE, LAST_AUTO)), current
        assert "delegate_task" in tools
        self.calls.append(query)
        if query == START:
            assert users[-1].startswith(self.prompt + "\n\n" + query)
            return tool("delegate_task", action="spawn", tasks=[{"goal": JOB}])
        if query == QUESTION:
            assert self.working.is_set() and not self.release.is_set()
            self.thinking.set()
            await asyncio.wait_for(self.redirected.wait(), 30)
            return "Stale answer"
        if query == CHANGE:
            return tool("delegate_task", action="list")
        if query == HOLD:
            assert str(users).count(EARLY) == 1, users
            self.holding.set()
            await asyncio.wait_for(self.finish.wait(), 30)
            return HELD_ANSWER
        assert self.finish.is_set()
        if query == LAST_AUTO:
            return COUNT
        assert query == QUEUE, query
        return QUEUED_ANSWER

    async def serve(self, request):
        from aiohttp import web
        body = await request.json()
        try:
            response = await self.completion(body)
        except Exception as exc:
            self.failure = self.failure or exc
            response = "Fixture failed"
        message = response if isinstance(response, dict) else {"role": "assistant", "content": response}
        streamed = bool(body.get("stream"))
        if streamed and "tool_calls" in message:
            message["tool_calls"][0]["index"] = 0
        payload = {"id": "chatcmpl-local", "model": body["model"], "created": 1234567890,
                   "object": "chat.completion.chunk" if streamed else "chat.completion",
                   "choices": [{"index": 0, "delta" if streamed else "message": message,
                                "finish_reason": "tool_calls" if "tool_calls" in message else "stop"}],
                   "usage": {"prompt_tokens": 80, "completion_tokens": 15, "total_tokens": 95}}
        if streamed:
            return web.Response(text=f"data: {json.dumps(payload)}\n\ndata: [DONE]\n\n",
                                content_type="text/event-stream")
        return web.json_response(payload)


async def exercise(scenario):
    from gateway.run import GatewayRunner
    from gateway.session_authority import initialize_session_authority
    from gateway.session_controls import AuthorityConnection

    # Boot only the authority and completion watcher, with no external messaging adapters.
    runner = GatewayRunner()
    owner = await initialize_session_authority(runner, profile_id=os.environ["HERMES_HOME"], instance_id="fixture")
    runner._running = True
    delivery = asyncio.create_task(runner._async_delegation_watcher(interval=0.05))
    notifications = []

    # AuthorityConnection publishes here just as it would to a GUI websocket.
    def deliver(message):
        notifications.append(message["params"])
        return True

    def connect():
        return AuthorityConnection(owner, SimpleNamespace(write=deliver), {"user_id": "fixture"})

    client = connect()

    async def rpc(method, **params):
        reply = await client.dispatch({"jsonrpc": "2.0", "method": method, "id": method, "params": params})
        assert "result" in reply, reply
        return reply["result"]

    try:
        created = await rpc("session.create", request_id="chat", source="gui", cwd=str(Path.cwd()))
        assert created["queue_held"] is False and created["stored_session_id"]
        sid = created["session_id"]
        snapshot = await rpc("session.resume", session_id=sid, omit_messages=True, defer_history=True, cols=96)
        assert snapshot["queue_held"] is False and snapshot["messages_omitted"]

        async def replay():
            result = await rpc("session.events.since", session_id=sid, replay_epoch=snapshot["replay_epoch"],
                               last_sequence=0)
            assert not result["snapshot_required"]
            return result["events"]

        async def turn(n, expected):
            async with asyncio.timeout(45):
                while True:
                    if scenario.failure is not None:
                        raise scenario.failure
                    done = [f for f in notifications if f["type"] == "message.complete"]
                    if len(done) >= n:
                        frame = done[n - 1]
                        assert frame["session_id"] == sid and frame["payload"]["text"] == expected, frame
                        print(f"Reply {n} — {expected}")
                        return
                    await asyncio.sleep(0.05)

        for index, (message, expected) in enumerate([(START, FIRST), (QUESTION, ANSWER), (CHANGE, UPDATED)], 1):
            # Auto → Steer → Auto in the same chat. Only the first Auto includes the definition.
            suffix = "auto-" if message != QUESTION else ""
            request = dict(session_id=sid, submission_id=f"hq-local-user-queued-inline-{suffix}{index}", text=message)
            if message != QUESTION:
                note = scenario.prompt if index == 1 else scenario.tag
                request["api_text"] = note + "\n\n" + message
            submitted = await rpc("prompt.submit", **request)
            if index == 1:
                assert submitted.get("status") in ("queued", "started"), submitted
                repeated = await rpc("prompt.submit", **request)
                assert repeated["admission_id"] == submitted["admission_id"]
                assert scenario.prompt not in str([submitted, repeated])
            if message == QUESTION:
                await asyncio.wait_for(scenario.thinking.wait(), 20)
                events = await replay()
                start = next(frame for frame in reversed(events) if frame["type"] == "message.start")
                reply = await rpc("session.redirect", session_id=sid, text=REDIRECT,
                                  execution_generation=start["execution_generation"])
                assert reply["status"] == "redirected", reply
                scenario.redirected.set()
            await turn(index, expected)
            if index == 1:
                assert any(frame["type"] == "message.start" and frame.get("admission_id") == submitted["admission_id"]
                           for frame in await replay()), "Missing start for the initial Auto admission"
                await asyncio.wait_for(scenario.working.wait(), 15)
                # Reattach while the helper is still running, as after switching devices.
                await client.close()
                client = connect()
                resumed = await rpc("session.resume", session_id=sid)
                first, = [row for row in resumed["messages"] if row["role"] == "user"]
                assert first["content"] == START and scenario.prompt in first["api_content"]
        scenario.release.set()
        # A helper has finished, but the parent has not produced its first word. This
        # is a report in progress, not a user turn to redirect with the next message.
        await asyncio.wait_for(scenario.reporting.wait(), 20)
        start = next(f for f in reversed(notifications) if f["type"] == "message.start")
        assert start["payload"]["display_kind"] == "async_delegation_complete"
        # A reconnect can miss the start. The pending producer identifies the same
        # execution without displaying the machine-generated prompt in a user bubble.
        await client.close()
        client = connect()
        reporting = await rpc("session.resume", session_id=sid, omit_messages=True, defer_history=True, cols=96)
        active, = [p for p in reporting["pending"] if p["status"] == "started" and not p.get("steering")]
        assert reporting["running"] and active["automation"]
        assert json.loads(active["input_id"])[0] == "async_delegation"
        assert active["admission_id"] == start["admission_id"]
        assert active["execution_generation"] == start["execution_generation"]
        # Send the staged memo as a distinct request. Repeating it after a lost
        # receipt must neither cancel the report nor deliver the memo twice.
        memo = dict(session_id=sid, submission_id="hq-local-user-queued-inline-auto-memo", text=MEMO, queued=True)
        receipt = await rpc("prompt.submit", **memo)
        assert receipt["status"] == "queued"
        assert (await rpc("prompt.submit", **memo))["admission_id"] == receipt["admission_id"]
        assert "memo" not in scenario.calls
        scenario.publish.set()
        await turn(4, FINAL)
        await turn(5, MEMO_ANSWER)

        # Pause only the worker thread before it installs its agent. The real authority
        # rejects redirect during this window, but can latch a steer for this generation.
        original = type(owner).adopt_agent
        started = asyncio.get_running_loop().create_future()
        resume = threading.Event()

        def delay_start(authority, session, generation, agent):
            assert threading.current_thread() is not threading.main_thread()
            started.get_loop().call_soon_threadsafe(started.set_result, generation)
            assert resume.wait(20)
            return original(authority, session, generation, agent)

        with patch.object(type(owner), "adopt_agent", delay_start):
            try:
                await rpc("prompt.submit", session_id=sid, submission_id="hq-held", text=HOLD)
                generation = await asyncio.wait_for(started, 20)
                args = dict(session_id=sid, execution_generation=generation, text=EARLY)
                refusal = await rpc("session.redirect", **args)
                assert refusal["status"] == "rejected" and refusal["delivered"] is False, refusal
                accepted = await rpc("session.steer", **args)
                assert accepted["status"] == "queued" and accepted["execution_generation"] == generation, accepted
            finally:
                resume.set()
        # Explicit Queue must stay pending while a foreground turn is in flight.
        await asyncio.wait_for(scenario.holding.wait(), 20)
        queued = await rpc("prompt.submit", session_id=sid, submission_id="hq-explicit", text=QUEUE, queued=True)
        assert queued["status"] == "queued", queued
        waiting = await rpc("session.resume", session_id=sid, omit_messages=True, cols=96)
        pending, = [row for row in waiting["pending"] if row["status"] == "queued"]
        assert pending["admission_id"] == queued["admission_id"] and pending["text"] == QUEUE
        assert QUEUE not in scenario.calls
        # An Auto message can also miss the live turn. The explicit Queue ahead of it
        # must stay untagged, and the two must reach the model in their original order.
        later = await rpc("prompt.submit", session_id=sid, submission_id="hq-local-user-queued-inline-auto-4",
                          text=LAST_AUTO, queued=True, api_text=scenario.tag + "\n\n" + LAST_AUTO)
        assert later["status"] == "queued" and scenario.tag not in str(later)
        scenario.finish.set()
        await turn(6, HELD_ANSWER)
        await turn(7, QUEUED_ANSWER)
        await turn(8, COUNT)
        assert scenario.calls == [START, QUESTION, "redirected", CHANGE, "steer", "worker updated", "result",
                                  "memo", HOLD, QUEUE, LAST_AUTO], scenario.calls
        await client.close()
        client = connect()
        history = await rpc("session.resume", session_id=sid)
        rows = history["messages"]
        users = [r.get("content") for r in rows if r["role"] == "user"]
        # A latched steer may be stored in Hermes's model envelope. HQ unwraps only
        # rows explicitly tagged "steer", preserving pasted examples in ordinary messages.
        early, = [row for row in rows if row["role"] == "user" and EARLY in str(row.get("content"))]
        if early["content"] != EARLY:
            assert early.get("display_kind") == "steer"
            assert early["content"].startswith("[OUT-OF-BAND USER MESSAGE")
            assert early["content"].endswith("\n" + EARLY + "\n[/OUT-OF-BAND USER MESSAGE]")
        sent = [START, QUESTION, REDIRECT, CHANGE, MEMO, HOLD, QUEUE, LAST_AUTO]
        assert [text for text in users if text in sent] == sent, users
        assert sum(str(r.get("api_content")).count(scenario.prompt) for r in rows) == 1
        assert [row["content"] for row in rows if scenario.tag in str(row.get("api_content"))] == [START, CHANGE, LAST_AUTO]
        visible = [r.get("content") for r in rows]
        assert [text for text in visible if text in (FINAL, MEMO, MEMO_ANSWER)] == [FINAL, MEMO, MEMO_ANSWER]
        assert scenario.tag not in str(visible) and "Stale answer" not in str(visible)
        assert history["pending"] == [] and history["queue_held"] is False
        for stream in [notifications, await replay()]:
            assert scenario.tag not in str(stream) and "Stale answer" not in str(stream)
            assert [f["payload"]["text"] for f in stream if f["type"] == "message.complete"] == [
                FIRST, ANSWER, UPDATED, FINAL, MEMO_ANSWER, HELD_ANSWER, QUEUED_ANSWER, COUNT
            ]
    finally:
        scenario.redirected.set()
        scenario.release.set()
        scenario.publish.set()
        scenario.finish.set()
        delivery.cancel()
        with contextlib.suppress(asyncio.CancelledError):
            await delivery
        await client.close()


async def main():
    from aiohttp import web
    scenario = Scenario()
    app = web.Application()
    app.router.add_post("/v1/chat/completions", scenario.serve)
    provider = web.AppRunner(app)
    await provider.setup()
    try:
        await web.TCPSite(provider, "127.0.0.1", 0).start()
        base = f"http://127.0.0.1:{provider.addresses[0][1]}/v1"
        os.environ.update(OPENAI_API_KEY="fixture", OPENAI_BASE_URL=base)
        home = Path(os.environ["HERMES_HOME"])
        home.mkdir()
        config = {
            "model": {"provider": "custom", "base_url": base, "default": "hq-local", "context_length": 65536},
            "gateway": {"multiplex_profiles": False},
            "platform_toolsets": {"cli": ["file", "delegation"]},
            "auxiliary": {"title_generation": {"enabled": False}},
        }
        (home / "config.yaml").write_text(json.dumps(config))
        Path("venues.txt").write_text("Cedar Room: indoor\nMeadow: outdoor\n")
        await exercise(scenario)
    finally:
        await provider.cleanup()


if __name__ == "__main__":
    sys.exit(launch())
elif __name__ == "__isolated__":
    sys.addaudithook(offline)
    asyncio.run(main())
    print("PASS — one background job, live redirect, startup steer, targeted correction, "
          "helper report and voice memo across reconnect, mode switches and explicit queue")
