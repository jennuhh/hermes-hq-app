import assert from 'node:assert/strict'
import { join } from 'node:path'
import test from 'node:test'
// @ts-expect-error Build scripts are plain JavaScript.
import { encodeIcon, iconSizes, windowsIcon } from '../scripts/windows-icon.mjs'
// @ts-expect-error Build scripts are plain JavaScript.
import { dotnet, signs, windowsArchs } from '../scripts/package-windows.mjs'

test('the Windows icon holds one PNG for each size at its stated position', () => {
  const icon: Buffer = windowsIcon('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 8 8"><rect width="8" height="8"/></svg>')
  assert.deepEqual([icon.readUInt16LE(0), icon.readUInt16LE(2), icon.readUInt16LE(4)], [0, 1, iconSizes.length])
  let end = 6 + iconSizes.length * 16
  iconSizes.forEach((size: number, i: number) => {
    const at = 6 + i * 16
    assert.equal(icon[at] || 256, size)
    const length = icon.readUInt32LE(at + 8)
    const offset = icon.readUInt32LE(at + 12)
    assert.equal(offset, end)
    assert.equal(icon.toString('latin1', offset + 1, offset + 4), 'PNG')
    assert.equal(icon.readUInt32BE(offset + 16), size)
    end = offset + length
  })
  assert.equal(icon.length, end)
  assert.equal(encodeIcon([]).length, 6)
})

test('the Windows build accepts only the supported processors', () => {
  assert.deepEqual(windowsArchs([]), ['x64'])
  assert.deepEqual(windowsArchs(['--arch=all']), ['x64', 'arm64'])
  assert.throws(() => windowsArchs(['--arch=ia32']), /arm64/)
})

test('signing covers the speech engine and skips what Microsoft signed', () => {
  assert.deepEqual(['HQ 2 Preview.exe', 'sherpa-onnx.node', 'onnxruntime.dll', 'dxil.dll', 'app.asar'].filter(signs),
    ['HQ 2 Preview.exe', 'sherpa-onnx.node', 'onnxruntime.dll'])
})

test('dotnet finds DOTNET, ~/.dotnet, and the Windows user-local SDK install', () => {
  const home = '/Users/me'
  const localAppData = '/Users/me/AppData/Local'
  const dotNetHome = join(home, '.dotnet', 'dotnet.exe')
  const localSdk = join(localAppData, 'Microsoft', 'dotnet', 'dotnet.exe')
  assert.equal(dotnet({ env: { DOTNET: '/custom/dotnet', LOCALAPPDATA: localAppData }, platform: 'win32', home, exists: () => true }), '/custom/dotnet')
  assert.equal(dotnet({ env: { LOCALAPPDATA: localAppData }, platform: 'win32', home, exists: (p: string) => p === dotNetHome || p === localSdk }), dotNetHome)
  assert.equal(dotnet({ env: { LOCALAPPDATA: localAppData }, platform: 'win32', home, exists: (p: string) => p === localSdk }), localSdk)
  assert.equal(dotnet({ env: { LOCALAPPDATA: localAppData }, platform: 'darwin', home, exists: (p: string) => p === localSdk }), 'dotnet')
})
