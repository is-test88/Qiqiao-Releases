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
 {title:'截图', task:'标注、遮挡和取色', key:'⌥ A',
  description:'框选画面后可画箭头、添加文字或遮挡敏感内容。按回车复制。', extra:'在七巧主窗口按 ⌘K 搜索「连续截图」。每截一张按回车收下，按 Esc 取消当前这张。切换应用后按 ⌥A 继续，点「完成」调整顺序。',
  gif:'capture', png:'capture-region', icon:'M3 8V3h5m8 0h5v5M3 16v5h5m8 0h5v-5M8 12h8m-4-4v8'},
 {title:'暂存架', task:'一起拖出多份文件', key:'拖动时轻晃指针',
  description:'把不同文件夹里的文件放到同一个暂存架，再一起拖进邮件。', extra:'选中文件后可复制文件名清单。清空暂存架会保留原文件。',
  gif:'shelf', png:'shelf-floating', icon:'M2 8l10-5 10 5-10 5zM2 12l10 5 10-5M2 16l10 5 10-5'},
 {title:'窗口切换', task:'按标题查找窗口', key:'⌥ Tab',
  description:'按住 ⌥ 连按 Tab，选中目标窗口后松开。按 Esc 取消。', extra:'切换时直接输入标题，就能筛选同一应用的多个窗口。',
  gif:'window', png:'window-preview', icon:'M2 4h16v12H2zM6 20h16V8M2 8h16'},
 {title:'剪贴板', task:'查找和粘贴历史记录', key:'⇧ ⌘ V',
  description:'滚动浏览记录，按空格预览，双击粘贴。也可搜索图片里的文字。', extra:'按 ⇧⌘C 依次选择多条记录，开始连续粘贴。在目标应用里每按一次 ⌘V 粘贴一条。',
  gif:'paste', png:'clipboard-cards', icon:'M8 5H4v16h16V5h-4M8 3h8v4H8zM8 12h8m-8 4h5'},
 {title:'菜单栏', task:'收起不常用的图标', key:'⌥ 点按七巧图标',
  description:'将图标拖入「收起」组，需要时用快捷操作展开。', extra:'拖动可调整顺序，放错位置可撤销。还可以设置自动收起时间。',
  gif:'bar', png:'bar-glass', icon:'M2 6h20v12H2zM6 11v2m4-2v2m5-1h3'},
 {title:'鼠标增强', task:'调整滚轮方向和速度', key:'试滚 10 秒',
  description:'单独设置鼠标滚轮，保留触控板的滚动方向。', extra:'可以为不同应用分别调整滚动平滑度。',
  gif:'mouse', png:'mouse-scroll', icon:'M5 10a7 7 0 0 1 14 0v4a7 7 0 0 1-14 0zM12 7v4'},
 {title:'保持唤醒', task:'定时阻止 Mac 休眠', key:'右键点按七巧图标',
  description:'选择时长，到点自动恢复。需要让屏幕休息时可允许息屏。', extra:'开始前可以查看结束时间。使用 MacBook 时请保持屏幕打开。',
  gif:'awake', png:'awake-menu', icon:'M3 6h14v8a5 5 0 0 1-5 5H8a5 5 0 0 1-5-5zM17 8h2a3 3 0 0 1 0 6h-2M7 2v1m5-1v1'}
]
const facets=[
 ['222,196 380,38 380,196',331,148,'#ff893f'],
 ['390,38 470,118 390,196',417,117,'#ffbf55'],
 ['112,318 216,214 270,268 220,318',202,279,'#f0782e'],
 ['224,206 330,206 277,260',277,226,'#ffbe75'],
 ['283,268 380,208 380,315 330,364',346,284,'#f97126'],
 ['227,326 276,276 323,370 275,419',274,351,'#ffa53f'],
 ['102,326 211,326 157,381 48,381',129,352,'#ffac58']
]
// Each piece and its corresponding tool link share a stable, bookmarkable target.
const bird=facets.map(([points,x,y,color],i)=>`<a href="#tool-${i+1}" aria-label="${tools[i].title}" data-part="${i}" data-key="${tools[i].key}">
<polygon points="${points}" fill="${color}"/><path transform="translate(${x-12} ${y-12})" d="${tools[i].icon}"/></a>`).join('')
const birdpreviews=tools.map(({title,png},i)=>`<img data-bp-img="${i}" src="assets/${png}-thumb.jpg" alt="${title}" loading="eager" decoding="async">`).join('')
const controls=tools.map(({title},i)=>`<a href="#tool-${i+1}" data-select="${i}">${title}</a>`).join('')
// Keep video & fallback GIF paths pinned across app releases.
const releases='https://gitee.com/fantasy0114/Qiqiao-Releases/releases/download/'
const media=releases+'v1.0.0-309/'
const panels=tools.map(({title,task,key,description,extra,gif,png},i)=>`
<article id="tool-${i+1}" class="panel" aria-label="${title}">
 <div class="copy">
 <h3>${task}</h3><p>${description}</p>
 <div class="meta"><span>${key}</span><a href="assets/${png}.png" data-lightbox="${title}界面">查看原图</a></div>
 <details><summary>更多用法</summary><p>${extra}</p></details></div>
 <figure class="stage-media"><video muted loop playsinline preload="none" width="800" height="450" poster="assets/${gif}-poster.jpg" data-src="assets/${gif}.mp4" data-backup="${media}${gif}.gif" data-local-gif="assets/${gif}.gif" aria-label="${title}操作演示"></video><div class="media-bar"><button type="button" data-media-toggle>播放演示</button><button type="button" data-media-replay>重播</button></div></figure>
</article>`).join('')
const release=releases+'v'+version+'-'+build+'/'
const standalone=process.argv.includes('--standalone')
const domestic=standalone ? base : release+'Qiqiao-'+version+'-universal.'
const github='https://github.com/is-test88/Qiqiao-Releases'
const gitee='https://gitee.com/fantasy0114/Qiqiao-Releases'
// Do not rely on post-render text or class names to remove a missing mirror.
const line=standalone ? '' : '<span>主线路为 Gitee</span>'
const mirror=standalone ? '' : `<div class="domestic"><span>官网备用下载</span><a href="${base}dmg" data-dl="dmg">DMG</a><a href="${base}zip" data-dl="zip">ZIP</a></div>`
const values={version,build,base,dir,domestic,media,github,gitee,bird,birdpreviews,controls,panels,dmg,zip,line,mirror}
const html=readFileSync('website/index.html','utf8').replace(/\{\{(\w+)\}\}/g,(_,k)=>{
 if(!(k in values))throw Error(k)
 return values[k]
})
verifyDownloadPage(html,build,archives)
writeFileSync(join(dest,'index.html'),html)
for(const f of ['style.css','site.js','_headers','_redirects'])cpSync('website/'+f,join(dest,f))
