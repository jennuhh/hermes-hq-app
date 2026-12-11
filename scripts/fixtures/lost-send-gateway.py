#!/usr/bin/env python3
"""Demo-only lost-send/compaction gateway, using the vendored performance fixture.

Run with --port and --credentials (outside the repository). No upstream calls.
POST /__lost/reset seeds numbered history and arms one nonpersisting disconnect.
POST /__lost/compact keeps the same stored/runtime session ids, replaces old history
with summary rows and rewrites the kept tail under ids above the lost-send anchor.
GET /__lost/state exposes phase, history reads and the synthetic send ledger.
POST /__fixture/finish emits a later live reply. Pages are capped at twelve rows
so scrolling to older history exercises the real paging path.
"""
import importlib.util
import json
import pathlib
import time
from urllib.parse import parse_qs, urlparse

ROOT = pathlib.Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location(
    'lost_perf', ROOT / 'windows/ci/fixtures/performance-fixture-gateway.py')
perf = importlib.util.module_from_spec(spec)
spec.loader.exec_module(perf)
base = perf.base
STATE = {'phase': 'initial', 'reads': []}


def reset():
    with base.LOCK:
        now = int(time.time()) - 3600
        base.MESSAGES['default'] = [
            {'role': 'user' if i % 2 == 0 else 'assistant',
             'content': f'Demo history {i + 1:02d}: preparing the garden plan.',
             'row_id': 100 + i, 'timestamp': now + i * 30}
            for i in range(32)]
        base.NEXT_ROW = 132
        base.PLANS[:] = [{'persist': False, 'disconnect': True}]
        base.LEDGER.clear()
        STATE.update(phase='initial', reads=[])


def compact():
    with base.LOCK:
        now = int(time.time()) - 3600
        # Summary lineage retains low ids; the rewritten tail has new ids. None
        # of the old tail ids (including the send's anchor 131) survives.
        summaries = [
            {'role': 'user' if i % 2 == 0 else 'assistant',
             'content': f'Demo summary {i + 1:02d}: earlier garden decisions.',
             'row_id': 10 + i, 'timestamp': now + i * 30}
            for i in range(24)]
        tail = [
            {'role': 'user' if i % 2 == 0 else 'assistant',
             'content': f'Compacted tail {i + 1:02d}: saved before the uncertain send.',
             'row_id': 200 + i, 'timestamp': now + 1200 + i * 30}
            for i in range(6)]
        base.MESSAGES['default'] = summaries + tail
        base.NEXT_ROW = 206
        STATE['phase'] = 'compacted'


parent_handler = base.handler


def handler(gateway):
    parent = parent_handler(gateway)

    class Handler(parent):
        def do_GET(self):
            parsed = urlparse(self.path)
            if parsed.path == '/__lost/state':
                with base.LOCK:
                    return self.reply(200, {**STATE, 'ledger': list(base.LEDGER),
                        'session_id': base.voice.SIDS['default'],
                        'messages': list(base.MESSAGES['default'])})
            if parsed.path.startswith('/api/sessions/') and parsed.path.endswith('/messages'):
                query = parse_qs(parsed.query)
                profile = query.get('profile', [None])[0] or next(
                    (p for p, sid in base.voice.SIDS.items() if sid in parsed.path), 'default')
                offset = max(0, int(query.get('offset', ['0'])[0]))
                limit = min(12, max(1, int(query.get('limit', ['12'])[0])))
                order = query.get('order', ['latest'])[0]
                with base.LOCK:
                    rows = list(base.MESSAGES[profile])
                    page = rows[::-1][offset:offset + limit][::-1] if order == 'latest' else rows[offset:offset + limit]
                    STATE['reads'].append({'phase': STATE['phase'], 'offset': offset,
                        'row_ids': [r['row_id'] for r in page]})
                return self.reply(200, {'session_id': base.voice.SIDS[profile],
                    'profile': profile, 'messages': page, 'pagination': {
                        'limit': limit, 'offset': offset, 'order': order,
                        'returned': len(page), 'has_more': offset + len(page) < len(rows),
                        'next_offset': offset + len(page)}})
            return super().do_GET()

        def do_POST(self):
            if urlparse(self.path).path in ('/__lost/reset', '/__lost/compact'):
                self.rfile.read(int(self.headers.get('Content-Length') or 0))
                reset() if self.path == '/__lost/reset' else compact()
                return self.reply(200, {'ok': True, 'phase': STATE['phase']})
            return super().do_POST()

    return Handler


base.handler = handler
reset()
if __name__ == '__main__':
    base.main()
