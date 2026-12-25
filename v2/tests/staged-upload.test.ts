import assert from 'node:assert/strict'
import { mkdtemp, rm, writeFile } from 'node:fs/promises'
import { createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'
import { Files } from '../electron/files'
import { GatewayHttpError } from '../electron/gatewayHttp'
import { measured, releaseStaged, stagedUpload } from '../electron/stagedUpload'
import { JsonRpcGatewayError } from '../vendor/hermes/json-rpc-channel'
import type { GatewayClient } from '../vendor/hermes/node/gateway-client'

const MiB = 1024 * 1024

test('the count follows what a slow connection has taken, not what was read', async (t) => {
  const body = Buffer.alloc(24 * MiB, 7)
  let received = 0
  let lead = 0
  let sent = 0
  const seen: number[] = []
  const server = createServer((req, res) => {
    req.on('data', (chunk: Buffer) => {
      received += chunk.length
      lead = Math.max(lead, sent - received)
      req.pause()
      setTimeout(() => req.resume(), 1)
    })
    req.on('end', () => res.end('{}'))
  })
  await new Promise<void>((done) => server.listen(0, '127.0.0.1', done))
  t.after(() => server.close())
  const init = {
    method: 'POST',
    body: measured(body, (at) => {
      sent = at
      seen.push(at)
    }),
    duplex: 'half',
  } as RequestInit
  assert.equal((await fetch('http://127.0.0.1:' + (server.address() as AddressInfo).port, init)).status, 200)
  assert.equal(received, body.length)
  assert.equal(seen.at(-1), body.length)
  assert.ok(seen.length > 100)
  // Socket buffers may hold some of it. Most of the file must still be uncounted while the first part travels.
  assert.ok(lead < body.length / 2, String(lead))
})

test('a file goes to its own upload folder, and an older gateway falls back', async () => {
  const calls: { method?: string; path: string; body?: unknown }[] = []
  const http = async (q: { method?: string; path: string; body?: unknown }) => {
    calls.push({ method: q.method, path: q.path, body: q.body })
    return { path: '/srv/hermes/' }
  }
  let form = ''
  const stage = stagedUpload(
    http,
    async ({ rawBody, progress, path }) => {
      form = rawBody.toString()
      progress?.(rawBody.length, rawBody.length)
      assert.equal(path, '/api/files/upload-stream')
      return { path: /name="path"\r\n\r\n([^\r]+)/.exec(form)![1] }
    },
    () => true,
  )
  const marks: number[] = []
  const staged = await stage({
    profile: 'juno',
    name: '../"plan".pdf',
    bytes: Buffer.from('Plan'),
    progress: (at, all) => marks.push(at / all),
  })
  assert.match(staged!.path, /^\/srv\/hermes\/\.dispatch-attachments\/[\w-]{36}\/_+_plan_\.pdf$/)
  assert.match(form, /filename="_+_plan_\.pdf"[\s\S]*Plan/)
  assert.deepEqual(marks, [1])
  staged!.release()
  assert.deepEqual(calls.at(-1), {
    method: 'DELETE',
    path: '/api/files',
    body: { path: staged!.path.slice(0, staged!.path.lastIndexOf('/')), recursive: true },
  })

  const old = stagedUpload(
    http,
    async () => {
      throw new GatewayHttpError(404)
    },
    () => true,
  )
  const q = { profile: 'juno', name: 'a.pdf', bytes: Buffer.from('a'), progress: () => {} }
  assert.equal(await old(q), undefined)
  // A proxy with its own size limit, a dropped connection, or an answer that names another place.
  for (const answer of [
    () => {
      throw new GatewayHttpError(413)
    },
    () => {
      throw new GatewayHttpError(0)
    },
    () => ({ path: '/etc/passwd' }),
  ])
    assert.equal(
      await stagedUpload(
        http,
        async () => answer(),
        () => true,
      )(q),
      undefined,
    )
  const signedOut = stagedUpload(
    http,
    async () => {
      throw new GatewayHttpError(401)
    },
    () => true,
  )
  await assert.rejects(signedOut(q), GatewayHttpError)
  let connected = true
  const moved = stagedUpload(
    http,
    async () => {
      connected = false
      throw new GatewayHttpError(0)
    },
    () => connected,
  )
  await assert.rejects(moved(q), GatewayHttpError)
  const stop = new AbortController()
  const cancelled = stagedUpload(
    http,
    async () => {
      stop.abort(Error('Upload cancelled.'))
      throw Error('aborted')
    },
    () => true,
  )
  await assert.rejects(cancelled({ ...q, signal: stop.signal }))
})

test('a large remote file reports its percent and is attached by its place, a small one travels as before', async (t) => {
  const dir = await mkdtemp(join(tmpdir(), 'hq-staged-'))
  t.after(() => rm(dir, { recursive: true, force: true }))
  const events: [string, number | undefined][] = []
  const files = new Files(dir, true, (_message, _file, state, percent) => events.push([state, percent]))
  let released = 0
  files.stageFile = async ({ progress }) => {
    for (const at of [10, 10, 60, 100]) progress(at, 100)
    return {
      path: '/srv/hermes/.dispatch-attachments/x/plan.bin',
      release: () => {
        released++
      },
    }
  }
  const attached: Record<string, unknown>[] = []
  const client = {
    request: async (_method: string, params: Record<string, unknown>) => {
      attached.push(params)
      return { attached: true, uploaded: true, ref_text: '@file:plan' }
    },
  } as unknown as GatewayClient
  const add = async (name: string, bytes: number) => {
    await writeFile(join(dir, name), Buffer.alloc(bytes, 1))
    return files.pick(join(dir, name))
  }
  const large = await add('plan.bin', 2 * MiB),
    small = await add('note.bin', 10)
  await files.attach(client, 'one', [large, small], 'message', 'juno')
  assert.deepEqual(attached[0], {
    session_id: 'one',
    name: 'plan.bin',
    path: '/srv/hermes/.dispatch-attachments/x/plan.bin',
  })
  assert.match(String(attached[1].data_url), /^data:/)
  assert.equal(released, 1)
  assert.deepEqual(events, [
    ['uploading', undefined],
    ['uploading', 10],
    ['uploading', 60],
    ['uploading', 99],
    ['uploaded', undefined],
    ['uploading', undefined],
    ['uploaded', undefined],
  ])
  files.stageFile = async () => undefined
  await files.attach(client, 'one', [large], 'again', 'juno')
  assert.match(String(attached[2].data_url), /^data:/)
})

test('a file that travelled ahead is attached by its place, and one the gateway cleared goes with the message', async (t) => {
  const dir = await mkdtemp(join(tmpdir(), 'hq-ahead-'))
  t.after(() => rm(dir, { recursive: true, force: true }))
  const events: [string, number | undefined][] = []
  const files = new Files(dir, true, (_message, _file, state, percent) => events.push([state, percent]))
  const calls: string[] = []
  files.drafts = {
    take: async (
      _id: string,
      profile: string,
      stamp: string,
      _signal: unknown,
      progress: (at: number, all: number) => void,
    ) => {
      assert.equal(profile, 'juno')
      assert.ok(stamp)
      progress(70, 100)
      return '/srv/.dispatch-attachments/x/note.txt'
    },
    delivered: (_id: string, copied: boolean) => {
      calls.push('delivered ' + copied)
    },
    lost: () => {
      calls.push('lost')
    },
  } as unknown as typeof files.drafts
  await writeFile(join(dir, 'note.txt'), 'Bring both samples')
  const note = await files.pick(join(dir, 'note.txt'))
  assert.equal(files.canTravelAhead(note.id), true)
  const attached: Record<string, unknown>[] = []
  let answer: (() => unknown) | undefined
  const client = {
    request: async (_method: string, params: Record<string, unknown>) => {
      attached.push(params)
      const now = answer
      answer = undefined
      return now ? now() : { attached: true, uploaded: true, ref_text: '@file:note' }
    },
  } as unknown as GatewayClient
  await files.attach(client, 'one', [note], 'first', 'juno')
  assert.deepEqual(attached, [
    { session_id: 'one', name: 'note.txt', path: '/srv/.dispatch-attachments/x/note.txt' },
  ])
  assert.deepEqual(calls, ['delivered true'])
  assert.deepEqual(events, [
    ['uploading', undefined],
    ['uploading', 70],
    ['uploaded', undefined],
  ])
  // Used where it is: the copy must stay.
  answer = () => ({ attached: true, uploaded: false, ref_text: '@file:note' })
  await files.attach(client, 'one', [note], 'second', 'juno')
  // The gateway's answer quotes a name that reads like a broken connection.
  answer = () => {
    throw new JsonRpcGatewayError('File not found: network-plan.txt', { code: 4004 })
  }
  await files.attach(client, 'one', [note], 'third', 'juno')
  assert.match(String((attached.at(-1) as Record<string, unknown>).data_url), /^data:/)
  assert.deepEqual(calls.slice(1, 3), ['delivered false', 'lost'])
  // A lost connection decides nothing about the copy.
  answer = () => {
    throw Error('Connection closed')
  }
  await assert.rejects(files.attach(client, 'one', [note], 'fourth', 'juno'), /Connection closed/)
  assert.equal(calls.filter((call) => call === 'lost').length, 1)
  await writeFile(join(dir, 'photo.png'), Buffer.from('89504e470d0a1a0a', 'hex'))
  assert.equal(files.canTravelAhead((await files.pick(join(dir, 'photo.png'))).id), false)
})
test('only an upload folder of ours is ever deleted', async () => {
  const paths: unknown[] = []
  const release = releaseStaged(
    async (q: { body?: unknown }) => {
      paths.push(q.body)
      return {}
    },
    () => true,
  )
  const own = '/srv/hermes/.dispatch-attachments/11111111-2222-3333-4444-555555555555'
  const mixedWin = 'C:\\Users\\me/hermes\\.dispatch-attachments/11111111-2222-3333-4444-555555555555'
  const winSlash = 'C:/Users/me/hermes/.dispatch-attachments/11111111-2222-3333-4444-555555555555'
  const uncMixed = '\\\\nas/share/hermes\\.dispatch-attachments/11111111-2222-3333-4444-555555555555'
  for (const folder of [
    own,
    mixedWin,
    winSlash,
    uncMixed,
    '/srv/hermes',
    own + '/..',
    '/srv/../.dispatch-attachments/11111111-2222-3333-4444-555555555555',
    'C:/Users/../.dispatch-attachments/11111111-2222-3333-4444-555555555555',
    'C:hermes\\.dispatch-attachments\\11111111-2222-3333-4444-555555555555',
    '/srv\\hermes/.dispatch-attachments/11111111-2222-3333-4444-555555555555',
    own + '/x',
    '',
  ])
    await release('juno', folder)
  assert.deepEqual(
    paths,
    [own, mixedWin, winSlash, uncMixed].map((path) => ({ path, recursive: true })),
  )
})
