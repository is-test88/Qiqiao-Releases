import {getStore} from '@netlify/blobs'

export const config = {path:'/v1/images/:name'}

export async function readImage(name, store) {
  const match = /^([a-f0-9]{64})-([0-2])\.jpg$/.exec(name)
  if (!match) return new Response(null, {status:404})
  const receipt = await store.get(match[1], {type:'json'})
  if (!receipt?.number) return new Response(null, {status:404})
  const data = await store.get(name, {type:'arrayBuffer'})
  if (!data) return new Response(null, {status:404})
  return new Response(data, {headers:{
    'Content-Type':'image/jpeg', 'X-Content-Type-Options':'nosniff',
    'Cache-Control':'public, max-age=300', 'X-Robots-Tag':'noindex, noarchive'
  }})
}

export default async function handler(req, context) {
  if (!['GET','HEAD'].includes(req.method)) return new Response(null, {status:405})
  return readImage(context.params.name, getStore({name:'receipts', consistency:'strong'}))
}
