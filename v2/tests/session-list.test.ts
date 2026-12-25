import test from 'node:test'
import assert from 'node:assert/strict'
import { botSection, dateSection, firstWeekday, listDay, recentSection } from '../src/shared/sessionDates'
import {
  appNames,
  chatOriginApp,
  inOtherApps,
  otherApps,
  sourceMark,
  sourceName,
} from '../src/shared/chatSource'
import { waitingPrompt } from '../src/shared/waitingPrompt'
import type { Question } from '../src/shared/types'

const format = (zone: string) => {
  const day = new Intl.DateTimeFormat('sv-SE', { timeZone: zone })
  return (time: number) => day.format(time)
}
test('the combined gateway list follows the iPhone: days from 4 AM, then weeks, then months', () => {
  const day = format('UTC'),
    at = (text: string) => Date.parse(text + 'Z')
  // Thursday, 20 August 2026.
  const today = listDay(at('2026-08-20T12:00'), day)
  const name = (text: string, weekStarts = 7, on = today) => dateSection(at(text), on, day, weekStarts, 'en')
  assert.equal(name('2026-08-20T04:00'), 'Earlier today')
  assert.equal(name('2026-08-20T03:59'), 'Yesterday')
  assert.equal(name('2026-08-21T09:00'), 'Earlier today')
  assert.equal(name('2026-08-19T04:00'), 'Yesterday')
  assert.equal(name('2026-08-16T12:00'), 'Earlier this week')
  assert.equal(name('2026-08-16T12:00', 1), 'Last week')
  assert.equal(name('2026-08-16T03:00'), 'Last week')
  assert.equal(name('2026-08-09T12:00'), 'Last week')
  assert.equal(name('2026-08-08T12:00'), 'Earlier this month')
  assert.equal(name('2026-08-01T03:00'), 'July')
  assert.equal(name('2026-01-05T12:00'), 'January')
  assert.equal(name('2025-12-31T12:00'), 'December 2025')
  assert.equal(dateSection(0, today, day, 7, 'en'), 'Earlier')
  assert.equal(dateSection(NaN, today, day, 7, 'en'), 'Earlier')
  assert.equal(dateSection(at('2025-12-31T12:00'), today, day, 7, 'zh-Hans'), '2025年12月')
  // Still the evening before, at 1 AM.
  assert.equal(name('2026-08-19T23:50', 7, listDay(at('2026-08-20T01:00'), day)), 'Earlier today')
  // The chosen time zone decides the day.
  const tokyo = format('Asia/Tokyo')
  assert.equal(
    dateSection(at('2026-08-19T20:00'), listDay(at('2026-08-20T02:00'), tokyo), tokyo, 7, 'en'),
    'Earlier today',
  )
  assert.equal(firstWeekday('en-US'), 7)
  assert.equal(firstWeekday('de-DE'), 1)
})

test('the Chats list has four sections that change at midnight', () => {
  const day = format('UTC'),
    at = (text: string) => Date.parse(text + 'Z')
  const name = (text: string, zone = day, now = '2026-08-20T12:00') =>
    recentSection(at(text), zone(at(now)), zone)
  assert.equal(name('2026-08-20T00:00'), 'Today')
  assert.equal(name('2026-08-21T09:00'), 'Today')
  assert.equal(name('2026-08-19T23:59'), 'Yesterday')
  assert.equal(name('2026-08-18T23:59'), 'This Week')
  assert.equal(name('2026-08-14T00:00'), 'This Week')
  assert.equal(name('2026-08-13T23:59'), 'Older')
  assert.equal(recentSection(0, '2026-08-20', day), 'Older')
  assert.equal(recentSection(NaN, '2026-08-20', day), 'Older')
  // The chosen time zone decides the day, and a clock change does not move one.
  assert.equal(name('2026-08-19T16:00', format('Asia/Tokyo'), '2026-08-20T01:00'), 'Today')
  assert.equal(name('2026-03-07T12:00', format('America/New_York'), '2026-03-09T03:30'), 'Yesterday')
})

test('one Bot’s chats are Active, Pinned, Today and Earlier, in that order of claim', () => {
  const day = format('UTC'),
    quiet = {
      waiting: false,
      working: false,
      unread: false,
      pinned: false,
      time: Date.parse('2026-08-20T01:00Z'),
    }
  const name = (more: object = {}) => botSection({ ...quiet, ...more }, '2026-08-20', day)
  assert.equal(name(), 'Today')
  assert.equal(name({ time: Date.parse('2026-08-19T23:00Z') }), 'Earlier')
  assert.equal(name({ time: 0 }), 'Earlier')
  assert.equal(name({ pinned: true }), 'Pinned')
  for (const state of ['waiting', 'working', 'unread'])
    assert.equal(name({ pinned: true, [state]: true }), 'Active')
})

test('a chat from another app names it, including where a finished handoff began', () => {
  assert.equal(chatOriginApp({ source: ' Telegram ' }), 'telegram')
  assert.equal(chatOriginApp({ source: 'gui' }), undefined)
  assert.equal(
    chatOriginApp({ source: 'gui', handoff_platform: 'Slack', handoff_state: 'completed' }),
    'slack',
  )
  assert.equal(
    chatOriginApp({ source: 'gui', handoff_platform: 'slack', handoff_state: 'pending' }),
    undefined,
  )
  assert.equal(
    chatOriginApp({ source: 'gui', handoff_platform: 'cli', handoff_state: 'completed' }),
    undefined,
  )
  assert.equal(sourceName('bluebubbles'), 'iMessage')
  assert.equal(sourceName('team_chat-app'), 'Team Chat App')
  assert.deepEqual(sourceMark('newapp'), { letter: 'N', color: '#71717a' })
  assert.deepEqual(sourceMark('constructor'), { letter: 'C', color: '#71717a' })
  assert.deepEqual(
    ['telegram', 'cron', 'oneshot', 'subagent', 'codex', null].map((source) => inOtherApps({ source })),
    [true, true, true, false, false, false],
  )
})

test('Other apps gathers chats by app, newest first, and leaves pinned ones in Pinned', () => {
  const chat = (id: string, source: string, time: number, more: object = {}) => ({
    id,
    row: { source },
    time,
    ...more,
  })
  const list = [
    chat('a', 'gui', 9),
    chat('b', 'slack', 3),
    chat('c', 'telegram', 8, { pinned: true }),
    chat('d', 'slack', 5, { waiting: true }),
    chat('e', 'telegram', 1),
  ]
  const { rest, apps } = otherApps(list)
  assert.deepEqual(
    rest.map(({ id }) => id),
    ['a', 'c'],
  )
  assert.deepEqual(
    apps!.sections.map(({ source, entries }) => [source, entries.map(({ id }) => id)]),
    [
      ['telegram', ['c', 'e']],
      ['slack', ['d', 'b']],
    ],
  )
  assert.deepEqual([apps!.total, apps!.newest, apps!.waiting], [3, 5, true])
  const plain = [list[0], list[2]]
  assert.deepEqual(otherApps([list[0]]), { rest: [list[0]] })
  // The page still lists a pinned chat. The row leaves it to Pinned.
  const pinned = otherApps(plain)
  assert.deepEqual(pinned.rest, plain)
  assert.deepEqual([pinned.apps!.total, pinned.apps!.sources, pinned.apps!.sections.length], [0, [], 1])
  assert.deepEqual(otherApps([list[1], list[2]]).apps!.sources, ['slack'])
  assert.equal(
    appNames(['telegram', 'slack', 'signal', 'email', 'sms']),
    'Telegram, Slack, Signal and 2 more',
  )
})

test('a waiting chat says what it wants without repeating the request', () => {
  const ask = (more: object): Question => ({
    id: 'q',
    generation: 1,
    type: 'clarify',
    title: 'Which finish?',
    ...more,
  })
  const text = (...prompts: Question[]) => waitingPrompt(prompts, 1000)
  assert.deepEqual(text(ask({ choices: ['Brass', 'Copper'] })), { text: 'Choose between two options' })
  assert.deepEqual(text(ask({ choices: ['a', 'b', 'c'] })), { text: 'Choose from %@ options', count: 3 })
  assert.deepEqual(text(ask({ choices: ['a', 'b'], multi: true })), { text: 'Select the options you want' })
  assert.deepEqual(text(ask({ title: 'Which branch should I use?', choices: ['a', 'b'] })), {
    text: 'Choose a branch',
  })
  assert.deepEqual(text(ask({ title: 'Which branches?', choices: ['a', 'b'] })), {
    text: 'Choose between two options',
  })
  assert.deepEqual(text(ask({})), { text: 'Answer a question in chat' })
  assert.deepEqual(
    text(
      ask({
        questions: [
          { qid: 'one', question: 'Size?', choices: ['a', 'b'] },
          { qid: 'two', question: 'Color?', choices: ['a', 'b', 'c'] },
        ],
        locked: { one: 'a' },
      }),
    ),
    { text: 'Choose from %@ options', count: 3 },
  )
  assert.deepEqual(text(ask({}), ask({ type: 'approval' })), { text: 'Review the command before it runs' })
  const review = (kind?: string) => text(ask({ type: 'approval', approval: { kind } }))?.text
  assert.equal(review('command'), 'Review the command before it runs')
  assert.equal(review('schedule'), 'Review a job before it is scheduled')
  assert.equal(review('schedule_edit'), 'Review a job before it changes')
  assert.equal(review('access'), 'Review the folder access request')
  assert.equal(review('network'), 'Review the website access request')
  assert.deepEqual(text(ask({}), ask({ type: 'device' })), { text: 'A Bot wants to use this Mac' })
  assert.deepEqual(text(ask({ type: 'secret', protectedKind: 'code' })), { text: 'Enter your sign-in code' })
  assert.deepEqual(text(ask({ type: 'sudo' })), { text: 'Administrator password needed' })
  assert.equal(text(ask({ expiresAt: 900 })), undefined)
  assert.equal(text(), undefined)
})

test('an empty list says why, and offers one way on', async () => {
  const { emptyWords } = await import('../src/shared/emptyChats')
  const words = (more: object) => {
    const { title, action } = emptyWords({ text: '', failed: false, view: 'all', filters: 0, ...more })
    return [title, action]
  }
  assert.deepEqual(words({}), ['No chats yet', 'new'])
  assert.deepEqual(words({ bot: 'Otto' }), ['%@ has no chats yet', 'new'])
  assert.deepEqual(words({ bot: 'Otto', filters: 2 }), ['No matching chats', 'clear'])
  assert.deepEqual(words({ view: 'attention' }), ['Nothing needs your input', 'all'])
  assert.deepEqual(words({ view: 'archived', bot: 'Otto' }), ['No archived chats', 'all'])
  assert.deepEqual(words({ view: 'week' }), ['No matching chats', 'all'])
  assert.deepEqual(words({ text: 'poster', view: 'unread' }), ['No results for “%@”', undefined])
  assert.deepEqual(words({ text: 'poster', failed: true, filters: 1 }), [
    'Couldn’t search your gateway',
    'clear',
  ])
})

test('a working chat keeps its step while the Bot thinks, until the reply is written', async () => {
  const { stepLine } = await import('../src/liveLine')
  const row = (role: string, more: object = {}) => ({ id: role, role, text: '', time: 1, ...more })
  const line = (...rows: object[]) => stepLine({ running: true, rows } as never)
  const read = row('tool', { name: 'read_file', args: '{"path":"site/notes.md"}' })
  assert.equal(line(row('user', { text: 'Hi' }), { ...read, pending: true }), 'Reading notes.md…')
  assert.equal(
    line(row('user', { text: 'Hi' }), read, row('assistant', { pending: true })),
    'Reading notes.md…',
  )
  assert.equal(line(read, row('tool', { name: 'todo' })), 'Reading notes.md…')
  assert.equal(line(read, row('assistant', { text: 'Here' })), undefined)
  assert.equal(line(read, row('user', { text: 'Next' })), undefined)
  assert.equal(stepLine({ running: false, rows: [read] } as never), undefined)
})

test('listedChatTitle prefers row title, then root title, then live thread title', async () => {
  const { listedChatTitle } = await import('../src/shared/sessionVisibility')
  assert.equal(listedChatTitle({ title: 'Paper stock review', root_title: 'Root' }, 'Live'), 'Paper stock review')
  assert.equal(listedChatTitle({ title: '  ', root_title: 'Root title' }, 'Live'), 'Root title')
  assert.equal(listedChatTitle({ title: null, root_title: '' }, 'Studio checklist'), 'Studio checklist')
  assert.equal(listedChatTitle({}, 'New chat'), 'Untitled chat')
  assert.equal(listedChatTitle({ title: 'Snippet', root_title: 'Root title' }, 'Live', true), 'Root title')
  assert.equal(listedChatTitle({ title: 'Snippet' }, 'Live title', true), 'Live title')
})
