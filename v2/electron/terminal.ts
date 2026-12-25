import { spawn, execFile, type ChildProcessWithoutNullStreams } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { join, resolve, isAbsolute } from 'node:path'
import { promisify } from 'node:util'
import {
  wizards,
  type TerminalOpen,
  type TerminalInput,
  type TerminalOutput,
  type HelpIndex,
} from '../src/shared/setup'
import type { Profiles } from './profiles'
import { localCommand } from './connection'
import { localProfile } from './agent'

const host = readFileSync(
  join(typeof __dirname === 'string' ? __dirname : resolve('electron'), process.platform === 'win32' ? 'tty_host_windows.py' : 'tty_host.py'),
  'utf8',
)
const exec = promisify(execFile)
function install(profiles: Profiles, profile: string) {
  const { python, base } = localProfile(profiles, profile)
  const { bin, env, cwd } = localCommand()
  if (!isAbsolute(bin)) throw new Error('Select a local Hermes CLI installation to use interactive setup.')
  return {
    python,
    bin,
    cwd,
    env: { ...env, HERMES_HOME: base, TERM: 'xterm-256color', COLORTERM: 'truecolor' },
    args: ['--profile', profile],
  }
}

export function topicsFromHelp(raw: string) {
  const text = raw.replace(/\x1b\[[\d;]*[A-Za-z]/g, '')
  const topics: HelpIndex['topics'] = []
  let section = false
  for (const line of text.split('\n')) {
    if (/^positional arguments:/i.test(line)) {
      section = true
      continue
    }
    if (!section) continue
    if (/^\S/.test(line)) break
    const row = /^    ([a-z][\w-]*)(?: \([^)]+\))?(?:\s{2,}(.+))?\s*$/.exec(line)
    if (row) topics.push({ name: row[1], summary: row[2]?.trim() || '' })
    else if (/^ {12,}\S/.test(line) && topics.length)
      topics.at(-1)!.summary = (topics.at(-1)!.summary + ' ' + line.trim()).trim()
  }
  return { text, topics }
}
const dimensions = (rows: number, cols: number) =>
  Number.isInteger(rows) && rows >= 2 && rows <= 400 && Number.isInteger(cols) && cols >= 5 && cols <= 800
export class HermesTerminal {
  private current?: { id: string; child: ChildProcessWithoutNullStreams }
  private topics = new Map<string, Set<string>>()
  constructor(
    private profiles: Profiles,
    private output: (packet: TerminalOutput) => void,
    private hasChat: (profile: string, sid: string) => boolean,
  ) {}
  async help({ profile, topic }: { profile: string; topic?: string }): Promise<HelpIndex> {
    const { bin, cwd, env, args } = install(this.profiles, profile)
    if (topic) {
      if (!this.topics.has(profile)) await this.help({ profile })
      if (!this.topics.get(profile)?.has(topic))
        throw new Error('Choose a topic from the installed Hermes help.')
    }
    try {
      const { stdout } = await exec(bin, [...args, ...(topic ? [topic] : []), '--help'], {
        cwd,
        env: { ...env, NO_COLOR: '1', COLUMNS: '104' },
        timeout: 18000,
        maxBuffer: 1024 * 1024,
        windowsHide: true,
      })
      const info = topicsFromHelp(stdout)
      if (!topic) this.topics.set(profile, new Set(info.topics.map((c) => c.name)))
      return info
    } catch {
      throw new Error('The Hermes CLI could not show help for this command.')
    }
  }
  start({ profile, id, wizard, rows, cols, target }: TerminalOpen) {
    if (this.current) throw new Error('Close the current interactive session first.')
    const { python, bin, env, cwd, args } = install(this.profiles, profile)
    const selection = wizards.find((row) => row[0] === wizard)
    if (!selection || typeof id !== 'string' || !/^[\da-f-]{36}$/.test(id) || !dimensions(rows, cols))
      throw new Error('Invalid interactive session.')
    const argv: string[] = [bin, ...args, ...selection[3]]
    if (wizard === 'mcp' || wizard === 'mcp-login' || wizard === 'resume') {
      if (typeof target !== 'string' || !/^[\w][\w.:-]{0,180}$/.test(target))
        throw new Error('Choose a valid target for this command.')
      if (wizard === 'resume' && !this.hasChat(profile, target))
        throw new Error('Open a saved conversation before resuming it here.')
      argv.push(target)
    }
    // Windows allows 32,767 characters for a whole command, which the script stays well under.
    const child = spawn(python, ['-I', '-u', '-c', host, String(rows), String(cols), ...argv], {
      cwd,
      env,
      stdio: 'pipe',
      windowsHide: true,
    })
    this.current = { id, child }
    child.stderr.resume()
    child.stdin.on('error', () => {})
    child.stdout.on('data', (data: Buffer) => {
      if (this.current?.child === child) this.output({ id, data: new Uint8Array(data) })
    })
    const finish = (code: number | null) => {
      if (this.current?.child !== child) return
      this.current = undefined
      this.output({ id, exit: code ?? 1 })
    }
    child.on('error', () => finish(127))
    child.once('close', finish)
  }
  input(packet: TerminalInput) {
    const proc = this.current
    if (!proc || proc.id !== packet.id || proc.child.stdin.destroyed || proc.child.stdin.writableEnded) return
    const { stdin } = proc.child
    if ('data' in packet) {
      if (typeof packet.data !== 'string' || packet.data.length > 65536 || stdin.writableLength > 1024 * 1024)
        return
      stdin.write(JSON.stringify({ data: packet.data }) + '\n')
    } else if (dimensions(packet.rows, packet.cols)) {
      stdin.write(JSON.stringify({ rows: packet.rows, cols: packet.cols }) + '\n')
    }
  }
  close(id?: string) {
    const proc = this.current
    if (!proc || (id !== undefined && proc.id !== id)) return
    this.current = undefined
    proc.child.stdin.end()
    const exit = setTimeout(() => {
      proc.child.kill('SIGTERM')
    }, 2200)
    exit.unref()
    proc.child.once('close', () => clearTimeout(exit))
  }
}
