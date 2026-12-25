// Builds HQ 2 Preview for Windows on a Mac or a PC: node scripts/package-windows.mjs [--arch=x64|arm64|all]
// Run npm run build first. It needs the .NET SDK for the Windows Hello helper.
// --installer also makes a setup program. That part needs a PC with Inno Setup 6.
// The result is unsigned unless HQ_WINDOWS_SIGN holds a signing command with $f where the file goes. Only signed
// builds update themselves, because the updater compares the publisher of the running app with the download's.
import { flipFuses } from '@electron/fuses'
import { execFileSync, execSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { existsSync } from 'node:fs'
import { cp, mkdir, mkdtemp, readFile, readdir, rm, writeFile } from 'node:fs/promises'
import { homedir, tmpdir } from 'node:os'
import { basename, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { fuseConfig, registerPlistCompatHook } from './package.mjs'
import { windowsIcon } from './windows-icon.mjs'

const root = fileURLToPath(new URL('../', import.meta.url))
const json = async (file) => JSON.parse(await readFile(join(root, file), 'utf8'))
const productName = 'HQ 2 Preview'

export function windowsArchs(args) {
  const value = args.find((arg) => arg.startsWith('--arch='))?.slice(7) ?? 'x64'
  if (value === 'all') return ['x64', 'arm64']
  if (value !== 'x64' && value !== 'arm64') throw Error('Choose --arch=x64, --arch=arm64 or --arch=all.')
  return [value]
}

const signing = process.env.HQ_WINDOWS_SIGN
if (signing && !signing.includes('$f')) throw Error('HQ_WINDOWS_SIGN needs $f where the file goes.')

// These two already carry Microsoft's signature.
export const signs = (name) => /\.(exe|dll|node)$/i.test(name) && !/^(d3dcompiler_47|dxil)\.dll$/i.test(name)

async function sign(folder) {
  for (const dir of [folder, join(folder, 'resources'), join(folder, 'resources/speech')])
    for (const name of (await readdir(dir)).filter(signs))
      execSync(signing.replaceAll('$f', '"' + join(dir, name) + '"'), { stdio: 'inherit' })
}

function installer(folder, arch, version, icon) {
  if (process.platform !== 'win32') throw Error('Inno Setup makes the installer, and it needs a PC.')
  const compiler = process.env.ISCC ?? join(process.env['ProgramFiles(x86)'], 'Inno Setup 6', 'ISCC.exe')
  const output = resolve(root, 'release')
  const values = { Version: version, Arch: arch, Source: folder, Icon: icon, Output: output }
  execFileSync(compiler, [
    '/Qp',
    ...Object.entries(values).map(([name, value]) => `/D${name}=${value}`),
    // Inno Setup writes a quote as $q and puts its own quotes around $f.
    ...(signing ? ['/DSign', '/Shq=' + signing.replaceAll('"', '$q')] : []),
    join(root, 'packaging/windows/installer.iss'),
  ], { stdio: 'inherit' })
  console.log('Built', join(output, `HQ-2-Preview-${version}-${arch}-setup.exe`))
}

// The speech engine is built per processor. npm only installs the one for this computer, so take the locked
// package itself, checked against the lockfile.
async function speechEngine(arch, folder, temp) {
  const { packages } = await json('package-lock.json')
  const { resolved, integrity } = packages['node_modules/sherpa-onnx-win-' + arch]
  const reply = await fetch(resolved)
  if (!reply.ok) throw Error('The speech engine could not be downloaded: ' + reply.status)
  const data = Buffer.from(await reply.arrayBuffer())
  if ('sha512-' + createHash('sha512').update(data).digest('base64') !== integrity)
    throw Error('The speech engine is not the one in package-lock.json.')
  const unpacked = await mkdtemp(join(temp, 'speech-'))
  await writeFile(join(unpacked, 'engine.tgz'), data)
  execFileSync('tar', ['-xzf', 'engine.tgz'], { cwd: unpacked })
  await mkdir(folder, { recursive: true })
  for (const name of (await readdir(join(unpacked, 'package'))).filter((name) => /\.(node|dll)$/.test(name)))
    await cp(join(unpacked, 'package', name), join(folder, name))
}

export function dotnet({ env = process.env, platform = process.platform, home = homedir(), exists = existsSync } = {}) {
  if (env.DOTNET) return env.DOTNET
  const name = platform === 'win32' ? 'dotnet.exe' : 'dotnet'
  const candidates = [join(home, '.dotnet', name)]
  if (platform === 'win32' && env.LOCALAPPDATA) candidates.push(join(env.LOCALAPPDATA, 'Microsoft', 'dotnet', name))
  return candidates.find((candidate) => exists(candidate)) ?? 'dotnet'
}

async function notices(appDir) {
  const items = []
  for (const file of ['THIRD_PARTY.md', 'src/fonts/LICENSE.txt', 'src/fonts/families/OFL.txt',
    'src/components/terminal/fonts/LICENSE.txt'])
    items.push(await readFile(join(root, file), 'utf8'))
  for (const dir of ['src/hq', 'vendor/hermes'])
    items.push(dir + '\n' + (await readFile(join(root, dir, 'LICENSE'), 'utf8')))
  // noVNC's license asks for its unmodified source to ship with the app.
  const rfb = join(root, 'node_modules/@novnc/novnc')
  items.push('noVNC · unmodified source in novnc-source')
  for (const file of (await readdir(join(rfb, 'docs'))).filter((name) => name.startsWith('LICENSE.')))
    items.push(await readFile(join(rfb, 'docs', file), 'utf8'))
  await cp(rfb, join(appDir, 'novnc-source'), { recursive: true })
  const { packages } = await json('package-lock.json')
  for (const [dir, info] of Object.entries(packages)) {
    if (!dir || info.dev) continue
    const files = await readdir(join(root, dir)).catch(() => [])
    const license = files.find((name) => /^(licen[cs]e|copying)(?:\.|$)/i.test(name))
    items.push(dir.replace(/^node_modules\//, '') + ' ' + info.version + '\n' +
      (license ? await readFile(join(root, dir, license), 'utf8') : info.license))
  }
  await writeFile(join(appDir, 'THIRD-PARTY-NOTICES.txt'), items.join('\n\n-----------\n\n'))
}

async function main() {
  const archs = windowsArchs(process.argv.slice(2))
  const { description, main: entry } = await json('package.json')
  const { version } = await json('scripts/beta.json')
  const { version: electronVersion } = await json('node_modules/electron/package.json')
  registerPlistCompatHook()
  const { packager } = await import('@electron/packager')
  const temp = await mkdtemp(join(tmpdir(), 'hq-win-pack-'))
  try {
    const appDir = join(temp, 'app')
    await mkdir(appDir)
    await cp(join(root, 'dist'), join(appDir, 'dist'), { recursive: true })
    await writeFile(join(appDir, 'package.json'),
      JSON.stringify({ name: 'hq-2-preview', productName, version, description, main: entry, ...(signing ? { updates: true } : {}) }))
    await notices(appDir)
    const icon = join(temp, 'HQ.ico')
    await writeFile(icon, windowsIcon(await readFile(join(root, 'assets/hq-bot.svg'))))
    // Build a copy, so the helper's bin and obj folders never land in the repository.
    const source = join(temp, 'unlock')
    await mkdir(source)
    for (const file of ['HQUnlock.csproj', 'Program.cs'])
      await cp(join(root, 'packaging/windows/unlock', file), join(source, file))
    const helper = join(temp, 'helper')
    execFileSync(dotnet(), ['build', source, '-c', 'Release', '-o', helper, '--nologo', '-v', 'quiet'], {
      stdio: 'inherit',
      env: { ...process.env, DOTNET_CLI_TELEMETRY_OPTOUT: '1' },
    })
    const folders = await packager({
      dir: appDir,
      tmpdir: temp,
      out: resolve(root, 'release'),
      overwrite: true,
      platform: 'win32',
      arch: archs,
      electronVersion,
      name: productName,
      executableName: productName,
      appVersion: version,
      appCopyright: 'Copyright © 2026 HQ Bot',
      icon,
      win32metadata: { CompanyName: 'HQ Bot', FileDescription: productName, ProductName: productName },
      extraResource: [icon, join(helper, 'HQUnlock.exe'), join(helper, 'HQUnlock.exe.config'),
        join(root, 'assets/HermesHQScreenSetup.zip')],
      asar: { unpack: '**/tile-tools.cjs' },
      prune: false,
      afterCopyExtraResources: [
        async ({ buildPath, arch }) => {
          await speechEngine(arch, join(buildPath, 'resources/speech'), temp)
          await flipFuses(join(buildPath, productName + '.exe'), fuseConfig())
        },
      ],
    })
    for (const folder of folders) {
      if (signing) await sign(folder)
      console.log(signing ? 'Built' : 'Built unsigned', folder)
      if (process.argv.includes('--installer')) installer(folder, basename(folder).split('-').at(-1), version, icon)
    }
  } finally {
    await rm(temp, { recursive: true, force: true, maxRetries: 3 })
  }
}

if (import.meta.main) await main()
