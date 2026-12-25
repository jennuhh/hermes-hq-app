export function samePath(a: string, b: string, platform: NodeJS.Platform = process.platform) {
  if (platform !== 'win32') return a === b
  const canonical = (path: string) => path.replaceAll('/', '\\').toLowerCase()
  return canonical(a) === canonical(b)
}
