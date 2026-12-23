import assert from 'node:assert/strict'
import {createHash} from 'node:crypto'
import {mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {test} from 'node:test'
import {stageUpdates} from './stage-updates.mjs'

function fixture(t) {
  const root = mkdtempSync(join(tmpdir(), 'qiqiao-site-'))
  t.after(() => rmSync(root, {recursive: true, force: true}))
  const input = join(root, 'input'), output = join(root, 'output')
  function put(build, name, content) {
    mkdirSync(join(input, String(build)), {recursive: true})
    writeFileSync(join(input, String(build), name), content)
  }
  const current = {tag_name: 'v1.0.8+349', draft: false, prerelease: false, body: '七巧 1.0.8', assets: []}
  put(349, 'release.txt', current.body)
  for (const extension of ['zip', 'dmg']) {
    const name = 'Qiqiao-1.0.8-universal.' + extension
    const data = Buffer.from(name)
    const digest = createHash('sha256').update(data).digest('hex')
    put(349, name, data)
    put(349, name + '.sha256', digest + '  ' + name + '\n')
    if (extension === 'zip') current.assets.push({name, size: data.length, digest: 'sha256:' + digest})
  }
  return {put, current, output, stage: () => stageUpdates(input, output, current)}
}

test('a fresh release needs only the current package and no release inventory', t => {
  const {stage, output} = fixture(t)
  stage()
  assert.deepEqual(readdirSync(output), ['349'])
  assert.equal(readdirSync(join(output, '349')).length, 5)
})

test('carry available files only, collapse rebuilds and preserve old notes', t => {
  const {put, stage, output} = fixture(t)
  for (const [version, build] of [['1.0.5', 342], ['1.0.6', 343], ['1.0.7', 347], ['1.0.7', 348]]) {
    put(build, 'release.txt', String(build))
    put(build, 'Qiqiao-' + version + '-universal.dmg', 'no historical checksum')
  }
  put(348, 'private.txt', 'do not publish')
  put(350, 'Qiqiao-1.0.9-universal.zip', 'future')
  stage()
  assert.deepEqual(readdirSync(join(output, '342')), ['release.txt'])
  assert.deepEqual(readdirSync(join(output, '347')), ['release.txt'])
  assert.deepEqual(readdirSync(join(output, '348')).sort(), ['Qiqiao-1.0.7-universal.dmg', 'release.txt'])
  assert.equal(readFileSync(join(output, '343/Qiqiao-1.0.6-universal.dmg'), 'utf8'), 'no historical checksum')
  assert(!readdirSync(output).includes('350'))
})

test('reject corrupted current files or mismatch with the signed release', t => {
  const a = fixture(t)
  a.put(349, 'Qiqiao-1.0.8-universal.dmg', 'corrupted')
  assert.throws(a.stage, /universal.dmg/)
  const b = fixture(t)
  b.current.assets[0].digest = 'sha256:' + '0'.repeat(64)
  assert.throws(b.stage, assert.AssertionError)
})
