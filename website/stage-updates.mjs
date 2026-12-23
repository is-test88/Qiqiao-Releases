import assert from 'node:assert/strict'
import {createHash} from 'node:crypto'
import {copyFileSync, mkdirSync, readdirSync, readFileSync, writeFileSync} from 'node:fs'
import {join} from 'node:path'
import {releasePlan} from './release-policy.mjs'

// Pages publishes a whole directory. Carry forward only files already present
// in the local site, without fetching, hashing or repairing past releases.
function carryForward(source, out, current) {
  const byTag = new Map()
  for (const dir of readdirSync(source, {withFileTypes: true})) {
    if (!dir.isDirectory() || !/^[1-9]\d*$/.test(dir.name) || Number(dir.name) >= current.build) continue
    for (const file of readdirSync(join(source, dir.name), {withFileTypes: true})) {
      if (!file.isFile()) continue
      if (file.name === 'release.txt') {
        copy(dir.name, file.name)
        continue
      }
      const match = /^Qiqiao-(\d+\.\d+\.\d+)-universal\.(?:dmg|zip)(?:\.sha256)?$/.exec(file.name)
      if (!match) continue
      const tag = 'v' + match[1] + '+' + dir.name
      if (!byTag.has(tag)) byTag.set(tag, [])
      byTag.get(tag).push(file.name)
    }
  }
  function copy(build, file) {
    mkdirSync(join(out, build), {recursive: true})
    copyFileSync(join(source, build, file), join(out, build, file))
  }
  for (const row of releasePlan([current.tag, ...byTag.keys()])) {
    if (row.keep && row.tag !== current.tag) {
      for (const file of byTag.get(row.tag)) copy(String(row.build), file)
    }
  }
}

export function stageUpdates(source, out, release) {
  const [current] = releasePlan([release.tag_name])
  assert(current && release.draft === false && release.prerelease === false, 'Expected a stable release')
  const target = join(out, String(current.build))
  const read = name => readFileSync(join(source, String(current.build), name))
  mkdirSync(target, {recursive: true})
  const notes = read('release.txt')
  assert.equal(notes.toString(), release.body, 'Signed release notes differ')
  writeFileSync(join(target, 'release.txt'), notes)
  for (const ext of ['zip', 'dmg']) {
    const name = 'Qiqiao-' + current.version + '-universal.' + ext
    const bytes = read(name), sums = read(name + '.sha256')
    const digest = createHash('sha256').update(bytes).digest('hex')
    assert.equal(sums.toString().trim().split(/\s+/)[0], digest, name)
    if (ext === 'zip') {
      assert.equal(release.assets[0].name, name)
      assert.equal(release.assets[0].size, bytes.length)
      assert.equal(release.assets[0].digest, 'sha256:' + digest)
    }
    writeFileSync(join(target, name), bytes)
    writeFileSync(join(target, name + '.sha256'), sums)
  }
  carryForward(source, out, current)
}
