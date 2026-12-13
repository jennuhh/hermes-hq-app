"""Invented answers for the reads the OpenClaw tool and settings pages make (scripts/fixtures/openclaw-gateway.py
--pages). The shapes follow OpenClaw 2026.10.2's answers; every name, path, host and figure is made up: the demo bots
(otto, herald, ivy, wren, juno), example.com, /Users/me, tail1234. Writes are not modelled: a method in WRITES
answers {"ok": true} and changes nothing. A method in neither table answers "unknown method", as a gateway without it.
"""
import datetime
import json
import time

SCOPES = ["operator.admin", "operator.read", "operator.write", "operator.approvals", "operator.pairing",
          "operator.questions", "operator.sessions.read", "operator.sessions.write", "operator.talk"]

NOW = int(time.time() * 1000)
MIN, HOUR, DAY = 60_000, 3_600_000, 86_400_000
HOME = "/Users/me"
WORKSPACE = HOME + "/openclaw/workspace"
VERSION = "2026.10.2"
BOTS = [("otto", "Otto", "Helpful OpenClaw assistant", "anthropic/claude-sonnet-4"),
        ("herald", "Herald", "Morning briefs and news", "openai/gpt-5"),
        ("ivy", "Ivy", "Research and reading", "anthropic/claude-sonnet-4"),
        ("wren", "Wren", "Code reviewer", "openai/gpt-5"),
        ("juno", "Juno", "Numbers and reports", "anthropic/claude-haiku-4")]


def iso(ms):
    return datetime.datetime.fromtimestamp(ms / 1000, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")


def day(offset):
    return (datetime.date.today() - datetime.timedelta(days=offset)).isoformat()


def hexid(seed, length=64):
    return (seed.encode().hex() * 8)[:length]


READS = {}
WRITES = {
    "config.set", "config.patch", "config.apply", "secrets.store.set", "secrets.store.delete", "secrets.reload",
    "exec.approvals.set", "exec.approvals.node.set", "exec.approval.grants.revoke", "sessions.groups.put",
    "sessions.groups.rename", "sessions.groups.delete", "sessions.groups.update", "voicewake.set", "talk.voice.set",
    "plugins.setEnabled", "plugins.refresh", "plugins.reload", "skills.update", "device.pair.rename",
    "users.prefs.set", "workboard.cards.move", "workboard.cards.update", "taskSuggestions.dismiss",
    "sessions.subscribe", "sessions.messages.subscribe", "sessions.messages.unsubscribe", "sessions.viewers.set",
}


def install(state):
    """The roster the mockups use: five bots, each with a Main chat."""
    have = {a["id"] for a in state.agents}
    for bot, name, theme, model in BOTS:
        if bot not in have:
            state.agents.append({"id": bot, "name": name, "identity": {"name": name, "theme": theme}, "model": {"primary": model}})
        key = f"agent:{bot}:main"
        if key not in state.sessions:
            state.sessions[key] = {"key": key, "agentId": bot, "kind": "direct", "label": "Bot Chat",
                                   "lastMessagePreview": "Ready when you are.", "createdAt": NOW - 3 * DAY,
                                   "updatedAt": NOW - 2 * HOUR, "messageCount": 4, "model": model}
    for agent in state.agents:
        agent.setdefault("workspace", f"{WORKSPACE}/{agent['id']}")
        agent.setdefault("workspaceGit", True)
        agent.setdefault("defaultPermissionMode", "ask")
    state.sessions["agent:otto:main"].update({"totalTokens": 363_900, "contextTokens": 480_000, "inputTokens": 301_200,
                                              "outputTokens": 62_700})


def methods():
    return sorted(set(READS) | WRITES | set(ADVERTISED))


def answer(method, params):
    if method in READS:
        value = READS[method]
        return value(params or {}) if callable(value) else value
    if method in WRITES:
        return {"ok": True}
    return None


def read(name):
    def register(function):
        READS[name] = function
        return function
    return register


# ---------------------------------------------------------------------------------------------------------------------
# Everywhere: approvals, questions, groups, config

READS["exec.approval.list"] = []
READS["plugin.approval.list"] = []
READS["openclaw.approval.list"] = []
READS["question.list"] = {"questions": [
    {"id": "q-venue", "sessionKey": "agent:otto:main", "agentId": "otto", "createdAtMs": NOW - 4 * MIN,
     "expiresAtMs": NOW + 26 * MIN, "status": "pending", "title": "Which venue should I book?",
     "prompt": "Two rooms are free on Thursday. Which one should I hold?",
     "question": "Two rooms are free on Thursday. Which one should I hold?",
     "kind": "choice", "allowFreeText": True, "multiple": False,
     "options": [{"id": "a", "label": "Harbour Room", "description": "Seats 12, has a screen"},
                 {"id": "b", "label": "Garden Room", "description": "Seats 8, quieter"}],
     "questions": [{"questionId": "venue", "header": "Venue", "question": "Two rooms are free on Thursday. Which one should I hold?",
                    "multiSelect": False,
                    "options": [{"label": "Harbour Room", "description": "Seats 12, has a screen"},
                                {"label": "Garden Room", "description": "Seats 8, quieter"}]}]},
    {"id": "q-tone", "sessionKey": "agent:wren:main", "agentId": "wren", "createdAtMs": NOW - 31 * MIN,
     "expiresAtMs": NOW + 2 * HOUR, "status": "pending", "title": "Release notes tone",
     "prompt": "Should the release notes be short and plain, or detailed?",
     "question": "Should the release notes be short and plain, or detailed?", "kind": "choice", "allowFreeText": True,
     "options": [{"id": "short", "label": "Short and plain"}, {"id": "long", "label": "Detailed"}],
     "questions": [{"questionId": "tone", "header": "Tone", "question": "Should the release notes be short and plain, or detailed?",
                    "multiSelect": False, "options": [{"label": "Short and plain"}, {"label": "Detailed"}]}]},
]}


@read("question.get")
def question_get(params):
    rows = READS["question.list"]["questions"]
    return {"question": next((row for row in rows if row["id"] == params.get("id")), rows[0])}


READS["sessions.groups.list"] = {"groups": [{"name": "Work", "position": 0},
                                            {"name": "Trips", "position": 1}, {"name": "Home", "position": 2}],
                                 "sectionOrder": []}
READS["sessions.groups.defaults"] = {"defaults": [{"name": "Work", "cwd": HOME + "/code/hq-app", "worktree": True}]}

CONFIG = {
    "meta": {"lastTouchedVersion": VERSION},
    "agents": {
        "defaults": {
            "heartbeat": {"every": "30m", "target": "telegram"},
            "model": {"primary": "anthropic/claude-sonnet-4", "fallbacks": ["openai/gpt-5"]},
            "models": {"anthropic/claude-sonnet-4": {"alias": "sonnet"}, "anthropic/claude-haiku-4": {"alias": "haiku"},
                       "openai/gpt-5": {}, "openai/gpt-5-mini": {"alias": "mini"}},
            "thinkingDefault": "low", "workspace": WORKSPACE,
        },
        "entries": {bot: {"name": name, "identity": {"name": name, "theme": theme}, "workspace": f"{WORKSPACE}/{bot}",
                          "model": {"primary": model}} for bot, name, theme, model in BOTS},
        "list": [{"id": bot, "name": name, "identity": {"name": name, "theme": theme}, "workspace": f"{WORKSPACE}/{bot}",
                  "model": {"primary": model}} for bot, name, theme, model in BOTS],
    },
    "auth": {"profiles": {"anthropic:default": {"mode": "api_key", "provider": "anthropic"},
                          "openai:me@example.com": {"mode": "oauth", "provider": "openai", "email": "me@example.com"}}},
    "bindings": [{"agentId": "otto", "match": {"channel": "telegram", "accountId": "*"}}],
    "channels": {"telegram": {"enabled": True, "botToken": {"id": "telegram-bot", "provider": "default", "source": "store"},
                              "groups": {"*": {"requireMention": True}}},
                 "whatsapp": {"enabled": True}},
    "gateway": {"auth": {"mode": "token", "token": {"id": "gateway-token", "provider": "default", "source": "store"}},
                "bind": "loopback", "port": 18789, "mode": "local",
                "controlUi": {"allowedOrigins": ["https://gateway.tail1234.ts.net"]}},
    "mcp": {"servers": {
        "files": {"command": "npx", "args": ["-y", "@example/mcp-files", HOME + "/Documents"], "enabled": True},
        "calendar": {"url": "https://mcp.example.com/calendar", "transport": "http", "enabled": True},
        "issues": {"url": "https://mcp.example.com/issues", "transport": "sse", "enabled": False},
    }, "apps": {"enabled": True}},
    "plugins": {"entries": {
        "memory-core": {"enabled": True, "config": {"dreaming": {"enabled": True, "frequency": "0 3 * * *"}}},
        "workboard": {"enabled": True}, "telegram": {"enabled": True}, "duckduckgo": {"enabled": True},
        "custodian": {"enabled": True}, "logbook": {"enabled": True, "config": {"capture": True}},
        "skill-workshop": {"enabled": True, "config": {"selfLearning": True}},
        "memory-wiki": {"enabled": True},
    }},
    "skills": {"entries": {"git-helper": {"enabled": True}, "weather": {"enabled": True}}},
    "talk": {"provider": "system", "interruptOnSpeech": True, "silenceTimeoutMs": 1500},
    "tools": {"web": {"search": {"enabled": True, "provider": "duckduckgo"}}, "profile": "coding"},
    "cron": {"enabled": True},
    "labs": {"sideChat": True, "teamMode": False},
    "update": {"channel": "stable", "auto": {"enabled": False}},
}
READS["config.get"] = {"path": HOME + "/.openclaw/openclaw.json", "includedPaths": [], "includeProvenance": [],
                       "exists": True, "valid": True, "raw": json.dumps(CONFIG, indent=2), "parsed": CONFIG,
                       "config": CONFIG, "resolved": CONFIG, "hash": hexid("config"), "issues": [], "warnings": [],
                       "legacyIssues": [], **{k: v for k, v in CONFIG.items() if k == "gateway"}}


def _prop(title, description, kind="string", **more):
    return {"type": kind, "title": title, "description": description, **more}


def _obj(title, description, properties):
    return {"type": "object", "title": title, "description": description, "additionalProperties": False,
            "properties": properties}


CONFIG_SCHEMA = _obj("OpenClaw config", "Everything the gateway reads at start.", {
    "gateway": _obj("Gateway", "How the gateway listens and who may connect.", {
        "port": _prop("Port", "The port the gateway listens on.", "number", default=18789),
        "bind": _prop("Bind", "Which addresses the gateway listens on.", enum=["loopback", "lan", "tailnet"]),
        "mode": _prop("Mode", "Local or remote gateway.", enum=["local", "remote"]),
        "auth": _obj("Auth", "How clients sign in.", {
            "mode": _prop("Auth mode", "Token or password.", enum=["token", "password"]),
        }),
    }),
    "agents": _obj("Agents", "Defaults for every agent, and each agent's own settings.", {
        "defaults": _obj("Defaults", "Used by an agent that sets nothing of its own.", {
            "thinkingDefault": _prop("Thinking", "How long models think by default.", enum=["off", "low", "medium", "high"]),
            "workspace": _prop("Workspace", "The folder agents work in."),
        }),
    }),
    "channels": _obj("Channels", "Messaging apps the gateway answers on.", {
        "telegram": _obj("Telegram", "Telegram bot settings.", {"enabled": _prop("Enabled", "Answer on Telegram.", "boolean")}),
        "whatsapp": _obj("WhatsApp", "WhatsApp settings.", {"enabled": _prop("Enabled", "Answer on WhatsApp.", "boolean")}),
    }),
    "tools": _obj("Tools", "What agents may use.", {
        "profile": _prop("Tool profile", "The set of tools agents start with.", enum=["minimal", "coding", "messaging", "full"]),
    }),
    "talk": _obj("Talk", "Voice conversations.", {
        "interruptOnSpeech": _prop("Interrupt on speech", "Stop speaking when you start.", "boolean"),
        "silenceTimeoutMs": _prop("Silence timeout", "How long a pause ends your turn, in ms.", "number"),
    }),
    "cron": _obj("Automations", "Scheduled jobs.", {"enabled": _prop("Enabled", "Run scheduled jobs.", "boolean")}),
    "update": _obj("Updates", "How OpenClaw updates itself.", {
        "channel": _prop("Channel", "Which releases to follow.", enum=["stable", "beta", "dev"]),
    }),
})
READS["config.schema"] = {"schema": CONFIG_SCHEMA, "version": VERSION, "generatedAt": iso(NOW),
                          "uiHints": {"gateway": {"label": "Gateway", "order": 10}, "agents": {"label": "Agents", "order": 20},
                                      "channels": {"label": "Channels", "order": 30}, "tools": {"label": "Tools", "order": 40},
                                      "talk": {"label": "Talk", "order": 50}, "cron": {"label": "Automations", "order": 60},
                                      "update": {"label": "Updates", "order": 70},
                                      "gateway.auth.token": {"label": "Gateway token", "sensitive": True}}}


@read("config.schema.lookup")
def config_schema_lookup(params):
    path = params.get("path", "")
    return {"path": path, "schema": {"type": "object", "additionalProperties": False, "title": "Memory",
                                     "description": "How the bot keeps and tidies what it remembers."},
            "reloadKind": "hot", "hint": {"label": "Memory", "help": "Dreaming and recall.", "advanced": False},
            "hintPath": path,
            "children": [{"key": "dreaming", "path": path + ".dreaming", "type": "object", "required": False,
                          "hasChildren": True, "reloadKind": "hot", "hint": {"advanced": False}, "hintPath": path + ".dreaming"},
                         {"key": "memoryPolicy", "path": path + ".memoryPolicy", "type": "object", "required": False,
                          "hasChildren": True, "reloadKind": "hot", "hint": {"advanced": False},
                          "hintPath": path + ".memoryPolicy"}]}


# ---------------------------------------------------------------------------------------------------------------------
# Models, web search, voice

THINKING = [{"id": level, "label": level} for level in ("off", "low", "medium", "high")]


def _model(provider, model, name, window, alias=None, tags=()):
    row = {"id": model, "name": name, "provider": provider, "contextWindow": window, "reasoning": True,
           "tags": list(tags), "thinkingLevels": THINKING, "thinkingDefault": "low", "available": True,
           "input": ["text", "image"]}
    if alias:
        row["alias"] = alias
    return row


MODELS = [
    _model("anthropic", "claude-sonnet-4", "Claude Sonnet 4", 480_000, "sonnet", ("default", "configured")),
    _model("anthropic", "claude-haiku-4", "Claude Haiku 4", 200_000, "haiku", ("configured",)),
    _model("anthropic", "claude-opus-4", "Claude Opus 4", 480_000),
    _model("openai", "gpt-5", "GPT-5", 258_000, None, ("configured",)),
    _model("openai", "gpt-5-mini", "GPT-5 mini", 258_000, "mini", ("configured",)),
    _model("ollama", "llama-local", "Llama (local)", 32_000),
]
READS["models.list"] = {"models": MODELS, "pendingProviders": [],
                        "defaultModels": {"automaticUtilityModel": "anthropic/claude-haiku-4"},
                        "providerOutcomes": [{"provider": "anthropic", "profileId": "anthropic:default", "status": "ready"},
                                             {"provider": "openai", "profileId": "openai:me@example.com", "status": "ready"}]}
READS["models.authStatus"] = {
    "ts": NOW,
    "providers": [
        {"provider": "anthropic", "authProvider": "anthropic", "displayName": "Anthropic", "status": "ok",
         "profiles": [{"profileId": "anthropic:default", "type": "api_key", "status": "ok", "source": "saved"}]},
        {"provider": "openai", "authProvider": "openai", "displayName": "OpenAI", "status": "ok",
         "profiles": [{"profileId": "openai:me@example.com", "type": "oauth", "status": "ok", "source": "saved",
                       "email": "me@example.com", "expiresAtMs": NOW + 6 * DAY}]},
        {"provider": "ollama", "authProvider": "ollama", "displayName": "Ollama", "status": "missing", "profiles": []},
    ],
    "providerCapabilities": [{"provider": "anthropic", "apiKeySupported": True, "quickApiKeySetup": True},
                             {"provider": "openai", "apiKeySupported": True, "quickApiKeySetup": True},
                             {"provider": "ollama", "apiKeySupported": False, "quickApiKeySetup": False}],
}
READS["openclaw.setup.detect"] = {
    "manualProviders": [{"id": "openai-api-key", "brandId": "openai", "label": "OpenAI API key", "hint": "Paste a key from your account",
                         "groupLabel": "OpenAI", "website": "https://example.com/openai"},
                        {"id": "anthropic-api-key", "brandId": "anthropic", "label": "Anthropic API key",
                         "hint": "Paste a key from your account", "groupLabel": "Anthropic", "website": "https://example.com/anthropic"}],
    "authOptions": [{"id": "openai-device-code", "brandId": "openai", "label": "Sign in with OpenAI",
                     "hint": "Use your subscription", "groupLabel": "OpenAI", "kind": "device-code", "featured": True}],
    "prepareOptions": [{"id": "ollama", "brandId": "ollama", "label": "Ollama", "hint": "Run models on this computer",
                        "website": "https://example.com/ollama", "actionLabel": "Install Ollama"}],
    "nativeSessionCatalogs": [], "nativeSessionCatalogPreferenceRequired": False, "workspace": WORKSPACE,
    "setupComplete": True,
    "candidates": [{"kind": "existing-model", "modelRef": "anthropic/claude-sonnet-4", "label": "Claude Sonnet 4",
                    "detail": "Already set up on this gateway", "credentials": True, "recommended": True,
                    "brandId": "anthropic", "modelTarget": "primary"}],
    "unavailableCandidates": [], "recommendedInstalls": [], "configuredModel": "anthropic/claude-sonnet-4",
}


def _search(provider, label, hint, configured, needs_key):
    return {"id": provider, "pluginId": provider, "label": label, "hint": hint, "configured": configured,
            "installed": configured, "available": configured, "requiresCredential": needs_key,
            "credentialSource": "config" if configured and needs_key else ("none" if not needs_key else "missing"),
            "configPath": ["plugins", "entries", provider, "config", "webSearch"],
            "docsUrl": "https://example.com/docs/" + provider, "signupUrl": "https://example.com/signup/" + provider}


READS["webSearch.status"] = {
    "enabled": True, "provider": "duckduckgo", "agentId": "otto",
    "model": {"provider": "anthropic", "id": "claude-sonnet-4", "runtime": "pi", "runtimeLabel": "OpenClaw runtime"},
    "providers": [_search("duckduckgo", "DuckDuckGo", "No key needed", True, False),
                  _search("brave", "Brave Search", "Fast, needs a key", False, True),
                  _search("tavily", "Tavily", "Built for agents", False, True),
                  _search("exa", "Exa", "Neural search", False, True)],
    "route": {"kind": "provider", "provider": "duckduckgo", "label": "DuckDuckGo through the gateway", "testable": True},
    "testProvider": {"id": "duckduckgo", "label": "DuckDuckGo"},
}
READS["tts.status"] = {"enabled": True, "auto": "inbound", "provider": "openai", "persona": None, "personas": [],
                       "fallbackProvider": None, "fallbackProviders": ["system"],
                       "prefsPath": HOME + "/.openclaw/tts-prefs.json",
                       "providerStates": [{"id": "openai", "label": "OpenAI", "configured": True},
                                          {"id": "elevenlabs", "label": "ElevenLabs", "configured": False},
                                          {"id": "system", "label": "System voice", "configured": True}]}
VOICES = ["alloy", "ash", "cedar", "coral", "marin", "sage"]
READS["talk.catalog"] = {
    "modes": ["realtime", "stt-tts", "transcription"], "transports": ["webrtc", "gateway-relay"],
    "brains": ["agent-consult", "direct", "none"],
    "speech": {"activeProvider": "openai", "providers": [
        {"id": "openai", "label": "OpenAI", "configured": True, "modes": ["stt-tts"], "brains": ["agent-consult"],
         "models": ["tts-standard", "tts-hd"], "voices": VOICES},
        {"id": "system", "label": "System voice", "configured": True, "modes": ["stt-tts"], "brains": ["agent-consult"],
         "models": [], "voices": []}]},
    "transcription": {"ready": True, "activeProvider": "openai", "providers": [
        {"id": "openai", "label": "OpenAI transcription", "configured": True, "modes": ["transcription"],
         "transports": ["gateway-relay"], "brains": ["none"], "defaultModel": "transcribe-standard"}]},
    "realtime": {"ready": True, "activeProvider": "openai", "providers": [
        {"id": "openai", "label": "OpenAI realtime", "configured": True, "modes": ["realtime"], "brains": ["agent-consult"],
         "supportsBrowserSession": True, "defaultModel": "live-1", "models": ["live-1", "live-1-mini"], "voices": VOICES,
         "voicesByModel": {"live-1": VOICES, "live-1-mini": VOICES[:3]}, "transports": ["webrtc", "gateway-relay"],
         "supportsBargeIn": True, "supportsToolCalls": True, "supportsVideoFrames": False},
        {"id": "xai", "label": "xAI realtime", "configured": False, "modes": ["realtime"], "brains": ["agent-consult"],
         "defaultModel": "voice-1", "models": ["voice-1"], "voices": ["ara", "rex"], "transports": ["gateway-relay"]}]},
}
READS["talk.config"] = {"config": {"talk": {
    "agentId": "otto", "interruptOnSpeech": True, "silenceTimeoutMs": 1500, "provider": "openai",
    "providers": {"openai": {"voice": "cedar"}, "system": {}},
    "realtime": {"provider": "openai", "providers": {"openai": {"model": "live-1", "speakerVoice": "cedar"}},
                 "instructions": "Keep answers short when spoken.", "mode": "realtime", "transport": "gateway-relay",
                 "brain": "agent-consult"},
    "resolved": {"provider": "openai", "config": {"voice": "cedar"}}}}}
READS["voicewake.get"] = {"triggers": ["openclaw", "hey otto", "computer"]}
READS["voicewake.routing.get"] = {"routes": [], "defaultAgentId": "otto"}
READS["talk.voice.get"] = {"voice": "cedar", "provider": "openai"}

# ---------------------------------------------------------------------------------------------------------------------
# Profile

READS["users.self"] = {"user": {"id": "user-me", "displayName": "Me", "role": "owner", "email": "me@example.com",
                                "emails": ["me@example.com"], "createdAtMs": NOW - 90 * DAY, "avatarUrl": None},
                       "id": "user-me", "displayName": "Me", "role": "owner", "email": "me@example.com",
                       "multiUser": False, "authenticated": True}
READS["users.prefs.get"] = {"prefs": {"git.coauthor.enabled": True}, "values": {"git.coauthor.enabled": True}}
READS["users.personalFile.get"] = {"agentId": "otto", "path": WORKSPACE + "/otto/USER.md", "exists": True,
                                   "content": "# About me\n\n- Call me Me.\n- I work mornings; keep afternoon pings short.\n"
                                              "- Prefer plain words and short lists.\n",
                                   "updatedAtMs": NOW - 2 * DAY}
READS["users.github.status"] = {"connected": True, "configured": True, "account": {"login": "me-example", "id": 1001},
                                "login": "me-example", "scopes": ["repo", "read:user"], "connectedAtMs": NOW - 20 * DAY}
READS["tools.github.status"] = {
    "agentId": "otto", "selectedScope": "agent", "selected": {"scope": "agent", "configured": False, "identity": None},
    "effective": {"source": "system-detected", "credentialKind": "native", "credentialState": "available",
                  "account": {"login": "me-example"}, "gitAuthor": {"name": "Me Example", "email": "me@example.com"},
                  "evidence": "github-api", "accessExpiresAtMs": None, "refreshState": "not_applicable",
                  "oauthScopes": ["repo"], "repositoryGrants": "unknown"}}
READS["users.listModelAccounts"] = {"accounts": [
    {"id": "anthropic:default", "profileId": "anthropic:default", "provider": "anthropic", "label": "Anthropic API key",
     "type": "api_key", "selected": True, "status": "ok"},
    {"id": "openai:me@example.com", "profileId": "openai:me@example.com", "provider": "openai", "label": "me@example.com",
     "type": "oauth", "selected": True, "status": "ok", "email": "me@example.com"}]}
READS["users.list"] = {"users": [{"id": "user-me", "displayName": "Me", "role": "owner", "email": "me@example.com"}]}
READS["users.listChannelIdentities"] = {"identities": [{"channel": "telegram", "id": "5550101", "label": "Me on Telegram"}]}
ARTIFACTS = [
    {"id": "art-1", "name": "release-notes.md", "title": "Release notes draft", "kind": "file", "mimeType": "text/markdown",
     "path": WORKSPACE + "/otto/out/release-notes.md", "size": 4_812, "sizeBytes": 4_812, "createdAtMs": NOW - 3 * HOUR,
     "updatedAtMs": NOW - 3 * HOUR, "sessionKey": "agent:otto:main", "agentId": "otto"},
    {"id": "art-2", "name": "venue-shortlist.csv", "title": "Venue shortlist", "kind": "file", "mimeType": "text/csv",
     "path": WORKSPACE + "/otto/out/venue-shortlist.csv", "size": 1_204, "sizeBytes": 1_204, "createdAtMs": NOW - DAY,
     "updatedAtMs": NOW - DAY, "sessionKey": "agent:otto:main", "agentId": "otto"},
    {"id": "art-3", "name": "usage-week-49.png", "title": "Weekly usage chart", "kind": "image", "mimeType": "image/png",
     "path": WORKSPACE + "/otto/out/usage-week-49.png", "size": 88_420, "sizeBytes": 88_420, "createdAtMs": NOW - 2 * DAY,
     "updatedAtMs": NOW - 2 * DAY, "sessionKey": "agent:otto:main", "agentId": "otto"},
]
READS["artifacts.list"] = {"artifacts": ARTIFACTS}

# ---------------------------------------------------------------------------------------------------------------------
# Secrets, approvals

READS["secrets.store.list"] = {"entries": [
    {"name": name, "scopeKind": "team", "scopeId": "", "createdAtMs": NOW - age * DAY, "updatedAtMs": NOW - age * DAY // 2,
     "updatedBy": who, "kind": kind, "allowedHosts": hosts}
    for name, age, who, kind, hosts in [
        ("ANTHROPIC_API_KEY", 60, "cli", "secret", ["api.example.com"]),
        ("OPENAI_API_KEY", 44, "cli", "secret", []),
        ("TELEGRAM_BOT_TOKEN", 30, "control-ui", "secret", []),
        ("WEATHER_API_KEY", 12, "control-ui", "secret", ["weather.example.com"]),
        ("TZ", 90, "cli", "env", []),
        ("REPORT_RECIPIENT", 3, "control-ui", "env", [])]]}
NODE_PERMISSIONS = {"calendar": False, "camera": True, "contacts": False, "location": False, "microphone": True,
                    "motion": False, "photos": False, "reminders": False, "screenRecording": True,
                    "speechRecognition": True}
NODES = [
    {"nodeId": hexid("node-mac"), "displayName": "Owner's Mac", "platform": "macos", "version": VERSION, "clientId": "node-host",
     "clientMode": "node", "deviceFamily": "Mac", "modelIdentifier": "Mac15,1", "caps": ["browser", "exec", "screen", "camera"],
     "commands": ["system.run", "browser.open", "screen.capture"], "sessionHost": True,
     "hostStats": {"cpuCount": 12, "loadAverage": [1.8, 2.1, 2.0], "memoryTotalBytes": 64 * 2 ** 30,
                   "memoryFreeBytes": 31 * 2 ** 30, "diskTotalBytes": 2000 * 10 ** 9, "diskAvailableBytes": 1210 * 10 ** 9,
                   "updatedAtMs": NOW - 20_000},
     "approvalState": "approved", "connectedAtMs": NOW - 5 * HOUR, "lastConnectedAtMs": NOW - 5 * HOUR,
     "lastSeenAtMs": NOW - 20_000, "lastSeenReason": "connect", "approvedAtMs": NOW - 40 * DAY, "paired": True,
     "connected": True, "gatewayLocal": True, "remoteIp": "127.0.0.1", "permissions": NODE_PERMISSIONS},
    {"nodeId": hexid("node-phone"), "displayName": "iPhone", "platform": "ios", "version": VERSION, "clientId": "openclaw-ios",
     "clientMode": "node", "deviceFamily": "iPhone", "modelIdentifier": "iPhone18,1", "caps": ["camera", "location"],
     "commands": ["camera.snap", "location.get"], "sessionHost": False, "approvalState": "approved",
     "lastConnectedAtMs": NOW - 3 * HOUR, "lastDisconnectedAtMs": NOW - 2 * HOUR, "lastSeenAtMs": NOW - 2 * HOUR,
     "lastSeenReason": "disconnect", "approvedAtMs": NOW - 21 * DAY, "paired": True, "connected": False,
     "gatewayLocal": False, "remoteIp": "100.64.0.12", "permissions": NODE_PERMISSIONS},
    {"nodeId": hexid("node-mini"), "displayName": "Studio mini", "platform": "linux", "version": VERSION, "clientId": "node-host",
     "clientMode": "node", "deviceFamily": "Linux", "caps": ["exec"], "commands": ["system.run"], "sessionHost": True,
     "hostStats": {"cpuCount": 8, "loadAverage": [0.2, 0.3, 0.3], "memoryTotalBytes": 16 * 2 ** 30,
                   "memoryFreeBytes": 9 * 2 ** 30, "diskTotalBytes": 500 * 10 ** 9, "diskAvailableBytes": 322 * 10 ** 9,
                   "updatedAtMs": NOW - 40_000},
     "approvalState": "approved", "connectedAtMs": NOW - 2 * DAY, "lastConnectedAtMs": NOW - 2 * DAY,
     "lastSeenAtMs": NOW - 40_000, "lastSeenReason": "connect", "approvedAtMs": NOW - 10 * DAY, "paired": True,
     "connected": True, "gatewayLocal": False, "remoteIp": "100.64.0.20", "permissions": {}},
]
READS["node.list"] = {"ts": NOW, "nodes": NODES}
READS["node.pair.list"] = {"pending": [
    {"requestId": "node-req-1", "nodeId": hexid("node-new"), "displayName": "iPad", "platform": "ipados",
     "deviceFamily": "iPad", "version": VERSION, "remoteIp": "100.64.0.31", "createdAtMs": NOW - 6 * MIN, "ts": NOW - 6 * MIN,
     "caps": ["camera"], "commands": ["camera.snap"]}],
    "paired": [{k: v for k, v in node.items() if k not in ("hostStats", "connected")} | {"createdAtMs": NOW - 40 * DAY}
               for node in NODES]}
READS["exec.approvals.get"] = {
    "path": HOME + "/.openclaw/exec-approvals.json", "exists": True, "hash": hexid("approvals"),
    "file": {"version": 1, "socket": {"path": HOME + "/.openclaw/exec-approvals.sock"},
             "defaults": {"security": "allowlist", "ask": "on-miss", "askFallback": "deny", "autoAllowSkills": True},
             "agents": {
                 "otto": {"security": "allowlist", "ask": "on-miss", "allowlist": [
                     {"id": "al-1", "pattern": "/usr/bin/git", "lastUsedAt": NOW - 2 * HOUR, "lastUsedCommand": "git status",
                      "lastResolvedPath": "/usr/bin/git"},
                     {"id": "al-2", "pattern": "/opt/homebrew/bin/rg", "lastUsedAt": NOW - DAY, "lastUsedCommand": "rg TODO"},
                     {"id": "al-3", "pattern": HOME + "/code/hq-app/scripts/*.sh", "lastUsedAt": NOW - 3 * DAY}]},
                 "wren": {"security": "full", "ask": "off", "allowlist": []}}},
    "resolvedDefaults": {"security": "allowlist", "ask": "on-miss", "askFallback": "deny", "autoAllowSkills": True}}
READS["exec.approvals.node.get"] = READS["exec.approvals.get"]
READS["exec.approval.grants.list"] = {"grants": [
    {"id": "grant-1", "agentId": "otto", "sessionKey": "agent:otto:main", "command": "npm test", "pattern": "npm test",
     "scope": "session", "decision": "allow-always", "createdAtMs": NOW - 5 * HOUR, "expiresAtMs": NOW + 19 * HOUR,
     "grantedBy": "Me", "host": "gateway", "cwd": HOME + "/code/hq-app"},
    {"id": "grant-2", "agentId": "wren", "sessionKey": "agent:wren:main", "command": "gh pr view", "pattern": "gh pr *",
     "scope": "agent", "decision": "allow-always", "createdAtMs": NOW - 2 * DAY, "grantedBy": "Me", "host": "gateway"}]}
# Rows as the gateway sends them: the request's words under `presentation`, who asked under `source`. A real gateway
# may leave out the source, the reason or the resolver, so the last rows carry none of them (the page must not print
# "Unknown" for what it was not told).
def _history_row(i, kind, bot, decision, age, command, reason, resolver):
    row = {"id": f"hist-{i}", "kind": kind, "decision": decision,
           "status": "denied" if decision == "deny" else "allowed",
           "resolvedAtMs": NOW - age, "createdAtMs": NOW - age - 30_000, "requestedAtMs": NOW - age - 30_000,
           "presentation": {"commandText" if kind == "exec" else "title": command},
           "request": {"command": command, "cwd": HOME + "/code/hq-app", "host": "gateway"}}
    if bot:
        name, _, chat = bot.partition(":")
        row["source"] = {"agentId": name, "sessionKey": f"agent:{name}:{chat or 'main'}"}
    if reason:
        row["reason"] = reason
    if resolver:
        row["resolver"] = {"kind": "operator", "label": resolver}
    return row


READS["approval.history"] = {"items": [
    _history_row(i, *entry)
    for i, entry in enumerate([
        ("exec", "otto", "allow-once", 14 * MIN, "git push origin feat/release-notes", "user", "Owner"),
        ("exec", "wren", "deny", 2 * HOUR, "rm -rf build", "user", "Owner"),
        ("plugin", "ivy:research", "allow-always", 6 * HOUR, "Read the shared calendar", "user", "Owner"),
        ("exec", None, "allow-always", DAY, "npm test", None, None),
        ("exec", None, "allow-once", 2 * DAY, "python3 report.py --week 49", None, None)])],
    "nextCursor": None}
READS["approval.pending"] = {"items": []}

# ---------------------------------------------------------------------------------------------------------------------
# Devices & status, about, debug

EVENT_LOOP = {"degraded": False, "degradedSinceMs": None, "reasons": [], "intervalMs": 1000, "delayP99Ms": 12,
              "delayMaxMs": 31, "utilization": 0.047, "cpuCoreRatio": 0.065,
              "cpuBreakdown": {"mainThreadCoreRatio": 0.046, "hostUtilization": 0.31, "hostCpuCount": 12}}
PROCESS_MEMORY = {"rssBytes": 412 * 2 ** 20, "heapUsedBytes": 188 * 2 ** 20, "heapTotalBytes": 240 * 2 ** 20,
                  "externalBytes": 22 * 2 ** 20, "arrayBuffersBytes": 4 * 2 ** 20}
READS["system.info"] = {
    "machineName": "Owner's Mac", "hostname": "mac.tail1234.ts.net", "platform": "darwin", "release": "27.0.0",
    "arch": "arm64", "osLabel": "macOS 27.0", "lanAddress": "192.168.0.10", "port": 18789, "nodeVersion": "v24.4.0",
    "pid": 4242, "processInstanceId": "0f0e0d0c-0b0a-4908-8706-050403020100", "uptimeMs": 5 * HOUR + 12 * MIN,
    "cpuCount": 12, "cpuModel": "Apple M-series", "loadAverage": [1.8, 2.1, 2.0], "memoryTotalBytes": 64 * 2 ** 30,
    "memoryFreeBytes": 31 * 2 ** 30, "eventLoop": EVENT_LOOP, "processMemory": PROCESS_MEMORY,
    "disks": [{"path": "/", "totalBytes": 2000 * 10 ** 9, "availableBytes": 1210 * 10 ** 9}],
    "diskTotalBytes": 2000 * 10 ** 9, "diskAvailableBytes": 1210 * 10 ** 9, "diskPath": HOME + "/.openclaw",
    "defaultAgentUtilityModel": {"status": "auto", "model": "anthropic/claude-haiku-4",
                                 "runtime": {"id": "pi", "kind": "embedded", "label": "OpenClaw"}}}
READS["status"] = {
    "runtimeVersion": VERSION,
    "sqliteWal": {"state": "complete", "observedAtMs": NOW - 30_000, "walBytes": 1_048_576, "databaseBytes": 19_600_000,
                  "logFrames": 4, "checkpointedFrames": 4, "lastCompletedAtMs": NOW - 30_000, "consecutiveBlocked": 0,
                  "warning": False},
    "hostDesktop": {"enabled": True, "state": "attached", "port": 5900, "security": "vnc"},
    "heartbeat": {"defaultAgentId": "otto", "agents": [{"agentId": "otto", "enabled": True, "every": "30m",
                                                       "everyMs": 30 * MIN, "waitingForRoute": False}]},
    "channelSummary": ["Telegram: connected (polling)", "WhatsApp: linked", "Discord: not configured"],
    "queuedSystemEvents": [], "degradedSecretOwners": [], "degradedPlugins": [],
    "sessions": {"paths": [], "count": 12, "defaults": {"model": "claude-sonnet-4", "contextTokens": 480_000}, "recent": [],
                 "byAgent": [{"agentId": bot, "path": f"agents/{bot}", "count": count, "recent": []}
                             for bot, count in (("otto", 6), ("wren", 2), ("ivy", 2), ("herald", 1), ("juno", 1))]},
    "eventLoop": EVENT_LOOP, "processMemory": PROCESS_MEMORY, "pid": 4242,
    "workerPools": {"modelCatalog": {"maxWorkers": 1, "workers": 1, "workersCreated": 1, "activeTasks": 0, "pendingTasks": 0}},
    "childRuntime": {"execPath": "/usr/local/bin/node", "available": True}}
CHANNEL_ACCOUNT = {"accountId": "default", "enabled": True, "lastStartAt": NOW - 5 * HOUR, "lastStopAt": None,
                   "restartPending": False, "reconnectAttempts": 0, "lastConnectedAt": NOW - 5 * HOUR,
                   "lastEventAt": NOW - 3 * MIN, "lastInboundAt": NOW - 14 * MIN, "lastOutboundAt": NOW - 13 * MIN,
                   "configured": True, "running": True, "connected": True, "lastError": None, "lastProbeAt": None}
CHANNELS = {
    "telegram": {**CHANNEL_ACCOUNT, "tokenSource": "config", "tokenStatus": "available", "mode": "polling",
                 "lifecycle": "ready", "name": "Otto bot", "bot": {"username": "otto_example_bot"}},
    "whatsapp": {**CHANNEL_ACCOUNT, "linked": True, "self": {"e164": "+15555550100"}, "lastInboundAt": NOW - 2 * HOUR,
                 "lastOutboundAt": NOW - 2 * HOUR},
    "discord": {"accountId": "default", "enabled": True, "configured": False, "running": False, "tokenSource": "none",
                "tokenStatus": "missing", "stateReason": "not configured", "lastError": None, "lastStartAt": None,
                "lastStopAt": None, "lastProbeAt": None},
    "slack": {"accountId": "default", "enabled": True, "configured": True, "running": False, "connected": False,
              "botTokenSource": "config", "appTokenSource": "config", "lastError": "socket closed: invalid_auth",
              "lastStartAt": NOW - DAY, "lastStopAt": NOW - 20 * HOUR, "lastProbeAt": None, "reconnectAttempts": 5},
}
CHANNEL_ORDER = ["telegram", "whatsapp", "discord", "slack"]
CHANNEL_LABELS = {"telegram": "Telegram", "whatsapp": "WhatsApp", "discord": "Discord", "slack": "Slack"}
READS["health"] = {
    "ok": True, "ts": NOW, "durationMs": 6,
    "plugins": {"loaded": ["anthropic", "openai", "telegram", "whatsapp", "memory-core", "workboard", "duckduckgo"],
                "errors": [], "unavailable": []},
    "configReload": {"hotReloadStatus": "active"},
    "channels": {name: {**row, "accounts": {"default": row}} for name, row in CHANNELS.items()},
    "channelOrder": CHANNEL_ORDER, "channelLabels": CHANNEL_LABELS, "heartbeatSeconds": 1800, "defaultAgentId": "otto",
    "agents": [{"agentId": bot, "name": name, "isDefault": bot == "otto",
                "heartbeat": {"enabled": bot == "otto", "every": "30m", "everyMs": 30 * MIN, "target": "telegram"},
                "sessions": {"path": f"agents/{bot}", "count": 2, "recent": []}} for bot, name, _, _ in BOTS],
    "sessions": {"path": "agents", "count": 12, "recent": []}}
READS["usage.status"] = {"updatedAt": NOW - 2 * MIN, "providers": [
    {"provider": "anthropic", "displayName": "Anthropic", "plan": "max",
     "windows": [{"label": "5h", "usedPercent": 38, "resetAt": NOW + 2 * HOUR},
                 {"label": "Week", "usedPercent": 61, "resetAt": NOW + 3 * DAY}], "accountEmail": "me@example.com"},
    {"provider": "openai", "displayName": "OpenAI", "plan": "pro",
     "windows": [{"label": "5h", "usedPercent": 12, "resetAt": NOW + 4 * HOUR},
                 {"label": "Week", "usedPercent": 27, "resetAt": NOW + 5 * DAY}],
     "billing": [{"type": "balance", "amount": 120, "unit": "credits"}], "accountEmail": "me@example.com"}]}
DEVICE_SCOPES = ["operator.read", "operator.write", "operator.approvals", "operator.pairing"]


def _device(seed, platform, family, client, mode, name, seen, connected, via="bootstrap"):
    return {"deviceId": hexid(seed), "publicKey": hexid(seed + "-key", 43), "platform": platform, "deviceFamily": family,
            "clientId": client, "clientMode": mode, "displayName": name, "role": "operator", "roles": ["operator"],
            "scopes": DEVICE_SCOPES, "approvedVia": via, "createdAtMs": NOW - 30 * DAY, "approvedAtMs": NOW - 30 * DAY,
            "lastSeenAtMs": NOW - seen, "lastSeenReason": "device-token-auth", "connected": connected,
            "remoteIp": "100.64.0.12",
            "tokens": [{"role": "operator", "scopes": DEVICE_SCOPES, "createdAtMs": NOW - 30 * DAY,
                        "rotatedAtMs": NOW - 9 * DAY, "lastUsedAtMs": NOW - seen}]}


READS["device.pair.list"] = {
    "pending": [{"requestId": "pair-req-1", "deviceId": hexid("device-new"), "publicKey": hexid("device-new-key", 43),
                 "platform": "iPadOS 27.0", "deviceFamily": "iPad", "clientId": "hermes-hq", "clientMode": "ui",
                 "displayName": "iPad", "role": "operator", "roles": ["operator"], "scopes": DEVICE_SCOPES,
                 "remoteIp": "100.64.0.31", "ts": NOW - 3 * MIN, "createdAtMs": NOW - 3 * MIN, "isRepair": False}],
    "paired": [_device("device-phone", "iOS 27.0", "iPhone", "hermes-hq", "ui", "Owner's iPhone", 30_000, True),
               _device("device-mac", "macOS 27.0", "Mac", "hermes-hq", "ui", "Owner's Mac", 4 * MIN, True),
               _device("device-web", "macOS 27.0", "Mac", "openclaw-control-ui", "webchat", "Control UI (browser)", 6 * HOUR, False,
                       "token"),
               _device("device-cli", "macOS 27.0", "Mac", "cli", "cli", "openclaw CLI", 2 * DAY, False, "local"),
               _device("device-old", "iOS 26.4", "iPhone", "openclaw-ios", "ui", "Old iPhone", 40 * DAY, False)]}
READS["system-presence"] = [
    {"host": "mac.tail1234.ts.net", "ip": "192.168.0.10", "version": VERSION, "platform": "macos 27.0", "deviceFamily": "Mac",
     "modelIdentifier": "Mac15,1", "mode": "gateway", "reason": "self", "instanceId": "gateway-1", "ts": NOW - 5_000,
     "text": "Gateway: Owner's Mac (192.168.0.10)", "lastInputSeconds": 40},
    {"host": "Owner's iPhone", "ip": "100.64.0.12", "version": "1.0", "platform": "ios 27.0", "deviceFamily": "iPhone",
     "mode": "ui", "reason": "connect", "instanceId": "phone-1", "deviceId": hexid("device-phone"), "ts": NOW - 30_000,
     "text": "Hermes HQ on Owner's iPhone", "roles": ["operator"], "scopes": DEVICE_SCOPES},
    {"host": "Studio mini", "ip": "100.64.0.20", "version": VERSION, "platform": "linux", "deviceFamily": "Linux",
     "mode": "node", "reason": "connect", "instanceId": "node-mini", "ts": NOW - 40_000, "text": "Node: Studio mini"},
]


def _update_run(i, status, age, version_from, version_to):
    return {"runId": f"0000000{i}-1111-4222-8333-444444444444", "createdAtMs": NOW - age, "updatedAtMs": NOW - age + 4 * MIN,
            "trigger": "api", "phase": "finished", "status": status,
            "reason": None if status == "succeeded" else "package install failed",
            "origin": {"sessionKey": "agent:otto:main", "deliveryContext": {"channel": "webchat"}},
            "target": {"channel": "stable", "tag": "latest", "kind": "package", "version": version_to,
                       "installationMethod": "npm-global"},
            "before": {"version": version_from}, "after": {"version": version_to} if status == "succeeded" else {},
            "steps": [{"step": step, "status": "succeeded" if status == "succeeded" or n < 2 else "failed",
                       "startedAtMs": NOW - age + n * 40_000, "endedAtMs": NOW - age + (n + 1) * 40_000, "exitCode": 0}
                      for n, step in enumerate(["requested", "download", "install", "restart", "verify"])],
            "verification": {"runningVersion": version_to if status == "succeeded" else version_from,
                             "serviceRunning": True, "pid": 4242, "noticeDelivered": True},
            "repair": [], "confirmedAtMs": NOW - age + 5 * MIN, "finishedAtMs": NOW - age + 4 * MIN,
            "downtimeMs": 21_000 if status == "succeeded" else None}


UPDATE_RUNS = [_update_run(1, "succeeded", 6 * DAY, "2026.10.1", VERSION),
               _update_run(2, "failed", 7 * DAY, "2026.10.1", VERSION),
               _update_run(3, "succeeded", 30 * DAY, "2026.9.4", "2026.10.1")]
READS["update.status"] = {"sentinel": None, "lastRun": UPDATE_RUNS[0],
                          "updateAvailable": {"currentVersion": VERSION, "latestVersion": "2026.10.3", "channel": "latest"},
                          "effectiveChannel": "stable",
                          "schedule": {"channel": "stable", "autoEnabled": False,
                                       "target": {"kind": "package", "version": "2026.10.3"}, "install": {"kind": "package"}}}
READS["update.runs.list"] = {"runs": UPDATE_RUNS}
READS["update.runs.get"] = lambda params: {"run": next((run for run in UPDATE_RUNS if run["runId"] == params.get("runId")),
                                                       UPDATE_RUNS[0])}
READS["logbook.standup"] = lambda params: {"day": params.get("day") or day(0), "status": "ready", "generatedAtMs": NOW - HOUR,
                                           "text": "Yesterday: release notes and a review. Today: the venue and the numbers.",
                                           "standup": "Yesterday: release notes and a review. Today: the venue and the numbers."}
READS["gateway.identity.get"] = {"deviceId": hexid("gateway"), "publicKey": hexid("gateway-key", 43)}
READS["diagnostics.lanes"] = {
    "ts": NOW,
    "lanes": [{"lane": lane, "queuedCount": queued, "activeCount": active, "maxConcurrent": most, "draining": False,
               "generation": 0, "blockedBy": None, "concurrencyScope": "session", "saturatedLaneCount": 0}
              for lane, queued, active, most in [("main", 0, 1, 4), ("cron", 1, 1, 2), ("subagent", 0, 2, 8),
                                                 ("active-memory", 0, 0, 8), ("heartbeat", 0, 0, 1)]],
    "dynamic": {"laneCount": 1, "activeCount": 1, "queuedCount": 0, "queuedLaneCount": 0}, "workerCount": 4,
    "workerPoolCount": 2, "workerPools": [{"poolId": 1, "script": "model-catalog-worker.mjs", "workerCount": 1},
                                          {"poolId": 2, "script": "transcript-worker.mjs", "workerCount": 3}]}
READS["diagnostics.stability"] = {"ts": NOW, "events": [], "summary": {"restarts24h": 0, "crashes24h": 0}}
READS["last-heartbeat"] = {"ts": NOW - 18 * MIN, "status": "ok-empty", "reason": "interval", "channel": "telegram",
                           "indicatorType": "ok", "silent": True, "durationMs": 2_140}
READS["commands.list"] = {"commands": [
    {"name": name, "nativeName": name, "textAliases": ["/" + name], "description": description, "category": category,
     "source": "native", "scope": "both", "acceptsArgs": bool(args), "args": args}
    for name, description, category, args in [
        ("help", "Show what you can ask", "status", []),
        ("status", "Show the session's status", "status", []),
        ("new", "Start a new chat", "session", []),
        ("model", "Pick the model for this chat", "session", [{"name": "model", "description": "Model id", "type": "string"}]),
        ("think", "Set how long the model thinks", "session",
         [{"name": "level", "description": "Thinking level", "type": "string",
           "choices": [{"value": level, "label": level} for level in ("off", "low", "medium", "high")]}]),
        ("compact", "Shorten the chat's history", "session", []),
        ("stop", "Stop the run", "session", []),
        ("usage", "Show token use", "status", [])]]}


@read("logs.tail")
def logs_tail(params):
    lines = [
        (40, "info", "gateway", "listening on ws://127.0.0.1:18789"),
        (38, "info", "channels/telegram", "polling started for otto_example_bot"),
        (31, "info", "cron", "heartbeat-main finished in 2140 ms (ok-empty)"),
        (22, "warn", "channels/slack", "socket closed: invalid_auth, retry 5 of 5"),
        (17, "info", "agent/otto", "run started session=agent:otto:main model=claude-sonnet-4"),
        (16, "debug", "tools/exec", "git status (cwd " + HOME + "/code/hq-app) exit 0"),
        (9, "info", "agent/otto", "run finished in 48 s, 12.4k tokens"),
        (4, "error", "plugins/weather", "request to weather.example.com timed out after 10 s"),
        (1, "info", "ws", "client connected hermes-hq (Owner's iPhone)"),
    ]
    return {"file": HOME + "/.openclaw/logs/gateway.log", "cursor": 4096, "size": 4096, "truncated": False, "reset": False,
            "lines": [json.dumps({"time": iso(NOW - age * MIN), "level": level, "subsystem": subsystem, "msg": message,
                                  "0": message, "_meta": {"logLevelName": level.upper(), "name": subsystem,
                                                          "date": iso(NOW - age * MIN)}})
                      for age, level, subsystem, message in lines]}


# ---------------------------------------------------------------------------------------------------------------------
# Live workspace

READS["terminal.list"] = {"sessions": [
    {"id": "term-1", "sessionId": "term-1", "title": "zsh: hq-app", "cwd": HOME + "/code/hq-app", "shell": "/bin/zsh",
     "cols": 120, "rows": 32, "createdAtMs": NOW - 50 * MIN, "lastActivityAtMs": NOW - 2 * MIN, "attached": False,
     "exited": False, "agentId": "otto", "nodeId": "gateway", "pid": 5151},
    {"id": "term-2", "sessionId": "term-2", "title": "npm test", "cwd": HOME + "/code/hq-app", "shell": "/bin/zsh",
     "cols": 100, "rows": 30, "createdAtMs": NOW - 3 * HOUR, "lastActivityAtMs": NOW - 2 * HOUR, "attached": False,
     "exited": True, "exitCode": 0, "agentId": "wren", "nodeId": "gateway"}]}


# The shell's screen so far, replayed on attach (invented commands, stand-in paths). Live `terminal.data` never comes:
# the screen stays as attached, which is all a picture needs.
_TERMINAL_BUFFERS = {
    "term-1": ("\x1b[32mme@mac\x1b[0m:\x1b[34m~/code/hq-app\x1b[0m$ git status --short\r\n"
               " M App/Chat/ChatChrome.swift\r\n"
               "?? notes/release-0.9.90.md\r\n"
               "\x1b[32mme@mac\x1b[0m:\x1b[34m~/code/hq-app\x1b[0m$ npm test -- --silent\r\n"
               "\r\n  1,200 passing (11s)\r\n\r\n"
               "\x1b[32mme@mac\x1b[0m:\x1b[34m~/code/hq-app\x1b[0m$ "),
    "term-2": ("\x1b[32mme@mac\x1b[0m:\x1b[34m~/code/hq-app\x1b[0m$ npm test\r\n"
               "\r\n  1,200 passing (12s)\r\n\r\n[process exited with code 0]\r\n"),
}


@read("terminal.attach")
def terminal_attach(params):
    sid = params.get("sessionId") or "term-1"
    row = next((s for s in READS["terminal.list"]["sessions"] if s["sessionId"] == sid), None)
    buffer = _TERMINAL_BUFFERS.get(sid, "")
    return {"ok": True, "sessionId": sid, "title": row["title"] if row else sid, "shell": "/bin/zsh",
            "cwd": row["cwd"] if row else HOME, "seq": len(buffer.encode("utf-16-le")) // 2, "buffer": buffer}


WRITES.update({"terminal.input", "terminal.resize", "terminal.close"})

@read("browser.request")
def browser_request(params):
    path = params.get("path", "/")
    if path.startswith("/tabs"):
        return {"running": True, "tabs": [
            {"targetId": "tab-1", "title": "Example Domain", "url": "https://example.com/", "type": "page"},
            {"targetId": "tab-2", "title": "Venue booking", "url": "https://example.com/venues", "type": "page"}]}
    if path.startswith("/profiles"):
        return {"profiles": [{"name": "openclaw", "running": True, "cdpPort": 18800, "tabCount": 2, "isDefault": True,
                              "color": "#FF4500"}]}
    return {"enabled": True, "profile": "openclaw", "driver": "openclaw", "engine": "chromium", "sessionScope": "browser",
            "transport": "cdp", "running": True, "cdpReady": True, "cdpHttp": True, "pageReady": True, "pid": 6161,
            "cdpPort": 18800, "cdpUrl": "http://127.0.0.1:18800", "chosenBrowser": "chrome", "detectedBrowser": "chrome",
            "detectedExecutablePath": "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", "detectError": None,
            "userDataDir": HOME + "/.openclaw/browser/openclaw", "color": "#FF4500", "headless": False,
            "headlessSource": "default", "noSandbox": False, "executablePath": None, "attachOnly": False}


ENVIRONMENTS = [
    {"id": "gateway", "type": "local", "label": "This gateway", "status": "available", "platform": "darwin",
     "sessionHost": True, "trust": "persistent", "capabilities": ["exec", "browser", "desktop", "files"], "desktop": True,
     "lastConnectedAtMs": NOW - 5 * HOUR, "lastSeenAtMs": NOW - 20_000, "lastSeenReason": "connect"},
    {"id": "node:studio-mini", "type": "node", "label": "Studio mini", "status": "available", "platform": "linux",
     "sessionHost": True, "trust": "persistent", "capabilities": ["exec", "files"], "desktop": False,
     "lastConnectedAtMs": NOW - 2 * DAY, "lastSeenAtMs": NOW - 40_000, "lastSeenReason": "connect"},
    {"id": "cloud:review-1", "type": "cloud", "label": "review-1", "status": "running", "platform": "linux",
     "sessionHost": True, "trust": "ephemeral", "capabilities": ["exec", "browser", "files"], "desktop": True,
     "profileId": "review", "profile": "review", "provider": "crabbox", "region": "eu-west", "size": "medium",
     "createdAtMs": NOW - 2 * HOUR, "lastSeenAtMs": NOW - MIN, "attachedSessions": 1, "sessionCount": 1,
     "repository": "example/hq-app", "branch": "feat/release-notes", "expiresAtMs": NOW + 6 * HOUR},
    {"id": "cloud:build-2", "type": "cloud", "label": "build-2", "status": "prepared", "platform": "linux",
     "sessionHost": True, "trust": "ephemeral", "capabilities": ["exec", "files"], "desktop": False,
     "profileId": "build", "profile": "build", "provider": "crabbox", "region": "us-east", "size": "large",
     "createdAtMs": NOW - DAY, "lastSeenAtMs": NOW - 3 * HOUR, "attachedSessions": 0, "sessionCount": 0,
     "repository": "example/hq-app", "branch": "main"},
    {"id": "cloud:idle-3", "type": "cloud", "label": "idle-3", "status": "stopped", "platform": "linux",
     "sessionHost": True, "trust": "ephemeral", "capabilities": ["exec"], "desktop": False, "profileId": "review",
     "profile": "review", "provider": "crabbox", "region": "eu-west", "size": "small", "createdAtMs": NOW - 4 * DAY,
     "lastSeenAtMs": NOW - 2 * DAY, "attachedSessions": 0, "sessionCount": 0},
]
READS["environments.list"] = {
    "environments": ENVIRONMENTS,
    "profiles": [{"id": "review", "label": "Review", "provider": "crabbox", "size": "medium", "region": "eu-west",
                  "repositories": ["example/hq-app"], "desktop": True, "idleTimeoutMinutes": 60},
                 {"id": "build", "label": "Build", "provider": "crabbox", "size": "large", "region": "us-east",
                  "repositories": ["example/hq-app", "example/site"], "desktop": False, "idleTimeoutMinutes": 30}],
    "pool": {"enabled": True, "min": 1, "max": 4, "warm": 1, "retentionHours": 24},
    "desktopSetup": {"available": True, "enabled": True}}
READS["crabbox.images.list"] = {"images": [
    {"id": "img-3", "label": "review 2026-12-06", "profileId": "review", "createdAtMs": NOW - 2 * DAY, "sizeBytes": 6 * 2 ** 30,
     "pinned": True, "current": True, "status": "ready"},
    {"id": "img-2", "label": "review 2026-11-29", "profileId": "review", "createdAtMs": NOW - 9 * DAY, "sizeBytes": 6 * 2 ** 30,
     "pinned": False, "current": False, "status": "ready"},
    {"id": "img-1", "label": "build 2026-11-20", "profileId": "build", "createdAtMs": NOW - 18 * DAY, "sizeBytes": 9 * 2 ** 30,
     "pinned": False, "current": True, "status": "ready"}]}
READS["computer.status"] = {"configured": True, "available": True, "error": None, "display": {"width": 1440, "height": 900},
                            "provider": "host-desktop"}
READS["process.list"] = {"processes": []}

# ---------------------------------------------------------------------------------------------------------------------
# Activity, dashboards, usage, jobs


def _audit(i, bot, kind, action, status, age, tool=None, summary=None):
    row = {"schemaVersion": 1, "sequence": 9000 - i, "eventId": f"0000{i:04d}-aaaa-4bbb-8ccc-dddddddddddd",
           "sourceSequence": 400 - i, "occurredAt": NOW - age, "redaction": "metadata_only", "agentId": bot,
           "sessionKey": f"agent:{bot}:main", "sessionId": f"1111{i:04d}-aaaa-4bbb-8ccc-dddddddddddd",
           "runId": f"2222{i // 3:04d}-aaaa-4bbb-8ccc-dddddddddddd", "kind": kind, "action": action, "status": status,
           "eventType": kind, "actor": {"type": "agent", "id": bot}}
    if tool:
        row.update({"toolCallId": f"call-{i}", "toolName": tool})
    if summary:
        row["summary"] = summary
    return row


AUDIT = [
    _audit(0, "otto", "agent_run", "run.started", "running", 40_000, summary="Morning brief"),
    _audit(1, "otto", "tool_call", "tool.completed", "succeeded", 2 * MIN, "exec"),
    _audit(2, "otto", "tool_call", "tool.completed", "succeeded", 3 * MIN, "read"),
    _audit(3, "wren", "agent_run", "run.completed", "succeeded", 14 * MIN, summary="Review pull request 42"),
    _audit(4, "wren", "tool_call", "tool.completed", "failed", 15 * MIN, "web_fetch"),
    _audit(5, "ivy", "approval", "approval.resolved", "succeeded", 31 * MIN, summary="Read the shared calendar"),
    _audit(6, "ivy", "agent_run", "run.completed", "succeeded", 50 * MIN, summary="Reading list for Friday"),
    _audit(7, "juno", "agent_run", "run.completed", "failed", 2 * HOUR, summary="Weekly usage report"),
    _audit(8, "herald", "message", "message.sent", "succeeded", 3 * HOUR, summary="Morning brief posted to Telegram"),
    _audit(9, "otto", "tool_call", "tool.completed", "succeeded", 4 * HOUR, "edit"),
    _audit(10, "otto", "agent_run", "run.completed", "succeeded", 4 * HOUR, summary="Tidy the release notes"),
    _audit(11, "herald", "agent_run", "run.completed", "succeeded", 14 * HOUR, summary="Evening digest"),
]
READS["audit.activity.list"] = {"events": AUDIT, "nextCursor": None}
READS["audit.list"] = {"events": AUDIT, "nextCursor": None}
READS["taskSuggestions.list"] = {"suggestions": [
    {"id": "sug-1", "title": "Reply to the venue about Thursday", "summary": "They asked for a headcount by noon.",
     "agentId": "otto", "sessionKey": "agent:otto:main", "createdAtMs": NOW - 20 * MIN, "source": "inbox", "status": "open"},
    {"id": "sug-2", "title": "Renew the domain example.com", "summary": "It lapses in 9 days.", "agentId": "juno",
     "sessionKey": "agent:juno:main", "createdAtMs": NOW - 5 * HOUR, "source": "calendar", "status": "open"}]}


def _widget(tab, name, title, *, blocks=None, kind="session:report", props=None, position=0, width=12):
    return {"name": name, "tabId": tab, "title": title, "contentKind": "plugin", "contentOwner": "plugin",
            "heightMode": "fixed", "pluginKind": kind, "sizeW": width, "sizeH": 4, "position": position,
            "grantState": "none", "revision": 2, "instanceId": hexid("widget-" + name, 32),
            "props": {"blocks": blocks} if blocks is not None else (props or {})}


def _dashboard(tabs, widgets):
    # OpenClaw orders widget rows by tab id, not the visible tab order.
    return {"revision": 7,
            "tabs": [{"tabId": tab, "title": title, "position": i, "chatDock": "right"}
                     for i, (tab, title) in enumerate(tabs)],
            "widgets": sorted(widgets, key=lambda w: (w["tabId"], w["position"]))}


DASHBOARDS = {
    "agent:otto:hq-demo1": _dashboard(
        [("overview", "Overview"), ("checks", "Checks"), ("progress", "Progress")],
        [_widget("overview", "release", "Release readiness", width=6, blocks=[
            {"type": "metrics", "items": [
                {"label": "Checks passed", "value": "18 of 20", "detail": "Two reviews left"},
                {"label": "Regressions", "value": "0", "detail": "Since the last build"}]},
            {"type": "text", "text": "Test the sign-in flow and review the release notes."}]),
         _widget("overview", "trend", "Build history", width=6, position=1, blocks=[
             {"type": "chart", "style": "line", "title": "Passing checks",
              "points": [{"label": day, "value": value} for day, value in
                         [("Mon", 9), ("Tue", 13), ("Wed", 12), ("Thu", 16), ("Fri", 18)]]}]),
         _widget("checks", "reviews", "Final reviews", blocks=[
             {"type": "table", "columns": ["Check", "Reviewer", "Status"],
              "rows": [["Sign-in flow", "Wren", "In review"], ["Release notes", "Ivy", "Queued"]]},
             {"type": "links", "title": "Reference", "items": [
                 {"label": "Review guide", "url": "https://example.com/guide", "detail": "Testing instructions"}]}]),
         _widget("progress", "status", "Task progress", kind="session:progress")]),
    "agent:wren:cron:nightly": _dashboard(
        [("audit", "Audit"), ("resources", "Resources")],
        [_widget("audit", "diff", "Open issues", blocks=[
            {"type": "chart", "title": "Daily change", "style": "bar",
             "points": [{"label": day, "value": value} for day, value in
                        [("Mon", 3), ("Tue", -4), ("Wed", 0), ("Thu", 1), ("Fri", -2)]]}]),
         _widget("resources", "docs", "Audit handbook", kind="session:website", props={"url": "https://example.com/audit"})]),
    "agent:wren:hq-old-review": _dashboard(
        [("review", "Review")],
        [_widget("review", "summary", "Review complete", blocks=[
            {"type": "text", "text": "Both reviewers approved the changes."}])]),
}


def dashboard_row(row, params):
    agent = row["agentId"]
    result = {**row, "createdActor": {"type": "agent", "id": agent, "label": agent.title()}}
    if result["kind"] == "cron":
        result.update({"kind": "direct", "classification": "cron"})
    if params.get("rowMode") == "compact":
        result["rowMode"] = "compact"
    return result


@read("board.get")
def board_get(params):
    key = params.get("sessionKey", "agent:otto:main")
    return {"sessionKey": key, **DASHBOARDS.get(key, {"revision": 0, "tabs": [], "widgets": []})}


@read("progressCard.get")
def progress_card_get(params):
    key = params.get("sessionKey")
    if key != "agent:otto:hq-demo1":
        return {"card": None}
    return {"card": {"sessionKey": key, "revision": 3, "updatedAt": NOW - MIN,
                     "markdown": "Finish the two reviews before publishing.",
                     "steps": [{"step": "Build the app", "status": "completed"},
                               {"step": "Review the changes", "status": "in_progress"},
                               {"step": "Publish the update", "status": "pending"}]}}


READS["dashboards.list"] = {"dashboards": []}
MODELS_USED = [("anthropic", "claude-sonnet-4", 13_900_000, 21.40, 310), ("openai", "gpt-5", 6_800_000, 11.10, 122),
               ("anthropic", "claude-haiku-4", 3_200_000, 2.90, 201), ("openai", "gpt-5-mini", 900_000, 2.80, 44)]


def _totals(tokens, cost):
    return {"input": int(tokens * 0.18), "output": int(tokens * 0.07), "cacheRead": int(tokens * 0.68),
            "cacheWrite": int(tokens * 0.07), "totalTokens": int(tokens), "totalCost": round(cost, 2),
            "inputCost": round(cost * 0.31, 2), "outputCost": round(cost * 0.42, 2), "cacheReadCost": round(cost * 0.17, 2),
            "cacheWriteCost": round(cost * 0.10, 2), "missingCostEntries": 0}


def _daily(days):
    rows = []
    for offset in range(days - 1, -1, -1):
        weight = 0.35 + ((offset * 7) % 11) / 10.0
        if offset % 7 in (5, 6):
            weight *= 0.3
        rows.append({"date": day(offset), **_totals(820_000 * weight, 1.27 * weight)})
    return rows


@read("usage.cost")
def usage_cost(params):
    days = int(params.get("days") or 30)
    daily = _daily(days)
    return {"updatedAt": NOW - MIN, "days": days, "daily": daily,
            "totals": _totals(sum(row["totalTokens"] for row in daily), sum(row["totalCost"] for row in daily)),
            "cacheStatus": {"status": "fresh", "cachedFiles": 62, "pendingFiles": 0, "staleFiles": 0}}


def _usage_session(i, bot, label, channel, provider, model, tokens, cost, age, messages):
    return {"key": f"agent:{bot}:{'main' if i < 5 else 'hq-%d' % i}", "label": label, "sessionId": f"3333{i:04d}-aaaa-4bbb-8ccc-dddddddddddd",
            "scope": "instance", "updatedAt": NOW - age, "agentId": bot, "creatorKey": "human:me", "chatType": "direct",
            "modelProvider": provider, "model": model, "channel": channel, "computing": False,
            "createdActor": {"type": "human", "id": "me"},
            "origin": {"provider": channel, "surface": channel, "chatType": "direct", "label": label},
            "usage": {**_totals(tokens, cost), "firstActivity": NOW - age - 3 * DAY, "lastActivity": NOW - age,
                      "durationMs": 42 * MIN, "activityDates": [day(0), day(1), day(3)],
                      "messageCounts": {"total": messages, "user": messages // 3, "assistant": messages // 3,
                                        "toolCalls": messages // 4, "toolResults": messages // 4, "errors": i % 3},
                      "toolUsage": {"totalCalls": messages // 4, "uniqueTools": 4,
                                    "tools": [{"name": "exec", "count": messages // 8}, {"name": "read", "count": messages // 10}]},
                      "modelUsage": [{"provider": provider, "model": model, "count": messages // 3, "totals": _totals(tokens, cost)}],
                      "latency": {"count": messages // 3, "avgMs": 4200, "p95Ms": 11800, "minMs": 900, "maxMs": 16400}}}


@read("sessions.usage")
def sessions_usage(params):
    daily = _daily(30)
    total_tokens = sum(row["totalTokens"] for row in daily)
    total_cost = sum(row["totalCost"] for row in daily)
    sessions = [
        _usage_session(0, "otto", "Main", "webchat", "anthropic", "claude-sonnet-4", 9_400_000, 14.20, 2 * MIN, 420),
        _usage_session(1, "wren", "Main", "webchat", "openai", "gpt-5", 5_100_000, 8.30, 3 * HOUR, 188),
        _usage_session(2, "ivy", "Main", "telegram", "anthropic", "claude-sonnet-4", 3_300_000, 5.40, 38 * HOUR, 96),
        _usage_session(3, "herald", "Morning brief", "cron", "anthropic", "claude-haiku-4", 2_400_000, 2.10, 14 * HOUR, 240),
        _usage_session(4, "juno", "Weekly usage report", "cron", "openai", "gpt-5-mini", 900_000, 2.80, 2 * DAY, 44),
        _usage_session(5, "otto", "Lisbon trip plan", "webchat", "anthropic", "claude-sonnet-4", 1_900_000, 3.10, 5 * HOUR, 61),
        _usage_session(6, "otto", "Release checklist", "webchat", "openai", "gpt-5", 1_700_000, 2.80, DAY, 52),
    ]
    by_agent = [("otto", 0.52), ("wren", 0.21), ("ivy", 0.13), ("herald", 0.10), ("juno", 0.04)]
    by_channel = [("webchat", 0.71), ("telegram", 0.13), ("cron", 0.14), ("whatsapp", 0.02)]
    return {
        "updatedAt": NOW - MIN, "startDate": day(29), "endDate": day(0), "sessions": sessions,
        "totals": _totals(total_tokens, total_cost),
        "aggregates": {
            "sessionCount": 62,
            "messages": {"total": 2_840, "user": 910, "assistant": 930, "toolCalls": 512, "toolResults": 488, "errors": 21},
            "tools": {"totalCalls": 512, "uniqueTools": 9,
                      "tools": [{"name": name, "count": count} for name, count in
                                [("exec", 188), ("read", 121), ("edit", 74), ("web_search", 52), ("web_fetch", 41),
                                 ("browser", 22), ("cron", 14)]]},
            "byModel": [{"provider": provider, "model": model, "count": count, "totals": _totals(tokens, cost)}
                        for provider, model, tokens, cost, count in MODELS_USED],
            "byProvider": [{"provider": "anthropic", "count": 511, "totals": _totals(17_100_000, 24.30)},
                           {"provider": "openai", "count": 166, "totals": _totals(7_700_000, 13.90)}],
            "byAgent": [{"agentId": bot, "totals": _totals(total_tokens * share, total_cost * share)} for bot, share in by_agent],
            "byChannel": [{"channel": channel, "totals": _totals(total_tokens * share, total_cost * share)}
                          for channel, share in by_channel],
            "byCreator": [{"key": "human:me", "actor": {"type": "human", "id": "me"}, "sessionCount": 48,
                           "totals": _totals(total_tokens * 0.86, total_cost * 0.86)},
                          {"key": "system:cron", "actor": {"type": "system", "id": "cron"}, "sessionCount": 14,
                           "totals": _totals(total_tokens * 0.14, total_cost * 0.14)}],
            "latency": {"count": 930, "avgMs": 4200, "p95Ms": 11800, "minMs": 700, "maxMs": 31000},
            "dailyLatency": [{"date": row["date"], "count": 30, "avgMs": 4000 + i * 20, "p95Ms": 11000, "minMs": 800,
                              "maxMs": 20000} for i, row in enumerate(daily)],
            "modelDaily": [{"date": row["date"], "provider": "anthropic", "model": "claude-sonnet-4",
                            "tokens": int(row["totalTokens"] * 0.6), "cost": round(row["totalCost"] * 0.6, 2), "count": 12}
                           for row in daily],
            "costDaily": [{"date": row["date"], "totalCost": row["totalCost"]} for row in daily],
            "daily": [{"date": row["date"], "tokens": row["totalTokens"], "cost": row["totalCost"], "messages": 90,
                       "toolCalls": 17, "errors": 1, **{k: row[k] for k in ("input", "output", "cacheRead", "cacheWrite")}}
                      for row in daily]},
        "creatorOptions": [{"key": "human:me", "actor": {"type": "human", "id": "me"}},
                           {"key": "system:cron", "actor": {"type": "system", "id": "cron"}}],
        "cacheStatus": {"status": "fresh", "cachedFiles": 62, "pendingFiles": 0, "staleFiles": 0}}


def _job(job, name, bot, schedule, description, next_in, last_ago, last_status, enabled=True, errors=0):
    state = {"nextRunAtMs": NOW + next_in if enabled else None, "lastRunAtMs": NOW - last_ago, "lastRunStatus": last_status,
             "lastStatus": last_status, "lastDurationMs": 48_000, "lastDeliveryStatus": "delivered" if last_status == "ok" else "not-delivered",
             "consecutiveErrors": errors, "consecutiveSkipped": 0}
    if last_status == "error":
        state["lastError"] = "Timed out while reading the calendar."
    return {"id": job, "name": name, "displayName": name, "agentId": bot, "effectiveAgentId": bot, "enabled": enabled,
            "description": description, "createdAtMs": NOW - 40 * DAY, "updatedAtMs": NOW - 2 * DAY, "schedule": schedule,
            "sessionTarget": "isolated", "wakeMode": "now",
            "payload": {"kind": "agentTurn", "message": description, "model": "anthropic/claude-haiku-4", "thinking": "low",
                        "timeoutSeconds": 300},
            "delivery": {"mode": "announce", "channel": "telegram", "to": "5550101", "bestEffort": True},
            "state": state, **{k: v for k, v in state.items() if k in ("nextRunAtMs", "lastRunAtMs", "lastRunStatus", "lastDeliveryStatus")},
            "scheduledToolPolicy": {"version": 1, "mode": "trusted"}, "lastDelivered": last_status == "ok"}


JOBS = [
    _job("cron-brief", "Morning brief", "otto", {"kind": "cron", "expr": "0 7 * * *", "tz": "Europe/Lisbon"},
         "Summarize mail, calendar and open tasks for the day", 9 * HOUR, 14 * HOUR, "ok"),
    _job("cron-triage", "Inbox triage", "wren", {"kind": "every", "everyMs": 2 * HOUR, "anchorMs": NOW - 40 * DAY},
         "Sort new mail and flag anything that needs a reply", 12 * MIN, 108 * MIN, "ok"),
    _job("cron-usage", "Weekly usage report", "juno", {"kind": "cron", "expr": "0 9 * * 1"},
         "Post the week's token and cost totals to the main timeline", 5 * DAY, 2 * DAY, "error", errors=2),
    _job("cron-audit", "Nightly Audit", "wren", {"kind": "cron", "expr": "0 3 * * *"},
         "Check the repositories for failing checks and stale branches", 5 * HOUR, 19 * HOUR, "ok"),
    _job("cron-reading", "Friday reading list", "ivy", {"kind": "cron", "expr": "0 16 * * 5"},
         "Collect the week's saved links into one note", 3 * DAY, 4 * DAY, "ok", enabled=False),
]
READS["cron.list"] = {"jobs": JOBS, "total": len(JOBS), "offset": 0, "limit": 200, "hasMore": False, "nextOffset": None,
                      "deliveryPreviews": {job["id"]: {"label": "Telegram", "detail": "Me"} for job in JOBS}}
READS["cron.status"] = {"enabled": True, "triggersEnabled": True, "storePath": HOME + "/.openclaw/cron/jobs.sqlite",
                        "storage": "sqlite", "jobs": len(JOBS), "nextWakeAtMs": NOW + 12 * MIN}


@read("cron.get")
def cron_get(params):
    wanted = params.get("id") or params.get("jobId")
    job = next((job for job in JOBS if job["id"] == wanted), JOBS[0])
    return {"job": job, **job}


@read("cron.runs")
def cron_runs(params):
    wanted = params.get("id") or params.get("jobId") or JOBS[0]["id"]
    job = next((job for job in JOBS if job["id"] == wanted), JOBS[0])
    notes = [("ok", "3 new mails need a reply, 2 meetings today, 1 task overdue. Posted to the main chat.", 48, 12_400),
             ("ok", "Quiet inbox. One meeting moved to Thursday. No overdue tasks.", 52, 13_100),
             ("error", None, 90, 4_200),
             ("ok", "5 new mails, none urgent. The venue confirmed Thursday.", 44, 11_800),
             ("skipped", None, 0, 0),
             ("ok", "Nothing new since yesterday.", 31, 8_900)]
    entries = []
    for i, (status, summary, seconds, tokens) in enumerate(notes):
        at = NOW - 14 * HOUR - i * DAY
        entry = {"ts": at + seconds * 1000, "jobId": job["id"], "jobName": job["name"], "action": "finished",
                 "status": status, "runAtMs": at, "durationMs": seconds * 1000, "nextRunAtMs": at + DAY,
                 "sessionId": f"4444{i:04d}-aaaa-4bbb-8ccc-dddddddddddd", "sessionKey": f"agent:{job['agentId']}:cron:{job['id']}:run:{i}",
                 "model": "claude-haiku-4", "provider": "anthropic", "agentId": job["agentId"],
                 "usage": {"input_tokens": int(tokens * 0.8), "output_tokens": int(tokens * 0.2), "total_tokens": tokens},
                 "deliveryStatus": "delivered" if status == "ok" else "not-delivered", "delivered": status == "ok"}
        if summary:
            entry["summary"] = summary
        if status == "error":
            entry["error"] = "Timed out while reading the calendar. No summary was posted."
        if status == "skipped":
            entry["error"] = "The gateway was restarting."
        entries.append(entry)
    return {"entries": entries, "runs": entries, "total": len(entries), "offset": 0, "limit": 20, "hasMore": False,
            "nextOffset": None}


# ---------------------------------------------------------------------------------------------------------------------
# Session tools

PATCH = ("diff --git a/docs/release-notes.md b/docs/release-notes.md\n--- a/docs/release-notes.md\n"
         "+++ b/docs/release-notes.md\n@@ -1,6 +1,7 @@\n # Release notes\n \n-This release has a lot of changes.\n"
         "+Faster launch and a calmer Sessions list.\n+The Mac download is on the website.\n \n ## Fixed\n")


@read("sessions.diff")
def sessions_diff(params):
    return {"sessionKey": params.get("sessionKey"), "root": HOME + "/code/hq-app", "branch": "feat/release-notes",
            "baseRef": "main", "additions": 42, "deletions": 9, "truncated": False,
            "files": [{"path": "docs/release-notes.md", "status": "modified", "additions": 18, "deletions": 6,
                       "untracked": False, "binary": False, "patch": PATCH},
                      {"path": "docs/whats-new.md", "status": "added", "additions": 21, "deletions": 0, "untracked": True,
                       "binary": False, "patch": "@@ -0,0 +1,3 @@\n+# What's new\n+\n+- Faster launch\n"},
                      {"path": "scripts/notes.sh", "status": "modified", "additions": 3, "deletions": 3, "untracked": False,
                       "binary": False, "patch": "@@ -4,3 +4,3 @@\n-OUT=build\n+OUT=dist\n"}],
            "commits": [{"sha": "a1b2c3d", "subject": "Shorten the intro", "author": "Wren", "date": iso(NOW - 2 * HOUR)},
                        {"sha": "d4e5f6a", "subject": "Add the Mac download line", "author": "Wren", "date": iso(NOW - 3 * HOUR)}]}


READS["sessions.github.options"] = {"personal": {"source": "personal", "accountId": 1001, "login": "me-example"},
                                    "shared": {"source": "system-detected", "accountId": 1001, "login": "me-example"},
                                    "pendingPersonal": None, "latestShared": None}
READS["sessions.github.status"] = {"configured": True, "repository": "example/hq-app", "branch": "feat/release-notes",
                                   "pullRequest": None, "ahead": 2, "behind": 0}


@read("sessions.files.list")
def sessions_files_list(params):
    root = HOME + "/code/hq-app"
    return {"sessionKey": params.get("sessionKey"), "root": root, "gitCheckout": True,
            "files": [{"path": root + "/docs/release-notes.md", "name": "release-notes.md", "kind": "modified",
                       "workspacePath": "docs/release-notes.md", "missing": False, "size": 4_812, "updatedAtMs": NOW - 2 * MIN},
                      {"path": root + "/docs/whats-new.md", "name": "whats-new.md", "kind": "created",
                       "workspacePath": "docs/whats-new.md", "missing": False, "size": 612, "updatedAtMs": NOW - 14 * MIN},
                      {"path": root + "/README.md", "name": "README.md", "kind": "read", "workspacePath": "README.md",
                       "missing": False, "size": 2_204, "updatedAtMs": NOW - 9 * DAY}],
            "browser": {"path": "", "entries": [
                {"path": "docs", "name": "docs", "kind": "directory", "updatedAtMs": NOW - 2 * MIN},
                {"path": "scripts", "name": "scripts", "kind": "directory", "updatedAtMs": NOW - 3 * HOUR},
                {"path": "README.md", "name": "README.md", "kind": "file", "size": 2_204, "updatedAtMs": NOW - 9 * DAY,
                 "sessionKind": "read"},
                {"path": "package.json", "name": "package.json", "kind": "file", "size": 1_102, "updatedAtMs": NOW - 20 * DAY}]}}


READS["sessions.companion.state"] = {"exchanges": [
    {"id": "ex-1", "question": "What changed in the intro?", "answer": "It went from five sentences to two and lost the last bullet.",
     "createdAtMs": NOW - 20 * MIN, "askedAtMs": NOW - 20 * MIN, "answeredAtMs": NOW - 20 * MIN + 4_000, "status": "done"},
    {"id": "ex-2", "question": "Is the Mac download mentioned?", "answer": "Yes, in the second line of the notes.",
     "createdAtMs": NOW - 6 * MIN, "askedAtMs": NOW - 6 * MIN, "answeredAtMs": NOW - 6 * MIN + 3_000, "status": "done"}]}
READS["sessions.branches.list"] = {"branches": [
    {"leafEntryId": "leaf-main", "headline": "Main path", "messageCount": 18, "updatedAt": iso(NOW - 2 * MIN), "active": True},
    {"leafEntryId": "leaf-short", "headline": "Shorter intro", "messageCount": 11, "updatedAt": iso(NOW - HOUR), "active": False},
    {"leafEntryId": "leaf-untitled", "headline": "", "messageCount": 6, "updatedAt": iso(NOW - DAY), "active": False}]}
READS["sessions.storage.status"] = {
    "agents": [{"agentId": bot, "storePath": f"{HOME}/.openclaw/agents/{bot}/sessions/sessions.sqlite", "hotTranscripts": hot,
                "coldTranscripts": cold, "embeddedArchiveBytes": 0, "databaseBytes": size * 2 ** 20, "walBytes": 2 ** 20,
                "archiveBytes": cold * 300_000}
               for bot, hot, cold, size in (("otto", 42, 118, 38), ("wren", 17, 40, 12), ("ivy", 9, 12, 6))],
    "maintenance": {"running": False, "lastStartedAt": NOW - DAY, "lastCompletedAt": NOW - DAY + 40_000, "lastError": None,
                    "archivedTranscripts": 6, "externalizedTranscripts": 2}}

# ---------------------------------------------------------------------------------------------------------------------
# Skills, skill workshop, plugins, MCP, channels


def _skill(name, description, emoji, source, disabled=False, eligible=True, missing_bins=(), always=False):
    return {"name": name, "description": description, "source": source, "bundled": source == "openclaw-bundled",
            "filePath": f"{HOME}/.openclaw/skills/{name}/SKILL.md", "baseDir": f"{HOME}/.openclaw/skills/{name}",
            "skillKey": name, "always": always, "disabled": disabled, "blockedByAllowlist": False, "eligible": eligible,
            "emoji": emoji, "homepage": "https://example.com/skills/" + name,
            "missing": {"bins": list(missing_bins), "anyBins": [], "env": [], "config": [], "os": []},
            "configChecks": [], "blockedByAgentFilter": False, "platformIncompatible": False,
            "modelVisible": eligible and not disabled, "userInvocable": True, "commandVisible": eligible and not disabled,
            "requirements": {"bins": list(missing_bins), "anyBins": [], "env": [], "config": [], "os": []},
            "install": [{"id": "brew", "kind": "brew", "label": "Install " + missing_bins[0] + " (brew)", "bins": list(missing_bins)}]
            if missing_bins else []}


SKILLS = [
    _skill("git-helper", "Stage, commit and tidy branches the careful way.", "🌿", "openclaw-bundled", always=True),
    _skill("weather", "Forecasts and rain alerts for a place.", "🌦", "openclaw-bundled"),
    _skill("release-notes", "Turn merged changes into plain release notes.", "📝", "openclaw-workspace"),
    _skill("meeting-minutes", "Summaries and action items from a transcript.", "🗒", "openclaw-managed"),
    _skill("trip-planner", "Day plans, travel times and bookings to make.", "🧭", "openclaw-managed"),
    _skill("pdf-tools", "Read, split and merge PDF files.", "📄", "openclaw-bundled", eligible=False, missing_bins=("qpdf",)),
    _skill("image-resize", "Resize and convert pictures.", "🖼", "openclaw-bundled", disabled=True),
    _skill("spreadsheet", "Read and write spreadsheet files.", "📊", "openclaw-bundled"),
]
READS["skills.status"] = {"workspaceDir": WORKSPACE + "/otto", "managedSkillsDir": HOME + "/.openclaw/skills",
                          "agentId": "otto", "skills": SKILLS}
READS["skills.securityVerdicts"] = {"schema": "openclaw.skills.security-verdicts.v1", "items": [
    {"skillKey": "trip-planner", "name": "trip-planner", "verdict": "review", "severity": "medium",
     "summary": "Opens web pages you have not listed.", "scannedAtMs": NOW - DAY},
    {"skillKey": "release-notes", "name": "release-notes", "verdict": "clean", "severity": "none", "summary": "No findings.",
     "scannedAtMs": NOW - DAY}]}
READS["skills.curator.status"] = {"lastAttemptAtMs": NOW - 3 * HOUR, "lastSuccessAtMs": NOW - 3 * HOUR, "lastError": None,
                                  "collectionReview": {}, "experienceReview": {},
                                  "counts": {"active": 6, "stale": 1, "archived": 1},
                                  "skills": [{"name": "meeting-minutes", "skillKey": "meeting-minutes", "state": "stale",
                                              "lastUsedAtMs": NOW - 45 * DAY, "useCount": 2}],
                                  "overlaps": [{"skills": ["release-notes", "git-helper"], "reason": "Both write commit summaries."}]}
READS["skills.library.list"] = {"entries": [
    {"id": "lib-notes", "name": "release-notes", "skillKey": "release-notes", "description": "Turn merged changes into plain release notes.",
     "scope": "workspace", "active": True, "updatedAtMs": NOW - 2 * DAY, "version": 3},
    {"id": "lib-minutes", "name": "meeting-minutes", "skillKey": "meeting-minutes",
     "description": "Summaries and action items from a transcript.", "scope": "user", "active": True,
     "updatedAtMs": NOW - 9 * DAY, "version": 1},
    {"id": "lib-trip", "name": "trip-planner", "skillKey": "trip-planner", "description": "Day plans, travel times and bookings to make.",
     "scope": "user", "active": False, "updatedAtMs": NOW - 20 * DAY, "version": 2}],
    "profileId": None, "multipleProfiles": False, "defaultTarget": "workspace", "canManageWorkspace": True,
    "defaultSelectionLimit": 24}
READS["tools.catalog"] = {"agentId": "otto",
                          "profiles": [{"id": "minimal", "label": "Minimal"}, {"id": "coding", "label": "Coding"},
                                       {"id": "messaging", "label": "Messaging"}, {"id": "full", "label": "Full"}],
                          "groups": [
                              {"id": "fs", "label": "Files", "source": "core", "tools": [
                                  {"id": tool, "label": tool, "description": words, "source": "core", "defaultProfiles": ["coding", "full"]}
                                  for tool, words in (("read", "Read a file"), ("write", "Write a file"), ("edit", "Change part of a file"),
                                                      ("ls", "List a folder"))]},
                              {"id": "runtime", "label": "Runtime", "source": "core", "tools": [
                                  {"id": "exec", "label": "exec", "description": "Run a command", "source": "core",
                                   "defaultProfiles": ["coding", "full"]},
                                  {"id": "process", "label": "process", "description": "Manage background commands", "source": "core",
                                   "defaultProfiles": ["coding", "full"]}]},
                              {"id": "web", "label": "Web", "source": "core", "tools": [
                                  {"id": "web_search", "label": "web_search", "description": "Search the web", "source": "core",
                                   "defaultProfiles": ["full"]},
                                  {"id": "web_fetch", "label": "web_fetch", "description": "Read a web page", "source": "core",
                                   "defaultProfiles": ["full"]}]},
                              {"id": "plugin:workboard", "label": "Workboard", "source": "plugin", "pluginId": "workboard", "tools": [
                                  {"id": "workboard_card", "label": "workboard_card", "description": "Create or move a card",
                                   "source": "plugin", "pluginId": "workboard", "defaultProfiles": ["full"]}]}]}
READS["tools.effective"] = {"agentId": "otto", "sessionKey": "agent:otto:main", "profile": "coding", "groups": [
    {"id": "fs", "label": "Files", "source": "core", "tools": [
        {"id": tool, "label": tool, "description": words, "source": "core", "rawDescription": words}
        for tool, words in (("read", "Read a file"), ("write", "Write a file"), ("edit", "Change part of a file"))]},
    {"id": "runtime", "label": "Runtime", "source": "core", "tools": [
        {"id": "exec", "label": "exec", "description": "Run a command", "source": "core", "rawDescription": "Run a command"}]}]}
PROPOSALS = [
    {"id": "prop-standup", "kind": "create", "status": "pending", "title": "Daily stand-up notes",
     "description": "Collect yesterday's runs into three lines per bot.", "skillName": "standup-notes", "skillKey": "standup-notes",
     "createdAt": iso(NOW - 3 * HOUR), "updatedAt": iso(NOW - 3 * HOUR), "scanState": "clean", "revisionHash": hexid("prop-1"),
     "agentId": "otto", "evidenceCount": 4},
    {"id": "prop-notes", "kind": "update", "status": "pending", "title": "Release notes: add a Fixed section",
     "description": "The last four runs added a Fixed list by hand.", "skillName": "release-notes", "skillKey": "release-notes",
     "createdAt": iso(NOW - DAY), "updatedAt": iso(NOW - 20 * HOUR), "scanState": "clean", "revisionHash": hexid("prop-2"),
     "agentId": "wren", "evidenceCount": 4},
    {"id": "prop-venue", "kind": "create", "status": "applied", "title": "Venue booking checklist",
     "description": "Headcount, screen, catering, door code.", "skillName": "venue-checklist", "skillKey": "venue-checklist",
     "createdAt": iso(NOW - 6 * DAY), "updatedAt": iso(NOW - 5 * DAY), "scanState": "clean", "revisionHash": hexid("prop-3"),
     "agentId": "otto"},
    {"id": "prop-scrape", "kind": "create", "status": "quarantined", "title": "Price watcher",
     "description": "Checks a shop page every hour.", "skillName": "price-watcher", "skillKey": "price-watcher",
     "createdAt": iso(NOW - 8 * DAY), "updatedAt": iso(NOW - 8 * DAY), "scanState": "flagged", "revisionHash": hexid("prop-4"),
     "agentId": "ivy"},
    {"id": "prop-old", "kind": "create", "status": "stale", "title": "Podcast summaries",
     "description": "Three bullets per episode.", "skillName": "podcast-summaries", "skillKey": "podcast-summaries",
     "createdAt": iso(NOW - 30 * DAY), "updatedAt": iso(NOW - 30 * DAY), "scanState": "clean", "revisionHash": hexid("prop-5"),
     "agentId": "ivy"},
]
READS["skills.proposals.list"] = {"schema": "openclaw.skill-workshop.proposals.v1", "updatedAt": iso(NOW - 3 * HOUR),
                                  "proposals": PROPOSALS,
                                  "installedSkills": [{"name": s["name"], "skillKey": s["skillKey"], "description": s["description"]}
                                                      for s in SKILLS[:5]]}
READS["skills.workshop.read"] = {"enabled": True, "selfLearning": True, "workspace": WORKSPACE + "/otto"}
CATEGORIES = [{"slug": slug, "label": label, "description": description, "icon": icon, "order": order, "pinnedPackages": []}
              for order, (slug, label, description, icon) in enumerate([
                  ("channels", "Channels", "Talk to your bots where you already chat.", "message-circle"),
                  ("productivity", "Productivity", "Calendars, notes, tasks and mail.", "check-square"),
                  ("memory", "Memory", "What your bots remember.", "brain"),
                  ("search", "Search", "Search providers.", "search"),
                  ("developer", "Developer", "Code hosts, CI and review.", "code")])]


def _plugin(plugin, name, description, version, installed, enabled, category, origin="official", featured=False, update=None):
    state = "enabled" if enabled else ("disabled" if installed else "not-installed")
    row = {"id": plugin, "name": name, "packageName": "@example/" + plugin, "clawhubPackage": "@example/" + plugin,
           "description": description, "version": version, "origin": origin, "installed": installed, "enabled": enabled,
           "state": state, "featured": featured, "install": {"source": origin, "pluginId": plugin},
           "catalogId": "catalog:" + plugin, "runtime": {"state": "loaded" if enabled else "unloaded"}, "kind": ["plugin"],
           "removable": origin != "bundled", "categories": [category], "category": category, "hasIcon": False,
           "author": "Example Labs" if origin != "official" else "openclaw"}
    if update:
        row.update({"updateAvailable": True, "latestVersion": update})
    return row


PLUGINS = [
    _plugin("telegram", "Telegram", "Chat with your bots on Telegram.", "2026.10.2", True, True, "channels", "bundled"),
    _plugin("whatsapp", "WhatsApp", "Chat with your bots on WhatsApp.", "2026.10.2", True, True, "channels", "bundled"),
    _plugin("memory-core", "Memory", "Recall, dreaming and the memory files.", "2026.10.2", True, True, "memory", "bundled"),
    _plugin("workboard", "Workboard", "Cards your bots work through.", "1.4.0", True, True, "productivity", featured=True,
            update="1.5.0"),
    _plugin("duckduckgo", "DuckDuckGo", "Web search with no key.", "2026.10.2", True, True, "search", "bundled"),
    _plugin("calendar", "Calendar", "Read and write your calendars.", "0.9.2", True, False, "productivity"),
    _plugin("github", "GitHub", "Issues, pull requests and checks.", "2.1.0", False, False, "developer", featured=True),
    _plugin("discord", "Discord", "Chat with your bots on Discord.", "2026.10.2", False, False, "channels", featured=True),
    _plugin("field-notes", "Field Notes", "Quick notes from anywhere.", "0.3.1", False, False, "productivity", "community"),
]
READS["plugins.list"] = {"plugins": PLUGINS, "diagnostics": [], "mutationAllowed": True, "generation": 2}
READS["plugins.catalog.categories"] = {"categories": CATEGORIES}


@read("plugins.catalog.browse")
def plugins_catalog_browse(params):
    intent = params.get("intent", "all")
    rows = [p for p in PLUGINS if intent == "all" or p["featured"] or intent == "trending"]
    items = [{"id": "catalog:" + p["id"],
              "catalog": {"name": p["name"], "packageName": p["packageName"], "summary": p["description"],
                          "family": "code-plugin", "author": p["author"], "official": p["origin"] != "community",
                          "categories": p["categories"], "categoryRanks": {p["category"]: i + 1}, "latestVersion": p["version"],
                          "downloads": 48_000 - i * 4_100, "installs": 12_000 - i * 1_100,
                          "verificationTier": "source-linked", "publishedToClawHub": True},
              "local": {"present": True, "installed": p["installed"], "enabled": p["enabled"], "state": p["state"],
                        "pluginId": p["id"], "install": p["install"],
                        "action": "open" if p["installed"] else "install"}}
             for i, p in enumerate(rows)]
    return {"items": items, "categories": CATEGORIES, "nextCursor": None, "total": len(items)}


READS["plugins.uiDescriptors"] = {"ok": True, "generation": 2, "descriptors": [], "methods": [],
                                  "controlUiTabs": [{"pluginId": "workboard", "id": "workboard", "label": "Workboard",
                                                     "icon": "kanban", "placement": "sidebar", "group": "control"}],
                                  "controlUiWidgetKinds": [
                                      {"pluginId": "session", "kind": "session:progress", "label": "Session progress"},
                                      {"pluginId": "session", "kind": "session:report", "label": "Report"},
                                      {"pluginId": "session", "kind": "session:website", "label": "Website"}],
                                  "controlUiLinkReaders": [], "pluginSurfaceUrls": {}}
READS["mcp.app.discover"] = {"apps": [
    {"id": "calendar:week", "serverName": "calendar", "name": "Week view", "title": "Week view",
     "description": "Your week at a glance.", "resourceUri": "ui://calendar/week", "enabled": True},
    {"id": "files:browser", "serverName": "files", "name": "File browser", "title": "File browser",
     "description": "Browse the shared folder.", "resourceUri": "ui://files/browser", "enabled": True}]}
READS["mcp.app.settings"] = {"enabled": True, "apps": {}}
READS["channels.status"] = {
    "ts": NOW, "channelOrder": CHANNEL_ORDER, "channelLabels": CHANNEL_LABELS,
    "channelDetailLabels": {"telegram": "Telegram Bot", "whatsapp": "WhatsApp Web", "discord": "Discord Bot", "slack": "Slack App"},
    "channelSystemImages": {"telegram": "paperplane", "whatsapp": "message", "discord": "bubble.left.and.bubble.right",
                            "slack": "number"},
    "channelMeta": [{"id": name, "label": CHANNEL_LABELS[name], "detailLabel": CHANNEL_LABELS[name], "systemImage": "paperplane"}
                    for name in CHANNEL_ORDER],
    "eventLoop": EVENT_LOOP, "channels": CHANNELS, "channelAccounts": {name: [row] for name, row in CHANNELS.items()},
    "channelDefaultAccountId": {name: "default" for name in CHANNEL_ORDER},
    "statusIssues": [{"channel": "slack", "accountId": "default", "kind": "auth", "message": "Slack rejected the app token.",
                      "fix": "Paste a new app token in Channels › Slack."}]}
READS["channels.pairing.list"] = {
    "accounts": [{"channel": "telegram", "channelLabel": "Telegram", "accountId": "default", "notifySupported": True},
                 {"channel": "whatsapp", "channelLabel": "WhatsApp", "accountId": "default", "notifySupported": True}],
    "requests": [{"channel": "telegram", "channelLabel": "Telegram", "accountId": "default", "id": "5550103", "code": "K7M2QX",
                  "createdAt": iso(NOW - 9 * MIN), "createdAtMs": NOW - 9 * MIN, "lastSeenAt": iso(NOW - 2 * MIN),
                  "expiresAtMs": NOW + 51 * MIN, "meta": {"username": "sam_example", "firstName": "Sam", "lastName": "Rivera"}}],
    "commandOwnerConfigured": True, "limits": {"pendingPerAccount": 3, "ttlMs": HOUR}}

# ---------------------------------------------------------------------------------------------------------------------
# Dreaming, memory, wiki


def _memory_entry(i, snippet, recall, daily, light, rem):
    return {"key": f"memory:2026-12-0{i + 1}:{i}", "path": f"{WORKSPACE}/otto/memory/2026-12-0{i + 1}.md", "startLine": 4 + i,
            "endLine": 6 + i, "snippet": snippet, "recallCount": recall, "dailyCount": daily, "groundedCount": 0,
            "totalSignalCount": recall + daily, "lightHits": light, "remHits": rem, "phaseHitCount": light + rem,
            "lastRecalledAt": iso(NOW - (i + 1) * 5 * HOUR)}


SNIPPETS = ["Prefers the Harbour Room for team meetings; needs the screen.",
            "Release notes go out on Tuesdays at 4, plain words, no jargon.",
            "Ivy keeps the reading list; Friday is the cut-off.",
            "The weekly usage report failed twice on calendar timeouts.",
            "Lisbon trip: three days in May, walking pace, no early starts."]


@read("doctor.memory.status")
def doctor_memory_status(params):
    entries = [_memory_entry(i, text, 5 - i, 2 + i, i % 3, i % 2) for i, text in enumerate(SNIPPETS)]
    return {"agentId": params.get("agentId", "otto"), "provider": "local",
            "embedding": {"ok": True, "checked": True, "provider": "local", "model": "embed-small"},
            "dreaming": {
                "enabled": True, "verboseLogging": False, "storageMode": "separate", "separateReports": False,
                "timezone": "Europe/Lisbon",
                "phases": {"light": {"enabled": True, "cron": "0 */6 * * *", "lookbackDays": 2, "limit": 100,
                                     "managedCronPresent": True, "nextRunAtMs": NOW + 2 * HOUR},
                           "deep": {"enabled": True, "cron": "0 3 * * *", "limit": 10, "minScore": 0.75, "minRecallCount": 3,
                                    "minUniqueQueries": 3, "recencyHalfLifeDays": 14, "managedCronPresent": True,
                                    "maxAgeDays": 30, "nextRunAtMs": NOW + 9 * HOUR},
                           "rem": {"enabled": True, "cron": "0 5 * * 0", "lookbackDays": 7, "limit": 10,
                                   "minPatternStrength": 0.75, "managedCronPresent": True, "nextRunAtMs": NOW + 4 * DAY}},
                "shortTermCount": 38, "recallSignalCount": 9, "dailySignalCount": 22, "groundedSignalCount": 3,
                "totalSignalCount": 34, "phaseSignalCount": 12, "lightPhaseHitCount": 8, "remPhaseHitCount": 4,
                "promotedTotal": 14, "promotedToday": 2, "lastPromotedAt": iso(NOW - 10 * HOUR),
                "shortTermEntries": entries, "signalEntries": entries[:3],
                "promotedEntries": [{**entry, "promotedAt": iso(NOW - 10 * HOUR)} for entry in entries[:2]],
                "storePath": f"{WORKSPACE}/otto/memory/.dreams/short-term-recall.json",
                "phaseSignalPath": f"{WORKSPACE}/otto/memory/.dreams/phase-signals.json"}}


DIARY = "\n".join([
    "# Dream Diary", "", "<!-- openclaw:dreaming:diary:start -->", "---", "",
    f"*{day(0)}, 03:00*", "",
    "The Harbour Room keeps coming up. Three chats this week settled on it, each time for the screen. "
    "I have moved that from a passing note to something I simply know.", "",
    "What it means: when a meeting needs a room and nobody says which, hold the Harbour Room first.", "", "---", "",
    f"*{day(1)}, 03:00*", "",
    "Tuesday at four is when the release notes go out. I had it as two separate facts, the day and the hour; "
    "they belong together.", "", "---", "",
    f"*{day(2)}, 03:00*", "",
    "A quiet night. The reading list and the Friday cut-off were already where they should be.", "",
    "<!-- openclaw:dreaming:diary:end -->", ""])


@read("doctor.memory.dreamDiary")
def dream_diary(params):
    return {"agentId": params.get("agentId", "otto"), "found": True, "path": "DREAMS.md", "content": DIARY,
            "updatedAtMs": NOW - 10 * HOUR}


@read("memory.search")
def memory_search(params):
    return {"results": [{"path": f"memory/2026-12-0{i + 1}.md", "startLine": 4, "endLine": 6, "score": 0.91 - i * 0.07,
                         "snippet": text, "source": "memory", "citation": f"memory/2026-12-0{i + 1}.md#L4-L6"}
                        for i, text in enumerate(SNIPPETS[:4])], "provider": "local", "model": "embed-small",
            "mode": "hybrid"}


WIKI_PAGES = [("people/sam-rivera", "Sam Rivera", "person", "Runs the venue; answers within the hour."),
              ("projects/hq-app", "HQ app", "project", "The app's releases, notes and checks."),
              ("places/harbour-room", "Harbour Room", "place", "Seats 12, has a screen, door code at the desk."),
              ("topics/release-notes", "Release notes", "topic", "Tuesdays at four, plain words.")]
READS["wiki.status"] = {"enabled": True, "initialized": True, "vaultMode": "isolated", "vaultPath": WORKSPACE + "/otto/wiki",
                        "vaultExists": True, "renderMode": "native", "bridge": {"enabled": True, "ready": True},
                        "pageCounts": {"entity": 2, "concept": 1, "source": 6, "synthesis": 1, "report": 2},
                        "sourceCounts": {"native": 4, "bridge": 2, "unsafeLocal": 0, "other": 0},
                        "warnings": [], "obsidianCli": {"enabled": False, "available": False}}
READS["wiki.overview"] = {
    "status": READS["wiki.status"], "pageCount": 12, "sourceCount": 6, "lastCompiledAt": iso(NOW - 10 * HOUR),
    "recent": [{"path": path + ".md", "title": title, "kind": kind, "summary": summary, "updatedAt": iso(NOW - (i + 1) * 6 * HOUR),
                "updatedAtMs": NOW - (i + 1) * 6 * HOUR} for i, (path, title, kind, summary) in enumerate(WIKI_PAGES)],
    "pages": [{"path": path + ".md", "title": title, "kind": kind, "summary": summary, "updatedAt": iso(NOW - (i + 1) * 6 * HOUR),
               "updatedAtMs": NOW - (i + 1) * 6 * HOUR, "sourceCount": 2 + i} for i, (path, title, kind, summary) in enumerate(WIKI_PAGES)]}
READS["wiki.search"] = {"results": [{"path": path + ".md", "title": title, "kind": kind, "snippet": summary, "score": 0.9 - i * 0.1,
                                     "corpus": "wiki"} for i, (path, title, kind, summary) in enumerate(WIKI_PAGES)]}
READS["wiki.importRuns"] = {"runs": [
    {"id": "import-1", "runId": "import-1", "source": "chatgpt-export", "status": "applied", "appliedAt": iso(NOW - 12 * DAY),
     "createdAt": iso(NOW - 12 * DAY), "conversationCount": 214, "createdCount": 38, "updatedCount": 6, "skippedCount": 170},
    {"id": "import-2", "runId": "import-2", "source": "claude-export", "status": "rolled_back", "appliedAt": iso(NOW - 30 * DAY),
     "createdAt": iso(NOW - 30 * DAY), "rolledBackAt": iso(NOW - 29 * DAY), "conversationCount": 51, "createdCount": 9,
     "updatedCount": 0, "skippedCount": 42}], "totalRuns": 2, "activeRuns": 1, "rolledBackRuns": 1}
READS["wiki.importInsights"] = {"sourceType": "chatgpt", "totalItems": 3, "totalClusters": 2, "clusters": [
    {"key": "work", "label": "Work", "itemCount": 2, "highRiskCount": 0, "withheldCount": 0, "preferenceSignalCount": 3,
     "items": [{"pagePath": "sources/chatgpt-release-notes.md", "title": "Release notes habits", "riskLevel": "low",
                "riskReasons": [], "labels": ["work"], "topicKey": "work", "topicLabel": "Work", "digestStatus": "available",
                "activeBranchMessages": 22, "userMessageCount": 11, "assistantMessageCount": 11,
                "summary": "Plain words, Tuesdays at four.", "candidateSignals": ["Prefers short release notes."],
                "correctionSignals": [], "preferenceSignals": ["Plain words."], "updatedAt": iso(NOW - 12 * DAY)}]},
    {"key": "travel", "label": "Travel", "itemCount": 1, "highRiskCount": 0, "withheldCount": 0, "preferenceSignalCount": 1,
     "items": [{"pagePath": "sources/chatgpt-lisbon.md", "title": "Lisbon in May", "riskLevel": "low", "riskReasons": [],
                "labels": ["travel"], "topicKey": "travel", "topicLabel": "Travel", "digestStatus": "available",
                "activeBranchMessages": 14, "userMessageCount": 7, "assistantMessageCount": 7,
                "summary": "Three days, walking pace.", "candidateSignals": ["No early starts."], "correctionSignals": [],
                "preferenceSignals": ["Walking pace."], "updatedAt": iso(NOW - 12 * DAY)}]}]}
READS["migrations.memory.plan"] = {"sources": [
    {"id": "chatgpt", "label": "ChatGPT export", "detected": True, "path": HOME + "/Downloads/chatgpt-export.zip",
     "conversationCount": 214, "sizeBytes": 48 * 2 ** 20},
    {"id": "claude", "label": "Claude export", "detected": False}], "items": [], "ready": True}
READS["memory.sessionBackfill.preview"] = {"sessions": 62, "eligible": 41, "alreadyIndexed": 21, "estimatedEntries": 380,
                                           "agents": [{"agentId": "otto", "sessions": 42, "eligible": 28},
                                                      {"agentId": "wren", "sessions": 17, "eligible": 13}]}
READS["session.foreign.list"] = {"sources": [
    {"id": "claude-code", "label": "Claude Code", "available": True, "sessionCount": 18},
    {"id": "codex", "label": "Codex", "available": True, "sessionCount": 7}], "sessions": []}

# ---------------------------------------------------------------------------------------------------------------------
# Workboard


def _card(i, title, status, bot, priority="normal", labels=(), notes="", blocked=None):
    card = {"id": f"card-{i}", "boardId": "default", "title": title, "status": status, "column": status, "priority": priority,
            "labels": list(labels), "assigneeAgentId": bot, "agentId": bot, "notes": notes, "description": notes,
            "position": i, "createdAt": NOW - (i + 2) * DAY, "updatedAt": NOW - (i + 1) * HOUR,
            "createdAtMs": NOW - (i + 2) * DAY, "updatedAtMs": NOW - (i + 1) * HOUR,
            "sessionKey": f"agent:{bot}:workboard:card-{i}" if status in ("in_progress", "review", "done") else None,
            "comments": [], "dependencies": [], "attachments": [], "revision": 1}
    if blocked:
        card["blockedReason"] = blocked
    return card


CARDS = [
    _card(0, "Write the 1.1 release notes", "in_progress", "wren", "high", ("release",), "Plain words. Mention the Mac download."),
    _card(1, "Book the Harbour Room for Thursday", "todo", "otto", "normal", ("venue",), "12 people, needs the screen."),
    _card(2, "Fix the weekly usage report", "blocked", "juno", "high", ("reports",), "Calendar read times out.",
          "Waiting for a calendar token"),
    _card(3, "Friday reading list", "todo", "ivy", "low", ("reading",)),
    _card(4, "Review pull request 42", "review", "wren", "normal", ("code",), "Two comments left."),
    _card(5, "Morning brief wording", "done", "herald", "low", ("brief",)),
    _card(6, "Tidy the stale branches", "backlog", "wren", "low", ("code",)),
    _card(7, "Lisbon: hold two hotel options", "in_progress", "otto", "normal", ("trip",)),
    _card(8, "Renew example.com", "backlog", "juno", "normal", ("admin",)),
]
BOARD = {"id": "default", "name": "Team board", "title": "Team board", "description": "What the bots are working through.",
         "columns": [{"id": key, "title": title, "label": title, "wipLimit": limit}
                     for key, title, limit in (("backlog", "Backlog", None), ("todo", "To do", None),
                                               ("in_progress", "In progress", 3), ("blocked", "Blocked", None),
                                               ("review", "Review", 2), ("done", "Done", None))],
         "archived": False, "createdAt": NOW - 60 * DAY, "updatedAt": NOW - HOUR}
READS["workboard.cards.list"] = {"cards": CARDS, "boards": [BOARD], "board": BOARD, "boardId": "default",
                                 "statuses": [c["id"] for c in BOARD["columns"]], "revision": 12, "total": len(CARDS)}
READS["workboard.boards.list"] = {"boards": [BOARD]}
READS["workboard.sessionsBoard.read"] = {"board": {"columns": BOARD["columns"], "cards": []}, "revision": 1}
READS["workboard.cards.attachments.list"] = {"attachments": []}

# ---------------------------------------------------------------------------------------------------------------------
# Systems, worktrees, portals, cloud workers

READS["backup.status"] = {
    "targets": [{"kind": "git", "target": "git@example.com:me/openclaw-backup.git",
                 "latest": {"id": "bk-2", "createdAt": NOW - 5 * HOUR, "archivePath": "git@example.com:me/openclaw-backup.git",
                            "status": "ok", "kind": "git", "target": "git@example.com:me/openclaw-backup.git"},
                 "latestOk": {"id": "bk-2", "createdAt": NOW - 5 * HOUR, "status": "ok", "kind": "git",
                              "target": "git@example.com:me/openclaw-backup.git"}},
                {"kind": "archive", "target": HOME + "/Backups/openclaw",
                 "latest": {"id": "bk-1", "createdAt": NOW - 2 * DAY, "archivePath": HOME + "/Backups/openclaw/2026-12-06.tar.gz",
                            "status": "failed", "kind": "archive", "target": HOME + "/Backups/openclaw",
                            "error": "The disk was not mounted."},
                 "latestOk": {"id": "bk-0", "createdAt": NOW - 9 * DAY, "status": "ok", "kind": "archive",
                              "archivePath": HOME + "/Backups/openclaw/2026-11-29.tar.gz", "target": HOME + "/Backups/openclaw"}}],
    "schedules": [{"id": "nightly", "cron": "0 2 * * *", "target": "git@example.com:me/openclaw-backup.git", "enabled": True,
                   "nextRunAtMs": NOW + 6 * HOUR}],
    "locations": []}
READS["storage.locations.list"] = {"locations": [
    {"id": "state", "label": "State", "kind": "local", "path": HOME + "/.openclaw", "status": "ok", "writable": True,
     "totalBytes": 2000 * 10 ** 9, "availableBytes": 1210 * 10 ** 9, "usedBytes": 4 * 2 ** 30, "lastProbeAtMs": NOW - HOUR},
    {"id": "archive", "label": "Archive disk", "kind": "volume", "path": "/Volumes/Archive", "status": "unavailable",
     "writable": False, "error": "Not mounted", "lastProbeAtMs": NOW - HOUR}]}
READS["worktrees.list"] = {"worktrees": [
    {"id": "wt-notes", "path": HOME + "/code/hq-app-wt/release-notes", "branch": "feat/release-notes", "baseBranch": "main",
     "projectId": "hq-app", "project": "hq-app", "repoRoot": HOME + "/code/hq-app", "sessionKey": "agent:wren:main",
     "agentId": "wren", "status": "active", "dirty": True, "ahead": 2, "behind": 0, "createdAtMs": NOW - 3 * HOUR,
     "lastUsedAtMs": NOW - 2 * MIN, "sizeBytes": 310 * 2 ** 20},
    {"id": "wt-report", "path": HOME + "/code/site-wt/usage-report", "branch": "fix/usage-report", "baseBranch": "main",
     "projectId": "site", "project": "site", "repoRoot": HOME + "/code/site", "sessionKey": "agent:juno:main",
     "agentId": "juno", "status": "idle", "dirty": False, "ahead": 0, "behind": 4, "createdAtMs": NOW - 6 * DAY,
     "lastUsedAtMs": NOW - 2 * DAY, "sizeBytes": 120 * 2 ** 20},
    {"id": "wt-old", "path": HOME + "/code/hq-app-wt/old-spike", "branch": "spike/tabs", "baseBranch": "main",
     "projectId": "hq-app", "project": "hq-app", "repoRoot": HOME + "/code/hq-app", "sessionKey": None, "agentId": "wren",
     "status": "orphaned", "dirty": False, "ahead": 0, "behind": 31, "createdAtMs": NOW - 40 * DAY,
     "lastUsedAtMs": NOW - 33 * DAY, "sizeBytes": 290 * 2 ** 20}],
    "removed": [{"id": "wt-gone", "path": HOME + "/code/hq-app-wt/gone", "branch": "fix/typo", "removedAtMs": NOW - DAY,
                 "restorable": True}]}
READS["projects.list"] = {"projects": [
    {"id": "hq-app", "displayName": "hq-app", "source": "registered", "agentId": "wren", "path": HOME + "/code/hq-app",
     "root": HOME + "/code/hq-app", "remote": "git@example.com:example/hq-app.git", "defaultBranch": "main", "worktreeCount": 2},
    {"id": "site", "displayName": "site", "source": "registered", "agentId": "juno", "path": HOME + "/code/site",
     "root": HOME + "/code/site", "remote": "git@example.com:example/site.git", "defaultBranch": "main", "worktreeCount": 1},
    {"id": "workspace", "displayName": "workspace", "source": "workspace", "agentId": "otto", "path": WORKSPACE + "/otto",
     "root": WORKSPACE + "/otto"}]}
READS["portal.list"] = {"portals": [
    {"id": "portal-preview", "portalId": "portal-preview", "title": "Site preview", "label": "Site preview",
     "url": "https://gateway.tail1234.ts.net/portal/preview/", "targetUrl": "http://127.0.0.1:5173", "port": 5173,
     "status": "open", "state": "open", "sessionKey": "agent:juno:main", "agentId": "juno", "createdAtMs": NOW - 2 * HOUR,
     "openedAtMs": NOW - 2 * HOUR, "lastAccessAtMs": NOW - 4 * MIN, "expiresAtMs": NOW + 22 * HOUR, "visibility": "private"},
    {"id": "portal-docs", "portalId": "portal-docs", "title": "Docs build", "label": "Docs build",
     "url": "https://gateway.tail1234.ts.net/portal/docs/", "targetUrl": "http://127.0.0.1:8000", "port": 8000,
     "status": "open", "state": "open", "sessionKey": "agent:wren:main", "agentId": "wren", "createdAtMs": NOW - DAY,
     "openedAtMs": NOW - DAY, "lastAccessAtMs": NOW - 6 * HOUR, "expiresAtMs": NOW + 2 * HOUR, "visibility": "private"}]}

# ---------------------------------------------------------------------------------------------------------------------
# Ask OpenClaw, meetings, logbook, agent files

READS["transcripts.status"] = {
    "enabled": True,
    "providers": [{"providerId": "discord-voice", "pluginId": "discord", "name": "Discord voice", "availability": "enabled",
                   "sourceKinds": ["live-audio"], "canStart": True, "canStop": True, "canImport": False},
                  {"providerId": "file-import", "pluginId": "transcripts", "name": "Audio file", "availability": "enabled",
                   "sourceKinds": ["file"], "canStart": False, "canStop": False, "canImport": True}],
    "configuredSources": [], "active": [], "latestTranscript": None,
    "omitted": {"providers": 0, "configuredSources": 0, "active": 0}}
MEETINGS = [("mt-1", "Release planning", 46, 5, 3 * HOUR, "Agreed to ship 1.1 on Tuesday. Wren writes the notes."),
            ("mt-2", "Venue walk-through", 22, 3, DAY, "The big room works. Door code is at the desk."),
            ("mt-3", "Weekly numbers", 31, 4, 3 * DAY, "Token use is flat. The report job needs a calendar token."),
            ("mt-4", "Trip planning", 18, 2, 6 * DAY, "Three days in May. Two hotel options to hold.")]
READS["transcripts.list"] = {"sessions": [
    {"id": meeting, "selector": meeting, "sessionId": meeting, "transcriptId": meeting, "title": title,
     "providerName": "Discord voice", "overview": summary, "active": False, "startedAtMs": NOW - age,
     "startedAt": iso(NOW - age), "endedAtMs": NOW - age + minutes * MIN, "endedAt": iso(NOW - age + minutes * MIN),
     "durationMs": minutes * MIN, "status": "completed", "state": "completed", "providerId": "discord-voice",
     "sourceKind": "live-audio", "participantCount": people, "speakerCount": people,
     "participants": ["Owner", "otto", "a tester", "wren", "juno"][:people], "summary": summary, "hasSummary": True,
     "utteranceCount": minutes * 9, "wordCount": minutes * 140}
    for meeting, title, minutes, people, age, summary in MEETINGS], "nextCursor": None}
CUSTODIAN_TURNS = [
    ("user", "Is anything on this gateway needing attention?", 26),
    ("assistant", "Two things. Slack rejected its app token, so that channel is off. And the weekly usage report has "
                  "failed twice on a calendar timeout.", 26),
    ("user", "What do I do about Slack?", 24),
    ("assistant", "Make a new app token in your Slack app's settings and paste it in Channels › Slack. I can open that "
                  "page for you.", 24)]
READS["openclaw.chat.history"] = {"turns": [{"role": role, "text": text, "at": NOW - age * MIN}
                                            for role, text, age in CUSTODIAN_TURNS]}
READS["openclaw.chat"] = {
    "sessionId": "custodian-1", "sensitive": False,
    "reply": "Hello. I look after this gateway: its models, channels, updates and repairs. What would you like to check?",
    "question": {"id": "start", "header": "Where to start", "question": "What should I look at first?", "allowFreeText": True,
                 "options": [{"label": "Check the channels", "description": "Slack needs a new token", "recommended": True},
                             {"label": "Check for an update", "description": "2026.10.3 is out"},
                             {"label": "Review the failing job", "description": "Weekly usage report"}]}}
READS["logbook.status"] = {"enabled": True, "capturing": True, "capture": {"enabled": True, "paused": False, "intervalSeconds": 60},
                           "lastFrameAtMs": NOW - 40_000, "frameCount": 412, "todayFrameCount": 188, "storageBytes": 210 * 2 ** 20,
                           "analyzing": False, "lastAnalysisAtMs": NOW - 40 * MIN, "retentionDays": 14}
READS["logbook.days"] = {"days": [{"date": day(i), "day": day(i), "frameCount": 300 - i * 40, "entryCount": 9 - i,
                                   "activeMinutes": 380 - i * 35, "summary": "Mostly release notes and review."}
                                  for i in range(5)]}


@read("logbook.timeline")
def logbook_timeline(params):
    blocks = [("09:10", "10:05", "Release notes", "Editor", "Rewrote the intro and the Fixed list."),
              ("10:05", "10:40", "Review", "Browser", "Read pull request 42 and left two comments."),
              ("10:40", "11:15", "Mail", "Mail", "Answered the venue about Thursday."),
              ("11:30", "12:20", "Planning", "Notes", "Trip: three days, two hotel options."),
              ("13:30", "14:45", "Numbers", "Spreadsheet", "Checked the weekly token totals.")]
    date = params.get("date") or params.get("day") or day(0)
    return {"date": date, "day": date, "entries": [
        {"id": f"lb-{i}", "startAt": f"{date}T{start}:00.000Z", "endAt": f"{date}T{end}:00.000Z", "startTime": start,
         "endTime": end, "title": title, "category": title, "app": app, "summary": summary, "frameCount": 30 + i * 4}
        for i, (start, end, title, app, summary) in enumerate(blocks)],
            "summary": "A release-notes morning, numbers after lunch.", "frameCount": 188}


FILES = [("AGENTS.md", 3_210, 2 * DAY), ("SOUL.md", 1_480, 20 * DAY), ("IDENTITY.md", 412, 40 * DAY),
         ("USER.md", 644, 2 * DAY), ("TOOLS.md", 2_050, 9 * DAY), ("HEARTBEAT.md", 318, 5 * DAY), ("MEMORY.md", 6_904, 10 * HOUR)]


@read("agents.files.list")
def agents_files_list(params):
    bot = params.get("agentId", "otto")
    root = f"{WORKSPACE}/{bot}"
    return {"agentId": bot, "workspace": root,
            "files": [{"name": name, "path": f"{root}/{name}", "missing": False, "size": size, "updatedAtMs": NOW - age,
                       "expectedAbsent": False} for name, size, age in FILES]
            + [{"name": "BOOTSTRAP.md", "path": f"{root}/BOOTSTRAP.md", "missing": True, "expectedAbsent": True}]}


FILE_TEXT = {
    "AGENTS.md": "# How to work here\n\n- Read SOUL.md and USER.md first.\n- Write down what matters in memory/.\n"
                 "- Ask before anything that leaves this computer.\n",
    "SOUL.md": "# Who you are\n\nHelpful without being loud. Plain words, short lists.\n",
    "IDENTITY.md": "- Name: Otto\n- Emoji: 🦦\n- Vibe: calm, practical\n",
    "USER.md": "# About me\n\n- Call me Me.\n- I work mornings; keep afternoon pings short.\n",
}


@read("agents.files.get")
def agents_files_get(params):
    bot, name = params.get("agentId", "otto"), params.get("name", "AGENTS.md")
    text = FILE_TEXT.get(name, f"# {name}\n\nNotes for {bot}.\n")
    return {"agentId": bot, "workspace": f"{WORKSPACE}/{bot}",
            "file": {"name": name, "path": f"{WORKSPACE}/{bot}/{name}", "missing": False, "size": len(text),
                     "updatedAtMs": NOW - 2 * DAY, "content": text}}


@read("agents.workspace.list")
def agents_workspace_list(params):
    bot = params.get("agentId", "otto")
    entries = [{"path": name, "name": name, "kind": "directory", "updatedAtMs": NOW - age}
               for name, age in (("memory", 10 * HOUR), ("out", 3 * HOUR), ("skills", 2 * DAY), ("wiki", 10 * HOUR))]
    entries += [{"path": name, "name": name, "kind": "file", "size": size, "updatedAtMs": NOW - age} for name, size, age in FILES]
    return {"agentId": bot, "path": params.get("path", ""), "entries": entries, "totalEntries": len(entries), "offset": 0}


READS["agent.identity.get"] = {"agentId": "otto", "name": "Otto", "emoji": "🦦", "avatar": None}
READS["themes.list"] = {
    "current": {"id": "tide", "mode": "light", "scope": "profile"},
    "themes": [
        {"id": "claw", "name": "Claw", "source": "builtin"},
        {"id": "tide", "name": "Tide", "source": "builtin"},
        {"id": "user/dawn", "name": "Dawn", "source": "user"},
    ],
}
READS["themes.get"] = {"theme": None}
READS["profiles.list"] = {"profiles": []}
READS["subagent.list"] = {"subagents": []}
READS["delegation.status"] = {"active": []}
READS["session.list"] = {"sessions": []}
READS["sessions.catalog.list"] = {"catalogs": [], "sessions": []}

# What `hello-ok.features.methods` also names, so a page that hides itself on a gateway without its methods shows.
ADVERTISED = """
agents.create agents.update agents.delete agents.files.set agents.workspace.get channels.logout channels.start channels.stop
channels.pairing.approve channels.pairing.dismiss chat.message.get chat.metadata chat.startup config.openFile cron.add
cron.remove cron.run cron.trigger cron.update crabbox.images.delete crabbox.images.pin crabbox.images.recover
crabbox.images.rollback desktop.launch desktop.observe desktop.release device.pair.approve device.pair.reject
device.pair.remove device.pair.setupCode device.pair.setupStatus device.token.revoke device.token.rotate
diagnostics.cpuProfile diagnostics.heapProfile diagnostics.heapSnapshot doctor.memory.backfillDreamDiary
doctor.memory.dedupeDreamDiary doctor.memory.repairDreamingArtifacts doctor.memory.resetDreamDiary
doctor.memory.resetGroundedShortTerm environments.create environments.destroy environments.prepare logbook.analyze.now
logbook.ask logbook.capture.set logbook.frame logbook.standup mcp.app.launch mcp.app.onboard mcp.app.view memory.get
memory.sessionBackfill.apply memory.sessionBackfill.rollback migrations.memory.apply models.authLogin models.authLogout
models.authOrderSet models.authSetApiKey models.probe models.snapshot node.describe node.hostStats node.pair.approve
node.pair.reject node.pair.remove node.rename plugin.approval.resolve plugins.catalog.get plugins.credentials.inspect
plugins.inspect plugins.install plugins.manage plugins.skills.read plugins.uninstall portal.close portal.open
progressCard.get progressCard.put progressCard.refresh projects.add projects.register projects.remove
projects.searchRemote projects.tree question.get question.resolve session.foreign.import session.foreign.preview
sessions.abort sessions.branches.switch sessions.catalog.import sessions.catalog.read sessions.compact
sessions.companion.ask sessions.companion.reset sessions.create sessions.describe sessions.files.assets
sessions.files.get sessions.files.reveal sessions.files.set sessions.fork sessions.get sessions.github.confirm
sessions.github.publish sessions.goal.clear sessions.goal.update sessions.patchMany sessions.preview sessions.recover
sessions.resolve sessions.rewind sessions.search sessions.send sessions.setInvolvement sessions.steer
sessions.storage.run skills.detail skills.install skills.library.activate skills.library.import skills.library.mutate
skills.library.read skills.library.save skills.proposals.apply skills.proposals.create skills.proposals.evaluate
skills.proposals.events.list skills.proposals.inspect skills.proposals.quarantine skills.proposals.reject
skills.proposals.requestRevision skills.proposals.revise skills.proposals.update skills.search skills.skillCard
storage.locations.probe taskSuggestions.accept terminal.attach terminal.close terminal.input terminal.open
terminal.resize terminal.upload themes.import themes.set tools.exec.node tools.github.authorize.start
tools.github.configure transcripts.export transcripts.get transcripts.summarize tts.speak update.hold update.report
update.run update.runs.get users.github.authorize.start users.github.disconnect users.personalFile.set
users.setDisplayName web.login.start web.login.wait webSearch.test wiki.bridge.import wiki.compile wiki.doctor wiki.get
wiki.init wiki.lint wizard.cancel wizard.next wizard.start workboard.boards.archive workboard.boards.delete
workboard.boards.upsert workboard.cards.archive workboard.cards.bulk workboard.cards.comment workboard.cards.create
workboard.cards.delete workboard.cards.diagnostics.refresh workboard.cards.dispatch workboard.cards.linkDependency
workboard.cards.proof workboard.cards.start workboard.sessionsBoard.move workboard.sessionsBoard.update
worktrees.branches worktrees.create worktrees.gc worktrees.remove worktrees.restore
""".split()
