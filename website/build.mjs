import {readFileSync,readdirSync,writeFileSync,cpSync,mkdirSync} from 'node:fs'
import {join} from 'node:path'
import {readCurrent, verifyDownloadPage} from './stage-updates.mjs'

// Reject wrong-case or missing README paths even on case-insensitive macOS filesystems.
function exactPathExists(rel) {
 if (!rel || rel.startsWith('/')) return false
 let cur = '.'
 for (const part of rel.split('/')) {
  if (!part || part === '.' || part === '..') return false
  const target = part.normalize('NFC')
  let entries
  try { entries = readdirSync(cur) } catch { return false }
  const actual = entries.find(name => name.normalize('NFC') === target)
  if (!actual) return false
  cur = join(cur, actual)
 }
 return true
}
function verifyReadmeLinks() {
 if (!exactPathExists('README.md')) throw Error('Broken or wrong-case README path: README.md')
 const text = readFileSync('README.md', 'utf8')
 const pattern = /\]\(([^)#?]+)(?:\?[^)#]*)?(?:#[^)]*)?\)/g
 for (const [i, line] of text.split(/\r?\n/).entries()) {
  for (const match of line.matchAll(pattern)) {
   const target = match[1]
   if (/^(?:https?:\/\/|mailto:)/.test(target)) continue
   if (!exactPathExists(target)) throw Error(`Broken or wrong-case README path: L${i + 1} ${target}`)
  }
 }
}
verifyReadmeLinks()

// Run against the public release checkout. No markdown input or build dependencies.
const dest=process.argv[2]
const info=readFileSync('Store/Info.plist','utf8')
const build=info.match(/CFBundleVersion<\/key><string>(\d+)/)[1]
const version=info.match(/CFBundleShortVersionString<\/key><string>([\d.]+)/)[1]
const dir='/updates/'+build+'/'
const base=dir+'Qiqiao-'+version+'-universal.'
const archives=readCurrent(join(dest,'updates'),{version,build})
const {zip:{digest:zip},dmg:{digest:dmg}}=archives
for(const f of ['assets','Qiqiao.mp4','Qiqiao-720p.mp4','安装说明.pdf','LICENSE','Store/Privacy.txt','Store/QiqiaoTitle-OFL.txt','Store/QiqiaoTitle.otf']){
 mkdirSync(join(dest,'Store'),{recursive:true})
 cpSync(f,join(dest,f),{recursive:true})
}
const tools=[
 {title:'截图取色', slogan:'一框，一指。', key:'⌥ A',
  description:'框住想分享的画面，画个箭头，回车就能复制。', extra:'准备好就点「现在截」，不用等倒计时结束。还可以提取文字、吸取颜色。长截图从页面中间开始也可以，向上、向下滚动，七巧自动拼接，点「复制」就能粘贴整张长图。',
  gif:'capture', png:'capture-region', icon:'M3 8V3h5m8 0h5v5M3 16v5h5m8 0h5v-5M8 12h8m-4-4v8'},
 {title:'暂存架', slogan:'晃一晃，一次拖走。', key:'轻晃指针',
  description:'海报在下载目录，路线图在桌面？拖着文件轻晃指针，把它们放到同一个架子上。', extra:'写好邮件，两份附件一起拖进去。要把文件名贴进正文？选中文件，点「复制名称清单」。清空架子不会删除原文件。',
  gif:'shelf', png:'shelf-floating', icon:'M2 8l10-5 10 5-10 5zM2 12l10 5 10-5M2 16l10 5 10-5'},
 {title:'窗口切换', slogan:'就这扇。', key:'⌥ Tab',
  description:'同一个应用开了五扇窗口？按住 ⌥，轻点 Tab，看到想去的那一扇就松手。', extra:'直接输入标题可以搜索窗口。临时改了主意，按 Esc 就能留在原处。',
  gif:'window', png:'window-preview', icon:'M2 4h16v12H2zM6 20h16V8M2 8h16'},
 {title:'剪贴板', slogan:'刚才那句，还在。', key:'⇧ ⌘ V',
  description:'后来又复制了网址和色值？按下快捷键，双击卡片，把之前那句话贴回来。', extra:'上下滚动鼠标滚轮即可左右浏览，按空格预览。右键卡片可选「粘贴」或「粘贴为文本」。按 ⇧⌘C 选好顺序，点「开始连续粘贴」。每按一次 ⌘V 粘贴一条，浮窗显示进度。',
  gif:'paste', png:'clipboard-cards', icon:'M8 5H4v16h16V5h-4M8 3h8v4H8zM8 12h8m-8 4h5'},
 {title:'菜单栏', slogan:'不常点的，先收起来。', key:'⌥ 点按',
  description:'把音乐图标拖进「收起」。想找回来，按住 ⌥，点一下菜单栏里的七巧。', extra:'拖动时看插入线，放错位置可以撤销。把七巧放在「始终显示」最左边，展开的图标就会整齐排在它左侧。在 macOS 27 上，七巧会核对常显图标的顺序。设好自动收起时间，鼠标停在菜单栏也会按时收起。',
  gif:'bar', png:'bar-glass', icon:'M2 6h20v12H2zM6 11v2m4-2v2m5-1h3'},
 {title:'鼠标增强', slogan:'滚轮反向，触控板照旧。', key:'试滚 10 秒',
  description:'鼠标和触控板，各有各的习惯。单独调整滚轮方向，触控板保持原样。', extra:'点「试滚 10 秒」试试手感。不同应用里，还能分别调整滚动平滑度。',
  gif:'mouse', png:'mouse-scroll', icon:'M5 10a7 7 0 0 1 14 0v4a7 7 0 0 1-14 0zM12 7v4'},
 {title:'保持唤醒', slogan:'屏幕休息，任务继续。', key:'右键点按',
  description:'测试还在跑，人可以先离开。选「允许息屏」，再选 15 分钟，开始前就能看到结束时间，到点自动恢复。', extra:'右键点菜单栏里的七巧即可选择时长。用 MacBook 时，请保持屏幕掀开。',
  gif:'awake', png:'awake-menu', icon:'M3 6h14v8a5 5 0 0 1-5 5H8a5 5 0 0 1-5-5zM17 8h2a3 3 0 0 1 0 6h-2M7 2v1m5-1v1'}
]
const facets=[
 ['222,196 380,38 380,196',331,148,'#ffb32d','#f14903'],
 ['390,38 470,118 390,196',417,117,'#ffda60','#ff7616'],
 ['112,318 216,214 270,268 220,318',202,279,'#ffae42','#e0380b'],
 ['224,206 330,206 277,260',277,226,'#ffdda0','#ff7b16'],
 ['283,268 380,208 380,315 330,364',346,284,'#ff912c','#d93100'],
 ['227,326 276,276 323,370 275,419',274,351,'#ffe07c','#ff6a0b'],
 ['102,326 211,326 157,381 48,381',129,352,'#ffc555','#ff550a']
]
// Each region has its own hit area, label, gradient, preview metadata and keyboard link.
const bird=facets.map(([points,x,y,a,b],i)=>`<a href="#tool-${i+1}" aria-label="${tools[i].title}" data-part="${i}" data-title="${tools[i].title}" data-slogan="${tools[i].slogan}" data-key="${tools[i].key}" data-preview="assets/${tools[i].png}-thumb.jpg">
<linearGradient id="g${i}" x1="0" x2=".36" y2="1"><stop stop-color="${a}"/><stop offset="1" stop-color="${b}"/></linearGradient>
<polygon points="${points}" fill="url(#g${i})"/><path transform="translate(${x-12} ${y-12})" d="${tools[i].icon}"/></a>`).join('')
const birdpreviews=tools.map(({title,png},i)=>`<img data-bp-img="${i}" src="assets/${png}-thumb.jpg" alt="${title}" loading="eager" decoding="async">`).join('')
const minibird=facets.map(([points],i)=>`<a href="#tool-${i+1}" aria-label="${tools[i].title}" data-mini-part="${i}"><polygon points="${points}"/></a>`).join('')
const icon=i=>`<svg viewBox="0 0 24 24" aria-hidden="true"><path d="${tools[i].icon}"/></svg>`
const controls=tools.map(({title},i)=>`<a href="#tool-${i+1}" data-select="${i}">${icon(i)}<span>${title}</span></a>`).join('')
const dots=tools.map(({title},i)=>`<button type="button" data-dot="${i}" aria-label="切换到${title}"></button>`).join('')
// Keep video & fallback GIF paths pinned across app releases.
const releases='https://gitee.com/fantasy0114/Qiqiao-Releases/releases/download/'
const media=releases+'v1.0.0-309/'
const captureUpdate='在七巧主窗口按 ⌘K 搜索「连续截图」。每截一张按回车收下，按 Esc 取消当前这张。切换应用后按 ⌥A 继续，点「完成」调整顺序。可以一起拖出、拼成长图、导出 PDF 或保存压缩副本。'
const panels=tools.map(({title,slogan,key,description,extra,gif,png},i)=>`
<article id="tool-${i+1}" class="panel">
 <div class="copy"><div class="eyebrow">0${i+1} / 07 <span>${title}</span></div>
 <h3>${slogan}</h3><p>${description}</p><div class="meta"><kbd>${key}</kbd><a href="assets/${png}.png" data-lightbox="${title} · 界面原图">查看界面原图 ↗</a></div>
 <details><summary>更多用法</summary><p>${extra}</p>${i===0?`<p>${captureUpdate}</p>`:''}</details></div>
 <figure class="stage-media"><video muted loop playsinline preload="none" width="800" height="450" poster="assets/${gif}-poster.jpg" data-src="assets/${gif}.mp4" data-backup="${media}${gif}.gif" data-local-gif="assets/${gif}.gif" aria-label="${title}操作演示"></video><div class="media-bar"><button type="button" data-media-toggle aria-label="暂停或播放演示">播放</button><button type="button" data-media-replay aria-label="重播演示">重播 ↺</button></div></figure>
</article>`).join('')
const release=releases+'v'+version+'-'+build+'/'
const standalone=process.argv.includes('--standalone')
const domestic=standalone ? base : release+'Qiqiao-'+version+'-universal.'
const github='https://github.com/is-test88/Qiqiao-Releases'
const gitee='https://gitee.com/fantasy0114/Qiqiao-Releases'
const line=standalone ? '' : ' · 主线路 Gitee'
const mirror=standalone ? '' : `<div class="domestic"><strong>备用线路</strong><a href="${base}dmg" data-dl="dmg">DMG ↓</a><a href="${base}zip" data-dl="zip">ZIP ↓</a></div>`
const values={version,build,base,dir,domestic,media,github,gitee,bird,birdpreviews,minibird,controls,dots,panels,dmg,zip,line,mirror}
const html=readFileSync('website/index.html','utf8').replace(/\{\{(\w+)\}\}/g,(_,k)=>{
 if(!(k in values))throw Error(k)
 return values[k]
})
verifyDownloadPage(html,build,archives)
writeFileSync(join(dest,'index.html'),html)
for(const f of ['style.css','site.js','_headers','_redirects'])cpSync('website/'+f,join(dest,f))
