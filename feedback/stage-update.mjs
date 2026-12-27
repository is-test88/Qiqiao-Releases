// Run after verifying the release archives. Never put the signing key in the deploy directory.
import { existsSync, lstatSync, mkdirSync, readFileSync, realpathSync, writeFileSync } from 'node:fs'
import { createHash, sign } from 'node:crypto'
import { dirname, join, resolve, sep } from 'node:path'
import { fileURLToPath } from 'node:url'
const [source, tag, keyFile, output, origin = 'https://qiqiao-azx.pages.dev'] = process.argv.slice(2)
const match = /^v(\d+\.\d+\.\d+)\+(\d+)$/.exec(tag)
if (!match || !output) throw Error('Usage: node stage-update.mjs ARCHIVES v1.0.0+BUILD PRIVATE_KEY OUTPUT')
const [,version,build] = match
// Legacy clients must keep seeing their bridge build. Reject the old deploy
// tree (including aliases) and existing manifests before reading signing input.
const legacy = fileURLToPath(new URL('./public', import.meta.url))
let ancestor = resolve(output)
while (!existsSync(ancestor) && ancestor !== dirname(ancestor)) ancestor = dirname(ancestor)
const isLegacy = root => root === legacy || root.startsWith(legacy + sep)
const site = new URL(origin)
if (site.hostname === 'qiqiao-feedback.netlify.app' || isLegacy(resolve(output)) || isLegacy(realpathSync(ancestor))) {
  throw Error('Legacy update source is frozen at build 335')
}
const manifest = join(output,'stable.json')
if (lstatSync(manifest,{throwIfNoEntry:false}) || lstatSync(join(output,build),{throwIfNoEntry:false})) {
  throw Error('Use a fresh update staging directory')
}
const repo = 'https://github.com/is-test88/Qiqiao-Releases/releases'
const name = 'Qiqiao-' + version + '-universal.zip'
const bytes = readFileSync(join(source, name))
const body = readFileSync(join(source,'release.md'),'utf8')
if (!body.trim()) throw Error('Empty release.md')
const hash = createHash('sha256').update(bytes).digest('hex')
if (readFileSync(join(source, name + '.sha256'), 'utf8').trim().split(/\s+/)[0] !== hash) throw Error('Checksum mismatch')
const payload = Buffer.from(JSON.stringify([{
  tag_name:tag, draft:false, prerelease:false, html_url:new URL('/#download',origin).href,
  name:'七巧 ' + version + '（构建 ' + build + '）', body,
  assets:[{name, size:bytes.length, digest:'sha256:' + hash, browser_download_url:repo + '/download/' + encodeURIComponent(tag) + '/' + name}]
}]))
const signature = sign(null, payload, readFileSync(keyFile))
mkdirSync(output, {recursive:true})
mkdirSync(join(output,build))
writeFileSync(join(output,build,name),bytes,{flag:'wx'})
writeFileSync(manifest,JSON.stringify({payload:payload.toString('base64'),signature:signature.toString('base64')}),{flag:'wx'})
