import assert from 'node:assert/strict'
import test from 'node:test'
import type { BrowserWindow, NativeImage, ShortcutDetails } from 'electron'
import { gitCommand } from '../electron/gitCommand'
import { availableKeys, candidateAgentSockets, windowsAgentPipe } from '../electron/sshIdentity'
import { approveWithHello, helloMissing, windowHandle } from '../electron/windowsApproval'
import {
  badgePixels,
  claimConnectLinks,
  ensureStartShortcut,
  linkArgument,
  TaskbarBadge,
  windowsAppId,
  windowsTitleBarOverlay,
} from '../electron/windowsDesktop'
import { forThisComputer } from '../src/shared/localization'
import { extractFiles, fileLinks } from '../src/shared/messages'

test('Windows runs only a Git found at an absolute path, never one from the open folder', () => {
  const env = { ProgramFiles: 'C:\\Program Files', Path: '.;tools;\\\\server\\bin;"D:\\Git\\cmd"', SystemRoot: 'C:\\Windows' }
  const asked: string[] = []
  const only = (path: string) => (found: string) => {
    asked.push(found)
    return found === path
  }
  assert.deepEqual(gitCommand('win32', env, only('D:\\Git\\cmd\\git.exe')), {
    bin: 'D:\\Git\\cmd\\git.exe',
    env: { PATH: 'D:\\Git\\cmd;C:\\Windows\\System32', SystemRoot: 'C:\\Windows' },
  })
  assert.deepEqual(asked, ['C:\\Program Files\\Git\\cmd\\git.exe', 'D:\\Git\\cmd\\git.exe'])
  assert.equal(gitCommand('win32', env, () => false), undefined)
  assert.deepEqual(gitCommand('darwin', {}, () => false), { bin: '/usr/bin/git', env: { PATH: '/usr/bin:/bin' } })
})

test('Windows offers keys from the SSH agent pipe, and IdentityAgent none still wins', async () => {
  const any = () => true
  assert.deepEqual(candidateAgentSockets(undefined, {}, 'C:\\Users\\me', 'win32', any), {
    primary: [],
    fallback: [windowsAgentPipe],
  })
  assert.deepEqual(candidateAgentSockets({ identityAgent: 'none' }, {}, 'C:\\Users\\me', 'win32', any), {
    primary: [],
    fallback: [],
  })
  assert.deepEqual(candidateAgentSockets(undefined, {}, '/home/me', 'linux', any).fallback, [])
  const key = { fingerprint: 'SHA256:' + 'A'.repeat(43), algorithm: 'ssh-ed25519' }
  const keys = await availableKeys(undefined, {
    env: {},
    platform: 'win32',
    homeDir: 'C:\\Users\\me',
    checkSocket: any,
    readSocket: async (path) => (path === '\\\\.\\pipe\\openssh-ssh-agent' ? [key] : []),
  })
  assert.deepEqual(keys, [key])
})

test('Windows Hello approves only on a clean exit and says what to do otherwise', async () => {
  const handle = Buffer.alloc(8)
  handle.writeBigUInt64LE(0x1234567890n)
  assert.equal(windowHandle(handle), '78187493520')
  assert.throws(() => windowHandle(Buffer.alloc(3)))
  let call: unknown[] = []
  const exit = (code?: unknown) => (file: string, args: string[], done: (error: { code?: unknown } | null) => void) => {
    call = [file.replaceAll('\\', '/'), args]
    done(code === undefined ? null : { code })
  }
  await approveWithHello('terminal', handle, 'Terminal stayed locked.', '/res', exit())
  assert.deepEqual(call, ['/res/HQUnlock.exe', ['terminal', '78187493520']])
  await assert.rejects(approveWithHello('vault', handle, 'Cancelled.', '/res', exit(1)), { message: 'Cancelled.' })
  for (const code of [2, 'ENOENT', null])
    await assert.rejects(approveWithHello('vault', handle, 'Cancelled.', '/res', exit(code)), { message: helloMissing })
})

test('a Windows launch accepts one valid connection link', () => {
  const link = 'hermes://connect?url=https://hq.example.com'
  assert.equal(linkArgument(['HQ.exe', '--flag', link]), link)
  assert.equal(linkArgument(['HQ.exe', 'hermes://new-chat?bot=ivy']), 'hermes://new-chat?bot=ivy')
  assert.equal(linkArgument(['HQ.exe']), undefined)
  assert.equal(linkArgument(['HQ.exe', link, link]), undefined)
})

test('the Start menu shortcut is written once and repaired after the app moves', () => {
  const target = 'C:\\Users\\me\\AppData\\Local\\Programs\\HQ 2 Preview\\HQ 2 Preview.exe'
  let saved: ShortcutDetails | undefined
  const writes: unknown[] = []
  const shell = {
    readShortcutLink: () => saved!,
    writeShortcutLink: (path: string, operation: unknown, details?: ShortcutDetails) => {
      writes.push([path, operation])
      saved = details
      return true
    },
  }
  const run = (at: string) => ensureStartShortcut(shell, 'C:\\Roaming', 'HQ 2 Preview', at, () => !!saved)
  const path = 'C:\\Roaming\\Microsoft\\Windows\\Start Menu\\Programs\\HQ 2 Preview.lnk'
  assert.equal(run(target), true)
  assert.equal(saved?.appUserModelId, windowsAppId)
  assert.equal(run(target.toUpperCase()), true)
  assert.deepEqual(writes, [[path, 'create']])
  run('D:\\HQ\\HQ 2 Preview.exe')
  assert.deepEqual(writes[1], [path, 'replace'])
})

test('hermes links stay with the original Windows app when it already owns them', () => {
  const claim = (mine: boolean, owner: string) => {
    let set = false
    const result = claimConnectLinks({
      isDefaultProtocolClient: () => mine,
      getApplicationNameForProtocol: () => owner,
      setAsDefaultProtocolClient: () => (set = true),
    })
    return [result, set]
  }
  assert.deepEqual(claim(false, 'Hermes HQ'), [false, false])
  assert.deepEqual(claim(false, ''), [true, true])
  assert.deepEqual(claim(true, 'HQ 2 Preview'), [true, false])
})

test('the taskbar shows a dot while something is unread', () => {
  const pixels = badgePixels()
  assert.deepEqual([...pixels.subarray(0, 4)], [0, 0, 0, 0])
  assert.deepEqual([...pixels.subarray((16 * 32 + 16) * 4, (16 * 32 + 16) * 4 + 4)], [0x30, 0x3b, 0xff, 0xff])
  const calls: unknown[] = []
  let drawn = 0
  const image = {} as NativeImage
  const badge = new TaskbarBadge(() => (drawn++, image))
  const open = { isDestroyed: () => false, setOverlayIcon: (...args: unknown[]) => void calls.push(args) }
  const closed = { isDestroyed: () => true, setOverlayIcon: () => assert.fail('A closed window has no taskbar button') }
  const windows = [open, closed] as unknown as BrowserWindow[]
  badge.show(windows, 1)
  badge.show(windows, 3)
  badge.show(windows, 0)
  assert.equal(drawn, 1)
  assert.deepEqual(calls, [[image, '1 unread message'], [image, '3 unread messages'], [null, '']])
})

test('Windows title bar overlay stays transparent with theme-contrasting symbols', () => {
  assert.deepEqual(windowsTitleBarOverlay(false), {
    color: '#00000000',
    symbolColor: '#1a1a1a',
    height: 44,
  })
  assert.deepEqual(windowsTitleBarOverlay(true), {
    color: '#00000000',
    symbolColor: '#e8e8e8',
    height: 44,
  })
})

test('file links and references keep Windows paths', () => {
  const paths = (text: string) => fileLinks(text).map((file) => file.path)
  assert.deepEqual(paths('[A](C:\\Notes\\a b.md) [B](C:/Notes/b.md) [C](file:///C:/Notes/c.md)'), [
    'C:\\Notes\\a b.md',
    'C:/Notes/b.md',
    'C:/Notes/c.md',
  ])
  assert.deepEqual(paths('[A](/notes/a.md) [B](sandbox:/notes/b%20b.md) [C](~/c.md)'), ['/notes/a.md', '/notes/b b.md', '~/c.md'])
  assert.deepEqual(paths('[Site](https://example.com/a.md) [Mail](mailto:a@example.com) [Bad](c:notes.md)'), [])
  for (const line of ['@image:C:\\Photos\\one.png', '[Image attached at: C:\\Photos\\one.png]']) {
    const { text, files } = extractFiles('One\n' + line, true)
    assert.equal(text, 'One')
    assert.equal(files[0].path, 'C:\\Photos\\one.png')
  }
})

test('labels name this computer off the Mac', () => {
  assert.equal(forThisComputer('HQ brings its chats to this Mac.'), 'HQ brings its chats to this computer.')
  assert.equal(forThisComputer('This Mac or another Mac'), 'This computer or another Mac')
  assert.equal(forThisComputer('可以在这台 Mac 上聊天'), '可以在这台电脑上聊天')
  assert.equal(forThisComputer('可以在這部 Mac 上聊天'), '可以在這台電腦上聊天')
  for (const [mac, windows] of [
    ['Show in Finder', 'Show in File Explorer'],
    ['在访达中显示', '在文件资源管理器中显示'],
    ['在 Finder 中顯示', '在檔案總管中顯示'],
    ['Open System Settings', 'Open Windows Settings'],
    ['打开系统设置', '打开 Windows 设置'],
    ['請在「系統設定」中允許', '請在 Windows 設定中允許'],
  ]) {
    assert.equal(forThisComputer(mac, true), windows)
    assert.equal(forThisComputer(mac, false), mac)
  }
  assert.equal(
    forThisComputer('Restores the theme. Keeps your Dock icon and pins.', true),
    'Restores the theme. Keeps your pins.',
  )
  // A gateway's own Mac keeps its names.
  const gateway = 'On the Mac, open System Settings › Privacy & Security › Full Disk Access.'
  assert.equal(forThisComputer(gateway, true), gateway)
})
