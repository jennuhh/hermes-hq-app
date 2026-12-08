#!/usr/bin/env python3
"""Offline self-test of the invented lost-send compaction lineage."""
import importlib.util
import pathlib
import unittest

spec = importlib.util.spec_from_file_location('lost_send_fixture',
    pathlib.Path(__file__).with_name('lost-send-gateway.py'))
fixture = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fixture)


class LostSendFixtureTests(unittest.TestCase):
    def test_compaction_rewrites_anchor_but_keeps_session(self):
        fixture.reset()
        base = fixture.base
        session = base.voice.SIDS['default']
        original = list(base.MESSAGES['default'])
        anchor = original[-1]['row_id']
        self.assertEqual(anchor, 131)
        self.assertEqual(base.PLANS, [{'persist': False, 'disconnect': True}])
        fixture.compact()
        rows = base.MESSAGES['default']
        self.assertEqual(base.voice.SIDS['default'], session)
        self.assertFalse(set(r['row_id'] for r in original) & set(r['row_id'] for r in rows))
        self.assertEqual(len(rows), 30)
        self.assertEqual(next(i for i, row in enumerate(rows) if row['row_id'] > anchor), 24)
        self.assertTrue(all('Compacted tail' in r['content'] for r in rows[-6:]))
        self.assertTrue(all(r['timestamp'] < __import__('time').time() - 60 for r in rows))
        self.assertEqual(base.NEXT_ROW, 206)

    def test_reset_is_repeatable(self):
        fixture.compact()
        fixture.reset()
        self.assertEqual(len(fixture.base.MESSAGES['default']), 32)
        self.assertEqual(fixture.STATE, {'phase': 'initial', 'reads': []})
        self.assertFalse(fixture.base.LEDGER)


if __name__ == '__main__':
    unittest.main()
