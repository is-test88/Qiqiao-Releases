import {test} from 'node:test'
import assert from 'node:assert/strict'
import {submit, issueFor, reserve} from '../netlify/functions/feedback.mjs'
const draft = {id:crypto.randomUUID(),kind:'功能异常',title:'按钮',detail:'第一行\n@sample **文字**',publish:true}
const req = (value=draft) => new Request('https://example.test/v1/feedback',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(value)})
function fakeStore(){
  const map = new Map()
  return {get:async k=>map.get(k), getWithMetadata:async k=>map.has(k)?{data:map.get(k),etag:String(map.get(k))}:null, delete:async k=>map.delete(k), setJSON:async(k,v,opts)=>{
    if(opts?.onlyIfNew && map.has(k))return {modified:false}
    if(opts?.onlyIfMatch && opts.onlyIfMatch!==String(map.get(k)))return {modified:false}
    map.set(k,v)
    return {modified:true}
  }}
}
test('no posting invalid or unconfirmed reports', async()=>{
  for(const patch of [{publish:false},{title:' '},{title:'a\nb'},{kind:'x'},{detail:'a'.repeat(3001)},{id:'x'}]){
    assert.equal((await submit(req({...draft,...patch}))).status,400)
  }
  assert.equal((await submit(new Request('https://example.test/'))).status,405)
  assert.equal((await submit(req({detail:'a'.repeat(26000)}))).status,413)
})
test('only approved content is rendered and mentions are disabled',()=>{
  const issue=issueFor({...draft,logs:'secret'})
  assert.ok(!issue.body.includes('secret') && !issue.body.includes('@sample'))
  assert.ok(!issue.body.includes('运行环境'))
  assert.ok(issueFor({...draft,environment:'macOS'}).body.includes('macOS'))
})
test('concurrent retry creates one issue',async()=>{
  const store=fakeStore()
  let posts=0
  const gh=async()=>({status:201,data:{number:++posts}})
  const results=await Promise.all(Array.from({length:12},()=>submit(req(),store,gh)))
  assert.equal(posts,1)
  assert.equal(results.filter(x=>x.status===200).length,1)
  assert.deepEqual(await (await submit(req(),store,gh)).json(),{number:1})
  assert.equal(posts,1)
})
test('reconcile after ambiguous network error',async()=>{
  const store=fakeStore()
  let posted
  assert.equal((await submit(req(),store,async(m,q,issue)=>{posted=issue;throw Error()})).status,503)
  const retry=await submit(req(),store,async method=>({data:method==='GET'?[{...posted,number:9}]:[]}))
  assert.deepEqual(await retry.json(),{number:9})
})
test('retry after upstream rejection',async()=>{
  const store=fakeStore()
  assert.equal((await submit(req(),store,async()=>({status:403}))).status,502)
  assert.equal((await submit(req(),store,async()=>({status:201,data:{number:42}}))).status,200)
})

test('daily quota is shared and bounded',async()=>{
  const store=fakeStore()
  for(let n=0;n<99;n++) assert.equal(await reserve(store),true)
  assert.equal((await Promise.all([reserve(store),reserve(store)])).filter(Boolean).length,1)
  assert.equal(await reserve(store),false)
})

import jpeg from 'jpeg-js'
import {readImage} from '../netlify/functions/image.mjs'
const jpg = jpeg.encode({width:4,height:4,data:Buffer.alloc(64,128)},80).data.toString('base64')
test('screenshots are visible only after a receipt, in order', async()=>{
  const store=fakeStore()
  store.set=store.setJSON
  let names
  const response=await submit(req({...draft,images:[jpg,jpg,jpg]}),store,async(m,q,issue)=>{
    names=[...issue.body.matchAll(/images\/([a-f0-9]+-\d\.jpg)/g)].map(x=>x[1])
    assert.equal((await readImage(names[0],store)).status,404)
    return {status:201,data:{number:18}}
  })
  assert.equal(response.status,200)
  assert.equal(names.length,3)
  for (const name of names) {
    const result=await readImage(name,store)
    assert.equal(result.headers.get('Content-Type'),'image/jpeg')
    assert.equal(jpeg.decode(Buffer.from(await result.arrayBuffer())).width,4)
  }
})
test('reject malformed or oversized screenshots before posting',async()=>{
  for (const images of [[jpg,jpg,jpg,jpg], ['bm90IGFuIGltYWdl'],[null],['A'.repeat(1066670)],{}]) {
    assert.equal((await submit(req({...draft,images}),fakeStore())).status,400)
  }
})
test('failed posts discard uploaded files',async()=>{
  const store=fakeStore()
  let name
  store.set=async(k,v)=>{name=k;return store.setJSON(k,v)}
  const result=await submit(req({...draft,images:[jpg]}),store,async()=>({status:403}))
  assert.equal(result.status,502)
  assert.ok(name)
  assert.equal(await store.get(name),undefined)
})
