// Stage from a verified website build into a new, isolated Pages directory.
import {cpSync,readFileSync,writeFileSync,mkdirSync,readdirSync,statSync} from 'node:fs'
import {join} from 'node:path'
import {createPublicKey,verify} from 'node:crypto'
import {stageUpdates} from './stage-updates.mjs'
import {verifyWebsite} from './brand.mjs'
import assert from 'node:assert/strict'
const [www,feed,out,origin]=process.argv.slice(2)
assert(/^https:\/\/[a-z0-9-]+\.pages\.dev$/.test(origin))
const signed=readFileSync(feed)
const {payload,signature}=JSON.parse(signed)
const bytes=Buffer.from(payload,'base64')
const key=createPublicKey({format:'der',type:'spki',key:Buffer.concat([
  Buffer.from('302a300506032b6570032100','hex'),
  Buffer.from('OuMzDXY7hPX43OVly2E8O6ugxyrJCVp2yNBNlGccvbA=','base64')
])})
assert(verify(null,bytes,key,Buffer.from(signature,'base64')),'Invalid update signature')
const [release]=JSON.parse(bytes)
assert.equal(release.html_url,origin+'/#download')
const page=readFileSync(join(www,'index.html'),'utf8')
verifyWebsite(page,readFileSync(join(www,'assets/seven-tools.png')))
const html=page.replaceAll('https://qiqiao-azx.pages.dev',origin)
mkdirSync(out)
stageUpdates(join(www,'updates'),join(out,'updates'),release,html)
mkdirSync(join(out,'Store'))
for(const entry of ['_headers','_redirects','assets','site.js','style.css','Store/Privacy.txt','Store/QiqiaoTitle.otf','Store/QiqiaoTitle-OFL.txt','安装说明.pdf','LICENSE','Qiqiao-720p.mp4']){
  cpSync(join(www,entry),join(out,entry),{recursive:true})
}
writeFileSync(join(out,'index.html'),html)
cpSync(new URL('./404.html',import.meta.url),join(out,'404.html'))
writeFileSync(join(out,'updates/stable.json'),signed)
cpSync(new URL('../feedback/cloudflare/worker.mjs',import.meta.url),join(out,'_worker.js'))
writeFileSync(join(out,'_routes.json'),JSON.stringify({version:1,include:['/v1/*'],exclude:[]}))
for(const name of readdirSync(out,{recursive:true})){
  const file=statSync(join(out,name))
  assert(!name.split('/').some(part=>part.startsWith('.')),name)
  assert(!file.isFile()||file.size<=25*1024**2,name)
}
