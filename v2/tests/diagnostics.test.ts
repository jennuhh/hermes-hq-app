import { test } from 'node:test'
import assert from 'node:assert/strict'
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { AppDiagnostics, groupErrors, rejectionText, systemReports } from '../electron/diagnostics'
import { redactDiagnostic, redactLogLine } from '../src/shared/diagnosticRedactor'

test('errors keep their own words and lose credentials, echoed text and private addresses', () => {
  const long = 'x '.repeat(60)
  for (const [input, expected] of [
    [
      'HTTP 401 at https://otto:pw@studio.example.com/api/ws?ticket=abc#frag',
      'HTTP 401 at https://[redacted]@studio.example.com/api/ws?[redacted]',
    ],
    ['Authorization: Bearer abc.def', 'Authorization: [redacted]'],
    ['token=abcdef, next', 'token=[redacted], next'],
    ['Token expired. Basic auth needed', 'Token expired. Basic auth needed'],
    ['bad "' + long + '" here', 'bad "[redacted]" here'],
    ['{"text": ["hello there", {"a": "]"}], "code": 4}', '{"text": [redacted], "code": 4}'],
    ['key sk-abcdefgh12345 and 123e4567-e89b-12d3-a456-426614174000', 'key [redacted] and [redacted]'],
    ['It can’t open the file', 'It can’t open the file'],
  ]) {
    assert.equal(redactDiagnostic(input), expected)
    assert.equal(redactDiagnostic(expected), expected, 'redacting again changes nothing')
  }
  assert.equal(
    redactLogLine('GET https://studio.tail1234.ts.net/x from /Users/me/notes at 10.0.0.8, otto@example.com'),
    'GET https://[address]/x from /Users/[name]/notes at [address], [email]',
  )
  assert.equal(
    redactLogLine('getaddrinfo ENOTFOUND hermes.example.com at 09:00:02 via fd7a:115c::1'),
    'getaddrinfo ENOTFOUND [address] at 09:00:02 via [address]',
  )
  assert.equal(redactLogLine('http://127.0.0.1:9119/api'), 'http://127.0.0.1:9119/api')
})

const facts = {
  system: '26.4',
  platform: 'darwin',
  network: true,
  gateway: 'g1',
  address: 'studio.example.com:9119',
}
test('one launch’s errors, crashes and reconnects are there to copy after the next', (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'hq-diagnostics-'))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  let now = 1_800_000_000_000
  const launch = () => {
    const app = new AppDiagnostics(dir, '2.0', now, () => now)
    app.start()
    return app
  }
  const first = launch()
  first.connection('g1', 'online')
  now += 1000
  first.connection('g1', 'offline')
  now += 2500
  first.connection('g1', 'online')
  first.error('sessions', Error('Gateway unavailable. token=fictional'))
  first.error('sessions', Error('Gateway unavailable. token=fictional'))
  first.error('gatewayUse', Error('Gateway change cancelled.'))
  let view = first.view(facts)
  assert.deepEqual(
    view.errors.map(({ message, count }) => [message, count]),
    [['sessions: Gateway unavailable. token=[redacted]', 2]],
  )
  const gateway = view.sections.find((s) => s.title === 'Gateway')!
  assert.deepEqual(
    gateway.rows.map((row) => row.value),
    ['studio.example.com:9119', 'Connected', '2', '1'],
  )
  assert.deepEqual([gateway.list?.rows[0].value, gateway.list?.rows[0].args], ['Connected in %@ s', ['2.5']])
  assert.match(view.text, /Connected in 2\.5 s/)
  assert.match(view.text, /Address: #[0-9a-f]{6}/)
  assert.doesNotMatch(view.text, /studio\.example\.com|fictional/)
  assert.doesNotMatch(readFileSync(first.log, 'utf8'), /fictional|"g1"/)
  // A second launch while HQ runs must not touch the running copy's records.
  new AppDiagnostics(dir, '2.0', now, () => now).closed()
  assert.ok(existsSync(join(dir, 'running')))
  // It stopped without quitting, then the next run quits normally.
  writeFileSync(join(dir, 'running'), '1.9')
  const second = launch()
  view = second.view(facts)
  assert.equal(view.errors.length, 0)
  assert.equal(view.earlier[0].count, 2)
  assert.equal(view.crashes, 1)
  assert.equal(view.reports[0].kind, 'HQ quit unexpectedly')
  assert.match(view.reports[0].text, /Version 1\.9/)
  assert.equal(view.sections.at(-1)!.rows[0].value, '0', 'an older version’s crash is not this one’s')
  second.hosts = () => ['hq.studio.example']
  second.error('tls', 'Certificate does not match hq.studio.example')
  assert.match(second.view(facts).errors[0].message, /match \[address\]/)
  second.closed()
  assert.equal(launch().view(facts).crashes, 1)
})

test('repeated errors fold, and macOS crash reports keep only the facts and the stack', (t) => {
  assert.deepEqual(
    groupErrors([
      { message: 'a', at: 1 },
      { message: 'b', at: 2 },
      { message: 'a', at: 3 },
    ]),
    [
      { message: 'a', count: 2, at: 3 },
      { message: 'b', count: 1, at: 2 },
    ],
  )
  const dir = mkdtempSync(join(tmpdir(), 'hq-reports-'))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  writeFileSync(
    join(dir, 'HQ Bot-2026-12-01.ips'),
    JSON.stringify({ app_version: '2.0' }) +
      '\n' +
      JSON.stringify({
        exception: { type: 'EXC_BAD_ACCESS', signal: 'SIGSEGV' },
        userID: 501,
        procPath: '/Users/me/HQ Bot.app',
        usedImages: [{ name: 'Electron Framework' }],
        threads: [{}, { triggered: true, frames: [{ imageIndex: 0, imageOffset: 42 }] }],
      }),
  )
  writeFileSync(join(dir, 'HQ Bot-broken.ips'), 'not a report')
  writeFileSync(join(dir, 'Another.ips'), '{}\n{}')
  const [report, ...rest] = systemReports(dir, 'HQ Bot')
  assert.equal(rest.length, 0)
  assert.equal(report.text, 'Version 2.0\nEXC_BAD_ACCESS · SIGSEGV\n0 Electron Framework +42')
  assert.deepEqual(systemReports(join(dir, 'missing'), 'HQ Bot'), [])
})

test('unhandled rejection text preserves errors and never throws or dumps object fields', () => {
  const err = new Error('Gateway failed. token=fictional')
  assert.match(rejectionText(err), /Gateway failed\. token=fictional/)
  const bare = new Error('')
  bare.stack = ''
  assert.equal(rejectionText(bare), 'Error')
  assert.equal(rejectionText('Timeout waiting for reply'), 'Timeout waiting for reply')
  assert.equal(rejectionText({ secret: 'private' }), '[object Object]')
  assert.equal(rejectionText(Object.create(null)), 'object')
  assert.equal(rejectionText(null), 'null')
  assert.equal(rejectionText(undefined), 'undefined')
})

test('unhandled rejections are recorded and redacted through diagnostics.error', (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'hq-rejections-'))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  let now = 1_800_000_000_000
  const diag = new AppDiagnostics(dir, '2.0', now, () => now)
  const shared: string[] = []
  diag.onLine = (_category, message) => shared.push(message)
  diag.start()
  diag.error('unhandledRejection', rejectionText(new Error('Request failed. token=fictional')))
  const view = diag.view(facts)
  assert.equal(view.errors.length, 1)
  assert.match(view.errors[0].message, /^unhandledRejection: Error: Request failed\. token=\[redacted\]/)
  assert.doesNotMatch(view.text, /fictional/)
  assert.doesNotMatch(readFileSync(diag.log, 'utf8'), /fictional/)
  assert.equal(shared.at(-1), 'unhandledRejection failed')
  assert.equal(view.crashes, 0)
  diag.closed()
})
