import { execFile } from 'node:child_process'
import { promisify } from 'node:util'
import { dirname, join } from 'node:path'
import { mkdtemp, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { recordingMime } from '../src/shared/recordingFormat'
import { bootstrap, localCommand } from './connection'

// Use the same recording filters and configured STT provider as Hermes Desktop.
// Credentials stay inside the local Hermes process.
const script = `
import contextlib, json, os, sys
from pathlib import Path
root = Path(sys.argv[1])
sys.path.insert(0, str(root))
with contextlib.redirect_stdout(sys.stderr):
    # Load the installation's packages first. Read settings and speech keys
    # only after restoring the selected profile, including a borrowed home.
    profile = os.environ["HERMES_HOME"]
    os.environ["HERMES_HOME"] = str(root.parent)
    os.environ.pop("HERMES_INSTALL_STATE_DIR", None)
    from pm.environments import activate_dependencies
    activate_dependencies(root)
    os.environ["HERMES_HOME"] = profile
    from hermes_constants import get_hermes_home
    if get_hermes_home().resolve() != Path(profile).resolve():
        raise RuntimeError("Unexpected voice profile")
    from hermes_cli.env_loader import load_hermes_dotenv
    load_hermes_dotenv()
    from speech.voice.mode import transcribe_recording
    result = transcribe_recording(sys.argv[2])
print(json.dumps({"success":result.get("success"), "transcript":result.get("transcript", "")}))
`
export async function transcribe(profile: string, data: ArrayBuffer, mime = 'audio/webm') {
  const cfg = bootstrap(profile)
  if (!cfg) throw new Error('Voice input requires a local Hermes source installation with speech support.')
  return transcribeClip(cfg, data, localCommand().env, mime)
}

export async function transcribeClip(
  cfg: { python: string; home: string; script?: string; root?: string },
  data: ArrayBuffer,
  env: NodeJS.ProcessEnv,
  mime = 'audio/webm',
) {
  if (!(data instanceof ArrayBuffer) || data.byteLength > 25 * 1024 * 1024)
    throw new Error('Record a shorter voice message.')
  const root = cfg.root || (cfg.script ? dirname(dirname(dirname(cfg.script))) : undefined)
  if (!root)
    throw new Error('Hermes couldn’t transcribe the recording. Check your speech provider and try again.')
  const dir = await mkdtemp(join(tmpdir(), 'hqbot-voice-'))
  try {
    const extension = { 'audio/wav': 'wav', 'audio/mp4': 'm4a', 'audio/webm': 'webm' }[recordingMime(mime)]
    const audio = join(dir, 'recording.' + extension)
    await writeFile(audio, new Uint8Array(data), { mode: 0o600 })
    const { stdout } = await promisify(execFile)(cfg.python, ['-I', '-c', script, root, audio], {
      cwd: cfg.home,
      env: { ...env, HERMES_HOME: cfg.home },
      timeout: 120000,
      windowsHide: true,
    })
    const result = JSON.parse(stdout)
    if (result.success) return String(result.transcript ?? '').trim()
  } catch {
    /* Only a friendly message is returned across IPC. */
  } finally {
    await rm(dir, { recursive: true, force: true })
  }
  throw new Error('Hermes couldn’t transcribe the recording. Check your speech provider and try again.')
}
