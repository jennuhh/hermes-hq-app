import { execFile } from 'node:child_process'
import { randomUUID } from 'node:crypto'
import { lstat, opendir, realpath, stat } from 'node:fs/promises'
import { isAbsolute, join, normalize } from 'node:path'
import { promisify } from 'node:util'
import { gitCommand } from './gitCommand'
import { samePath } from './samePath'
import type { FolderRef, FolderRow } from '../src/shared/types'

const run = promisify(execFile)
async function git(cwd: string, ...args: string[]): Promise<string> {
  // A checkout can define executable clean/process filters. Git can invoke
  // them even for a read-only status or diff. Discover and disable each one
  // before it can see file contents, and never inherit the user's Git config.
  const filters: string[] = []
  if (args[0] === 'diff' || args[0] === 'status') {
    const names = (await git(cwd, 'config', '--null', '--name-only', '--list')).split('\0')
    const drivers = new Set<string>()
    for (const name of names) {
      const match = /^filter\.(.*)\.(?:clean|smudge|process|required)$/is.exec(name)
      if (!match) continue
      if (!/^[a-z0-9_.-]{1,128}$/i.test(match[1]) || drivers.size >= 100)
        throw Error('This repository uses unsupported Git filters. Review it in your editor.')
      drivers.add(match[1])
    }
    for (const driver of drivers) for (const value of ['clean=', 'smudge=', 'process=', 'required=false'])
      filters.push('-c', 'filter.' + driver + '.' + value)
  }
  const command = gitCommand()
  if (!command) throw new Error('Install Git to review changes in this folder.')
  try {
    const { stdout } = await run(
      command.bin,
      [
        '--no-optional-locks',
        '--literal-pathspecs',
        '--no-pager',
        '-c',
        'core.fsmonitor=false',
        '-c',
        'core.hooksPath=/dev/null',
        '-c',
        'color.ui=false',
        ...filters,
        ...args,
      ],
      {
        cwd,
        timeout: 10000,
        maxBuffer: 2 * 1024 * 1024,
        windowsHide: true,
        env: { ...command.env, LC_ALL: 'C', GIT_TERMINAL_PROMPT: '0', GIT_NO_LAZY_FETCH: '1',
          GIT_CONFIG_GLOBAL: '/dev/null', GIT_CONFIG_NOSYSTEM: '1', GIT_ALLOW_PROTOCOL: '' },
      },
    )
    return stdout
  } catch (error) {
    const e = error as Error & { code?: string; stderr?: string }
    if (e.code === 'ERR_CHILD_PROCESS_STDIO_MAXBUFFER')
      throw new Error(
        'This change is too large to preview. Choose a smaller folder or review it in your editor.',
      )
    if (e.stderr?.includes('not a git repository'))
      throw new Error('This folder is outside a Git repository.')
    throw new Error('Could not read repository changes. Check your Git installation and folder permissions.')
  }
}
function parts(path: string) {
  if (typeof path !== 'string' || isAbsolute(path) || path.includes('\0'))
    throw new Error('Invalid folder path.')
  if (!path) return []
  const names = path.split('/')
  if (names.some((p) => !p || p === '.' || p === '..' || p.toLowerCase() === '.git'))
    throw new Error('Invalid folder path.')
  return names
}

// Grants are scoped to a single window and the original profile home. Nothing
// from a chat message or from a saved preference can create a folder grant.
export class Folders {
  private selected?: { grant: string; profile: string; home: string; root: string; ino: number; dev: number; birth: number }
  constructor(private profileHome: (profile: string) => string | undefined) {}
  clear(grant?: string) {
    if (!grant || this.selected?.grant === grant) this.selected = undefined
  }
  async open(profile: string, path: string, expected?: string) {
    const home = this.profileHome(profile)
    if (!home || profile.startsWith('room:')) throw new Error('Select a local bot first.')
    if (expected && !(await lstat(path)).isDirectory()) throw Error('This folder has moved. Choose it again.')
    const root = await realpath(path)
    if (expected && !samePath(root, path)) throw Error('This folder has moved. Choose it again.')
    const info = await stat(root)
    if (!info.isDirectory() || this.profileHome(profile) !== home) throw new Error('Choose a folder.')
    const grant = randomUUID()
    const selection = { profile, home, root, grant, ino: info.ino, dev: info.dev, birth: info.birthtimeMs }
    if (expected && expected !== JSON.stringify([info.dev, info.ino, info.birthtimeMs]))
      throw Error('This folder has moved. Choose it again.')
    this.selected = selection
    return { grant, profile, root }
  }
  // Only the main process can retain this identity for a later picker-free open.
  fingerprint(grant: string) {
    const s = this.selected
    if (s?.grant !== grant) throw Error('Choose the folder again.')
    return JSON.stringify([s.dev, s.ino, s.birth])
  }
  private async resolve({ profile, grant, path }: FolderRef) {
    const s = this.selected
    if (!s || s.grant !== grant || s.profile !== profile || s.home !== this.profileHome(profile))
      throw new Error('Choose the folder again.')
    const info = await lstat(s.root)
    if (!info.isDirectory() || s.ino !== info.ino || s.dev !== info.dev || s.birth !== info.birthtimeMs)
      throw new Error('This folder has moved. Choose it again.')
    let entry = s.root
    for (const part of parts(path)) {
      entry = join(entry, part)
      if ((await lstat(entry)).isSymbolicLink())
        throw new Error('Links are not followed. Choose the linked folder separately.')
    }
    if (!samePath(await realpath(entry), entry) || this.selected !== s) throw new Error('Choose the folder again.')
    return entry
  }
  root(q:FolderRef){
    return this.selected?.grant===q.grant&&this.selected.profile===q.profile?this.selected.root:undefined
  }
  async file(q: FolderRef) {
    const path = await this.resolve(q)
    if (!(await stat(path)).isFile()) throw new Error('Choose a regular file.')
    return path
  }
  async directory(q: FolderRef) {
    const dir = await this.resolve(q)
    if (!(await stat(dir)).isDirectory()) throw Error('Choose a folder.')
    return dir
  }
  async patch(q: FolderRef, staged: boolean) {
    const dir = await this.directory(q)
    const root = normalize((await git(dir, 'rev-parse', '--show-toplevel')).replace(/\n$/, ''))
    const metadata = normalize((await git(dir, 'rev-parse', '--absolute-git-dir')).replace(/\n$/, ''))
    const identity = await Promise.all([dir, root, metadata].map(async path => {
      const info = await lstat(path)
      if (!info.isDirectory() || !samePath(path, await realpath(path))) throw Error('Choose the repository again.')
      return [path, info.dev, info.ino]
    }))
    const branch = await git(dir, 'status', '--porcelain=v1', '--branch', '--untracked-files=no',
      '--ignore-submodules=all', '--', '.')
    const text = await git(dir, 'diff', '--no-ext-diff', '--no-textconv', '--no-color', '--relative',
      '--no-renames', '--ignore-submodules=all', ...(staged ? ['--cached'] : []), '--', '.')
    if (!samePath(await this.directory(q), dir)) throw Error('Choose the repository again.')
    return { text, repository: JSON.stringify([identity, branch.split('\n', 1)[0]]) }
  }
  async list(q: FolderRef & { hidden: boolean }) {
    const dir = await this.resolve(q)
    const rows: FolderRow[] = []
    for await (const entry of await opendir(dir)) {
      if (entry.name.toLowerCase() === '.git' || (!q.hidden && entry.name.startsWith('.'))) continue
      if (rows.length >= 5000)
        throw new Error('Choose a smaller folder. This folder has more than 5,000 items.')
      rows.push({ name: entry.name, kind: entry.isDirectory() ? 'folder' : entry.isFile() ? 'file' : 'link' })
    }
    return rows.sort(
      (a, b) =>
        Number(b.kind === 'folder') - Number(a.kind === 'folder') ||
        a.name.localeCompare(b.name, undefined, { numeric: true }),
    )
  }
  async changes(q: FolderRef) {
    const dir = await this.resolve(q)
    const prefix = (await git(dir, 'rev-parse', '--show-prefix')).replace(/\n$/, '')
    const text = await git(
      dir,
      'status',
      '--porcelain=v1',
      '-z',
      '--no-renames',
      '--untracked-files=all',
      '--ignore-submodules=all',
      '--',
      '.',
    )
    return text
      .split('\0')
      .filter(Boolean)
      .flatMap((line) => {
        const path = line.slice(3)
        if (!path.startsWith(prefix)) return []
        const name = path.slice(prefix.length)
        if (!parts(name).length) return []
        return [{ name, code: line.slice(0, 2) }]
      })
  }
  async diff(q: FolderRef & { name: string }) {
    const dir = await this.resolve(q)
    if (!parts(q.name).length) throw new Error('Select a changed file.')
    const options = [
      'diff',
      '--no-ext-diff',
      '--no-textconv',
      '--no-color',
      '--relative',
      '--no-renames',
      '--ignore-submodules=all',
    ]
    const staged = await git(dir, ...options, '--cached', '--', q.name)
    const working = await git(dir, ...options, '--', q.name)
    return { staged, working }
  }
}
