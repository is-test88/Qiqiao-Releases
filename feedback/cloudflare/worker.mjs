const reply = (status,data={}) => Response.json(data,{status,headers:{'Cache-Control':'no-store'}})
const types=['功能异常','体验建议','功能需求','其他']
const text=(s,n)=>typeof s==='string' && s.trim() && s.length<=n && !/[\p{Cc}\p{Cf}]/u.test(s.replace(/[\n\t\r\u200d]/g,''))
const line=(s,n)=>text(s,n)&&!/[\r\n\t]/.test(s)
async function hash(value){
  const bytes=await crypto.subtle.digest('SHA-256',new TextEncoder().encode(value))
  return Array.from(new Uint8Array(bytes),x=>x.toString(16).padStart(2,'0')).join('')
}
async function submit(req,{DB,REPORTS,RELAY_KEY}){
  if(req.headers.get('content-type')?.split(';')[0]!=='application/json')return reply(415)
  if(Number(req.headers.get('content-length'))>3300000)return reply(413)
  let data
  try{
    const reader=req.body.getReader()
    const chunks=[]
    let size=0
    while(true){
      const {value,done}=await reader.read()
      if(done)break
      size+=value.byteLength
      if(size>3300000){await reader.cancel();return reply(413)}
      chunks.push(value)
    }
    data=JSON.parse(await new Blob(chunks).text())
    if(!data?.images?.length&&size>24576)return reply(413)
  }catch{return reply(400)}
  if(typeof data?.id!=='string'||!/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(data.id)||
    data.publish!==true||!types.includes(data.kind)||!line(data.title,80)||!text(data.detail,3000)||
    (data.environment!==undefined&&!line(data.environment,120)))return reply(400)
  const images=data.images===undefined?[]:data.images
  if(!Array.isArray(images)||images.length>3)return reply(400)
  // The app exports fresh JPEGs. Decode, bound dimensions and re-encode in the
  // private relay before sending, outside the edge function CPU budget.
  for(const image of images){
    if(typeof image!=='string'||image.length>1066668||!image.startsWith('/9j/'))return reply(400)
    try{
      const raw=atob(image)
      if(raw.length>800000||raw.length<32||!raw.endsWith('\xff\xd9'))return reply(400)
    }catch{return reply(400)}
  }
  const issue={kind:data.kind,title:data.title.trim(),detail:data.detail.trim(),
    ...(data.environment?{environment:data.environment}:{})}
  const digest=await hash(JSON.stringify([data.id,issue])+(images.length?JSON.stringify(images):''))
  const number=parseInt(digest.slice(0,13),16)||1
  const now=Date.now(), day=now-now%86400000
  const bucket=await hash(RELAY_KEY+day+req.headers.get('CF-Connecting-IP'))
  const row=await DB.prepare(`INSERT OR IGNORE INTO inbox(number,digest,created,bucket)
    SELECT ?,?,?,? WHERE (SELECT count(*) FROM inbox WHERE created>=?)<100
    AND (SELECT count(*) FROM inbox WHERE bucket=? AND created>=?)<5
    AND (SELECT count(*) FROM inbox WHERE ready IN (0,1))<200 RETURNING number`)
    .bind(number,digest,now,bucket,day,bucket,now-60000).first()
  if(!row){
    const existing=await DB.prepare('SELECT digest,ready FROM inbox WHERE number=?').bind(number).first()
    if(!existing)return reply(429)
    return existing.digest===digest && existing.ready>0 ? reply(200,{number}) : reply(409)
  }
  try{
    await REPORTS.put('reports/'+number,JSON.stringify({number,received:new Date(now).toISOString(),...issue,images}),{expirationTtl:30*86400})
    await DB.prepare('UPDATE inbox SET ready=1 WHERE number=?').bind(number).run()
  }catch(e){
    await DB.prepare('DELETE FROM inbox WHERE number=? AND ready=0').bind(number).run()
    throw e
  }
  return reply(200,{number})
}
async function relay(req,{DB,REPORTS,RELAY_KEY},path){
  if(!RELAY_KEY||req.headers.get('Authorization')!=='Bearer '+RELAY_KEY)return reply(404)
  if(path==='/v1/relay'&&req.method==='GET'){
    await DB.prepare('DELETE FROM inbox WHERE created<? OR (ready=0 AND created<?)')
      .bind(Date.now()-30*86400000,Date.now()-600000).run()
    const pending=await DB.prepare('SELECT number FROM inbox WHERE ready=2 LIMIT 10').all()
    for(const item of pending.results){
      await REPORTS.delete('reports/'+item.number)
      await DB.prepare('UPDATE inbox SET ready=3 WHERE number=?').bind(item.number).run()
    }
    const {results}=await DB.prepare('SELECT number FROM inbox WHERE ready=1 ORDER BY created LIMIT 50').all()
    return reply(200,results.map(r=>r.number))
  }
  const id=path.match(/^\/v1\/relay\/([1-9]\d{0,15})$/)?.[1]
  if(!id)return reply(404)
  const item=await DB.prepare('SELECT ready FROM inbox WHERE number=?').bind(Number(id)).first()
  if(item?.ready!==1)return reply(404)
  const key='reports/'+id
  if(req.method==='GET'){
    const raw=await REPORTS.get(key)
    return raw?new Response(raw,{headers:{'Content-Type':'application/json','Cache-Control':'no-store'}}):reply(503)
  }
  if(req.method==='DELETE'){
    await DB.prepare('UPDATE inbox SET ready=2 WHERE number=?').bind(Number(id)).run()
    await REPORTS.delete(key)
    await DB.prepare('UPDATE inbox SET ready=3 WHERE number=?').bind(Number(id)).run()
    return reply(200,{ok:true})
  }
  return reply(405)
}
export default {
  async fetch(req,env){
    const {pathname,search}=new URL(req.url)
    try{
      if(!pathname.startsWith('/v1/'))return env.ASSETS.fetch(req)
      if(!env.RELAY_KEY)return reply(503)
      if(pathname!=='/v1/feedback')return await relay(req,env,pathname)
      if(req.method==='GET'&&!search){
        await env.DB.prepare('SELECT number FROM inbox LIMIT 1').first()
        await env.REPORTS.get('health')
        return reply(200,{service:'qiqiao-feedback',ready:true})
      }
      return req.method==='POST'?await submit(req,env):reply(405)
    }catch{return reply(503)}
  }
}
