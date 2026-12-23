import {readFileSync} from 'node:fs'

// Release notes keep their build numbers. Only installers compete for a slot.
const limit = 3
const compareVersion = (a, b) => {
  const x = a.split('.').map(Number)
  const y = b.split('.').map(Number)
  return y[0] - x[0] || y[1] - x[1] || y[2] - x[2]
}

export function releasePlan(tags, separator = '+') {
  const latest = new Map()
  const rows = []
  for (const tag of tags) {
    const parts = /^v((?:0|[1-9]\d*)\.(?:0|[1-9]\d*)\.(?:0|[1-9]\d*))([-+])([1-9]\d*)$/.exec(tag)
    if (!parts || parts[2] !== separator) continue
    const version = parts[1], build = Number(parts[3])
    if (!Number.isSafeInteger(build) || !version.split('.').map(Number).every(Number.isSafeInteger)) continue
    latest.set(version, Math.max(build, latest.get(version) ?? 0))
    rows.push({version, build, tag})
  }
  const versions = new Set([...latest.keys()].sort(compareVersion).slice(0, limit))
  return rows.sort((a, b) => compareVersion(a.version, b.version) || b.build - a.build)
    .map(row => ({...row, keep: versions.has(row.version) && latest.get(row.version) === row.build}))
}

// The private mirror uploader and the public website use this same selection.
if (process.argv[2] === '--mirrors') {
  const {ge, gh} = JSON.parse(readFileSync(0, 'utf8'))
  process.stdout.write(JSON.stringify({ge: releasePlan(ge, '-'), gh: releasePlan(gh)}))
}
