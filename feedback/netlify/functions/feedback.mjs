import { getStore } from '@netlify/blobs'
import jpeg from 'jpeg-js'
import { createHash } from 'node:crypto'

export const config = {
  path: '/v1/feedback',
  rateLimit: { windowSize: 60, windowLimit: 5, aggregateBy: ['ip', 'domain'] }
}
const reply = (status, data = {}) => Response.json(data, {status, headers: {'Cache-Control': 'no-store'}})
const types = ['功能异常', '体验建议', '功能需求', '其他']
const validText = (s, max) => typeof s === 'string' && s.trim() && s.length <= max && !/[\p{Cc}\p{Cf}]/u.test(s.replace(/[\n\t\r\u200d]/g,''))
const single = (s, max) => validText(s, max) && !/[\r\n\t]/.test(s)

export function reportFor(input) {
  if (!input || typeof input.id !== "string" || !types.includes(input.kind) || !single(input.title, 80) ||
      !validText(input.detail, 3000) || (input.environment !== undefined && !single(input.environment, 120)) ||
      !/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(input.id) || input.publish !== true) return null
  return {kind:input.kind,title:input.title.trim(),detail:input.detail.trim(),
    ...(input.environment ? {environment:input.environment} : {})}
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
  // Only the decoded pixels are stored, never user-supplied image metadata.
  return jpeg.encode({width,height,data}, 85).data
}

export async function submit(req, store) {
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
  const issue = reportFor(input)
  if (!issue) return reply(400)
  const images = input.images === undefined ? [] : input.images
  if (!Array.isArray(images) || images.length > 3) return reply(400)
  if (!images.length && +req.headers.get('content-length') > 24576) return reply(413)
  const hash = createHash('sha256').update(JSON.stringify([input.id, issue]))
  if (images.length) hash.update(JSON.stringify(images))
  const key = hash.digest('hex')
  // 52 bits stay exact in JavaScript and in existing Swift Int receipts.
  const number = parseInt(key.slice(0,13),16) || 1
  const path = 'reports/' + number
  const receipt = record => record?.key === key ? reply(200,{number}) : reply(409)
  try {
    const saved = await store.get(path,{type:'json'})
    if (saved) return receipt(saved)
    let files
    try { files = images.map(image => cleanImage(image).toString('base64')) }
    catch { return reply(400) }
    if (!await reserve(store)) return reply(429)
    // Atomic record, including all images. A lost response can be retried safely.
    const result = await store.setJSON(path, {
      key, number, received:new Date().toISOString(), ...issue, images:files
    }, {onlyIfNew:true})
    if (!result.modified) return receipt(await store.get(path,{type:'json'}))
    return reply(200,{number})
  } catch { return reply(503) }
}

export default async function handler(req) {
  const store = getStore({name:'inbox', consistency:'strong'})
  if (req.method === 'GET' && !new URL(req.url).search) {
    try {
      await store.get('health')
      return reply(200,{service:'qiqiao-feedback',ready:true})
    } catch { return reply(503) }
  }
  return submit(req, store)
}
