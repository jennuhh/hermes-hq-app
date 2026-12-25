import assert from 'node:assert/strict'
import test from 'node:test'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { GatewayHttpError, type HttpRequest } from '../electron/gatewayHttp'
import { remoteTasks } from '../electron/remoteTasks'
import { taskOutbox } from '../electron/taskOutbox'
import { taskChange } from '../electron/taskChanges'
import { canUndoJob } from '../src/shared/jobs'
import { remoteJob } from '../electron/remoteJobs'
import { normalizeTask, normalizeTaskList } from '../src/shared/tasks'
import { ideaSources, offerAlternatives, taskPreferences, validPageId } from '../src/shared/taskActions'
import { cardDraft, cardMove, jobDraft } from '../src/shared/workCapture'
import { pageActions, pageChoice, restingAction, shouldShowPageActionField, type InputPage } from '../src/shared/pageActions'
import type { TaskDetail } from '../src/shared/agent'
import { pageSymbols, workIcons, workSymbols } from '../src/components/WorkSymbols'

const profile = 'default'
const known = (id: string) => ['default','ivy'].includes(id)

test('task sources, primary Bot, list metadata and offer flags pass through validated remote writes', async () => {
  const settings = { ideas: true, ideas_bot: profile, ideas_bots: [profile], ideas_sources: ideaSources() }
  const section = { id: 'prints', name: 'Prints', checked_at: '2026-12-01', icon: 'star.fill', bot: 'ivy', adds: 'ask' }
  const raw = { tasks: [], rev: 1, settings, sections: [section] }
  const list = normalizeTaskList(raw)
  const writes: HttpRequest[] = []
  const { ops } = remoteTasks(async q => {
    if (q.method === 'GET') return q.path.endsWith('/settings') ? settings : raw
    writes.push(q)
    return q.path.endsWith('/sections') ? { sections: [section, { id: 'art', name: 'Art' }] } : {}
  }, { known }, () => profile)
  const fields = { ideas_bots: ['ivy', profile], ideas_bot: 'ivy', ideas_note: 'Focus on proofs',
    ideas_sources: { ...ideaSources(), chat_bots: ['ivy'], files: true, connectors: ['mcp:calendar'] } }
  const change = { kind: 'preferences' as const, before: taskPreferences(settings), fields }
  await ops.taskChange({ profile, change })
  assert.deepEqual(writes[0].body, fields)
  assert.throws(() => taskChange({ ...change, fields: { ...fields, ideas_bot: profile } }, known))
  assert.throws(() => taskChange({ ...change, fields: { ...fields, ideas_note: 'x'.repeat(801) } }, known))
  await assert.rejects(ops.taskChange({ profile, change: { ...change, before: { ...change.before, ideas_bots: ['ivy'] } } }), /changed/)
  assert.equal(list.sections![0].checked_at, section.checked_at)
  await ops.taskListCreate({ profile, rev: 1, name: 'Art' })
  await ops.taskChange({ profile, change: { kind: 'section', rev: 1, section: { ...list.sections![0], icon: 'heart.fill' } } })
  for (const [index, icon] of [[1,'star.fill'], [2,'heart.fill']] as const) {
    assert.deepEqual((writes[index].body as typeof raw).sections[0], { id: 'prints', name: 'Prints', today: true,
      icon, bot: 'ivy', adds: 'ask', ...(index === 2 && { color: '' }) })
  }
  for (const [kind, key] of [['list','list'],['goal','plan'],['plan','plan'],['tasks','in_goal']]) {
    const [, options] = offerAlternatives(kind, true)[0]
    await ops.taskChange({profile, change: { kind: 'offer', id: 'offer', action: 'accept', ...options }})
    assert.deepEqual(writes.at(-1)?.body, { action: 'accept', [key]: false })
  }
  assert.throws(() => taskChange({kind:'offer',id:'o',action:'undo',plan:false},known))
})

test('suggestions only apply to the reviewed title and revision, with no conflict replay', async () => {
  const raw = { id: 't1', rev: 4, title: 'Print', suggested_title: 'Print blue proofs', suggested_for_title: 'Print',
    watch: 'Email', page_at: 'Monday', next_check: 'Tuesday', source: { from: { app: 'Mail', who: 'Ivy' } } }
  const task = normalizeTask(raw)
  assert.deepEqual([task.suggestedTitle,task.watch,task.pageAt,task.nextCheck,task.from],
    ['Print blue proofs','Email','Monday','Tuesday','Mail · Ivy'])
  assert.equal(normalizeTask({ ...raw, title: 'Other' }).suggestedTitle, undefined)
  let requests = 0
  const { ops } = remoteTasks(async q => {
    requests++
    if (q.method === 'GET') return { tasks: [raw] }
    throw new GatewayHttpError(409)
  }, { known }, () => profile)
  const outbox = taskOutbox(ops, () => profile, () => true)
  await outbox.tasks({profile})
  await assert.rejects(outbox.taskUpdate({ profile, id: raw.id, rev: raw.rev, exactRevision: true,
    fields: { title: task.suggestedTitle } }), /changed/)
  assert.equal(requests, 2)
})

test('goal pages check the selected goal and gateway before returning report bytes', async () => {
  let current = 'a'
  const { ops } = remoteTasks(async () => ({ tasks: [], goals: [{ id: 'g' }] }), { known }, () => current, async q => {
    assert.equal(q.path, '/api/plugins/hermes-hq-push/goals/g/page')
    assert.equal(q.profile, profile)
    return Buffer.from('<p>In progress</p>')
  })
  assert.equal((await ops.taskPage({ profile, id: 'goal:g' })).html, '<p>In progress</p>')
  await assert.rejects(ops.taskPage({ profile, id: 'goal:missing' }), /no longer/)
  for (const id of ['goal:', 'goal:..', 'goal:a/b', 'goal:x:y']) assert.equal(validPageId(id), false)
  const read = ops.taskPage({profile, id: 'goal:g'})
  current = 'b'
  await assert.rejects(read, /connection changed/)
})

test('Kanban capture recognizes unambiguous trailing instructions in either order and only stages legal moves', () => {
  const bots = [{id:'bot1',name:'Ivy'}]
  for (const text of ['Print @Ivy high priority','Print, priority 3, assigned to @bot1.'])
    assert.deepEqual(cardDraft(text,bots),{title:'Print',assignee:'bot1',priority:3})
  assert.deepEqual(cardDraft('Print @Ivy',[...bots,{id:'ivy',name:'Other'}]),{title:'Print @Ivy'})
  assert.deepEqual(cardDraft('Email ivy@example.com',bots),{title:'Email ivy@example.com'})
  const card = { status: 'ready', revision: 'r', writable: true, parents: [] } as unknown as TaskDetail
  assert.deepEqual(cardMove(card, 'blocked'), {action:'block',revision:'r',text:''})
  assert.deepEqual(cardMove(card, 'done'), {action:'complete',revision:'r',text:''})
  assert.equal(cardMove(card, 'running'), undefined)
  assert.equal(cardMove({...card,writable:false}, 'review'), undefined)
  assert.equal(cardMove({...card,status:'blocked',parents:[card]}, 'ready'), undefined)
  assert.deepEqual(cardMove({...card,status:'triage'}, 'ready'), {action:'move',revision:'r',lane:'ready'})
})

test('offline or empty remote catalog yields editable starters without any writes', async () => {
  for (const fail of [true,false]) {
    let reads = 0
    const http = async (q: HttpRequest) => {
      assert.equal(q.method, undefined)
      reads++
      if (fail) throw Error('Unavailable')
      return {blueprints: []}
    }
    const builtin = await remoteJob({profile,action:'builtins'},http)
    const catalog = await remoteJob({profile,action:'catalog'},http)
    assert.deepEqual(catalog.blueprints,builtin.blueprints)
    const { key, revision } = catalog.blueprints![0]
    const request = { profile, action:'blueprint' as const, key, revision, values: {prompt:'Review my notes'} }
    assert.equal((await remoteJob(request,http)).job?.prompt, request.values.prompt)
    await assert.rejects(remoteJob({...request,revision:'starter:stale'},http), /changed/)
    assert.equal(reads,2)
  }
  assert.equal(jobDraft('Recap weekdays at 9:15 am').schedule, '15 9 * * 1-5')
  assert.equal(jobDraft('Every Monday at 12 pm, recap').schedule, '0 12 * * 1')
  assert.equal(jobDraft('Daily at 25 pm').schedule, '')
})

test('undo excludes claimed jobs, completed attempts and handoffs still running in the Bot chat', () => {
  const job = { job_id: 'briefing', state: 'active' }
  assert.ok(canUndoJob(job))
  for (const patch of [{latest_run_status:'claimed'}, {bot_working:true}, {state:'running'}, {last_run_at:'yesterday'},
    {manual_run_at:'now'}, {last_status:'success'}]) assert.ok(!canUndoJob({...job,...patch}))
})

test('nine local page actions default off and downgrade unsupported choices without changing storage', () => {
  const values = new Map<string,string>()
  const storage = { getItem: (key: string) => values.get(key) ?? null }
  const pages = Object.keys(pageActions) as InputPage[]
  assert.equal(pages.length,9)
  for (const page of pages) assert.equal(restingAction(page,storage,true,true),'hidden')
  values.set('hq.showInputOutsideChats','true')
  for (const page of pages) assert.equal(restingAction(page,storage,false,false),'search')
  assert.equal(restingAction('kanban',storage,true,true),'create')
  assert.equal(pageChoice('more','create'),'search')
  values.set('hq.pageQuickAction.jobs','chat')
  assert.equal(restingAction('jobs',storage,true,false),'search')
  assert.equal(restingAction('jobs',storage,true,true),'chat')
  assert.equal(shouldShowPageActionField('search', true), false)
  assert.equal(shouldShowPageActionField('chat', true), true)
  assert.equal(shouldShowPageActionField('search', false), true)
  assert.equal(shouldShowPageActionField('hidden', false), false)
  assert.equal(pageSymbols.length,12)
  assert.ok(workSymbols.length > 40 && pageSymbols.every(([id]) => workIcons.has(id)))
})

test('mobile HTML fallback binds a single JSON object as text only, leaving marked and ambiguous documents alone', () => {
  const patch = readFileSync('native/phase2-work.patch','utf8')
  const script = patch.split('\n').filter(l => l.startsWith('+')).map(l => l.slice(1)).join('\n')
    .match(/document\.addEventListener\('DOMContentLoaded',[\s\S]*?\{once:true\}\);/)![0]
  const block = {id:'',textContent:'{"total":42,"note":"<em>x</em>","bad":[]}'}
  const slots = ['total','note','bad','toString','total'].map((key,index) =>
    ({ matches: () => index !== 4, getAttribute: () => key, textContent: '-' }))
  for (const scripts of [[block,block],[{...block,id:'hq-tile'}],[block]]) {
    runInNewContext(script, { document: {
      addEventListener: (_: string, ready: () => void) => ready(),
      querySelectorAll: (query: string) => query.startsWith('script') ? scripts : slots,
    } })
    assert.deepEqual(slots.map(slot => slot.textContent), scripts[0] === block && scripts.length === 1 ?
      ['42','<em>x</em>','-','-','-'] : ['-','-','-','-','-'])
  }
})

test('Favorites uses approved board pictures even when more tiles are visible than live web views', () => {
  const patch = readFileSync('native/favorite-tile-previews.patch', 'utf8')
  const swift = patch.split('\n').filter(line => !line.startsWith('-')).map(line => line.slice(1)).join('\n')
  assert.match(swift, /if let reading, !reading\.legacy \{\s*face = reading/)
  assert.match(swift, /source\.pictures\.picture\(kept,[\s\S]*?shape: shape, preview: reading\)/)
  assert.match(swift, /FavoriteTileFace\(pin: shown,[\s\S]*?dashboard: face/)
  assert.doesNotMatch(swift, /LiveTiles\(|liveTiles\?\.view\(/)
  assert.match(swift, /reading\.permitsDrawing\(reading\.generation\)/)
})

test('script-disabled WebKit restores fields from file data and distinguishes interactive tiles from static ones', () => {
  const swift = readFileSync('native/DashboardViews.swift', 'utf8')
  const binding = swift.split('static let binding = #"""')[1].split('"""#')[0]
  const read = (raw: string, innerText = '', graphic = false, full = false, botControl = false) => {
    const slot = { matches: () => true, getAttribute: () => 'count', textContent: '' }
    const body = { innerText, querySelector: (selector: string) =>
      selector.startsWith('[data-hermes-send]') ? botControl : graphic, querySelectorAll: () => [slot] }
    const run = runInNewContext('(function(){' + binding + '})()', { raw, full, document: { body } })
    return { run, value: slot.textContent }
  }
  const block = '<script type="application/json">{"count":"<b>42</b>"}</script>'
  const script = '<script>throw Error("never evaluate file contents")</script>'
  assert.deepEqual(read(block), { run: false, value: '<b>42</b>' })
  assert.equal(read(block + block).value, '')
  assert.equal(read(block.replace('<script', '<script id="hq-tile"')).value, '')
  assert.equal(read(script).run, true)
  assert.equal(read(script, 'Loading…').run, true)
  assert.equal(read(script, 'Orders 42').run, false)
  assert.equal(read(script, '', true).run, false)
  assert.equal(read(script, 'Count', true, true).run, true)
  assert.equal(read(script, 'Send', true, true, true).run, false)
  assert.equal(read(block, 'Totals', false, true).run, false)
})

test('old tile readings make a board face without running file scripts or exposing configuration', async () => {
  const { legacyTileFace } = await import('../src/shared/dashboard')
  const face = (value: unknown, id = 'data') => legacyTileFace(
    '<div></div><script type="application/json" id="' + id + '">' + JSON.stringify(value) +
    '</script><script>throw Error("not program text")</script>', 'Proofs')
  assert.deepEqual(face({ total: 37, updated: '2026-05-01', id: 10, settings: { theme: 5 } }),
    { kind: 'metric', title: 'Proofs', value: '37', caption: 'total' })
  assert.deepEqual(face({ items: [{ label: 'Ready', value: 9 }] }),
    { kind: 'list', title: 'Proofs', items: [{ label: 'Ready', value: '9' }] })
  assert.deepEqual(face({ points: [3, 8, 1] }),
    { kind: 'chart', title: 'Proofs', points: [3, 8, 1], style: 'line' })
  assert.equal(face({ points: [3, null] }), undefined)
  assert.equal(face({ total: 3 }, 'hq-tile'), undefined)
  assert.equal(face({ total: 3 }, 'config'), undefined)
  assert.equal(face({ updated: 123, note: 'offscreen', token: 123 }), undefined)
  assert.equal(face({ grand: 5, padding: 'a'.repeat(64000) }), undefined)
  const block = '<script type="application/json" id="data">{"total":42}</script>'
  assert.equal(legacyTileFace(block + block, 'Proofs'), undefined)
})
