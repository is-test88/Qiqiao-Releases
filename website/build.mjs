import {marked} from 'marked'
import {readFileSync,writeFileSync,cpSync,mkdirSync} from 'node:fs'
import {join} from 'node:path'
// Run from the public release checkout only, against staged signed archives.
const dest=process.argv[2]
const readme=readFileSync('README.md','utf8')
const build=readFileSync('Store/Info.plist','utf8').match(/CFBundleVersion<\/key><string>(\d+)/)[1]
const version=readFileSync('Store/Info.plist','utf8').match(/CFBundleShortVersionString<\/key><string>([\d.]+)/)[1]
const dir='/updates/'+build+'/'
const base=dir+'Qiqiao-'+version+'-universal.'
const file=path=>readFileSync(join(dest,path),'utf8')
const sha=ext=>file(base+ext+'.sha256').slice(0,64)
const md=s=>marked.parse(s.trim()).replaceAll('<img ','<img loading="lazy" ')
const part=(a,b)=>{const i=readme.indexOf(a),j=readme.indexOf(b,i+1);if(i<0||j<0)throw Error(a);return readme.slice(i,j)}
const tools=part('<a name="tool-1"','\n---\n\n## 开始使用').split(/<a name="tool-\d" id="tool-\d"><\/a>/).slice(1)
if(tools.length!==7)throw Error('Expected seven tools')
const features=tools.map((s,i)=>{
 const image=s.match(/!\[.*?\]\(assets\/.*?\)/)[0]
 return '<section class="feature" id="tool-'+(i+1)+'"><div><b>0'+(i+1)+' / 07</b>'+md(s.replace(image,''))+'</div>'+md(image)+'</section>'
}).join('')
for(const f of ['assets','Qiqiao.mp4','Qiqiao-720p.mp4','安装说明.pdf','LICENSE','Store/Privacy.txt','Store/QiqiaoTitle-OFL.txt']){
 mkdirSync(join(dest,'Store'),{recursive:true})
 cpSync(f,join(dest,f),{recursive:true})
}
const html=`<!doctype html><html lang="zh-CN"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><title>七巧 · 七件工具，一个入口。</title>
<meta name="description" content="七巧为 Mac 带来截图取色、暂存架、窗口切换、剪贴板、菜单栏、鼠标增强和保持唤醒。支持 Apple 芯片与 Intel。">
<link rel="icon" href="/assets/tangram.png"><link rel="stylesheet" href="/style.css">
<header><a href="/" class="brand"><img src="/assets/tangram.png" alt="">七巧</a><a href="#tool-1">功能</a><a href="#install-help">安装</a><a href="#feedback">反馈</a><a class="pill" href="#download">下载</a></header>
<main><article class="hero"><b>七巧 &nbsp; / &nbsp; macOS 15+ &nbsp; · &nbsp; Apple 芯片与 Intel</b>
<h1>七件工具，一个入口。</h1><p>截图标注、暂存文件、找回剪贴板里的那句话。<br>七巧住在菜单栏，陪你从灵感到完成。</p>
<div class="actions"><a class="pill" href="${base}dmg">下载七巧 ${version} ↓</a><a href="#install-help">首次安装图解 ↗</a></div>
<small>构建 ${build} · 本地临时签名，未经 Apple 公证</small></article>
<video controls playsinline preload="none" poster="assets/pulse.jpg" aria-label="七巧短片《别停》" src="Qiqiao-720p.mp4"></video>
<aside>《别停》 · 48 秒 &nbsp; <a href="Qiqiao.mp4" download>下载高清版</a>　<a href="assets/overview.gif">动图速览</a></aside>
<nav>${md(part('[截图取色](#tool-1)','<sub>适用于'))}</nav>${features}
<section id="download"><b>七巧 ${version} · 构建 ${build}</b><h2>下载七巧</h2>
<div class="actions"><a class="pill" href="${base}dmg">下载 DMG ↓</a><a href="${base}zip">下载 ZIP</a><a href="${dir}source.zip">MIT 源代码</a><a href="/安装说明.pdf">安装说明 PDF</a></div>
<p>官网无法下载时，请试试 <a href="https://qiqiao-feedback.netlify.app${base}dmg">备用下载</a>。</p>
${md(file(dir+'release.txt').split('\n').slice(1).join('\n').split(/\n[a-f0-9]{64}/)[0]||'')}
<details><summary>SHA-256 文件校验</summary>${['dmg','zip'].map(e=>'<p><a href="'+base+e+'.sha256">'+e.toUpperCase()+'</a> <code>'+sha(e)+'</code></p>').join('')}</details></section>
<section id="install-help">${md(part('## 开始使用','## 常见问题'))}</section>
<section id="feedback">${md(part('## 常见问题','**[查看安装包').replace('<a name="install-help" id="install-help"></a>',''))}</section>
<section><details><summary>从源码构建</summary>${md(part('## 从源码构建','## 许可与隐私'))}</details>${md(readme.slice(readme.indexOf('## 许可与隐私')))}</section></main></html>`
writeFileSync(join(dest,'index.html'),html)
cpSync('website/style.css',join(dest,'style.css'))
writeFileSync(join(dest,'_headers'),"/*\n  Referrer-Policy: no-referrer\n  X-Content-Type-Options: nosniff\n  Content-Security-Policy: default-src 'self'; object-src 'none'; frame-ancestors 'none'; base-uri 'none'\n/updates/stable.json\n  Cache-Control: no-store\n")
