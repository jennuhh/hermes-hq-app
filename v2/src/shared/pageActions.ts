export const pageActions = {
  bots: 'Bots', sessions: 'Sessions', jobs: 'Jobs', tasks: 'Tasks', kanban: 'Kanban',
  tiles: 'Tiles', artifacts: 'Files', 'connect-apps': 'Connect Apps', more: 'More',
}
export type InputPage = keyof typeof pageActions
export type PageAction = 'create' | 'search' | 'chat' | 'hidden'
export function pageDefault(page: InputPage): PageAction {
  return page === 'bots' ? 'chat' : ['jobs', 'tasks', 'kanban', 'tiles'].includes(page) ? 'create' : 'search'
}
export function pageChoice(page: InputPage, value: string | null): PageAction {
  if (value === 'search' || value === 'chat' || value === 'hidden') return value
  return pageDefault(page)
}
export function restingAction(page: InputPage, settings: Pick<Storage, 'getItem'>, create: boolean, chat: boolean) {
  if (settings.getItem('hq.showInputOutsideChats') !== 'true') return 'hidden'
  const choice = pageChoice(page, settings.getItem('hq.pageQuickAction.' + page))
  return (choice === 'create' && !create) || (choice === 'chat' && !chat) ? 'search' : choice
}
export function shouldShowPageActionField(action: PageAction, hasSearch?: boolean) {
  return action !== 'hidden' && !(action === 'search' && hasSearch)
}
