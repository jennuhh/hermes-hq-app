import assert from 'node:assert/strict'
import childProcess, { type ExecFileOptions } from 'node:child_process'
import { syncBuiltinESMExports } from 'node:module'
import { dirname, join } from 'node:path'
import test from 'node:test'
import { promisify } from 'node:util'
import { transcribeClip } from '../electron/transcribe'

function mockExecFile(
  t: test.TestContext,
  handler: (file: string, args: readonly string[], options: ExecFileOptions) => string,
) {
  const calls: { file: string; args: readonly string[]; options: ExecFileOptions }[] = []
  const original = childProcess.execFile
  const stub = Object.assign(
    (
      file: string,
      args: readonly string[],
      options: ExecFileOptions,
      cb: (err: Error | null, stdout: string, stderr: string) => void,
    ) => {
      calls.push({ file, args, options })
      queueMicrotask(() => cb(null, handler(file, args, options), ''))
    },
    {
      [promisify.custom]: async (file: string, args: readonly string[], options: ExecFileOptions) => {
        calls.push({ file, args, options })
        return { stdout: handler(file, args, options), stderr: '' }
      },
    },
  ) as unknown as typeof childProcess.execFile
  const mod = childProcess as { execFile: typeof childProcess.execFile }
  mod.execFile = stub
  syncBuiltinESMExports()
  t.after(() => {
    mod.execFile = original
    syncBuiltinESMExports()
  })
  return calls
}

test('transcribeClip uses cfg.root when script is undefined and hides the Windows console', async (t) => {
  const calls = mockExecFile(t, () => JSON.stringify({ success: true, transcript: '  hello world  ' }))
  const home = join('C:', 'Users', 'me', 'AppData', 'Local', 'hermes')
  const root = join(home, 'hermes-agent')
  const python = join(root, 'venv', 'Scripts', 'python.exe')
  const data = new Uint8Array([1, 2, 3]).buffer

  const transcript = await transcribeClip({ python, home, script: undefined, root }, data, { PATH: '' })

  assert.equal(transcript, 'hello world')
  assert.equal(calls.length, 1)
  assert.equal(calls[0].file, python)
  assert.equal(calls[0].args[0], '-I')
  assert.equal(calls[0].args[1], '-c')
  assert.equal(calls[0].args[3], root)
  assert.equal(calls[0].options.cwd, home)
  assert.equal(calls[0].options.env?.HERMES_HOME, home)
  assert.equal(calls[0].options.windowsHide, true)
})

test('transcribeClip prefers cfg.root over cfg.script when both are provided', async (t) => {
  const calls = mockExecFile(t, () => JSON.stringify({ success: true, transcript: 'ok' }))
  const explicitRoot = join('/opt', 'hermes-agent')
  const script = join('/other', 'hermes-agent', 'ui-tui', 'scripts', 'gateway_bootstrap.py')

  await transcribeClip(
    { python: '/usr/bin/python3', home: '/Users/me/.hermes', script, root: explicitRoot },
    new Uint8Array([1]).buffer,
    {},
  )

  assert.equal(calls.length, 1)
  assert.equal(calls[0].args[3], explicitRoot)
  assert.equal(calls[0].options.windowsHide, true)
})

test('transcribeClip falls back to deriving root from cfg.script when root is omitted', async (t) => {
  const calls = mockExecFile(t, () => JSON.stringify({ success: true, transcript: 'fallback' }))
  const script = join('/Users/me', '.hermes', 'hermes-agent', 'ui-tui', 'scripts', 'gateway_bootstrap.py')
  const expectedRoot = dirname(dirname(dirname(script)))

  const transcript = await transcribeClip(
    { python: '/usr/bin/python3', home: '/Users/me/.hermes', script },
    new Uint8Array([1]).buffer,
    {},
  )

  assert.equal(transcript, 'fallback')
  assert.equal(calls.length, 1)
  assert.equal(calls[0].args[3], expectedRoot)
  assert.equal(calls[0].options.windowsHide, true)
})

test('transcribeClip rejects cleanly without invoking Python when both root and script are missing', async (t) => {
  const calls = mockExecFile(t, () => JSON.stringify({ success: true, transcript: 'unreachable' }))

  await assert.rejects(
    transcribeClip(
      { python: '/usr/bin/python3', home: '/Users/me/.hermes', script: undefined, root: undefined },
      new Uint8Array([1]).buffer,
      {},
    ),
    /Hermes couldn’t transcribe the recording\./,
  )
  assert.equal(calls.length, 0)
})
