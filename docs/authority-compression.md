# Authority compression

`/compress` and `/compact` use the shared slash runner on iPhone, iPad and Mac Catalyst.

## Public contract checked

NousResearch/hermes-agent at `9c99107ba4eeb51504ef9dae550817a9bdcb5f5c`:

- `apps/desktop/src/api/canonical-protocol.ts`: `session.compress` becomes `session.mutate`,
  operation `compress`, with the complete original argument in `payload.focus` (empty argument → `{}`).
- `gateway/session_mutation_compress.py`: a focus-only payload is parsed by the common manual-compression parser.
  `here [N]`, `--preview` and `--dry-run` therefore retain their server semantics. Structured payloads may instead
  contain `focus`, `preview`, `partial` and `keep_last` (`keep_last` requires `partial: true`).
  `--aggressive` is refused as `unsupported_compress_options`.
- `persistence/authority/runtime.py`: both `expected_revision` and `expected_generation` are required for compression.
- `persistence/sqlite/authority/_mutation.py` and `_mutation_publish.py`: a committed receipt contains `session_id`
  (the logical owner), `operation`, `revision`, `execution_generation`, `target_session_id`,
  `previous_target_session_id`, `message_count` and `summary`. Unlike legacy `session.compress`, the receipt does
  **not** contain `before_messages`, `after_messages`, `removed`, `usage` or `info`.
- `gateway/session_mutation_compress.py`: preview returns `status: preview`, `lines`, `head_count`, `tail_count` and
  `message_count`; noop returns `status: noop` and `summary`. Neither writes a mutation receipt.
- `gateway/session_commands.py`: compression is not an allowed plain command on the authority.

The app resumes before mutation to obtain the owner and fences (snapshot REST fallback as for branching).
A timeout or disconnected reply retains the request identity for an exact retry. A fence refusal is not
silently rerun against a changed transcript. After a successful mutation, the app resumes the logical owner
again for current usage, keeps runtime routing on that owner, and follows `target_session_id` /
`stored_session_id` for stored-history reads. Failure of that read cannot turn a committed compression into
an apparent failure. Preview does not update usage or lineage. Legacy gateways retain `session.compress`
and its existing missing-method fallback; authority gateways never use that command fallback.

`web/src/lib/session-mutations.ts` is an HTTP metadata/import mutation helper, not a compression caller.
The Desktop canonical adapter is the compression reference. The checked public source splits preparation
into `session_mutation_compress.py`; it is not implemented inline in `session_mutations.py`.

## Regression coverage

`CompressMutationTests` covers canonical argument forwarding, fences and snapshot fallback, preview/dry-run,
usage, physical lineage versus logical runtime, named refusals, lost-reply replay, failed post-commit refresh,
and busy/concurrent guards. `MenusSlashTests` retains legacy compression and fallback coverage.
The current `scripts/fixtures` gateways do not implement `session.mutate`; authority advertisement alone
is not sufficient to run an authority-compression integration against them.
