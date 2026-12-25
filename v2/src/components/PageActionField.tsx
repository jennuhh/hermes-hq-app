import { uiText } from '../shared/localization'
import { useState, useSyncExternalStore } from 'react'
import {localMainBot} from '../shared/mainBot'
import { keyFor } from '../shared/identity'
import { pageActions, pageChoice, pageDefault, restingAction, shouldShowPageActionField, type InputPage } from '../shared/pageActions'
import { get, guardWorkspace, selectBot, setDraft, toast, useHQ } from '../store'
import type { LucideIcon } from 'lucide-react'
import { anchor, Button, Menu, Row, Section, Select, Toggle, type Action, type MenuPoint } from './ui'
import { FieldDictation } from './FieldDictation'
import './page-actions.css'

// Device-only, shared by this installation's Settings and owner windows across gateway switches.
const changed = 'hq.pageActionsChanged'
// A rejected handoff (for example an existing chat draft) must leave the page draft available.
const drafts = new Map<string, string>()
function subscribe(refresh: () => void) {
  window.addEventListener('storage', refresh)
  window.addEventListener(changed, refresh)
  return () => {
    window.removeEventListener('storage', refresh)
    window.removeEventListener(changed, refresh)
  }
}
function save(key: string, value: string) {
  localStorage.setItem(key, value)
  window.dispatchEvent(new Event(changed))
}
function PageChoice({ page }: { page: InputPage }) {
  const key = 'hq.pageQuickAction.' + page
  const value = useSyncExternalStore(subscribe, () => pageChoice(page, localStorage.getItem(key)))
  const options: [string, string][] = [['search','Search'],['chat','Chat with Main Bot'],['hidden','Hide field']]
  if (pageDefault(page) === 'create') options.unshift(['create','Quick add'])
  return <Row right={<Select label={uiText('%@ quick action').replace('%@', uiText(pageActions[page]))} value={value}
    options={options.map(([v, label]) => [v, uiText(label)])} change={value => save(key, value)} />}>{uiText(pageActions[page])}</Row>
}
export function PageActionSettings() {
  const key = 'hq.showInputOutsideChats'
  const enabled = useSyncExternalStore(subscribe, () => localStorage.getItem(key) === 'true')
  return <Section title={uiText("Quick actions by page")}>
    <Row detail={uiText("On this device, across gateways.")} right={<Toggle label={uiText("Show Quick Action Field")}
      on={enabled} change={v => save(key, String(v))} />}>{uiText("Show Quick Action Field")}</Row>
    {enabled && (Object.keys(pageActions) as InputPage[]).map(page => <PageChoice key={page} page={page} />)}
  </Section>
}

type Props = {
  page: InputPage
  query: string
  search: (value: string) => void
  submit?: () => void
  create?: { label: string; text: string; write: (text: string) => void; review: () => void; limit: number
    /** Choices about what is typed, on a button beside the field. */
    menu?: { label: string; title: string; icon: LucideIcon; items: Action[] } }
  /** Return opens the first result. The list shows which one, so there is no button for it. */
  first?: () => void
  close?: () => void
  /** Suppresses redundant search mode when the page already renders its own search field. */
  hasSearch?: boolean
}
function usePageAction(page: InputPage, create: boolean) {
  const main = useHQ(localMainBot)
  const readOnly = useHQ(s => !!s.host?.readOnly)
  const action = useSyncExternalStore(subscribe, () => restingAction(page, localStorage,
    create && !readOnly, !!main && !readOnly && !window.hq.utility))
  return { main, action }
}
// A page whose only filter is the optional field must show all rows when the field changes mode.
export function usePageQuery(page: 'bots' | 'more' | 'connect-apps') {
  const [query, search] = useState('')
  const { action } = usePageAction(page, false)
  return [action === 'search' ? query : '', search] as const
}
export function PageActionField(props: Props) {
  const gateway = useHQ(s => s.host?.gatewayId)
  const { main, action } = usePageAction(props.page, !!props.create)
  if (action === 'hidden' || !shouldShowPageActionField(action, props.hasSearch)) return null
  return <Field {...props} key={JSON.stringify([gateway, main])} main={main} action={action} />
}
function Field({ page, query, search, submit, first, create, close, main, action }: Props & {
  main: string; action: 'chat' | 'create' | 'search'
}) {
  const gatewayId = useHQ(s => s.host?.gatewayId)
  const scope = JSON.stringify([gatewayId, main, page])
  const [chat, setChat] = useState(() => drafts.get(scope) || '')
  const [menu, showMenu] = useState<MenuPoint>()
  function write(value: string) {
    if (value) drafts.set(scope, value)
    else drafts.delete(scope)
    setChat(value)
  }
  const name = useHQ(s => s.bots.find(b => b.id === main)?.name)
  const draft = action === 'create' ? create : undefined
  const label = draft?.label || (action === 'chat' ? uiText('Chat with %@').replace('%@', () => name ?? uiText('Main Bot')) : uiText('Search') + ' ' + uiText(pageActions[page]))
  const text = draft ? draft.text : action === 'chat' ? chat : query
  const change = draft ? draft.write : action === 'chat' ? write : search
  const limit = draft?.limit ?? (action === 'chat' ? 8000 : 200)
  function openChat() {
    const gateway = get().host?.gatewayId
    guardWorkspace(() => {
      if (get().host?.gatewayId !== gateway || get().recording || get().host?.readOnly) return
      const target = get().threads[keyFor(main)]
      if (text && (target?.draft || target?.files.length || target?.quoted || target?.links?.length))
        return toast('Your Main Bot has an unsent draft. Finish it first to keep both drafts.')
      close?.()
      void selectBot(main).then(() => {
        const { host, key, threads, workspace } = get()
        if (!text || workspace || host?.readOnly || host?.gatewayId !== gateway || key !== keyFor(main)) return
        const thread = threads[key]
        if (!thread || thread.draft || thread.quoted || thread.files.length || thread.links?.length ||
            thread.submitting || thread.readonly || thread.archived || thread.error) {
          toast('Review the existing chat before adding a draft.')
          return
        }
        if (drafts.get(scope) !== text) return
        setDraft(text, key)
        write('')
      }).catch(toast)
    })
  }
  return <form className="page-action-field" onSubmit={e => {
    e.preventDefault()
    if (draft) draft.review()
    else if (action === 'chat') openChat()
    else (submit ?? first)?.()
  }}>
    <input className="field" type={action === 'search' ? 'search' : 'text'} aria-label={label} placeholder={label}
      value={text} maxLength={limit} onChange={e => change(e.target.value)}
      onKeyDown={e => {
        if (e.key === 'Escape' && text && !e.nativeEvent.isComposing) {
          e.preventDefault()
          e.stopPropagation()
          if (action === 'search') change('')
          else e.currentTarget.blur()
        }
      }}/>
    {draft?.menu && (draft.menu.title
      ? <button type="button" className="secondary page-action-choice" aria-label={draft.menu.label + ', ' + draft.menu.title} title={draft.menu.label}
        aria-haspopup="menu" aria-expanded={!!menu} onClick={e => showMenu(menu ? undefined : anchor(e, true, true))}>
        <draft.menu.icon size={15} /><span className="ellipsis">{draft.menu.title}</span></button>
      : <Button plain icon={draft.menu.icon} label={draft.menu.label} aria-haspopup="menu" aria-expanded={!!menu}
        onClick={e => showMenu(menu ? undefined : anchor(e, true, true))} />)}
    {menu && draft?.menu && <Menu at={menu} items={draft.menu.items} close={() => showMenu(undefined)} />}
    {main && action !== 'search' && <FieldDictation disabled={false} key={action} profile={main}
      append={words => change([text, words].filter(Boolean).join(' ').slice(0, limit))} />}
    {(action !== 'search' || submit) && <button className="secondary" disabled={!!draft && !text.trim()}>
      {draft ? 'Review' : action === 'chat' ? uiText("Open chat") : uiText("Search")}
    </button>}
  </form>
}
