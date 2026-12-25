import { connectorOutcomeUnknown } from '../src/shared/connectorOutcome'
import { isDeepStrictEqual } from 'node:util'
import type { CanonicalSnapshot, TranscriptMessage } from '../vendor/hermes/gateway-contract.generated'
import type { GatewayHttp } from './gatewayHttp'
import type { Message, Page } from '../src/shared/types'
import { keyFor, millis, record, string } from '../src/shared/identity'
import { resultMetadata, shortResult, storedQuestionSource } from '../src/shared/messages'
import { toolError, visibleRow } from '../src/shared/timeline'
import { decisionMark } from '../src/shared/conversationText'
import { hiddenMessage, displayText } from '../src/shared/displayContent'
import { alertTools, conflictingOrderResult, deferredCard, jsonRecord, offerOutcome, successfulOrderResult } from '../src/shared/chatCards'

// A compact transcript can omit the outcome even though it included the
// call. Only restore fields the display client consumes. Never serialize the
// raw snapshot (prompts, system messages and inline images) to the window.
const fields: Record<string, string[]> = {
  tasks_add: ['id','title','rev','who','bot','due','status','asked','offer','task','tasks','steps','prep','started','start','took_part'],
  tasks_offer: ['offer','id','bot','session_id','list','new','why','tasks','move','move_state','state','added'],
  goals_offer: ['offer','id','kind','held','bot','session_id','title','goal','why','tasks','milestones','state'],
  proactive_task_deck: ['tasks'],
  image_generate: ['path','file','image_path','images','host_image','image','agent_visible_image','pixel_size'],
  video_generate: ['video','public_url','success','model','duration','aspect_ratio','request_id','operation','error'],
  phone_call: ['contact','name','to','summary','result','status','duration'],
  voice_memo: ['title','transcript','summary'],
  browser_navigate: ['title'],
  delegate_task: ['summary','result','results','status','goals','delegation_id'],
  clarify: ['answer','answers','status','outcome','skipped','timed_out'],
  ask_to_act: ['ask','id','answer','answers','status','outcome','skipped','timed_out'],
  edit_file: ['diff','patch','inline_diff','unified_diff','path','summary','status'],
}
fields.tasks_update = fields.tasks_add
fields.make_phone_call = fields.phone_call
fields.apply_patch = fields.patch = fields.write_file = fields.edit_file
const labels = /^(?:\[System: The active model for this chat has changed to )([A-Za-z0-9_.:@/+-]{1,192}?)(?: via provider ([A-Za-z0-9_.:@/+-]{1,96}?))?\. From this point/
const secondaryFields = new Set(('id title rev who bot due status asked offer kind by kept text action_prompt card_id note why reason body source description priority confidence impact effort duration prompt start_at scheduled_at expires_at name summary path url task_id completed_at list new move added state tasks milestones session_id goal result').split(' '))
const nested: Record<string,Set<string>> = {
  tasks_offer: new Set([...secondaryFields,'move_state','held']),
  tasks_add: new Set([...secondaryFields,'steps','done','prep','started','start','took_part']),
  proactive_task_deck: new Set(['card_id','title','pitch','action_prompt','source','why','icon','category','loop_id']),
  delegate_task: new Set(['name','agent','summary','result','status','error','route','model','duration_seconds','backend','label','provider','fallback_activated','refused']),
}
nested.tasks_update = nested.tasks_add
function safeValue(value: unknown, depth=0, allowed=secondaryFields): unknown {
  if (depth>4) return undefined
  if (typeof value==='boolean'||typeof value==='number') return value
  if (typeof value==='string') return value.length<=24000 && !value.includes('\0') ? value : undefined
  if (Array.isArray(value)) return value.length<=200 ? value.map(v=>safeValue(v,depth+1,allowed)) : undefined
  if (!value || typeof value!=='object') return undefined
  return Object.fromEntries(Object.entries(value).filter(([key])=>allowed.has(key)).map(([k,v])=>[k,safeValue(v,depth+1,allowed)]))
}
type PageRange = { first?: string; before?: string; recoveryOnly?: boolean }

// Hermes projects some tool rows without a row_id. A display-generated
// entry ID isn't a storage key. Bind those rows to one exact timed call.
function mixedParent(row: Message) {
  return row.protectedTurn && (row.role === 'note' || (row.role === 'assistant' && !!row.author))
    ? /^(row:[1-9]\d*):mixed:\d+$/.exec(row.id)?.[1] : undefined
}
function anchor(row?: Message) {
  if (row && mixedParent(row)) return mixedParent(row)
  if (row?.id.startsWith('row:')) return row.id
  if (row?.role === 'tool' && row.callId && row.name && row.time) return 'call:' + row.callId
}

// Retain only the identity of a read. Raw session messages can include model
// instructions and inline images, and must never enter the page cache.
export function checkpoint(s: CanonicalSnapshot) {
  return JSON.stringify([
    s.session_id, s.stored_session_id, s.info?.profile_name, s.subscription_id,
    s.authority_epoch, s.execution_generation, s.replay_epoch, s.last_sequence,
    s.revision, s.message_count, s.running,
  ])
}

const recoverableSteps = new Set([
  'todo', 'todo_list', 'react_to_message', 'tasks_add', 'tasks_offer', 'order_card',
  'tasks_update','goals_offer','proactive_task_deck','clarify','delegate_task','image_generate','video_generate',
  'show_products','show_flights','show_hotels','draft_message','ask_to_act',...alertTools,
])

function sameTool(row: Message, raw: TranscriptMessage) {
  const name = raw.tool_name || raw.name
  if (row.name === name) return true
  if (!row.deferredTool || name !== 'tool_call') return false
  if (raw.args == null) return true
  const inner = deferredCard(name,raw.args)
  return inner?.name === row.name && isDeepStrictEqual(inner?.args,jsonRecord(row.args))
}

function missingDetails(page: Page, window: Window) {
  const { rows, next } = page
  // Some hosts report the projected count. A gap can still contain a
  // typed notice, but is never itself evidence of a model change.
  const gap = (!next && !window.before && window.count > rows.length) ||
    rows.some((row, i) => {
      const newer = rows[i + 1]?.id ?? window.before
      return row.id.startsWith('row:') && newer?.startsWith('row:') &&
        Number(newer.slice(4)) > Number(row.id.slice(4)) + 1
    })
  const calls = rows.filter(row => row.role === 'tool' && row.callId && !row.result &&
    !row.toolFailed && !row.protectedTurn && !row.partialOutput)
  return {
    resume: gap || calls.length > 0,
    projection: gap || calls.some(row => recoverableSteps.has(row.name || '')),
  }
}

// Some peers also compact session.resume. Only try a second source when
// it supplied no stored bodies. Never work around an explicit redaction.
function compactOnly(history?: TranscriptMessage[]) {
  return !history?.length || history.every(row =>
    !hiddenMessage(row) && !Object.hasOwn(row, 'display_content') &&
    row.content == null && row.result == null && row.is_error == null &&
    !row.truncated && !row.content_truncated && !row.display_payload_ref)
}

function inactive(row: TranscriptMessage) {
  return !!row.archived || !!row.compacted || row.active === 0 || row.active === false
}

// The display projection gets its quote from the assistant invocation,
// while the stored tool result often has no arguments. Match both sides
// of that exact call before restoring any ability to decide on the order.
function orderReceipt(
  row: Message,
  rows: Message[],
  raw: TranscriptMessage,
  history: TranscriptMessage[],
  content: unknown,
) {
  if (!row.time || row.time !== millis(raw.timestamp) || Object.hasOwn(raw, 'display_content') ||
      inactive(raw) ||
      rows.filter(other => other.callId === row.callId).length !== 1) return
  const args = jsonRecord(row.args)
  const recorded = deferredCard(string(raw.tool_name || raw.name), raw.args)
  const data = jsonRecord(content)
  // The v1 order tool defaults to USD. Only a matching waiting receipt
  // proves that default when the original call omitted the currency.
  if ((!string(args.currency).trim() && !(args.currency === undefined && data.order === 'waiting')) ||
      (recorded && recorded.name !== row.name) ||
      (raw.args != null && !isDeepStrictEqual(args, recorded?.args ?? raw.args))) return
  const at = history.indexOf(raw)
  let invocation = false
  for (const [i, entry] of history.entries()) {
    if (!entry) return
    // The compact page may itself be stale. A missing later decision or
    // a newer quote must not reopen this one.
    if (i > at && entry.role === 'user') {
      const visible = rows.find(other => other.id === rowId(entry))
      if (visible?.role !== 'user' || !isDeepStrictEqual(visible.decision, decisionMark(displayText(entry)))) return
    }
    if (i > at && entry.role === 'tool' && (entry.tool_name || entry.name) === 'order_card') return
    if (entry.role !== 'assistant' || !Array.isArray(entry.tool_calls)) continue
    for (const value of entry.tool_calls) {
      const call = record(value)
      const fn = record(call.function)
      const inner = deferredCard(string(fn.name), fn.arguments)
      const tool = inner?.name ?? fn.name
      if (i > at && tool === 'order_card') return
      if (call.id !== row.callId) continue
      if (invocation || i >= at || hiddenMessage(entry) || inactive(entry) || entry.truncated ||
          entry.content_truncated || entry.display_payload_ref || Object.hasOwn(entry, 'display_content') ||
          tool !== row.name || !isDeepStrictEqual(args, inner?.args ?? jsonRecord(fn.arguments))) return
      invocation = true
    }
  }
  if (!invocation && raw.args == null) return
  if (conflictingOrderResult(content, raw.result, raw.text)) return
  if (!successfulOrderResult(args, data) && !offerOutcome(data)) return
  // Retain the original expiry and terminal state, never payment URLs,
  // addresses, or other arbitrary fields from a stored response.
  const receipt = Object.fromEntries(Object.entries(data).filter(([key, value]) =>
    (['ok', 'success'].includes(key) && typeof value === 'boolean') ||
    (data.order === 'waiting' && (key === 'order' || (key === 'id' && /^o-[0-9a-f]{8}$/.test(string(value))))) ||
    (['expires_at', 'deadline_at'].includes(key) && (typeof value === 'number' || typeof value === 'string')) ||
    offerOutcome({ [key]: value })))
  return shortResult(receipt)
}

function rowId(row:TranscriptMessage) {
  const id=row.row_id ?? row._row_id
  return typeof id==='number' && Number.isSafeInteger(id) && id>0 ? 'row:'+id : undefined
}
export function supplementDisplay(rows:Message[], history:TranscriptMessage[], range?:PageRange) {
  const calls=new Map<string,TranscriptMessage | null>()
  const pending = new Map<string, string>()
  const sources = new Map<TranscriptMessage, string>()
  const positions=new Map<string,number>()
  const duplicateIds = new Set<string>()
  const switches:{at:number; message:Message}[]=[]
  const existing=new Set(rows.map(m=>m.id))
  for (const [at,row] of history.entries()) {
    if (!row || typeof row!=='object') continue
    const source = storedQuestionSource(row, pending)
    if (source) sources.set(row, source)
    const id=rowId(row)
    if (id) {
      if (positions.has(id)) duplicateIds.add(id)
      positions.set(id,at)
    }
    const call=string(row.tool_call_id)
    if (row.role==='tool' && call) {
      const key = 'call:' + call
      if (positions.has(key)) {
        duplicateIds.add(key)
        calls.set(call,null)
      }
      positions.set(key,at)
    }
    if (hiddenMessage(row) || row.truncated || row.content_truncated || row.display_payload_ref ||
      (Object.hasOwn(row, 'display_content') && !displayText(row)) ||
      (row.display_kind && !['normal','tool','model_switch'].includes(row.display_kind))) continue
    if (row.role==='tool' && call) {
      calls.set(call, calls.has(call) ? null : row)
      continue
    }
    if (row.role!=='user' || row.display_kind!=='model_switch'||!id||existing.has(id)) continue
    // The kind itself establishes the event. Only a recognized label or
    // the public metadata can name the model. Never show the instruction.
    const body = displayText(row)
    const notice = visibleRow(row, labels.test(body) ? body : '')
    if (notice?.role === 'note') {
      switches.push({at, message:{...notice, id, time:millis(row.timestamp)}})
      existing.add(id)
    }
  }
  if (range) {
    // A page owns [its oldest visible row, the next newer page's oldest
    // visible row). A switch in that gap belongs on exactly one page.
    const start = range.first ? positions.get(range.first) : 0
    const end = range.before ? positions.get(range.before) : history.length
    if (start === undefined || end === undefined || start >= end || duplicateIds.size) return rows
    let previous = start - 1
    for (const row of rows) {
      const at = positions.get(anchor(row) ?? '')
      // A derived mixed notice shares its preceding user's physical span. It
      // cannot start a range, advance it, or anchor a different stored row.
      if (mixedParent(row)) {
        if (at === undefined || at < start || at >= end || at !== previous ||
            (row.time && history[at].timestamp && row.time !== millis(history[at].timestamp))) return rows
        continue
      }
      if (at === undefined || at <= previous || at >= end) return rows
      const raw = history[at]
      if ((row.role !== 'note' && raw.role !== row.role &&
          !(row.role === 'error' && raw.display_kind === 'failed_turn' && raw.role === 'assistant')) ||
          (row.time && raw.timestamp && row.time !== millis(raw.timestamp))) return rows
      if (row.role === 'tool' && (!row.callId || calls.get(row.callId) !== raw ||
          !sameTool(row, raw) || !row.id.startsWith('row:') &&
          (!raw.timestamp || !row.time || row.time !== millis(raw.timestamp)))) return rows
      previous = at
    }
    for (let i = switches.length - 1; i >= 0; i--)
      if (switches[i].at < start || switches[i].at >= end) switches.splice(i,1)
  }
  const out: Message[]=[]
  let cursor=0
  for(const row of rows) {
    const position=positions.get(row.callId?'call:'+row.callId:row.id)
    if (position!==undefined) {
      while(cursor<switches.length && switches[cursor].at<position) out.push(switches[cursor++].message)
    }
    const raw=row.role==='tool' && row.callId && calls.get(row.callId)
    const name=row.name || ''
    if (!raw || !name || row.protectedTurn || row.partialOutput || duplicateIds.has(row.id) ||
      (range?.recoveryOnly && !recoverableSteps.has(name)) ||
      (raw.name && raw.tool_name && raw.name !== raw.tool_name) ||
      !sameTool(row,raw) ||
      (row.time && raw.timestamp && row.time!==millis(raw.timestamp)) ||
      (row.id.startsWith('row:') && rowId(raw) && row.id!==rowId(raw))) {
      out.push(row)
      continue
    }
    const content=Object.hasOwn(raw, 'display_content') ? raw.display_content : raw.content ?? raw.result
    const data = jsonRecord(content)
    const meta = resultMetadata(raw)
    const unknown=connectorOutcomeUnknown(row, raw, content, raw.result)
    const failed=unknown || row.toolFailed || !!meta.error || meta.is_error === true || toolError(raw.is_error,content) || toolError(false,raw.result)
    const copy={...row, toolFailed:failed, ...(unknown ? {outcomeUnknown:true} : {}), protectedTurn:inactive(raw) || Object.hasOwn(raw, 'display_content') ||
      !!data.truncated || !!data.content_truncated}
    const source = sources.get(raw)
    if (source && (name === 'clarify' || name === 'ask_to_act') &&
        (!copy.questionSource || source.startsWith('stored-call-'))) copy.questionSource = source
    if (name === 'order_card' && !failed && !row.result) {
      const receipt = !range?.before && !duplicateIds.size && orderReceipt(row, rows, raw, history, content)
      if (receipt) {
        copy.result = receipt
        delete copy.outcomeUnavailable
      }
    } else if (failed || content != null || typeof raw.is_error === 'boolean') delete copy.outcomeUnavailable
    if (!row.result && !failed && ['show_products','show_hotels','show_flights'].includes(name)) {
      // Losing a deadline or a booked/paid state can reopen an offer. The
      // remaining fields (including provider URLs) stay out of the page.
      const lifecycle = Object.fromEntries(Object.entries(data).filter(([key,value]) =>
        (['expires_at','deadline_at'].includes(key) && value != null) || offerOutcome({[key]:value})))
      if (Object.values(lifecycle).some(v => !['string','number','boolean'].includes(typeof v)))
        copy.protectedTurn = true
      else if (Object.keys(lifecycle).length) copy.result = shortResult(lifecycle)
    }
    if(!row.result && Object.hasOwn(fields,name) && !failed) {
      const d=data
      const allowed=Object.fromEntries([...fields[name],'ok','success'].filter(k=>k in d).map(k=>[k,safeValue(d[k],0,nested[name])]))
      if (name === 'clarify' && Array.isArray(d.responses) && d.responses.length <= 12) {
        allowed.responses = d.responses.map(value => {
          const item = record(value)
          const answer = item.user_response
          return {
            question: safeValue(string(item.question)), status: string(item.status),
            choices_offered: Array.isArray(item.choices_offered) ? safeValue(item.choices_offered.filter(s=>typeof s==='string')) : undefined,
            user_response: typeof answer === 'string' || typeof answer === 'boolean' || typeof answer === 'number' || (Array.isArray(answer) && answer.every(s => typeof s === 'string'))
              ? safeValue(answer) : null,
          }
        })
      }
      if(Object.keys(allowed).length) copy.result=shortResult(allowed)
    }
    out.push(copy)
  }
  while(cursor<switches.length) out.push(switches[cursor++].message)
  return out
}

type Read = (omitMessages:boolean) => Promise<CanonicalSnapshot>
type Window = {
  stamp:string
  profile:string
  sid:string
  stored?:string | null
  count:number
  offset:number
  cursor?:string
  before?:string
}

function sameOwner(row: TranscriptMessage, w: Window) {
  return row && typeof row.role === 'string' &&
    (row.session_id == null || row.session_id === w.sid || row.session_id === w.stored) &&
    (row.profile == null || row.profile === w.profile) &&
    (row.profile_name == null || row.profile_name === w.profile)
}

// The HTTP projection uses the numeric database id rather than row_id.
// It can include more messages than a compact page (e.g. the assistant
// invocation before a result). Only reconcile the *same* timed display rows.
async function boundedHistory(source: GatewayHttp, w: Window, size: number, last: boolean) {
  const offset = Math.max(0,w.offset-size)
  const limit = 3*size
  const response = await source({
    profile:w.profile, path:'/api/sessions/'+encodeURIComponent(w.sid)+'/messages',
    includeDefaultProfile:true, timeout:4500,
    query:{limit:String(limit),offset:String(offset),order:'latest',include_compacted:'true',
      inline_images:'false',tool_preview_chars:'24000'},
  })
  const pagination = record(response.pagination)
  if (response.session_id !== w.sid || response.profile !== w.profile ||
      (response.profile_name && response.profile_name !== w.profile) ||
      !Array.isArray(response.messages) || response.messages.length>limit ||
      pagination.order !== 'latest' || pagination.offset !== offset ||
      pagination.returned !== response.messages.length || pagination.limit !== limit ||
      typeof pagination.has_more !== 'boolean' || (last && pagination.has_more)) return
  const rows:TranscriptMessage[] = []
  for (const value of response.messages) {
    const row = record(value)
    if (!Number.isSafeInteger(row.id) || Number(row.id)<=0 || typeof row.role !== 'string' ||
        (row.row_id != null && row.id!==row.row_id) || (row._row_id != null && row.id!==row._row_id) ||
        !row.session_id) return
    const message = { ...row, role: row.role, row_id: Number(row.id) }
    if (!sameOwner(message, w)) return
    rows.push(message)
  }
  return {rows,offset}
}

export class DisplayHistory {
  source?: GatewayHttp
  private windows = new Map<string, Window>()
  constructor(private pageSize:number) {}

  forget(profile?:string, sid?:string) {
    if (!profile) this.windows.clear()
    else if (sid) this.windows.delete(keyFor(profile, sid))
    else for (const key of this.windows.keys()) if (key.startsWith(profile+'::')) this.windows.delete(key)
  }

  async open(profile:string, page:Page, snapshot:CanonicalSnapshot, read:Read) {
    const key = keyFor(profile,snapshot.session_id)
    this.windows.delete(key)
    const count = snapshot.message_count
    const long = count > this.pageSize*3
    // A long chat may only use a bounded display read. Never request an
    // unbounded resume, or combine a running page with a later snapshot.
    if (page.reset || !Number.isSafeInteger(count) || count <= 0 ||
        (long && !this.source) || ((long || page.next) && snapshot.running) ||
        (snapshot.info?.profile_name && snapshot.info.profile_name !== profile)) return
    const window:Window = {stamp:checkpoint(snapshot),profile,sid:snapshot.session_id,
      stored:snapshot.stored_session_id,count,offset:0}
    this.windows.set(key, window)
    if (this.windows.size>64) this.windows.delete(this.windows.keys().next().value!)
    await this.enrich(key, window, page, read, snapshot)
  }

  async earlier(profile:string, sid:string, cursor:string, page:Page, read:Read) {
    const key = keyFor(profile,sid)
    const window = this.windows.get(key)
    if (!cursor || !window || cursor !== window.cursor || !window.before) return
    if (page.reset || cursor === page.next) {
      this.windows.delete(key)
      return
    }
    await this.enrich(key, window, page, read)
  }

  private async enrich(key:string, window:Window, page:Page, read:Read, snapshot?:CanonicalSnapshot) {
    const paged = !!(page.next || window.before)
    const first = page.next ? anchor(page.rows[0]) : undefined
    // Without both page boundaries the second snapshot could never be
    // attributed safely, even if its metadata matched.
    if (page.next && !first) {
      this.windows.delete(key)
      return
    }
    const stored = (s:CanonicalSnapshot & {stored_messages?:TranscriptMessage[]}) =>
      s.stored_messages ?? s.messages
    const long = window.count > this.pageSize*3
    let history = long ? undefined : snapshot && stored(snapshot)
    let nextOffset = window.offset + this.pageSize
    const missing = missingDetails(page, window)
    const matches = (fresh: CanonicalSnapshot) => {
      if (this.windows.get(key) !== window) return false
      if (checkpoint(fresh) === window.stamp) return true
      this.windows.delete(key)
      return false
    }
    if (!long && !history?.length && missing.resume) {
      try {
        const fresh = await read(false)
        if (!matches(fresh)) return
        history = stored(fresh)
      } catch {
        // A host that refuses full snapshots may still allow a bounded page.
      }
    }
    if (this.windows.get(key) !== window) return
    if (history && (!Array.isArray(history) || history.length > this.pageSize * 3 ||
        !history.every(row => sameOwner(row, window)))) {
      this.windows.delete(key)
      return
    }
    let bounded = false
    const needsPage = long
      ? missing.resume || page.rows.length < Math.min(this.pageSize, window.count - window.offset)
      : missing.projection && compactOnly(history)
    if (this.source && needsPage && !snapshot?.running && page.rows.length) {
      try {
        const part = await boundedHistory(this.source, window, this.pageSize, !page.next)
        if (this.windows.get(key) !== window) return
        if (part && (paged || part.rows.length >= window.count)) {
          // The REST page has no revision. Bracket it with the same live
          // attachment, even for a one-page conversation.
          if (!matches(await read(true))) return
          history = part.rows
          bounded = true
          if (first) {
            const index = part.rows.findIndex(row => rowId(row) === first ||
              (row.role === 'tool' && 'call:' + row.tool_call_id === first))
            if (index >= 0) nextOffset = part.offset + part.rows.length - index
          }
        }
      } catch {
        // Display-only hosts retain the compact page and its unknown outcomes.
      }
    }
    if (this.windows.get(key) !== window) return
    if (page.next && first)
      this.windows.set(key,{...window,cursor:page.next,before:first,offset:nextOffset})
    else this.windows.delete(key)
    if (Array.isArray(history) && history.length && history.length <= this.pageSize*3 &&
        (bounded || history.length === window.count))
      page.rows = supplementDisplay(page.rows, history, paged || bounded ? {
        first, before: window.before, recoveryOnly: bounded && !long,
      } : undefined)
  }
}
