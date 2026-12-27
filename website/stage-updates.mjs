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

// Both the website build and signed staging need the same five inputs.
// Reject an incomplete set before writing any downloads.
export function readCurrent(source, {version, build}) {
  const read = name => readFileSync(join(source, String(build), name))
  const notes = read('release.txt')
  assert(notes.toString().trim(), 'Empty release.txt')
  function archive(ext) {
    const name = 'Qiqiao-' + version + '-universal.' + ext
    const bytes = read(name), sums = read(name + '.sha256')
    assert(bytes.length > 0 && bytes.length <= 25 * 1024 ** 2, 'Invalid Pages file size: ' + name)
    const digest = createHash('sha256').update(bytes).digest('hex')
    assert.equal(sums.toString().trim().split(/\s+/)[0], digest, name)
    return {name, bytes, sums, digest}
  }
  return {notes, zip: archive('zip'), dmg: archive('dmg')}
}

// Repacking the same build changes its hashes without changing the links.
// Check both visible values and every copy button, including the install dialog.
export function verifyDownloadPage(html, build, {dmg, zip}) {
  assert(html.includes('/updates/' + build + '/release.txt'), 'Website build differs')
  const expected = new Map([dmg, zip].map(a => [a.name, a.digest]))
  const seen = new Set()
  for (const [button, name] of html.matchAll(/<button\b[^>]*\bdata-copy-verify="([^"]+)"[^>]*>/g)) {
    const digest = expected.get(name)
    assert(digest && button.includes('data-sha="' + digest + '"'), 'Verification command differs: ' + name)
    seen.add(name)
  }
  for (const [name, digest] of expected) {
    assert(seen.has(name) && html.includes('<code>' + digest + '</code>'), 'Missing or stale download hash: ' + name)
  }
}

export function stageUpdates(source, out, release, html) {
  const [current] = releasePlan([release.tag_name])
  assert(current && release.draft === false && release.prerelease === false, 'Expected a stable release')
  const {notes, zip, dmg} = readCurrent(source, current)
  assert.equal(notes.toString(), release.body, 'Signed release notes differ')
  assert.equal(release.assets[0].name, zip.name)
  assert.equal(release.assets[0].size, zip.bytes.length)
  assert.equal(release.assets[0].digest, 'sha256:' + zip.digest)
  verifyDownloadPage(html, current.build, {dmg, zip})
  const target = join(out, String(current.build))
  mkdirSync(target, {recursive: true})
  writeFileSync(join(target, 'release.txt'), notes)
  for (const {name, bytes, sums} of [zip, dmg]) {
    writeFileSync(join(target, name), bytes)
    writeFileSync(join(target, name + '.sha256'), sums)
  }
  carryForward(source, out, current)
}
