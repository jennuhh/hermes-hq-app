#!/usr/bin/env python3
"""Profile isolation smoke test for the demo settings gateway. Uses an ephemeral loopback port."""
import http.cookiejar
import importlib.util
import json
import pathlib
import threading
import unittest
import urllib.request
from http.server import ThreadingHTTPServer


class SettingsProfileFixtureTests(unittest.TestCase):
    def test_profile_config_models_and_delegation_are_isolated(self):
        path = pathlib.Path(__file__).with_name('settings-gateway.py')
        spec = importlib.util.spec_from_file_location('settings_fixture', path)
        fixture = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(fixture)
        fixture.S = fixture.seed()
        fixture.OWN_PROFILE_CONFIGS = True
        gateway = fixture.voice.auth.Gateway('demo', 'fixture-password', True, None, hermes=True)
        server = ThreadingHTTPServer(('127.0.0.1', 0), fixture.handler(gateway))
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()))

        def request(method, path, body=None):
            data = None if body is None else json.dumps(body).encode()
            req = urllib.request.Request(f'http://127.0.0.1:{server.server_port}{path}', data=data,
                                         headers={'Content-Type': 'application/json'}, method=method)
            with opener.open(req) as response:
                return json.load(response)

        try:
            request('POST', '/auth/password-login', {'username': 'demo', 'password': 'fixture-password'})
            request('PUT', '/api/config?profile=ivy', {'config': {'agent': {'max_turns': 21}}})
            self.assertEqual(request('GET', '/api/config?profile=ivy')['agent']['max_turns'], 21)
            self.assertNotEqual(request('GET', '/api/config')['agent']['max_turns'], 21)
            request('POST', '/api/model/set?profile=ivy', {'scope': 'main', 'provider': 'anthropic', 'model': 'demo-model'})
            self.assertEqual(request('GET', '/api/model/info?profile=ivy')['model'], 'demo-model')
            self.assertNotEqual(request('GET', '/api/model/info')['model'], 'demo-model')
            before = request('GET', '/api/model/moa')
            changed = request('GET', '/api/model/moa?profile=ivy')
            changed['presets']['demo'] = changed['presets'].pop(next(iter(changed['presets'])))
            changed['default_preset'] = 'demo'
            request('PUT', '/api/model/moa?profile=ivy', changed)
            self.assertIn('demo', request('GET', '/api/model/moa?profile=ivy')['presets'])
            self.assertEqual(request('GET', '/api/model/moa'), before)
            request('PUT', '/api/delegation/backend?profile=ivy', {'backend': 'model_map'})
            request('PUT', '/api/delegation/backends/model_map?profile=ivy', {'options': [], 'default': 'demo'})
            routing = request('GET', '/api/delegation/routing?profile=ivy')
            self.assertEqual(routing['configured'], 'model_map')
            self.assertEqual(routing['model_map']['default'], 'demo')
            self.assertEqual(request('GET', '/api/delegation/routing')['configured'], 'default')
            self.assertTrue(any(row['path'] == '/api/config?profile=ivy' and row['method'] == 'PUT'
                                for row in fixture.S['rest']))
        finally:
            server.shutdown()
            server.server_close()
            thread.join()


if __name__ == '__main__':
    unittest.main()
