# 3x Threads in a bot's chat

2026-11-17. The owner: "Is there any way to allow multiple threads in the same bot chat so that the bots can carry
multiple convos at the same time like grok bot does? I hate when the bot is doing something and I can't message it..."
He approved the mockup boards in `~/Projects/hermes-hq-share/2026-11-17-bot-threads/` ("No I like it. Go.").

## 1. What a thread is

Hermes runs one turn at a time in a session, and a bot's chat is one session (the hidden "Bot Chat"). A message sent
while the bot works therefore joins the running reply (`session.redirect`) or waits in the queue. A **thread** is a
second session of the same bot (same profile), started from inside the bot's chat, so its reply runs beside the main
one. The bot chat draws the thread in place, and the thread has a chat of its own.

A thread is an ordinary chat on the gateway: it lists under Sessions, other clients show it as a chat with that bot,
and nothing about it needs the add-on.

## 2. Starting one

- **Queued while a reply runs**: a locally queued message’s menu starts with **Send in a Thread** (`queue.thread`), subtitle
  "Starts a new thread with this message". In a chat with a threads host, visible messages (text, attachments and
  memos) can move to a new thread under `ThreadRules.composerAnchor`; slash commands, skill invocations, voice-chat
  records and hidden goal continuations cannot. Editing/sending rows wait. The row stays queued until the thread’s
  first prompt is accepted; a failure leaves it queued and paused. The main reply is never stopped.
- **Any time**: hold a message › **Reply in Thread** (`message.thread`). A banner over the field ("Reply in Thread",
  one line of that message, ✕) marks the next send; that send starts the thread under the held message and opens the
  thread's own chat.
- Available in bot chats and regular session chats (never nested inside a thread itself, and never in rooms or hidden
  task/goal/tile chats). On regular sessions, only explicitly recorded `BotThreadLink` threads are shown inline so
  manual "Branch in New Chat" sessions stay separate.

## 3. What a thread starts out knowing (`ThreadSeed`)

`session.create {profile, messages, cwd, follow_profile_config, idempotency_key}`:

- **No `parent_session_id` alongside `messages`**: real Hermes gateways route `parent_session_id + messages` into
  `_seed_branch_row` (Desktop `/branch`), which titles the child `"Bot Chat #2"` (locking out auto-titling) and persists
  the seed with `copy_fields=()`, stripping `display_kind: "hidden"`. Omitting `parent_session_id` hits `_seed_row`,
  which preserves `display_kind: "hidden"` and lets Hermes auto-title the thread from its first message. The thread's
  link to its parent Bot Chat (`BotThreadLink`) is kept in `SessionStore` device state and synced across devices via
  `GatewaySync`.
- `messages`: the newest part of the bot chat as seed rows, every one `display_kind: "hidden"` (the model reads them,
  no client draws them; Hermes `_coerce_seed_history`). At most 24 rows after merging neighbours of one role, 16,000
  characters in all, 4,000 per row (start and end kept). Yours and the bot's words only: no steps, no thoughts, no
  notices, no side answers, not the reply still arriving.
- The seed ends with a note in the bot's voice. While the main chat works: "(I am still working on that in the main
  chat. This is a side thread of the same chat: here I answer only what is asked in this thread, and I leave that job
  to the main chat.)". Otherwise: "(This is a side thread of the main chat above: …)". It keeps the roles alternating
  and keeps the thread from starting the main job a second time.
- The note carries `[thread anchor: row N]`: the stored row of the message the thread hangs under, so every device
  draws it at the same place.
- `cwd`: the bot chat's folder.

After that the two chats do not see each other's messages. The bot's saved memory is shared, as between any two chats.

## 4. Keeping it alive (`ThreadStore`)

The thread's first message is sent with no screen: `LiveChatSession.listenOffScreen()` opens the chat and hears the
gateway without becoming the focused chat (`threadHold`, beside `voiceHold`; the app model holds it in `awayChats`, so
opening it from Sessions gives the same chat). Every change reaches the bot chat through `onThreadChange`.

A thread is known three ways: started here this run (live), listed by the gateway (a Sessions row whose
`parent_session_id` is one of the bot chat's ids: read once over REST, again when its row moves), or opened (the chat
its screen uses, kept live). A running thread always stays live; of the idle ones the newest four do.

A thread's reply raises no alert while the bot chat drawing it is the chat on screen, and a thread standing open there
is marked read in place (`SessionStore.markReadInPlace`), so Sessions shows no dot for a reply already read.

## 5. In the bot chat (`ThreadRows`, `ChatThreadCell`)

- **Where**: under the message it hangs under (`ThreadRules.anchorIndex`): the message this device started it under,
  else the stored anchor row, else your newest message from before it began.
- **Open** while it is the newest thing in the chat, that is until the bot has finished saying something in the main
  chat after it; a thread still answering stays open wherever it is. One row (`…|th:<key>`): a header (the mark,
  "Thread" or its own short title, "· N messages" when it holds more than it shows, a caret), then your last message
  in it and what the bot answered, drawn by the chat's own bubble cells, beside a 1.5 pt line in the bot's colour
  (`Bot.chatsTint`'s rule). While its reply has nothing to show: its own "… is thinking…" line.
- **Folded** afterwards: one centred line like the chat's other grouped lines, "Flight on Friday · 4 messages ›"
  (`…|thf:<key>`).
- Opening-message attachments stay visible in both open and folded previews: up to three 48 pt rounded photos
  (the third says `+N` for more), existing named file rows, and the existing audio bubble for a voice memo. Photos
  align with the opening message's speaker edge (right for yours, left for the bot), directly above its text with
  the normal attachment-caption gap. The
  preview uses the child session's media snapshot, retained when an idle thread is released and hydrated from stored
  message attachments when reading history. No attachment is inferred when history has none. VoiceOver names the
  photo count, files and memo; tapping any part still opens the thread.
- A tap on either opens the thread's own chat. The bubble above a thread ends its run (it keeps its tail).

## 6. The thread's own chat

A full chat with the same bot: the bot's face stays in the bar beside the thread's title (its own short title once
it has one), with the bot's name under it. Its hidden seed draws nothing.

- **iPhone, iPad**: pushed over the bot chat; Back returns to it.
- **Mac**: it fills the pane beside the chat (where Info, Steps, Files and Helpers live), under its title, so the
  main chat stays in view; ✕ brings the tabs back, and so does opening another chat. In a window too narrow for the
  pane it is pushed over the chat instead. While both are on screen the thread is the focused chat; the bot chat
  beside it raises no alert for its own reply, and is the focused chat again when the pane closes.

## 7. Not in this version

- A thread and the main chat are not told what the other did after the thread began.
- Threads older than the newest 50 Sessions rows are not listed by the gateway's sidebar, so their folded lines are
  not drawn on a device that did not start them this run.
- No "Threads" list of its own: a bot's threads are its chats under Sessions.

## 8. Checking it

- Unit: `Tests/Chat/ThreadsTests.swift` (seed, anchor, open/folded, rows, layout); `Tests/Chat/ThreadBusySendTests.swift`
  (explicit handover hooks) and `Tests/Chat/ServerQueueTests.swift` (the normal send path).
- No gateway: `-HQDemoChat 12 -HQDemoAutoOpen -HQDemoThreads [later]` with `-HQDemoSend <request> -HQDemoHoldStep
  -HQDemoDraft <question> -HQDemoThreadTap <s>` and `-HQDemoThreadOpen <s>` (`App/Chat/Threads/ThreadsDemo.swift`).
- Stand-in gateway: `scripts/fixtures/sessions-gateway.py` keeps a new chat's parent and seed, and
  `/__fixture/mode {"prompts":"hold","threads":"reply","answer":"…"}` holds the main reply while a thread answers;
  the app: `-HQDebugOpenBot default -HQDebugSend <request> -HQDebugThread <question> [-HQDebugThreadOpen <s>]`.
- §9 in the app: `UITests/sessions/SessionsTests+BusyThread.swift` on that stand-in with `{"owned":true}` (every chat
  that is not a thread refuses prompts as one held by a scheduled job does).

## 9. Messages in a busy chat

Sending to a busy bot keeps the message in the open conversation. This also applies when a background job has
the chat or a message leaves the offline outbox. Starting a thread requires an explicit action from §2.

**Send While Replying** controls ordinary text. **Steer** asks Hermes to apply the message to the current reply.
**Queue** waits for a later turn. A choice on one message takes precedence over the setting. A definite refusal
to steer can safely fall back to Queue. If delivery is uncertain, HQ offers **Check** and avoids a second send.

On a session authority that supports queue holds, HQ submits eligible queued text in order and shows accepted
messages as **Received by Hermes**. The server can continue after HQ closes. HQ reconciles the queue by input
ID, so typing the same words twice still creates two messages. Stop holds the queue until Resume or new input.
Older gateways and messages that still need local preparation keep using the local queue.

Minimizing a question on Apple leaves the message field available. The question keeps its own draft and needs an
explicit answer or skip. Sending ordinary chat text while a question waits leaves the question open.
