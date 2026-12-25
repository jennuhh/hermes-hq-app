import type { App, BrowserWindow, NativeImage, Shell } from 'electron'
import { existsSync } from 'node:fs'
import { win32 } from 'node:path'

export const windowsAppId = 'com.hqbot.preview2.windows'

// Transparent overlay keeps the app's own tab bar visible behind the Windows caption buttons.
export function windowsTitleBarOverlay(dark: boolean) {
  return {
    color: '#00000000',
    symbolColor: dark ? '#e8e8e8' : '#1a1a1a',
    height: 44,
  }
}

// Windows starts the app with the link as an argument. More than one is not something Windows does, so it is ignored.
export function linkArgument(args: readonly string[]) {
  const links = args.filter((arg) => /^hermes:/i.test(arg))
  return links.length === 1 ? links[0] : undefined
}

// Alerts and taskbar pins belong to the app only when a Start menu shortcut carries the same id as the process.
export function ensureStartShortcut(
  shell: Pick<Shell, 'readShortcutLink' | 'writeShortcutLink'>,
  appData: string,
  name: string,
  target: string,
  exists: (path: string) => boolean = existsSync,
) {
  const path = win32.join(appData, 'Microsoft', 'Windows', 'Start Menu', 'Programs', name + '.lnk')
  let found = false
  try {
    if (exists(path)) {
      found = true
      const link = shell.readShortcutLink(path)
      if (link.target.toLowerCase() === target.toLowerCase() && link.appUserModelId === windowsAppId) return true
    }
  } catch {
    // Replace a shortcut Windows can no longer read.
  }
  return shell.writeShortcutLink(path, found ? 'replace' : 'create', {
    target,
    cwd: win32.dirname(target),
    appUserModelId: windowsAppId,
    description: name,
  })
}

// Call before the app is ready, so the first window and alert already use this id.
export function identifyWindowsApp(app: Pick<App, 'setAppUserModelId'>) {
  app.setAppUserModelId(windowsAppId)
}

// The original Hermes HQ app may own hermes:// links on this PC. Claim them only when nothing else has.
export function claimConnectLinks(
  app: Pick<App, 'getApplicationNameForProtocol' | 'isDefaultProtocolClient' | 'setAsDefaultProtocolClient'>,
) {
  if (app.isDefaultProtocolClient('hermes')) return true
  if (app.getApplicationNameForProtocol('hermes://')) return false
  return app.setAsDefaultProtocolClient('hermes')
}

// A 32 px red dot in BGRA, because the taskbar draws only a small picture over the app's icon.
export function badgePixels(size = 32) {
  const pixels = Buffer.alloc(size * size * 4)
  const middle = (size - 1) / 2
  const radius = size / 2 - 1
  for (let y = 0; y < size; y++) {
    for (let x = 0; x < size; x++) {
      const alpha = Math.max(0, Math.min(1, radius + 0.5 - Math.hypot(x - middle, y - middle)))
      const at = (y * size + x) * 4
      // Colors are premultiplied by the edge's transparency.
      pixels[at] = Math.round(0x30 * alpha)
      pixels[at + 1] = Math.round(0x3b * alpha)
      pixels[at + 2] = Math.round(0xff * alpha)
      pixels[at + 3] = Math.round(0xff * alpha)
    }
  }
  return pixels
}

export class TaskbarBadge {
  private image?: NativeImage
  constructor(private draw: (pixels: Buffer, size: { width: number; height: number }) => NativeImage) {}
  show(windows: Iterable<Pick<BrowserWindow, 'isDestroyed' | 'setOverlayIcon'>>, unread: number) {
    if (unread > 0) this.image ??= this.draw(badgePixels(), { width: 32, height: 32 })
    for (const window of windows) {
      if (window.isDestroyed()) continue
      if (unread > 0) window.setOverlayIcon(this.image!, unread === 1 ? '1 unread message' : unread + ' unread messages')
      else window.setOverlayIcon(null, '')
    }
  }
}
