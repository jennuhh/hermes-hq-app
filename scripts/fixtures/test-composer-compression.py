#!/usr/bin/env python3
"""Synthetic compression fixture contract; set HQN_REF as for composer-gateway.py."""
import importlib.util
import pathlib
import threading
import time
import unittest

spec = importlib.util.spec_from_file_location('composer', pathlib.Path(__file__).with_name('composer-gateway.py'))
fixture = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fixture)


class CompressionFixtureTests(unittest.TestCase):
    def test_correction_is_buffered_then_streamed_once(self):
        fixture.reset()
        fixture.set_mode({'redirect': 'compressing'})
        base = fixture.b47
        profile = 'default'
        params = {'session_id': base.resumed(profile)['session_id'], 'text': 'Include the demo checklist.',
                  'execution_generation': 1}
        base.RUNNING[profile] = True
        base.CANCEL[profile] = threading.Event()
        frames = []
        original_emit = base.emit
        base.emit = lambda p, kind, payload=None: frames.append((kind, payload))
        worker = threading.Thread(target=fixture.composer_stream, args=(profile, {}))
        try:
            rejected = fixture.composer_rpc('session.redirect', params)
            self.assertEqual(rejected['status'], 'rejected')
            self.assertNotIn('delivered', rejected)
            self.assertEqual(fixture.CORRECTIONS, [])
            self.assertEqual(fixture.composer_rpc('session.steer', params)['status'], 'queued')
            self.assertFalse(fixture.CORRECTIONS[0]['acknowledged'])
            fixture.CORRECTIONS[0]['readyAt'] = 0
            worker.start()
            deadline = time.monotonic() + 2
            while not fixture.CORRECTIONS[0]['acknowledged'] and time.monotonic() < deadline:
                time.sleep(.02)
            base.CANCEL[profile].set()
            worker.join(2)
            self.assertFalse(worker.is_alive())
            self.assertEqual(sum(params['text'] in (payload or {}).get('text', '') for _, payload in frames), 1)
            self.assertEqual(base.LEDGER[-1]['method'], 'session.steer')
            base.RUNNING[profile] = False
            self.assertEqual(fixture.composer_rpc('session.steer', params)['status'], 'rejected')
            fixture.reset()
            self.assertEqual(fixture.CORRECTIONS, [])
        finally:
            base.CANCEL[profile].set()
            base.emit = original_emit


if __name__ == '__main__':
    unittest.main()
