// Run after verifying the release archives. Never put the signing key in the deploy directory.
import { readFileSync, mkdirSync, writeFileSync } from 'node:fs'
import { createHash, sign } from 'node:crypto'
import { join } from 'node:path'
const [source, tag, keyFile, output, origin = 'https://qiqiao-azx.pages.dev'] = process.argv.slice(2)
const match = /^v(\d+\.\d+\.\d+)\+(\d+)$/.exec(tag)
if (!match || !output) throw Error('Usage: node stage-update.mjs ARCHIVES v1.0.0+BUILD PRIVATE_KEY OUTPUT')
const [,version,build] = match
const repo = 'https://github.com/is-test88/Qiqiao-Releases/releases'
const name = 'Qiqiao-' + version + '-universal.zip'
const bytes = readFileSync(join(source, name))
const hash = createHash('sha256').update(bytes).digest('hex')
if (readFileSync(join(source, name + '.sha256'), 'utf8').trim().split(/\s+/)[0] !== hash) throw Error('Checksum mismatch')
const payload = Buffer.from(JSON.stringify([{
  tag_name:tag, draft:false, prerelease:false, html_url:new URL('/#download',origin).href,
  name:'七巧 ' + version + '（构建 ' + build + '）', body:readFileSync(join(source,'release.md'),'utf8'),
  assets:[{name, size:bytes.length, digest:'sha256:' + hash, browser_download_url:repo + '/download/' + encodeURIComponent(tag) + '/' + name}]
}]))
const signature = sign(null, payload, readFileSync(keyFile))
mkdirSync(join(output,build), {recursive:true})
writeFileSync(join(output,build,name),bytes)
writeFileSync(join(output,'stable.json'),JSON.stringify({payload:payload.toString('base64'),signature:signature.toString('base64')}))
