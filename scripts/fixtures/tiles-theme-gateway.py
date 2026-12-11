#!/usr/bin/env python3
"""Synthetic Tiles theme stress gateway; no upstream traffic.

Uses the pages fixture's sign-in/file/session routes. Pin the twelve numbered HTML
artifacts with -HQPagesPinPages YES, then open Tiles. Each fills its tile and labels
CSS prefers-color-scheme plus the app prelude's foreground. Scroll beyond the live
view cap, switch dashboard pages, background, refresh and toggle appearance.
HQN_REF must contain scripts/action-voice-fixture-gateway.py (the vendored
windows/ci/fixtures files can be linked into a private reference directory).
"""
import importlib.util
import pathlib
import time

spec = importlib.util.spec_from_file_location('tiles_theme_pages', pathlib.Path(__file__).resolve().parents[1] / 'pages-fixture-gateway.py')
pages = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pages)


def tile(number, port):
    html = '''<!doctype html><html><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="hq-tile-refresh" content="30"><title>Demo tile %02d</title>
<style>
html,body{margin:0;padding:0;width:100%%;height:100%%;overflow:hidden}
body{box-sizing:border-box;padding:14px;background:#fff3db;color:var(--foreground);font:16px -apple-system}
h1{font-size:23px;margin:0 0 12px}.mode:after{content:'LIGHT'}
@media(prefers-color-scheme:dark){body{background:#102638}.mode:after{content:'DARK'}}
html[data-start=light] body{background:#fff3db}html[data-start=dark] body{background:#102638}
html[data-start=light] .mode:after{content:'LIGHT / JS'}html[data-start=dark] .mode:after{content:'DARK / JS'}
small{display:block;margin-top:8px;color:var(--muted-foreground)}
button{margin-top:12px;border:1px solid var(--border);border-radius:8px;background:var(--card);padding:6px;color:var(--foreground)}
</style></head><body><h1>Tile %02d</h1><b class="mode"></b>
<small>Demo theme check</small><button onclick="hermes.refresh()">Refresh</button>
</body></html>''' % (number, number)
    if number % 2 == 0:
        html = html.replace('</head>', "<script>document.documentElement.dataset.start=matchMedia('(prefers-color-scheme:dark)').matches?'dark':'light'</script></head>")
    if number > 3:
        html = html.replace('</body>', '<img alt="" width="1" height="1" src="http://127.0.0.1:%s/__fixture/theme-resource"></body>' % port)
    return html


base_files = pages.make_files
base_sessions = pages.seed_sessions


def make_files(port):
    base_files(port)
    for number in range(1, 13):
        (pages.FILES / ('demo-theme-%02d.html' % number)).write_text(tile(number, port))


def seed_sessions():
    base_sessions()
    # Keep only canonical chats plus these demo artifacts; unrelated static sample
    # pages deliberately have fixed light backgrounds and aren't theme probes.
    for sid in list(pages.SESSIONS):
        if sid not in {pages.bot_chat_id(bot[0]) for bot in pages.BOTS}:
            del pages.SESSIONS[sid]
    pages.add_session('s-theme-tiles', 'default', 'Demo theme tiles', [
        {'role': 'assistant', 'content': 'MEDIA:%s/tiles/demo-theme-%02d.html' % (pages.HOME, number)}
        for number in range(1, 13)
    ], pages.now())


base_handler = pages.fx.handler


def handler(gateway):
    class Handler(base_handler(gateway)):
        def do_GET(self):
            if self.path == '/__fixture/theme-resource':
                # A slow image keeps snapshot draws queued long enough to inspect
                # the previous picture while the new appearance is being drawn.
                time.sleep(3)
                return self.answer(200, ('image/png', pages.png(1, 1, lambda x, y: (16, 38, 56))))
            return super().do_GET()
    return Handler


pages.fx.handler = handler
pages.make_files = make_files
pages.seed_sessions = seed_sessions
if __name__ == '__main__':
    pages.main()
