#!/usr/bin/env python3
"""Synthetic queue-to-thread screenshot fixture: sessions/threads plus the existing voice fixture's uploads.

Uses the same arguments and HQN_REF as sessions-gateway.py. Set /__fixture/mode to
{"prompts":"hold","threads":"reply","keepAlive":true,"answer":"The garden notes are ready."}.
The state ledger records uploads and image.attach destinations; no upstream is contacted.
"""
import importlib.util
import pathlib
import threading
import time
from urllib.parse import urlparse

spec = importlib.util.spec_from_file_location('queue_sessions', pathlib.Path(__file__).with_name('sessions-gateway.py'))
sessions = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sessions)
base_rpc = sessions.rpc
pending = {}


def rpc(method, params):
    if method in ('image.attach', 'image.detach'):
        sid = sessions.find_session(params.get('session_id')) or sessions.pending_sid(params.get('session_id'))
        if not sid:
            raise sessions.Fault(4001, 'Session not found')
        path = params.get('path', '')
        uploads = sessions.fx.state['uploads']
        if method == 'image.attach' and not any(item['path'] == path for item in uploads):
            raise sessions.Fault(4016, 'Image was not uploaded')
        with sessions.lock:
            sessions.state['rpc'].append({'method': method, 'params': params})
            if method == 'image.attach':
                pending.setdefault(sid, []).append(path)
            else:
                pending[sid] = [value for value in pending.get(sid, []) if value != path]
        return {'attached': True, 'path': path, 'count': len(pending.get(sid, []))}
    result = base_rpc(method, params)
    if method == 'prompt.submit':
        sid = sessions.find_session(params.get('session_id'))
        with sessions.lock:
            images = pending.pop(sid, [])
            if images and sid in sessions.SESSIONS:
                rows = sessions.SESSIONS[sid]['messages']
                user = next((row for row in reversed(rows) if row.get('role') == 'user'), None)
                if user is not None:
                    user['content'] += ''.join('\n@image:' + path for path in images)
    return result


sessions.rpc = rpc
base_prompt = sessions.run_prompt


def run_prompt(sid, text):
    result = base_prompt(sid, text)
    held = sessions.SESSIONS[sid]
    if sessions.MODE.get('keepAlive') and not (held.get('parent') or held.get('seeded')):
        def progress():
            time.sleep(0.3)
            sessions.emit('message.delta', sid, {'text': 'Reviewing the garden plan…'})
            while sessions.SESSIONS.get(sid) is held and held.get('running'):
                time.sleep(5)
                if sessions.SESSIONS.get(sid) is held and held.get('running'):
                    sessions.emit('message.delta', sid, {'text': ' '})
        threading.Thread(target=progress, daemon=True).start()
    return result


sessions.run_prompt = run_prompt
base_handler = sessions.fx.handler


def handler(gateway):
    base = base_handler(gateway)
    uploads = sessions._handler(gateway)

    class Handler(base):
        def do_POST(self):
            if urlparse(self.path).path == '/api/files/upload-stream':
                sessions.fx.ACCEPT_PROMPTS = True
                return uploads.do_POST(self)
            return super().do_POST()

        def do_GET(self):
            if urlparse(self.path).path == '/__fixture/state':
                with sessions.lock:
                    return self.reply(200, {**sessions.state, 'uploads': sessions.fx.state['uploads']})
            return super().do_GET()
    return Handler


sessions.fx.handler = handler
if __name__ == '__main__':
    sessions.main()
