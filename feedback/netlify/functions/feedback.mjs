import { getStore } from '@netlify/blobs'
import jpeg from 'jpeg-js'
import { createHash } from 'node:crypto'

export const config = {
  path: '/v1/feedback',
  rateLimit: { windowSize: 60, windowLimit: 5, aggregateBy: ['ip', 'domain'] }
}
const issues = 'https://api.github.com/repos/is-test88/Qiqiao-Releases/issues'
const reply = (status, data = {}) => Response.json(data, {status, headers: {'Cache-Control': 'no-store'}})
const types = ['功能异常', '体验建议', '功能需求', '其他']
const validText = (s, max) => typeof s === 'string' && s.trim() && s.length <= max && !/[\p{Cc}\p{Cf}]/u.test(s.replace(/[\n\t\r\u200d]/g,''))
const single = (s, max) => validText(s, max) && !/[\r\n\t]/.test(s)

export function issueFor(input) {
  if (!input || !types.includes(input.kind) || !single(input.title, 80) ||
      !validText(input.detail, 3000) || (input.environment !== undefined && !single(input.environment, 120)) ||
      !/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(input.id) || input.publish !== true) return null
  // Render user text literally, without mentions, issue references or embedded images.
  const literal = s => s.trim().replace(/@/g,'＠').replace(/\r\n?/g,'\n').split('\n').map(line => '    ' + line).join('\n')
  const title = '【' + input.kind + '】' + input.title.trim().replace(/@/g, '＠')
  const body = '来自七巧应用内反馈\n\n' + literal(input.detail)
    + (input.environment ? '\n\n运行环境\n\n' + literal(input.environment) : '')
  return {title, body}
}

// Count creation attempts across the whole deployment, including simultaneous requests.
export async function reserve(store) {
  const day = 'quota-' + new Date().toISOString().slice(0,10)
  for (let tries = 0; tries < 4; tries++) {
    const current = await store.getWithMetadata(day, {type:'json'})
    const count = current?.data ?? 0
    if (count >= 100) return false
    const options = current ? {onlyIfMatch:current.etag} : {onlyIfNew:true}
    if ((await store.setJSON(day, count + 1, options)).modified) return true
  }
  return false
}

function cleanImage(text) {
  if (typeof text !== 'string' || text.length > 1_066_668) throw Error()
  const raw = Buffer.from(text, 'base64')
  if (raw.length > 800000 || raw.toString('base64') !== text ||
      raw[0] !== 255 || raw[1] !== 216) throw Error()
  const {width, height, data} = jpeg.decode(raw, {
    maxResolutionInMP:4.2, maxMemoryUsageInMB:128, tolerantDecoding:false
  })
  if (width > 2048 || height > 2048) throw Error()
  // Only the decoded pixels are published, never user-supplied image metadata.
  return jpeg.encode({width,height,data}, 85).data
}

export async function submit(req, store, github) {
  if (req.method !== 'POST') return reply(405)
  if (req.headers.get('content-type')?.split(';')[0] !== 'application/json') return reply(415)
  if (+req.headers.get('content-length') > 3300000) return reply(413)
  let input
  try {
    const raw = await req.text()
    if (Buffer.byteLength(raw) > 3300000) return reply(413)
    input = JSON.parse(raw)
    if (!input?.images?.length && Buffer.byteLength(raw) > 24576) return reply(413)
  } catch { return reply(400) }
  const issue = issueFor(input)
  if (!issue) return reply(400)
  const images = input.images === undefined ? [] : input.images
  if (!Array.isArray(images) || images.length > 3) return reply(400)
  if (!images.length && +req.headers.get('content-length') > 24576) return reply(413)
  const hash = createHash('sha256').update(JSON.stringify([input.id, issue]))
  if (images.length) hash.update(JSON.stringify(images))
  const key = hash.digest('hex')
  const names = images.map((_,i)=>key+'-'+i+'.jpg')
  names.forEach((name, i) => {
    issue.body += '\n\n![截图 ' + (i+1) + '](https://qiqiao-feedback.netlify.app/v1/images/' + name + ')'
  })
  const marker = '<!-- qiqiao:' + key + ' -->'
  issue.body += '\n\n' + marker
  try {
    const saved = await store.get(key, {type:'json'})
    if (saved?.number) return reply(200, saved)
    let number
    if (saved) {
      // A response may have been lost after GitHub accepted the issue.
      const recent = await github('GET', '?state=all&per_page=100')
      number = recent.data?.find?.(item => !item.pull_request && item.body?.endsWith(marker))?.number
      if (!number) return reply(409)
    } else {
      let files
      try { files = images.map(cleanImage) } catch { return reply(400) }
      const lock = await store.setJSON(key, {pending:true}, {onlyIfNew:true})
      if (!lock.modified) return reply(409)
      if (!await reserve(store)) {
        await store.delete(key)
        return reply(429)
      }
      const discard = async () => {
        await Promise.all(names.map(name => store.delete(name)))
        await store.delete(key)
      }
      try {
        for (const [i, file] of files.entries()) await store.set(names[i], file)
      } catch {
        await discard()
        return reply(503)
      }
      const result = await github('POST', '', issue)
      if (result.status !== 201) {
        if ([400,401,403,404,422,429].includes(result.status)) await discard()
        return reply(result.status === 429 ? 429 : 502)
      }
      number = result.data?.number
    }
    if (!Number.isSafeInteger(number) || number < 1) return reply(502)
    await store.setJSON(key, {number})
    return reply(200, {number})
  } catch { return reply(503) }
}

export default async function handler(req) {
  const token = process.env.QIQIAO_ISSUES_TOKEN
  if (req.method === 'GET' && !new URL(req.url).search) return reply(200, {service:'qiqiao-feedback', ready:Boolean(token)})
  if (!token) return reply(503)
  const store = getStore({name:'receipts', consistency:'strong'})
  return submit(req, store, async (method, query, issue) => {
    const res = await fetch(issues + query, {
      method, redirect:'error', signal:AbortSignal.timeout(9000),
      headers: {Authorization:'Bearer ' + token, Accept:'application/vnd.github+json',
        'User-Agent':'Qiqiao-Feedback','Content-Type':'application/json'},
      body:JSON.stringify(issue)
    })
    return {status:res.status, data:res.ok ? await res.json() : null}
  })
}
