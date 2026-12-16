// Stage from a verified website build into a new, isolated Pages directory.
import {cpSync,readFileSync,writeFileSync,mkdirSync,readdirSync,statSync} from 'node:fs'
import {join} from 'node:path'
import {createHash,createPublicKey,verify} from 'node:crypto'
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
const [,version,build]=release.tag_name.match(/^v(\d+\.\d+\.\d+)\+(\d+)$/)
const dir='updates/'+build+'/'
mkdirSync(out)
mkdirSync(join(out,'Store'))
for(const entry of ['_headers','assets','site.js','style.css','Store/Privacy.txt','Store/QiqiaoTitle.otf','Store/QiqiaoTitle-OFL.txt','安装说明.pdf','LICENSE','Qiqiao-720p.mp4']){
  cpSync(join(www,entry),join(out,entry),{recursive:true})
}
const html=readFileSync(join(www,'index.html'),'utf8').replaceAll('https://qiqiao-azx.pages.dev',origin)
assert(html.includes('/'+dir+'release.txt'))
writeFileSync(join(out,'index.html'),html)
mkdirSync(join(out,dir),{recursive:true})
writeFileSync(join(out,'updates/stable.json'),signed)
cpSync(join(www,dir,'release.txt'),join(out,dir,'release.txt'))
if(html.includes('href="/'+dir+'source.zip"')){
  cpSync(join(www,dir,'source.zip'),join(out,dir,'source.zip'))
}
for(const ext of ['zip','dmg']){
  const file='Qiqiao-'+version+'-universal.'+ext
  const bytes=readFileSync(join(www,dir,file))
  const digest=createHash('sha256').update(bytes).digest('hex')
  const sums=readFileSync(join(www,dir,file+'.sha256'),'utf8')
  assert.equal(sums.trim().split(/\s+/)[0],digest)
  if(ext==='zip')assert.equal('sha256:'+digest,release.assets[0].digest)
  writeFileSync(join(out,dir,file),bytes)
  writeFileSync(join(out,dir,file+'.sha256'),sums)
}
cpSync(new URL('../feedback/cloudflare/worker.mjs',import.meta.url),join(out,'_worker.js'))
writeFileSync(join(out,'_routes.json'),JSON.stringify({version:1,include:['/v1/*'],exclude:[]}))
for(const name of readdirSync(out,{recursive:true})){
  const file=statSync(join(out,name))
  assert(!name.split('/').some(part=>part.startsWith('.')),name)
  assert(!file.isFile()||file.size<=25*1024**2,name)
}
