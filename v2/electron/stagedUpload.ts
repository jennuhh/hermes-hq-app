import { absoluteFolder, climbs, insideFolder, joinFolder } from '../src/shared/folderPath'
import { randomUUID } from 'node:crypto'
import { GatewayHttpError, type GatewayHttp, type GatewayUpload } from './gatewayHttp'

export type SentBytes = (sent: number, total: number) => void
export type Staged = { path: string; release: () => void }
/** Puts one file in the gateway's own upload folder. Undefined means it has to travel the usual way. */
export type StageFile = (q: {
  profile: string
  name: string
  bytes: Buffer
  signal?: AbortSignal
  progress: SentBytes
  /** The folder this file goes to, before anything is sent to it. */
  began?: (folder: string) => void
  /** Why it has to travel the usual way. */
  failed?: (error: unknown) => void
}) => Promise<Staged | undefined>
const uploadFolder =
  /^(?:\/(?:[^\x00-\x1f"\\]*\/)?|(?:[a-z]:[\\/]|\\\\)(?:[^\x00-\x1f"]*[\\/])?)\.dispatch-attachments[\\/][\w-]{36}$/i
/** Deletes one upload folder of ours. */
export const releaseStaged =
  (http: GatewayHttp, current: () => boolean) => async (profile: string, folder: string) => {
    if (!uploadFolder.test(folder) || climbs(folder)) return
    await http({
      profile,
      method: 'DELETE',
      path: '/api/files',
      body: { path: folder, recursive: true },
      current,
    })
  }

const piece = 64 * 1024

/** The request takes the next piece only when the connection has room, so the count follows the upload. */
export function measured(body: Buffer, progress: SentBytes, signal?: AbortSignal) {
  let at = 0
  return new ReadableStream<Uint8Array>(
    {
      pull(controller) {
        if (signal?.aborted) return controller.error(signal.reason)
        if (at >= body.length) return controller.close()
        const next = body.subarray(at, at + piece)
        at += next.length
        controller.enqueue(new Uint8Array(next))
        progress(at, body.length)
      },
    },
    { highWaterMark: 0 },
  )
}

export function stagedUpload(http: GatewayHttp, upload: GatewayUpload, current: () => boolean): StageFile {
  return async ({ profile, name, bytes, signal, progress, began, failed }) => {
    try {
      const { path: root } = await http({ profile, path: '/api/files', current })
      if (
        typeof root !== 'string' ||
        !absoluteFolder(root) ||
        /[\x00-\x1f"]/.test(root) ||
        climbs(root)
      )
        return
      signal?.throwIfAborted()
      const folder = joinFolder(root, '.dispatch-attachments', randomUUID())
      const safe = name.replace(/[\x00-\x1f"\\/]/g, '_').replace(/^\.+/, '') || 'file'
      const destination = joinFolder(folder, safe)
      began?.(folder)
      const boundary = 'hermes-' + randomUUID()
      const head = Buffer.from(
        '--' +
          boundary +
          '\r\nContent-Disposition: form-data; name="path"\r\n\r\n' +
          destination +
          '\r\n--' +
          boundary +
          '\r\nContent-Disposition: form-data; name="overwrite"\r\n\r\nfalse' +
          '\r\n--' +
          boundary +
          '\r\nContent-Disposition: form-data; name="file"; filename="' +
          safe +
          '"\r\nContent-Type: application/octet-stream\r\n\r\n',
      )
      const body = Buffer.concat([head, bytes, Buffer.from('\r\n--' + boundary + '--\r\n')])
      const result = await upload({
        profile,
        method: 'POST',
        path: '/api/files/upload-stream',
        rawBody: body,
        contentType: 'multipart/form-data; boundary=' + boundary,
        // A large file on a slow line takes as long as it takes. The person can cancel it.
        timeout: 30 * 60_000,
        current,
        progress,
        signal,
      })
      if (typeof result.path !== 'string' || !insideFolder(result.path, folder))
        throw Error('The gateway couldn’t confirm the upload of ' + name + '.')
      return {
        path: result.path,
        release: () => void releaseStaged(http, current)(profile, folder).catch(() => {}),
      }
    } catch (error) {
      // Nothing refers to the staged copy yet, so the usual way is still open. An older gateway has no such upload, and a
      // proxy can refuse its size. Only a cancel, a new connection or a lost sign-in ends the send.
      if (signal?.aborted || !current() || (error instanceof GatewayHttpError && error.status === 401))
        throw error
      failed?.(error)
    }
  }
}
