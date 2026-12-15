import {test} from 'node:test'
import assert from 'node:assert/strict'
import {submit, reportFor, reserve} from '../netlify/functions/feedback.mjs'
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
test('daily quota is shared and bounded',async()=>{
  const store=fakeStore()
  for(let n=0;n<99;n++) assert.equal(await reserve(store),true)
  assert.equal((await Promise.all([reserve(store),reserve(store)])).filter(Boolean).length,1)
  assert.equal(await reserve(store),false)
})

import jpeg from 'jpeg-js'
import {readImage} from '../netlify/functions/image.mjs'
const jpg = jpeg.encode({width:4,height:4,data:Buffer.alloc(64,128)},80).data.toString('base64')
test('reject malformed or oversized screenshots before posting',async()=>{
  for (const images of [[jpg,jpg,jpg,jpg], ['bm90IGFuIGltYWdl'],[null],['A'.repeat(1066670)],{}]) {
    assert.equal((await submit(req({...draft,images}),fakeStore())).status,400)
  }
})

test('allowlisted fields and private receipt only', async()=>{
  const store=fakeStore()
  const value={...draft,images:[jpg],logs:'secret',environment:'macOS'}
  const responses=await Promise.all([submit(req(value),store),submit(req(value),store)])
  const [a,b]=await Promise.all(responses.map(r=>r.json()))
  assert.deepEqual(a,b)
  assert.deepEqual(Object.keys(a),['number'])
  assert.ok(Number.isSafeInteger(a.number) && a.number>0)
  const item=await store.get('reports/'+a.number)
  assert.equal(item.detail,draft.detail)
  assert.equal(item.environment,'macOS')
  assert.equal(item.logs,undefined)
  assert.equal(item.images.length,1)
  assert.equal(jpeg.decode(Buffer.from(item.images[0],'base64')).width,4)
  assert.equal((await readImage(item.key+'-0.jpg',store)).status,404)
})
test('lost response is recoverable without another record',async()=>{
  const store=fakeStore()
  const write=store.setJSON
  store.setJSON=async(k,...args)=>{
    const r=await write(k,...args)
    if(k.startsWith('reports/')) throw Error()
    return r
  }
  assert.equal((await submit(req(),store)).status,503)
  assert.equal((await submit(req(),store)).status,200)
})
test('unavailable storage and collisions never acknowledge another report',async()=>{
  assert.equal((await submit(req(),{})).status,503)
  assert.equal((await submit(req(),{get:async()=>({key:'different'})})).status,409)
})
