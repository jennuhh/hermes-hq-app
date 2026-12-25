import test from 'node:test'
import assert from 'node:assert/strict'
import type { CanonicalSnapshot, TranscriptMessage } from '../vendor/hermes/gateway-contract.generated'
import { DisplayHistory, supplementDisplay } from '../electron/displayHistory'
import { toMessages } from '../src/shared/messages'
import { cardsFor } from '../src/shared/chatCards'
import { cardChoices, decisionState, expiresAt } from '../src/shared/cardActions'

const row = (id: number, role = 'user'): TranscriptMessage => ({
  role,
  row_id: id,
  timestamp: id,
  text: 'Test ' + id,
})
const change = (id: number): TranscriptMessage => ({
  ...row(id),
  text: undefined,
  display_kind: 'model_switch',
  content:
    '[System: The active model for this chat has changed to choice-' +
    id +
    ' via provider studio. From this point private]',
})
const tool = {
  ...row(2, 'tool'),
  text: undefined,
  tool_name: 'tasks_add',
  name: 'tasks_add',
  tool_call_id: 'receipt',
}
const receipt = {
  ...tool,
  content: JSON.stringify({ id: 'task-1', rev: 1, title: 'Job received', secret: 'private' }),
}
const history = [row(1), receipt, change(3), row(4), change(5), row(6, 'assistant')]
const fresh = () => ({ rows: toMessages([row(4), row(6, 'assistant')]), next: 'earlier' })
const prior = () => ({ rows: toMessages([row(1), tool]) })
const snapshot = (messages: TranscriptMessage[] = [], changes: Partial<CanonicalSnapshot> = {}) =>
  ({
    session_id: 'session',
    stored_session_id: 'record',
    authority_epoch: 1,
    execution_generation: 3,
    last_sequence: 7,
    replay_epoch: 'epoch',
    revision: 5,
    running: false,
    subscription_id: 'subscription',
    message_count: history.length,
    info: { profile_name: 'Bot' },
    messages,
    ...changes,
  }) as CanonicalSnapshot

test('each page contains only its own outcomes, with a switch in the gap appearing exactly once', async () => {
  const reads = new DisplayHistory(2)
  const page = fresh()
  const older = prior()
  await reads.open('Bot', page, snapshot(), async () => snapshot(history))
  assert.deepEqual(
    page.rows.map((r) => r.id),
    ['row:4', 'row:5', 'row:6'],
  )
  await reads.earlier('Bot', 'session', 'earlier', older, async () => snapshot(history))
  assert.deepEqual(
    older.rows.map((r) => r.id),
    ['row:1', 'row:2', 'row:3'],
  )
  assert.equal(older.rows.flatMap(cardsFor)[0].title, 'Job received')
  assert.doesNotMatch(JSON.stringify([page, older]), /private|secret/)
  const late = prior()
  await reads.earlier('Bot', 'session', 'earlier', late, async () => snapshot(history))
  assert.deepEqual(late, prior())
})

test('missing, reset, stale, unrelated and ambiguous pages cannot manufacture a receipt', async () => {
  for (const stale of [
    snapshot(history, { session_id: 'other' }),
    snapshot(history, { subscription_id: 'elsewhere' }),
    snapshot(history, { stored_session_id: 'other' }),
    snapshot(history, { revision: 6 }),
    snapshot(history, { last_sequence: 12 }),
    snapshot(history, { execution_generation: 4 }),
    snapshot(history, { replay_epoch: 'new' }),
    snapshot(history, { authority_epoch: 2 }),
    snapshot(history, { message_count: 7 }),
    snapshot(history, { running: true }),
    snapshot(history.slice(0, -1)),
    snapshot([row(1), receipt, change(2), ...history.slice(3)]),
    snapshot([row(1), { ...receipt, timestamp: 4 }, ...history.slice(2)]),
    snapshot([row(1), { ...receipt, row_id: 200 }, ...history.slice(2)]),
    snapshot([row(1), receipt, change(3), row(5), ...history.slice(4)]),
    snapshot([]),
  ]) {
    const reads = new DisplayHistory(2),
      older = prior()
    await reads.open('Bot', fresh(), snapshot(), async () => snapshot(history))
    await reads.earlier('Bot', 'session', 'earlier', older, async () => stale)
    assert.deepEqual(older, prior())
  }
  let calls = 0
  const read = async () => {
    calls++
    return snapshot(history)
  }
  const reads = new DisplayHistory(2)
  await reads.open('Bot', fresh(), snapshot(history), read)
  await reads.earlier('Other', 'session', 'earlier', prior(), read)
  await reads.earlier('Bot', 'wrong', 'earlier', prior(), read)
  await reads.earlier('Bot', 'session', 'wrong', prior(), read)
  await reads.earlier('Bot', 'session', 'earlier', { ...prior(), reset: true }, read)
  await reads.earlier('Bot', 'session', 'earlier', prior(), read)
  assert.equal(calls, 0)
})

test('a slow read cannot outlive its account, a re-open, or its session', async () => {
  for (const reason of ['account', 'reopen', 'deleted', 'close']) {
    const reads = new DisplayHistory(2),
      older = prior()
    await reads.open('Bot', fresh(), snapshot(history), async () => snapshot(history))
    let release!: (s: CanonicalSnapshot) => void
    const delayed = reads.earlier(
      'Bot',
      'session',
      'earlier',
      older,
      () =>
        new Promise((resolve) => {
          release = resolve
        }),
    )
    if (reason === 'account') reads.forget('Bot')
    else if (reason === 'reopen')
      await reads.open('Bot', fresh(), snapshot(history), async () => snapshot(history))
    else if (reason === 'deleted') reads.forget('Bot', 'session')
    else reads.forget()
    release(snapshot(history))
    await delayed
    assert.deepEqual(older, prior())
  }
})

test('90-row boundary recovery is bounded and does not fetch raw content on contiguous pages', async () => {
  let calls = 0
  const read = async () => {
    calls++
    throw Error('Compact host')
  }
  const reads = new DisplayHistory(90)
  for (const count of [0, -1, NaN, 271, 9000])
    await reads.open('Bot', fresh(), snapshot([], { message_count: count }), read)
  await reads.open('Bot', fresh(), snapshot([], { running: true }), read)
  await reads.open(
    'Bot',
    { rows: toMessages([row(1), row(2)]), next: 'next' },
    snapshot([], { message_count: 105 }),
    read,
  )
  assert.equal(calls, 0)
  for (const count of [89, 90, 91, 270]) {
    const page = fresh()
    await reads.open('Bot', page, snapshot([], { message_count: count }), read)
    assert.deepEqual(page, fresh())
  }
  assert.equal(calls, 4)
})

const longSnapshot = (changes: Partial<CanonicalSnapshot> = {}) =>
  snapshot([], { message_count: 16, ...changes })

function projection(data = history) {
  return {
    session_id: 'session',
    profile: 'Bot',
    messages: data.map(({ row_id, ...entry }) => ({ ...entry, session_id: 'record', id: row_id })),
    pagination: { order:'latest', offset:0, limit:6, returned:data.length, has_more:true },
  }
}

test('a long chat uses a bounded overlapping projection with metadata-only resume and verified ownership', async () => {
  const windows = new DisplayHistory(2)
  const page = fresh()
  const reads: boolean[] = []
  windows.source = async request => {
    assert.equal(request.profile, 'Bot')
    assert.equal(request.path, '/api/sessions/session/messages')
    assert.deepEqual(request.query, { order: 'latest', limit: '6', offset: '0', include_compacted: 'true',
      inline_images: 'false', tool_preview_chars: '24000' })
    return projection()
  }
  await windows.open('Bot',page,longSnapshot(), async omit => {
    reads.push(omit)
    return longSnapshot()
  })
  assert.deepEqual(reads,[true])
  assert.deepEqual(page.rows.map(r=>r.id), ['row:4','row:5','row:6'])
  const priorPage = { ...prior(), next:'oldest' }
  windows.source = async request => {
    const packet = projection()
    packet.pagination.offset=1
    assert.equal(request.query?.offset,'1')
    return packet
  }
  await windows.earlier('Bot','session','earlier',priorPage,async omit => {
    reads.push(omit)
    return longSnapshot()
  })
  assert.deepEqual(reads,[true,true])
  assert.deepEqual(priorPage.rows.map(r=>r.id), ['row:1','row:2','row:3'])
  assert.equal(priorPage.rows.flatMap(cardsFor).length,1)
  assert(!JSON.stringify(priorPage).includes('private'))
})

test('unconfirmed long history never mixes profiles, sessions, paging windows or stale fields', async () => {
  const pageInfo = projection().pagination
  for (const bad of [
    { profile:'Other' }, { profile_name:'Other' }, { session_id:'Other' },
    ...[{offset:1},{returned:7},{order:'oldest'},{limit:12}].map(props=>({ pagination:{...pageInfo,...props} })),
    ...[{ row_id:3 },{ profile:'Other' },{ session_id:'Other' },{ id:5 },{ id:'6' },{ timestamp:5 }]
      .map(props=>({ messages:projection().messages.map((m,i)=>i===5?{...m,...props}:m) })),
    projection([...history,row(7)]),
  ]) {
    const windows = new DisplayHistory(2)
    windows.source = async () => ({...projection(),...bad})
    const page = fresh()
    await windows.open('Bot',page,longSnapshot(),async () => longSnapshot())
    assert.deepEqual(page,fresh())
  }
  for(const stale of [{revision:6},{running:true},{last_sequence:8},{subscription_id:'other'}]) {
    const windows = new DisplayHistory(2)
    windows.source=async()=>projection()
    const page=fresh()
    await windows.open('Bot',page,longSnapshot(),async()=>longSnapshot(stale))
    assert.deepEqual(page,fresh())
  }
})

test('an interrupted or forgotten long history read preserves the compact page', async () => {
  for(const reason of ['forget','reset','running','unavailable','expired']) {
    const windows=new DisplayHistory(2)
    const page={...fresh(),reset:reason==='reset'}
    const initial=structuredClone(page)
    let requests=0
    windows.source=async()=>{
      requests++
      if(reason==='unavailable') throw Error('Not supported')
      if(reason==='forget') windows.forget('Bot','session')
      return projection()
    }
    await windows.open('Bot',page,longSnapshot({running:reason==='running'}),async omit=>{
      if(reason==='expired') throw Error('Expired')
      assert.equal(omit,true)
      return longSnapshot()
    })
    assert.equal(requests,['reset','running'].includes(reason)?0:1)
    assert.deepEqual(page,initial)
  }
})

const quote = {
  store: 'Pine Paper',
  items: [{ title: 'Sketchbook', qty: 2, price: 13 }],
  total: 26,
  currency: 'USD',
}
const compactOrder = {
  role: 'tool',
  name: 'order_card',
  timestamp: 1790001007,
  args: quote,
  tool_call_id: 'book',
}
const invocation = {
  role: 'assistant',
  tool_calls: [
    { id: 'book', type: 'function', function: { name: 'order_card', arguments: JSON.stringify(quote) } },
  ],
}
const orderResult = {
  role: 'tool',
  tool_name: 'order_card',
  timestamp: compactOrder.timestamp,
  tool_call_id: 'book',
  content: JSON.stringify({ ok: true, private: 'hidden' }),
}

test('a short compact-only resume can recover a missing notice even when the reported count is projected', async () => {
  const shown = [row(1), { ...row(3, 'assistant'), display_kind: 'failed_turn' }]
  const full = [shown[0], change(2), shown[1]]
  const snap = snapshot([], { message_count: shown.length })
  for (const kind of ['empty', 'compact', 'unsupported']) {
    const history = new DisplayHistory(2)
    const page = { rows: toMessages(shown) }
    let requests = 0
    history.source = async () => {
      requests++
      const result = projection(full)
      result.pagination.has_more = false
      return result
    }
    const reads: boolean[] = []
    await history.open('Bot', page, snap, async (omit) => {
      reads.push(omit)
      if (!omit && kind === 'unsupported') throw Error('Metadata only')
      return !omit && kind === 'compact' ? { ...snap, messages: shown } : snap
    })
    assert.equal(requests, 1)
    assert.deepEqual(reads, [false, true])
    assert.deepEqual(
      page.rows.map((r) => r.role),
      ['user', 'note', 'error'],
    )
    assert.equal(page.rows[1].text, 'Model changed to choice-2 · studio')
    assert.doesNotMatch(JSON.stringify(page), /private/)
  }
})

test('a compact result never crosses a changed attachment, missing page edge, or hidden display boundary', async () => {
  const snap = snapshot([], { message_count: 2 })
  const shown = [{ ...tool, row_id: undefined }, row(4)]
  const data = [row(1), receipt, change(3), row(4)]
  for (const failure of [
    'revision',
    'session',
    'account',
    'forget',
    'running',
    'reset',
    'unconfirmed',
    'name',
    'time',
    'clipped',
    'hidden',
    'redacted',
    'ambiguous',
    'missing edge',
    'profile',
    'page',
    'partial',
  ]) {
    const history = new DisplayHistory(2)
    const page = { rows: toMessages(shown), reset: failure === 'reset' }
    const before = structuredClone(page)
    let requests = 0
    history.source = async () => {
      requests++
      const packet = projection(data)
      packet.pagination.has_more = failure === 'partial'
      if (failure === 'forget') history.forget()
      if (failure === 'account') packet.profile = 'Other'
      if (failure === 'name') Object.assign(packet.messages[1], { tool_name: 'todo' })
      if (failure === 'time') packet.messages[1].timestamp = 3
      if (failure === 'clipped') Object.assign(packet.messages[1], { content_truncated: true })
      if (failure === 'hidden') packet.messages[1].display_kind = 'hidden'
      if (failure === 'redacted') Object.assign(packet.messages[1], { display_content: '' })
      if (failure === 'ambiguous') packet.messages[0].id = 2
      if (failure === 'missing edge') packet.messages[3].id = 5
      if (failure === 'profile') Object.assign(packet.messages[1], { profile: 'Other' })
      if (failure === 'page') packet.pagination.offset = 1
      return packet
    }
    await history.open('Bot', page, { ...snap, running: failure === 'running' }, async (omit) => {
      if (omit && failure === 'unconfirmed') throw Error('Interrupted')
      if (omit && failure === 'revision') return { ...snap, revision: 6 }
      if (failure === 'session') return { ...snap, session_id: 'other' }
      return snap
    })
    assert.deepEqual(page, before, failure)
    assert.equal(requests, ['reset', 'running', 'session'].includes(failure) ? 0 : 1, failure)
  }
})

test('no HTTP lookup for complete, current resume history or a contiguous text-only conversation', async () => {
  const reads = new DisplayHistory(2)
  let lookups = 0
  reads.source = async () => {
    lookups++
    throw Error('Unexpected read')
  }
  const complete = { rows: toMessages([row(1), tool, row(4), row(6, 'assistant')]) }
  await reads.open('Bot', complete, snapshot(), async () => snapshot(history))
  assert.equal(complete.rows.flatMap(cardsFor)[0].title, 'Job received')
  const page = { rows: toMessages([row(1), row(2, 'assistant')]) }
  await reads.open('Bot', page, snapshot([], { message_count: 2 }), async () => {
    lookups++
    return snapshot()
  })
  assert.equal(lookups, 0)
})

test('a recovered order needs the exact priced call and a complete result, including its real deadline', () => {
  const display = toMessages([compactOrder])
  const recover = (...data: TranscriptMessage[]) => supplementDisplay(display, data)[0]
  const deadline = compactOrder.timestamp + 60
  const result = recover(invocation, {
    ...orderResult,
    content: JSON.stringify({ ok: true, expires_at: deadline, private: 'hidden' }),
  })
  const [card] = cardsFor(result)
  assert.equal(card.amount, '$26.00')
  assert.deepEqual(
    cardChoices(card).map((c) => c.label),
    ['Approve $26.00', 'Cancel order'],
  )
  assert.equal(expiresAt(card), deadline * 1000)
  assert.equal(decisionState(card, '', [], [], deadline * 1000), 'Expired')
  assert.doesNotMatch(JSON.stringify(result), /hidden|private/)
  for (const rows of [
    [orderResult],
    [invocation, invocation, orderResult],
    [orderResult, invocation],
    [invocation, { ...orderResult, timestamp: undefined }],
    [{ ...invocation, archived: true }, orderResult],
    [{ ...invocation, active: 0 }, orderResult],
    [{ ...invocation, display_content: '' }, orderResult],
    [{ ...invocation, display_payload_ref: {} }, orderResult],
    [invocation, { ...orderResult, display_content: '' }],
    [invocation, { ...orderResult, content_truncated: true }],
    [invocation, { ...orderResult, args: { ...quote, total: 27 } }],
    [invocation, { ...orderResult, result: { ok: true, status: 'paid' } }],
    [invocation, { ...orderResult, is_error: false, content: '' }],
    [invocation, orderResult, orderResult],
    [
      {
        ...invocation,
        tool_calls: [
          {
            id: 'book',
            function: {
              name: 'order_card',
              arguments: JSON.stringify({ ...quote, total: 25 }),
            },
          },
        ],
      },
      orderResult,
    ],
    ...[
      '{}',
      'ok',
      '{',
      '{"ok":true,"status":"paid"}',
      '{"ok":true,"cancelled":true}',
      '{"ok":true,"expires_at":"bad"}',
      '{"ok":true,"total":52}',
      '{"ok":true,"order":"processing"}',
    ].map((content) => [invocation, { ...orderResult, content }]),
  ]) {
    const restored = recover(...rows)
    assert.deepEqual(
      cardsFor(restored).flatMap((c) => cardChoices(c)),
      [],
      JSON.stringify(rows),
    )
  }
  for (const partial of [
    { is_error: false },
    { display_payload_ref: {} },
    { text: '{}' },
    { text: 'Order queued' },
    { content_truncated: true, content: '{"ok":true}' },
    { display_payload_ref: {}, content: '{"ok":true}' },
    { active: false, content: '{"ok":true}' },
    { compacted: 1, content: '{"ok":true}' },
    { text: '{"ok":true,"total":27}' },
    { text: '{"ok":true,"currency":"CAD"}' },
    { text: '{"ok":true,"items":[]}' },
    { text: '{"ok":true}', content: '{"ok":true,"status":"paid"}' },
    { result: '{"ok":true}', content: '{"ok":true,"status":"cancelled"}' },
    { text: '{"ok":true,"ship_to":{"name":"Other"}}' },
  ]) {
    const [entry] = toMessages([{ ...compactOrder, ...partial }])
    assert.deepEqual(
      cardsFor(entry).flatMap((c) => cardChoices(c)),
      [],
    )
  }
})

test('a protected compact row must not be refilled from a different public representation', () => {
  for (const attributes of [{ display_content: '' }, { truncated: true }, { archived: true }]) {
    const projected = toMessages([{ ...tool, ...attributes }])
    assert.deepEqual(supplementDisplay(projected, [receipt]), projected)
  }
})

test('a result without the rest of its current conversation cannot authorize the displayed quote', async () => {
  const raw = [invocation, orderResult]
  const shown = () => ({ rows: toMessages([compactOrder]) })
  for (const unverified of [
    [{ ...invocation, profile: 'other' }, orderResult],
    [invocation, { ...orderResult, session_id: 'another' }],
    [invocation, { ...orderResult, compacted: 1 }],
    [invocation, { ...orderResult, active: 0 }],
    [...raw, { ...row(3), text: '[Hermes HQ order o-aabbccdd: pay]\nApprove' }],
    [...raw, { ...orderResult, tool_call_id: 'replacement' }],
    [...raw, { role: 'assistant', tool_calls: [{ id: 'alternative', function: { name: 'order_card' } }] }],
  ]) {
    const page = shown()
    const snap = snapshot([], { message_count: unverified.length })
    await new DisplayHistory(90).open('Bot', page, snap, async () => ({ ...snap, messages: unverified }))
    assert.deepEqual(
      page.rows.flatMap(cardsFor).flatMap((c) => cardChoices(c)),
      [],
      JSON.stringify(unverified),
    )
  }
  const page = shown()
  await new DisplayHistory(90).open('Bot', page, snapshot(), async () => snapshot(raw))
  assert.deepEqual(
    page.rows.flatMap(cardsFor).flatMap((c) => cardChoices(c)),
    [],
  )
  const duplicate = toMessages([compactOrder, compactOrder])
  assert.deepEqual(
    supplementDisplay(duplicate, raw)
      .flatMap(cardsFor)
      .flatMap((c) => cardChoices(c)),
    [],
  )
})

test('the count and a gap at a page boundary can each signal a dropped model notice', async () => {
  const reads = new DisplayHistory(2)
  const data = [change(1), row(2), change(3), row(4), row(5, 'assistant')]
  const compact = snapshot([], { message_count: data.length })
  reads.source = async () => {
    const packet = projection(data)
    packet.pagination.has_more = false
    return packet
  }
  const last = { rows: toMessages(data.slice(3)), next: 'before' }
  const first = { rows: toMessages([row(2)]) }
  const all = { rows: toMessages([row(2)]) }
  await reads.open('Bot', last, compact, async () => compact)
  await reads.earlier('Bot', 'session', 'before', first, async () => compact)
  assert.deepEqual(
    first.rows.map((m) => m.id),
    ['row:1', 'row:2', 'row:3'],
  )
  const short = snapshot([], { message_count: 2 })
  reads.source = async () => {
    const packet = projection(data.slice(0, 2))
    packet.pagination.has_more = false
    return packet
  }
  await reads.open('Bot', all, short, async () => short)
  assert.deepEqual(
    all.rows.map((m) => m.id),
    ['row:1', 'row:2'],
  )
})

test('a short stored page only restores the missing history fields that prompted the read', async () => {
  const other = {
    ...tool,
    row_id: 3,
    tool_call_id: 'browser',
    tool_name: 'browser_navigate',
    name: 'browser_navigate',
  }
  const page = { rows: toMessages([tool, other]) }
  const original = structuredClone(page.rows[1])
  const reads = new DisplayHistory(2)
  const snap = snapshot([], { message_count: 2 })
  reads.source = async () => {
    const packet = projection([receipt, { ...other, content: '{"title":"unrelated"}' }])
    packet.pagination.has_more = false
    return packet
  }
  await reads.open('Bot', page, snap, async () => snap)
  assert.equal(page.rows.flatMap(cardsFor)[0].title, 'Job received')
  assert.deepEqual(page.rows[1], original)
})

test('archived offers remain readable without reopening decisions, even when only storage reports the archive', () => {
  const offer = { ...tool, name: 'tasks_offer', tool_name: 'tasks_offer' }
  const content = JSON.stringify({
    offer: { id: 'o', list: 'Paper', state: 'new', tasks: [{ title: 'Pack' }] },
  })
  for (const hidden of [{ archived: true }, { compacted: 1 }, { active: 0 }, { active: false }]) {
    const [card] = supplementDisplay(toMessages([offer]), [{ ...offer, content, ...hidden }]).flatMap(
      cardsFor,
    )
    assert.equal(card.title, 'Paper')
    assert.equal(card.readOnly, true)
  }
})

test('a typed switch may carry the public model in metadata without a usable prompt', () => {
  const switchRow = { ...change(2), content: 'PRIVATE_INSTRUCTIONS', display_metadata: { model: 'paper' } }
  const shown = toMessages([row(1), row(3)])
  const resolve = (entry: TranscriptMessage) => supplementDisplay(shown, [row(1), entry, row(3)])
  assert.equal(resolve(switchRow)[1].text, 'Model changed to paper')
  assert.equal(resolve({ ...switchRow, display_metadata: {} })[1].text, 'Model changed')
  assert.deepEqual(resolve({ ...switchRow, display_content: '' }), shown)
  assert.deepEqual(resolve({ ...switchRow, display_kind: undefined }), shown)
  assert.doesNotMatch(JSON.stringify(resolve(switchRow)), /PRIVATE_/)
})

test('a video left out of a compact page comes back as its card, without its prompt or provider details', async () => {
  const call = { ...row(2, 'tool'), text: undefined, tool_name: 'video_generate', name: 'video_generate', tool_call_id: 'film' }
  const video = 'https://media.example.org/oak.mp4'
  const page = { rows: toMessages([row(1), call]) }
  await new DisplayHistory(2).open('Bot', page, snapshot([], { message_count: 2 }), async () =>
    snapshot([row(1), { ...call, content: JSON.stringify({ success: true, video, prompt: 'private words', storage_notice: 'secret' }) }], { message_count: 2 }))
  assert.equal(page.rows.flatMap(cardsFor)[0].link, video)
  assert.doesNotMatch(JSON.stringify(page), /private words|secret/)
})

test('an ask_to_act outcome restores allowed fields without leaking unrelated data', async () => {
  const args = { question: 'Approve the sample draft?', choices: ['Approve', 'Wait'] }
  const call = {
    ...row(2, 'tool'),
    text: undefined,
    tool_name: 'ask_to_act',
    name: 'ask_to_act',
    tool_call_id: 'ask1',
    args,
  }
  const page = { rows: toMessages([row(1), call]) }
  await new DisplayHistory(2).open('Bot', page, snapshot([], { message_count: 2 }), async () =>
    snapshot(
      [
        row(1),
        {
          ...call,
          content: JSON.stringify({
            ok: true,
            ask: 'waiting',
            id: 'a-12345678',
            status: 'pending',
            outcome: 'submitted',
            answer: 'Approve',
            answers: ['Approve'],
            skipped: false,
            timed_out: false,
            secret: 'private',
          }),
        },
      ],
      { message_count: 2 },
    ),
  )
  const restored = page.rows[1]
  assert.equal(restored.outcomeUnavailable, undefined)
  assert.deepEqual(JSON.parse(restored.result!), {
    ask: 'waiting',
    id: 'a-12345678',
    answer: 'Approve',
    answers: ['Approve'],
    status: 'pending',
    outcome: 'submitted',
    skipped: false,
    timed_out: false,
    ok: true,
  })
  assert.equal(page.rows.flatMap(cardsFor)[0].title, 'Approve the sample draft?')
  assert.doesNotMatch(JSON.stringify(page), /private|secret/)
  const failed = supplementDisplay(toMessages([call]), [
    { ...call, content: JSON.stringify({ ok: false, error: 'Refused' }) },
  ])
  assert.equal(failed[0].toolFailed, true)
  assert.equal(failed.flatMap(cardsFor).length, 0)
})
