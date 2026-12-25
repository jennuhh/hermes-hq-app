import assert from 'node:assert/strict'
import { mkdir, mkdtemp, realpath, rm, writeFile } from 'node:fs/promises'
import { homedir, tmpdir } from 'node:os'
import { delimiter, join } from 'node:path'
import test from 'node:test'
import { localCommand } from '../electron/connection'

test('Windows CLI discovery adds LocalAppData and Scripts dirs and probes executable extensions', async (t) => {
  const root = await realpath(await mkdtemp(join(tmpdir(), 'hq-win-cli-')))
  const before = { ...process.env }
  t.after(async () => {
    process.env = before
    await rm(root, { recursive: true, force: true })
  })
  const localAppData = join(root, 'LocalAppData')
  const localHermes = join(localAppData, 'hermes')
  const customHome = join(root, 'custom-hermes')
  delete process.env.HQ_BOT_HERMES
  delete process.env.PATH
  process.env.LOCALAPPDATA = localAppData
  process.env.HERMES_HOME = customHome

  const empty = localCommand({ platform: 'win32' })
  const pathDirs = empty.env.PATH.split(delimiter)
  assert.ok(pathDirs.includes(localHermes))
  assert.ok(pathDirs.includes(join(localHermes, 'venv', 'Scripts')))
  assert.ok(pathDirs.includes(join(localHermes, '.venv', 'Scripts')))
  assert.ok(pathDirs.includes(join(customHome, 'venv', 'Scripts')))
  assert.ok(pathDirs.includes(join(customHome, '.venv', 'Scripts')))
  assert.ok(pathDirs.includes(join(homedir(), '.hermes', 'venv', 'Scripts')))
  assert.ok(pathDirs.includes(join(homedir(), '.hermes', '.venv', 'Scripts')))
  assert.equal(pathDirs.includes('/usr/bin'), false)

  // HERMES_HOME\venv\Scripts\hermes.bat is found when no higher-priority entry exists.
  const customScripts = join(customHome, 'venv', 'Scripts')
  await mkdir(customScripts, { recursive: true })
  const bat = join(customScripts, 'hermes.bat')
  await writeFile(bat, '@echo off\r\n')
  assert.equal(localCommand({ platform: 'win32' }).bin, bat)

  // .cmd beats .bat in the same directory.
  const cmd = join(customScripts, 'hermes.cmd')
  await writeFile(cmd, '@echo off\r\n')
  assert.equal(localCommand({ platform: 'win32' }).bin, cmd)

  // .exe beats .cmd in the same directory.
  const exe = join(customScripts, 'hermes.exe')
  await writeFile(exe, '')
  assert.equal(localCommand({ platform: 'win32' }).bin, exe)

  // %LOCALAPPDATA%\hermes\hermes.exe is also discovered when HERMES_HOME is unset.
  delete process.env.HERMES_HOME
  await mkdir(localHermes, { recursive: true })
  const localExe = join(localHermes, 'hermes.exe')
  await writeFile(localExe, '')
  assert.equal(localCommand({ platform: 'win32' }).bin, localExe)

  // POSIX discovery keeps its existing dirs and ignores Windows extensions.
  const posix = localCommand({ platform: 'darwin' })
  const posixDirs = posix.env.PATH.split(delimiter)
  assert.equal(posixDirs.includes(localHermes), false)
  assert.equal(posixDirs.includes(join(homedir(), '.hermes', 'venv', 'Scripts')), false)
  assert.ok(posixDirs.includes('/usr/bin'))
  assert.equal([localExe, exe, cmd, bat].includes(posix.bin), false)
})
