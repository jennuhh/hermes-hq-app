import assert from 'node:assert/strict'
import test from 'node:test'
import { samePath } from '../electron/samePath'

test('samePath ignores drive/case and separator differences only on Windows', () => {
  assert.equal(samePath('c:\\Users\\me\\App', 'C:\\Users\\me\\App', 'win32'), true)
  assert.equal(samePath('C:\\Users\\me\\App', 'C:\\users\\Me\\app', 'win32'), true)
  assert.equal(samePath('C:/Users/me/App', 'C:\\Users\\me\\App', 'win32'), true)
  assert.equal(samePath('C:\\Users\\me\\App', 'D:\\Users\\me\\App', 'win32'), false)
  assert.equal(samePath('C:\\Users\\me\\App', 'C:\\Users\\me\\App\\', 'win32'), false)

  for (const platform of ['darwin', 'linux'] as const) {
    assert.equal(samePath('/Users/me/App', '/Users/me/App', platform), true)
    assert.equal(samePath('/Users/me/App', '/users/me/app', platform), false)
    assert.equal(samePath('/Users/me/App', '\\Users\\me\\App', platform), false)
    assert.equal(samePath('c:\\App', 'C:\\App', platform), false)
  }
})
