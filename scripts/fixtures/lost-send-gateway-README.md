# Lost send after compaction (demo only)

`lost-send-gateway.py` uses the vendored performance gateway; no external reference
checkout is required. All conversations are invented. Credentials and screenshots
belong outside the repository.

1. Start `python3 scripts/fixtures/lost-send-gateway.py --port 9821 --credentials <private-file>`.
2. Launch a DEBUG simulator build with the existing `HQN_SIGNIN_URL`,
   `HQN_SIGNIN_USERNAME`, `HQN_SIGNIN_PASSWORD` environment variables, using the
   credentials file. Pass `-HQDebugResetAccounts YES -HQDebugResetSessionsView YES
   -HQDebugOpenBot default -HQDebugNoWarmer YES`. ResetSessionsView also clears
   locally kept lost sends from a previous run; ResetAccounts alone does not.
   Never put credentials in launch arguments.
3. Wait for Demo history 32, then send `Please save the blue garden plan.`. The
   gateway receives `prompt.submit`, records it, does not persist the prompt, and
   disconnects before acknowledging. The app must show **Delivery unconfirmed**.
4. Allow the local lost-send file to flush, terminate the app, and POST `{}` to
   `/__lost/compact`. This keeps the session identity, removes original row ids,
   and replaces the history with summary segments and a rewritten kept tail.
5. Relaunch without resetting accounts. On the old implementation the restored
   bubble is inserted before Compacted tail 01, inside the history. On the fix it
   appears below Compacted tail 06, at the end of the visible chat.
6. POST `{"text":"Live demo reply after the uncertain send."}` to
   `/__fixture/finish`. Without reopening the chat, the live reply should append
   below the uncertain bubble. The restored bubble is not a pinned footer.
7. Scroll to older messages. `/__lost/state` records paginated history requests;
   offsets above zero prove the older-page endpoint was exercised. The chat
   prefetches up to six screens ahead, so this short fixture may page everything
   before a manual scroll. Older summary segments should prepend above the lost
   bubble, which remains marked.

`POST /__lost/reset` resets the transcript and arms one more dropped send. Use a
clean account reset for each independent run, not between losing and restoring a
send. `GET /__lost/state` supplies the exact demo transcript, stable session id,
read offsets and send ledger for evidence. The latest page is capped at twelve
rows so older paging is exercised with a small transcript.
