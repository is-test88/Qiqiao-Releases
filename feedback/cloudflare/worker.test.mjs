import {test} from 'node:test'
import assert from 'node:assert/strict'
import {DatabaseSync} from 'node:sqlite'
import {readFileSync} from 'node:fs'
import worker from './worker.mjs'
function sandbox(){
  const db=new DatabaseSync(':memory:')
  db.exec(readFileSync(new URL('./schema.sql',import.meta.url),'utf8'))
  const stored=new Map()
  const env={DB:{prepare(sql){
    const stmt=db.prepare(sql)
    const bound=(...params)=>({first:()=>stmt.get(...params),run:()=>stmt.run(...params),all:()=>({results:stmt.all(...params)})})
    return {bind:bound,...bound()}
  }},REPORTS:{put:(k,v)=>stored.set(k,v),get:k=>stored.get(k),delete:k=>stored.delete(k)},RELAY_KEY:crypto.randomUUID()}
  const post=(patch={},ip='local')=>worker.fetch(new Request('https://localhost/v1/feedback',{method:'POST',
    headers:{'Content-Type':'application/json','CF-Connecting-IP':ip},
    body:JSON.stringify({id:crypto.randomUUID(),kind:'其他',publish:true,title:'测试',detail:'本地',...patch})}),env)
  const relay=(path='',method='GET')=>worker.fetch(new Request('https://localhost/v1/relay'+path,
    {method,headers:{Authorization:'Bearer '+env.RELAY_KEY}}),env)
  return {post,relay,stored,env,db}
}
test('receipts survive delivery, parallel submissions only store one record',async()=>{
  const {post,relay,stored}=sandbox()
  const draft={id:crypto.randomUUID(),extra:'discard'}
  const results=await Promise.all(Array.from({length:5},()=>post(draft)))
  assert(results.every(r=>[200,409].includes(r.status)))
  const {number}=await results.find(r=>r.status===200).json()
  assert.deepEqual(await (await relay()).json(),[number])
  assert.equal(stored.size,1)
  assert.equal((await (await relay('/'+number)).json()).extra,undefined)
  assert.equal((await relay('/'+number,'DELETE')).status,200)
  assert.equal(stored.size,0)
  assert.equal((await (await post(draft)).json()).number,number)
  assert.equal(stored.size,0)
})
test('both per-minute and daily limits apply',async()=>{
  const {post}=sandbox()
  for(let i=0;i<100;i++)assert.equal((await post({},String(Math.floor(i/5)))).status,200)
  assert.equal((await post({},'new')).status,429)
  const local=sandbox()
  for(let i=0;i<5;i++)assert.equal((await local.post()).status,200)
  assert.equal((await local.post()).status,429)
})
test('storage failure allows retry and an expired receipt is purged',async()=>{
  const {env,post,db,relay}=sandbox()
  const draft={id:crypto.randomUUID()}
  const put=env.REPORTS.put
  env.REPORTS.put=()=>{throw Error()}
  assert.equal((await post(draft)).status,503)
  env.REPORTS.put=put
  assert.equal((await post(draft)).status,200)
  db.exec('UPDATE inbox SET created=1')
  assert.deepEqual(await (await relay()).json(),[])
})
