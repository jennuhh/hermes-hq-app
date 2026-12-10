#!/usr/bin/env python3
"""Loopback-only quote selection chat. Reuses the vendored authenticated performance fixture.

Run with --port and --credentials, then open the default bot. /__fixture/state retains the exact Markdown sends.
All words are invented; this fixture never forwards traffic to a model or another gateway.
"""
import importlib.util
import pathlib

source = pathlib.Path(__file__).resolve().parents[2] / 'windows/ci/fixtures/performance-fixture-gateway.py'
spec = importlib.util.spec_from_file_location('quote_performance', source)
performance = importlib.util.module_from_spec(spec)
spec.loader.exec_module(performance)
base = performance.base

with base.LOCK:
    base.MESSAGES['default'] = []
    base.append('default', 'user', 'How could we make the next release easier to review?')
    base.append('default', 'assistant',
                'Start with a small pilot. Choose one workflow and give the team enough time to use it before expanding the scope. '
                'A short trial makes it easier to notice details that a checklist can miss.\n\n'
                'Keep the feedback loop short. Ask people what felt clear, what slowed them down, and which change would help most. '
                'Collect a few concrete examples rather than a long list of wishes.\n\n'
                'After the pilot, compare the results with the original goal. Keep the parts that worked and revise the parts that did not. '
                'Write down the decision so the next review starts from shared context.')

if __name__ == '__main__':
    base.main()
