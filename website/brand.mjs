import assert from 'node:assert/strict'
import {createHash} from 'node:crypto'
import {readFileSync} from 'node:fs'
import {join} from 'node:path'
import {fileURLToPath} from 'node:url'

// Keep the approved identity independent of release numbers and feature notes.
const headline = '七巧｜一个就够了。'
const title = headline + 'Mac 效率工具七合一'
const actions = '截长图、搜剪贴板、切窗口、暂存文件，整理菜单栏、调鼠标滚轮、保持唤醒。'
const coverSHA256 = '89c61420ab7394cd56093f0328959ae61862f373013fb95d3476f9f649428ed7'

export function verifyWebsite(html, cover) {
  const intro = html.match(/<section class="hero">([\s\S]*?)<\/section>/)?.[1] ?? ''
  const text = intro.replace(/<[^>]*>/g, '').replace(/\s/g, '')
  assert(text.startsWith('七巧·Mac效率工具七合一一个就够了。' + actions), '官网首屏与定稿不一致')
  assert(html.includes('<title>' + title + '</title>') &&
    html.includes('property="og:title" content="' + title + '"') &&
    /property="og:image" content="https:\/\/qiqiao-azx\.pages\.dev\/assets\/seven-tools\.png"/.test(html),
    '官网或分享标题、图片地址与定稿不一致')
  assert.equal(createHash('sha256').update(cover).digest('hex'), coverSHA256, '分享图与定稿不一致')
}

export function verifyReadme(text) {
  assert.equal(text.match(/^# (.+)$/m)?.[1], headline, 'README 标题与定稿不一致')
  assert.match(text, /^\[!\[七巧 · Mac 效率工具七合一。一个就够了。.*?\]\([Aa]ssets\/seven-tools\.png\)/)
  assert(text.includes('七巧把七件常用的 Mac 工具放进一个菜单栏图标'), 'README 缺少七合一介绍')
  assert.deepEqual([...text.matchAll(/^## (.+)$/gm)].slice(0, 7).map(([, name]) => name),
    ['截图取色', '暂存架', '窗口切换', '剪贴板', '菜单栏', '鼠标增强', '保持唤醒'], 'README 七件工具介绍不完整')
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  verifyReadme(readFileSync('README.md', 'utf8'))
  verifyWebsite(readFileSync('website/index.html', 'utf8'), readFileSync(join(process.argv[2] ?? 'assets', 'seven-tools.png')))
}
