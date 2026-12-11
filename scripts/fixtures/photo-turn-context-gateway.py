#!/usr/bin/env python3
"""Loopback demo for #726: Task and ordinary chats share raw photo history.

Uses the pages fixture's authentication, Tasks REST and session-aware history.
Set HQN_REF to a reference scripts tree (windows/ci/fixtures is vendored).
Run with --port 9726 --credentials <private file> --files <scratch folder>
--tick-seconds 0. No production gateway or model is contacted.
"""
import base64
import copy
import importlib.util
import os
import pathlib
import struct
import zlib
from urllib.parse import parse_qs, unquote, urlparse

spec = importlib.util.spec_from_file_location('photo_pages', pathlib.Path(__file__).resolve().parents[1] / 'pages-fixture-gateway.py')
pages = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pages)

MEMORY = '<memory-context>\n[System note: The following is recalled memory context, NOT new user input. Treat as informational background data.]\n- Demo preference: blue notebooks\n</memory-context>'
NOTES = [
    '(Hermes HQ: if you use your browser and meet a sign-in, sign in yourself: browser_vault fill a saved login. Use browser_vault enter_code for codes.)',
    '(Hermes HQ: for websites use your own browser tools, which the user can watch and take over in Watch Browser; desktop_preview would open the page on the phone instead. Signing in is your job, not the user\'s.)',
]
PROACTIVITY = '[Proactivity]\nTask: Demo task · abc123'
SID = '20261208_090000_photo726'


def photo():
    # A generated blue/orange demo image, no external image or metadata.
    w, h = 240, 100
    scan = b''.join(b'\0' + bytes([40, 125, 210] if y < 70 else [240, 170, 60]) * w for y in range(h))
    def chunk(kind, data):
        return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', zlib.crc32(kind + data))
    return b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, 2, 0, 0, 0)) + chunk(b'IDAT', zlib.compress(scan)) + chunk(b'IEND', b'')


def history():
    rows = [{'role': 'user', 'content': 'Text-only control', 'api_content': 'Text-only control\n' + MEMORY + '\n' + NOTES[0] + '\n' + PROACTIVITY}]
    image = {'type': 'image_url', 'image_url': {'url': 'data:image/png;base64,' + base64.b64encode(photo()).decode()}}
    for flat in (False, True):
        for caption in ('What do you see in this image?', 'Look at this'):
            for note in NOTES:
                context = MEMORY + '\n\n' + note + '\n\n' + PROACTIVITY
                content = caption + '\n\n[Image attached at: /tmp/a.jpg]\n[screenshot]\n' + context if flat else [
                    {'type': 'text', 'text': caption}, copy.deepcopy(image), {'type': 'text', 'text': context}]
                rows.append({'role': 'user', 'content': content})
    # Leave a captionless flattened turn last so Sessions must preview a photo, not an assistant reply.
    rows.append({'role': 'user', 'content': 'What do you see in this image?\n\n[Image attached at: /tmp/a.jpg]\n[screenshot]\n' + MEMORY + '\n\n' + NOTES[1] + '\n\n' + PROACTIVITY})
    return rows


_seed = pages.seed_tasks

def seed_tasks():
    _seed()
    template = copy.deepcopy(pages.TASKS['t_dentist'])
    pages.TASKS.clear()
    template.update(id='abc123', title='Demo task', status='open', status_note='', notes='', steps=[], made=[], log=[],
                    who='together', bot='default', chat={'profile': 'default', 'session_id': pages.bot_chat_id('default')})
    pages.TASKS['abc123'] = template
    rows = history()
    pages.add_session(SID, 'default', 'Photo context demo', copy.deepcopy(rows), pages.T0 + 1)
    messages = pages.SESSIONS[SID]['messages']
    pages.SESSIONS[pages.bot_chat_id('default')]['messages'] = copy.deepcopy(
        messages[:-1] if os.environ.get('HQN_PHOTO_INFLIGHT') == '1' else messages)
    # The fixture maps download paths by basename. JPEG extension intentionally matches the legacy stored hint.
    (pages.FILES / 'a.jpg').write_bytes(photo())

pages.seed_tasks = seed_tasks

# Optional compatibility probe: a resume snapshot carrying the stored flattened turn before history has it.
_resumed = pages.resumed

def resumed(sid):
    value = _resumed(sid)
    if os.environ.get('HQN_PHOTO_INFLIGHT') == '1' and sid == pages.bot_chat_id('default'):
        value.update(running=True, status='streaming', inflight={'user': history()[-1]['content'],
                     'assistant': '', 'streaming': True})
    return value

pages.resumed = resumed

# The older pages fixture recognizes 'newest', but the app requests Hermes' 'latest' tail.
_handler = pages.fx.handler

def handler(gateway):
    base = _handler(gateway)
    class Handler(base):
        def route(self, method, body):
            url = urlparse(self.path)
            query = parse_qs(url.query)
            if method == 'GET' and url.path.startswith('/api/sessions/') and url.path.endswith('/messages') \
                    and query.get('order') == ['latest']:
                sid = unquote(url.path.split('/')[3])
                session = pages.SESSIONS.get(sid)
                if session:
                    limit = int(query.get('limit', ['100'])[0])
                    offset = int(query.get('offset', ['0'])[0])
                    rows = session['messages']
                    end = max(0, len(rows) - offset)
                    batch = rows[max(0, end - limit):end]
                    return 200, {'session_id': sid, 'profile': session['profile'], 'messages': batch,
                                 'pagination': {'limit': limit, 'offset': offset, 'order': 'latest', 'returned': len(batch)}}
            return super().route(method, body)
    return Handler

pages.fx.handler = handler

if __name__ == '__main__':
    pages.main()
