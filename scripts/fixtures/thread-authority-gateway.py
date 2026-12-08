#!/usr/bin/env python3
"""Demo-only authority thread regression gateway; loopback, stdlib, no upstream/model.

Run with --port 9837 --credentials /tmp/thread-demo.json, or --self-test.
Uses vendored fixtures, not a separate reference checkout. The parent bot chat has
240 synthetic rows. Hold an older message, Reply in Thread, and send a question.
The authority create path rejects messages with RPC 4001 invalid_params. A valid
create stays empty; prompt.submit accepts api_text as model-only seed, while only
text is persisted. The reply is synthetic, not evidence of model inference.
POST /__fixture/mode {"failCreate":true} forces even valid creates to fail for
Remove testing; false restores success. GET /__fixture/state records all RPCs.
POST /__fixture/reset restores the long chat and clears failures and the ledger.
"""
import importlib.util
import os
import pathlib
import sys
import time

ROOT = pathlib.Path(__file__).resolve().parents[2]
os.environ['HQN_FIXTURE_DIR'] = str(ROOT / 'windows/ci/fixtures')
spec = importlib.util.spec_from_file_location('thread_sessions', pathlib.Path(__file__).with_name('sessions-gateway.py'))
base = importlib.util.module_from_spec(spec)
spec.loader.exec_module(base)

_original_seed = base.seed
_original_rpc = base.rpc
# Deliberately narrow fixture subset of the authority create policy. In particular,
# messages/parent seed imports are not supported. Do not copy the sidecar contract.
CREATE_FIELDS = {'profile', 'source', 'request_id', 'cwd', 'cwd_explicit', 'follow_profile_config'}


def seed():
    _original_seed()
    base.BOTS[:] = [('default', 'Otto', 'Synthetic thread demo')]
    base.BOT_NAMES.clear()
    base.BOT_NAMES['default'] = 'Otto'
    rows = []
    for index in range(120):
        rows.extend([
            {'role': 'user', 'content': f'Demo planning note {index + 1}: keep the kite blue.'},
            {'role': 'assistant', 'content': f'Demo checkpoint {index + 1}: the blue kite plan is ready. This is invented context for thread testing.'},
        ])
    base.add_session(base.bot_chat_id('default'), 'default', 'Bot Chat', rows, base.now() - 60, hidden=True)
    base.MODE.update(sessionAuthority=True, prompts='reply', answer='Demo thread reply: the kite stays blue.')


def rpc(method, params):
    if method == 'session.create' and (base.MODE.get('failCreate') or set(params) - CREATE_FIELDS):
        with base.lock:
            base.state['rpc'].append({'method': method, 'params': params, 'refused': 'invalid_params', 'code': 4001})
        raise base.Fault(4001, 'invalid_params')
    if method == 'prompt.submit' and params.get('api_text'):
        # Never persist api_text. It is available to the synthetic model path only.
        if 'blue kite' not in params['api_text'] or params.get('text', '') not in params['api_text']:
            raise base.Fault(4001, 'invalid demo thread context')
    return _original_rpc(method, params)


base.seed = seed
base.rpc = rpc
base.fx.rpc = rpc


def self_test():
    base.reseed()
    assert base.MODE['sessionAuthority'] is True
    parent = base.bot_chat_id('default')
    assert len(base.SESSIONS[parent]['messages']) == 240
    valid = {'profile': 'default', 'source': 'gui', 'request_id': 'demo-create'}
    for extra in ({'messages': []}, {'messages': [{'role': 'user', 'content': 'demo'}]}, {'unknown': True}):
        try:
            rpc('session.create', {**valid, **extra})
            raise AssertionError('invalid create accepted')
        except base.Fault as error:
            assert error.code == 4001 and error.message == 'invalid_params'
    assert not base.PENDING
    made = rpc('session.create', valid)
    sid = made['stored_session_id']
    assert sid != parent and base.PENDING_SEED[sid]['seed'] == []
    assert rpc('session.resume', {'session_id': made['session_id']})['message_count'] == 0
    question = 'Which color should it be?'
    rpc('prompt.submit', {'session_id': made['session_id'], 'text': question,
                          'submission_id': 'demo-submit', 'api_text': 'Context: blue kite\n' + question})
    time.sleep(.6)
    assert [row['content'] for row in base.SESSIONS[sid]['messages']] == [question, base.MODE['answer']]
    assert len(base.SESSIONS[parent]['messages']) == 240
    base.MODE['failCreate'] = True
    try:
        rpc('session.create', valid)
        raise AssertionError('forced failure accepted')
    except base.Fault as error:
        assert error.code == 4001 and error.message == 'invalid_params'
    base.reseed()
    assert not base.MODE.get('failCreate') and not base.state['rpc']
    print('PASS: rejected seed/unknown fields, empty create/resume, model-only context, session-isolated history/reply, forced failure, reset')


if __name__ == '__main__':
    if '--self-test' in sys.argv:
        self_test()
    else:
        base.main()
