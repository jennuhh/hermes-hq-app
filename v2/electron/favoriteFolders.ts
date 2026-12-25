import { opendir, realpath } from 'node:fs/promises'
import { isAbsolute, normalize, parse, sep } from 'node:path'
import { folderHint } from '../src/shared/folderPreferences'
import type { FolderGrant, Ops } from '../src/shared/types'
import type { Folders } from './folders'
import type { RemoteFolders } from './remoteFolders'
import { samePath } from './samePath'

type Consent = { profile: string; owner: string; path: string; grant: string; fingerprint?: string }
type Request = NonNullable<Ops['folderOpen'][0]['favorite']>
const changed = 'This folder or its Bot changed. Review the folder in Edit.'

// Without the trailing separator, except on the root itself: / or C:\
function folderPath(hint: string) {
  const path = normalize(hint)
  return path.endsWith(sep) && path !== parse(path).root ? path.slice(0, -1) : path
}

// This object belongs to one desktop window. Never put a capability or a
// remembered authorization in preferences, sync, or the renderer's board.
export class FavoriteFolders {
  private approvals = new Map<string, Consent>()
  private epoch = 0
  constructor(
    private local: Folders,
    private remote: RemoteFolders | undefined,
    private owner: (profile: string) => string | undefined,
    private choose: (profile: string, hint: string) => Promise<string | undefined>,
    private approveRemote: (profile: string, path: string) => Promise<boolean>,
  ) {}
  clear() {
    this.epoch++
    this.approvals.clear()
  }
  private async openLocal(profile: string, path: string, expected?: string) {
    const folder = await this.local.open(profile, path, expected)
    try {
      // A directory can still be stat-able after its read grant is revoked.
      const dir = await opendir(folder.root)
      await dir.close()
      return folder
    } catch {
      this.local.clear(folder.grant)
      throw Error('This Mac can no longer read that folder. Choose it again in Edit.')
    }
  }
  async request(profile: string, startAt: string | undefined, { id, action }: Request) {
    if (typeof id !== 'string' || !id || id.length > 512 || !['open', 'choose', 'forget'].includes(action))
      throw Error('Choose a valid Favorite.')
    const owner = this.owner(profile)
    if (!owner || profile.startsWith('room:')) throw Error('Choose an available Bot.')
    const old = this.approvals.get(id)
    const epoch = ++this.epoch
    const valid = () => epoch === this.epoch && this.owner(profile) === owner
    if (action === 'forget') {
      this.approvals.delete(id)
      if (old) (this.remote ?? this.local).clear(old.grant)
      return
    }
    const hint = folderHint(startAt)
    if (action === 'open' && (!hint || hint !== startAt || (!this.remote && !isAbsolute(hint))))
      throw Error('Choose an absolute folder path in Edit.')
    const path = this.remote ? hint : folderPath(hint)
    const same =
      action === 'open' &&
      old?.profile === profile &&
      old.owner === owner &&
      (this.remote ? old.path === path : samePath(old.path, path))
    let folder: FolderGrant | undefined
    try {
      if (this.remote) {
        if (action !== 'open') throw Error('Enter a folder on this gateway.')
        if (!same && !(await this.approveRemote(profile, hint))) return
        if (!valid()) throw Error(changed)
        folder = await this.remote.open(profile, undefined, hint)
        // A remote grant is a path under the selected account, never a Mac
        // filesystem path. Check existence and access on every open.
        await this.remote.list({ ...folder, path: '', hidden: false })
      } else {
        if (same && old.fingerprint) {
          try {
            folder = await this.openLocal(profile, path, old.fingerprint)
          } catch {
            this.approvals.delete(id)
          }
        }
        if (!folder) {
          if (!valid()) throw Error(changed)
          const selected = await this.choose(profile, hint)
          if (!selected) return
          const root = await realpath(selected)
          if (action === 'open' && !samePath(root, path))
            throw Error('Choose the saved folder. If it moved, select its new location in Edit.')
          if (!valid()) throw Error(changed)
          folder = await this.openLocal(profile, root)
          if (!samePath(folder.root, root)) throw Error(changed)
        }
      }
      if (!valid() || folder.profile !== profile) throw Error(changed)
      this.approvals.set(id, {
        profile,
        owner,
        path: this.remote ? hint : folder.root,
        grant: folder.grant,
        fingerprint: this.remote ? undefined : this.local.fingerprint(folder.grant),
      })
      return folder
    } catch (e) {
      if (folder) (this.remote ?? this.local).clear(folder.grant)
      if (epoch === this.epoch) this.approvals.delete(id)
      if (this.remote)
        throw Error('This gateway folder is unavailable. Check its location and access in Edit.')
      if (e instanceof Error && 'code' in e)
        throw Error('This folder moved or is unavailable. Choose it again in Edit.')
      throw e
    }
  }
}
