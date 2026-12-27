const all=s=>Array.from(document.querySelectorAll(s))
const qs=s=>document.querySelector(s)

/* 1. Sticky Header */
const header=qs('.site-header')
const syncHeader=()=>{if(header)header.dataset.scrolled=window.scrollY>12?'true':'false'}
syncHeader()
window.addEventListener('scroll',syncHeader,{passive:true})

/* Theme */
const themeBtn=qs('[data-theme-toggle]')
const themeMeta=qs('meta[name="theme-color"]')
function applyTheme(theme){
 const light=theme==='light'
 document.documentElement.dataset.theme=light?'light':'dark'
 if(themeMeta)themeMeta.content=light?'#faf7f2':'#0b0c11'
 if(themeBtn){
  themeBtn.querySelector('.theme-icon').textContent=light?'☾':'☀'
  const name=light?'深色':'浅色'
  themeBtn.querySelector('.theme-label').textContent=name
  themeBtn.title='切换到'+name+'外观'
  themeBtn.setAttribute('aria-label',themeBtn.title)
 }
 try{localStorage.setItem('qiqiao-theme',light?'light':'dark')}catch{}
}
try{
 const saved=localStorage.getItem('qiqiao-theme')
 if(saved==='light'||saved==='dark')applyTheme(saved)
}catch{}
if(themeBtn){
 themeBtn.addEventListener('click',()=>{
  applyTheme(document.documentElement.dataset.theme==='light'?'dark':'light')
 })
}

/* Feature links and trial controls share one URL. Old #tool-n bookmarks still work. */
const panels=all('.panel')
const tabs=all('[data-select]')
const pgTabs=all('[data-pg]')
const pgPanes=all('[data-pg-pane]')
const area=qs('#features')
const reducedMotion=window.matchMedia('(prefers-reduced-motion: reduce)')
let current=0

function remember(anchor,changes){
 const url=new URL(location.href)
 for(const [key,value] of Object.entries(changes)){
  if(value===null)url.searchParams.delete(key)
  else url.searchParams.set(key,value)
 }
 url.hash=anchor
 if(url.href!==location.href)history.replaceState(history.state,'',url)
}

function playDemo(video){
 video.muted=true
 video.play().catch(()=>{
  const btn=video.closest('.panel')?.querySelector('[data-media-toggle]')
  if(btn)btn.textContent='播放演示'
 })
}

function mountMedia(panel){
 const video=panel.querySelector('video')
 if(!video)return
 video.muted=true
 video.defaultMuted=true
 video.loop=true
 video.playsInline=true
 const toggle=panel.querySelector('[data-media-toggle]')
 const replay=panel.querySelector('[data-media-replay]')
 if(!video.dataset.bound){
  video.dataset.bound='1'
  video.addEventListener('play',()=>{if(toggle)toggle.textContent='暂停演示'})
  video.addEventListener('pause',()=>{if(toggle)toggle.textContent='播放演示'})
  video.addEventListener('error',()=>{
   const img=document.createElement('img')
   img.width=800
   img.height=450
   img.alt=video.getAttribute('aria-label')||''
   img.src=reducedMotion.matches?video.poster:(video.dataset.localGif||video.dataset.backup||video.poster)
   img.addEventListener('error',()=>{
    if(!reducedMotion.matches&&video.dataset.backup&&img.src!==video.dataset.backup)img.src=video.dataset.backup
   },{once:true})
   video.replaceWith(img)
   const bar=panel.querySelector('.media-bar')
   if(bar)bar.hidden=true
  },{once:true})
  if(toggle){
   toggle.addEventListener('click',()=>{
    if(video.paused){playDemo(video)}
    else{video.pause()}
   })
  }
  if(replay){
   replay.addEventListener('click',()=>{
    video.currentTime=0
    playDemo(video)
   })
  }
 }
 if(!video.getAttribute('src')&&video.dataset.src){
  video.preload=reducedMotion.matches?'none':'auto'
  video.src=video.dataset.src
  video.load()
 }
}

function show(i){
 current=(i+panels.length)%panels.length
 panels.forEach((panel,n)=>{
  const active=n===current
  const video=panel.querySelector('video')
  panel.hidden=!active
  if(active){
   tabs[n].setAttribute('aria-current','true')
   if(video&&!video.dataset.bound){
    mountMedia(panel)
    if(!reducedMotion.matches)playDemo(video)
   }else if(video?.dataset.resume){
    delete video.dataset.resume
    if(!reducedMotion.matches)playDemo(video)
   }
  }else{
   tabs[n].removeAttribute('aria-current')
   if(video&&!video.paused){
    video.dataset.resume='1'
    video.pause()
   }
  }
 })
}

function select(i,scroll){
 show(i)
 remember(panels[current].id,{tool:current+1})
 if(scroll)area.scrollIntoView({block:'start'})
}

const preview=qs('.bird-preview')
const bpImgs=all('[data-bp-img]')
const bpTitle=qs('.bp-title')
const bpKey=qs('.bp-key')
all('[data-part]').forEach((piece,i)=>{
 const enter=()=>{
  bpImgs.forEach((img,idx)=>{img.dataset.active=String(idx===i)})
  bpTitle.textContent=tabs[i].textContent
  bpKey.textContent=piece.dataset.key
  preview.dataset.visible='true'
 }
 const leave=()=>{preview.dataset.visible='false'}
 piece.addEventListener('mouseenter',enter)
 piece.addEventListener('focus',enter)
 piece.addEventListener('mouseleave',leave)
 piece.addEventListener('blur',leave)
 piece.addEventListener('click',e=>{
  if(e.metaKey||e.ctrlKey||e.shiftKey||e.altKey)return
  e.preventDefault()
  leave()
  select(i,true)
  tabs[i].focus({preventScroll:true})
 })
})

// Keep navigation within the focused group. Arrow keys outside it belong to the page.
function bindChoices(items,choose){
 items.forEach((item,i)=>{
  item.addEventListener('click',e=>{
   if(item.hasAttribute('href')&&(e.metaKey||e.ctrlKey||e.shiftKey||e.altKey))return
   e.preventDefault()
   choose(i)
  })
  item.addEventListener('keydown',e=>{
   if(e.metaKey||e.ctrlKey||e.shiftKey||e.altKey||e.isComposing)return
   const next={ArrowLeft:i-1,ArrowRight:i+1,Home:0,End:items.length-1}[e.key]
   if(typeof next!=='number')return
   e.preventDefault()
   const index=(next+items.length)%items.length
   choose(index)
   items[index].focus()
  })
 })
}
bindChoices(tabs,i=>select(i,false))

/* Touch swipe on panels */
let touchStart
const stage=qs('.panels')
if(stage){
 stage.addEventListener('touchstart',e=>touchStart=e.touches.length===1?e.touches[0]:null,{passive:true})
 stage.addEventListener('touchend',e=>{
  if(!touchStart)return
  const dx=e.changedTouches[0].clientX-touchStart.clientX
  const dy=e.changedTouches[0].clientY-touchStart.clientY
  if(Math.abs(dx)>55&&Math.abs(dx)>Math.abs(dy)*2)select(current+(dx<0?1:-1),false)
  touchStart=null
 },{passive:true})
}

function showTrial(id){
 const selected=pgTabs.find(tab=>tab.dataset.pg===id)??pgTabs[0]
 pgTabs.forEach(tab=>{
  tab.tabIndex=tab===selected?0:-1
  tab.setAttribute('aria-selected',String(tab===selected))
 })
 pgPanes.forEach(p=>p.hidden=p.dataset.pgPane!==selected.dataset.pg)
}
bindChoices(pgTabs,i=>{
 const demo=pgTabs[i].dataset.pg
 showTrial(demo)
 remember('playground',{demo,tool:current+1})
})

/* Menu bar trial */
const macScreen=qs('.mac-screen')
const barToggle=qs('[data-bar-toggle]')
const barPeek=qs('[data-bar-peek]')
const barStrip=qs('[data-bar-strip]')
const barNote=qs('[data-bar-note]')
if(macScreen&&barToggle&&barStrip&&barPeek){
 const setBar=(clean,expanded)=>{
  macScreen.dataset.barState=clean?'clean':'messy'
  barToggle.textContent=clean?'恢复图标':'收起图标'
  barStrip.hidden=!expanded
  barPeek.setAttribute('aria-expanded',String(expanded))
  barPeek.title=expanded?'关闭浮条':'查看收起的图标'
  barPeek.setAttribute('aria-label',barPeek.title)
  barNote.textContent=clean&&!expanded?'点按七巧图标查看收起的图标':''
 }
 barToggle.addEventListener('click',()=>setBar(macScreen.dataset.barState!=='clean',false))
 barPeek.addEventListener('click',()=>setBar(true,barStrip.hidden))
}

/* Shelf trial. The sample files stay on the page. */
const desk=qs('[data-shelf-desk]')
const tray=qs('[data-tray]')
const trayItems=qs('[data-tray-items]')
const traySend=qs('[data-tray-send]')
const summon=qs('[data-shelf-summon]')
const mailStatus=qs('[data-mail-status]')
const collected=new Set()
const attached=new Set()

function renderTray(){
 trayItems.replaceChildren()
 traySend.hidden=!collected.size
 if(!collected.size){
  const empty=document.createElement('span')
  empty.className='tray-empty'
  empty.textContent='把文件拖到这里'
  trayItems.appendChild(empty)
 }
 for(const name of collected){
  const row=document.createElement('span')
  row.textContent=name
  trayItems.appendChild(row)
 }
}

function showTray(visible){
 tray.hidden=!visible
 summon.disabled=visible
}

function collectFile(el){
 const name=el.dataset.file
 if(!name||el.disabled)return
 const focused=document.activeElement===el
 collected.add(name)
 el.disabled=true
 showTray(true)
 renderTray()
 if(focused)(all('.desk-file').find(f=>!f.disabled)??traySend).focus({preventScroll:true})
}

if(desk&&tray){
 const reset=qs('[data-shelf-reset]')
 summon.addEventListener('click',()=>{
  showTray(true)
  all('.desk-file').find(f=>!f.disabled)?.focus({preventScroll:true})
 })
 reset.addEventListener('click',()=>{
  collected.clear()
  attached.clear()
  all('.desk-file').forEach(f=>f.disabled=false)
  showTray(false)
  mailStatus.textContent=''
  renderTray()
 })
 traySend.addEventListener('click',()=>{
  if(!collected.size)return
  for(const name of collected)attached.add(name)
  collected.clear()
  renderTray()
  showTray(false)
  mailStatus.textContent=Array.from(attached).join('、')
  const next=all('.desk-file').find(f=>!f.disabled)
  summon.disabled=!next
  ;(next??reset).focus({preventScroll:true})
 })

 all('.desk-file').forEach(file=>{
  // A pointer drag is often followed by a click. Only a click or a drop inside
  // the highlighted target can add a file, never a cancellation or a missed drop.
  let dragged=false
  file.addEventListener('click',e=>{
   if(!dragged||e.detail===0)collectFile(file)
  })
  file.addEventListener('pointerdown',e=>{
   if(!e.isPrimary||e.button!==0||file.disabled)return
   dragged=false
   file.setPointerCapture(e.pointerId)
   const rect=desk.getBoundingClientRect()
   const ghost=document.createElement('div')
   ghost.className='drag-ghost'
   ghost.textContent=file.dataset.file
   const inside=ev=>{
    if(tray.hidden)return false
    const tr=tray.getBoundingClientRect()
    return ev.clientX>=tr.left&&ev.clientX<=tr.right&&ev.clientY>=tr.top&&ev.clientY<=tr.bottom
   }
   let lastX=e.clientX,dir=0,flips=0,moved=0,flipTime=Date.now()
   const onMove=ev=>{
    if(ev.pointerId!==e.pointerId)return
    if(!dragged){
     if(Math.hypot(ev.clientX-e.clientX,ev.clientY-e.clientY)<5)return
     dragged=true
     file.dataset.dragging='true'
     desk.appendChild(ghost)
    }
    ghost.style.left=(ev.clientX-rect.left)+'px'
    ghost.style.top=(ev.clientY-rect.top)+'px'
    const dx=ev.clientX-lastX
    if(Math.abs(dx)>8){
     const nextDir=Math.sign(dx)
     moved+=Math.abs(dx)
     if(dir!==0&&nextDir!==dir){
      const now=Date.now()
      flips=now-flipTime<800?flips+1:1
      flipTime=now
      if(flips>=2&&moved>32&&tray.hidden)showTray(true)
     }
     dir=nextDir
     lastX=ev.clientX
    }
    tray.dataset.hot=String(inside(ev))
   }
   const end=ev=>{
    if(ev.pointerId!==e.pointerId)return
    file.removeEventListener('pointermove',onMove)
    file.removeEventListener('pointerup',end)
    file.removeEventListener('pointercancel',end)
    file.removeEventListener('lostpointercapture',end)
    delete file.dataset.dragging
    delete tray.dataset.hot
    ghost.remove()
    if(ev.type!=='pointerup')dragged=true
    else if(dragged&&inside(ev))collectFile(file)
   }
   file.addEventListener('pointermove',onMove)
   file.addEventListener('pointerup',end)
   file.addEventListener('pointercancel',end)
   file.addEventListener('lostpointercapture',end)
  })
 })
}

/* Scroll trial */
const ruler=qs('[data-ruler]')
const rulerTrack=qs('[data-ruler-track]')
const modes=all('[data-scroll-mode]')
const feels=all('[data-feel]')
const feelGroup=qs('[data-feels]')
const revBox=qs('[data-scroll-reverse]')
const damping={soft:.08,standard:.15,snappy:.28}
let mode='smooth',feel='standard'

function setWheel(nextMode,nextFeel,reverse){
 mode=nextMode==='step'?'step':'smooth'
 feel=feels.some(b=>b.dataset.feel===nextFeel)?nextFeel:'standard'
 revBox.checked=reverse
 modes.forEach(b=>b.setAttribute('aria-pressed',String(b.dataset.scrollMode===mode)))
 feels.forEach(b=>b.setAttribute('aria-pressed',String(b.dataset.feel===feel)))
 feelGroup.hidden=mode!=='smooth'
}

function saveWheel(nextMode,nextFeel){
 setWheel(nextMode,nextFeel,revBox.checked)
 remember('playground',{demo:'mouse',tool:current+1,scroll:mode,feel,reverse:revBox.checked?'1':'0'})
}

function follow(){
 const url=new URL(location.href)
 const params=url.searchParams
 const anchor=panels.findIndex(p=>'#'+p.id===url.hash)
 const chosen=panels.findIndex(p=>p.id==='tool-'+params.get('tool'))
 show(anchor>=0?anchor:Math.max(chosen,0))
 showTrial(params.get('demo'))
 setWheel(params.get('scroll'),params.get('feel'),params.get('reverse')!=='0')
 if(anchor>=0){
  remember(url.hash,{tool:current+1})
  area.scrollIntoView({block:'start'})
 }
 if(url.hash==='#feedback')qs('#feedback').open=true
}
follow()
window.addEventListener('hashchange',follow)
window.addEventListener('popstate',follow)

if(ruler&&rulerTrack){
 const scenes=['项目计划','会议记录','设计草图','标注截图','调研笔记','交付清单']
 const rowH=46,totalRows=36,loopH=rowH*18
 for(let i=0;i<totalRows;i++){
  const row=document.createElement('div')
  row.className='ruler-row'
  row.textContent=scenes[i%scenes.length]+' '+(1+i%18)
  rulerTrack.appendChild(row)
 }
 let pos=loopH/2,target=pos,raf=0
 function draw(){
  const wrapped=((pos%loopH)+loopH)%loopH
  rulerTrack.style.transform='translate3d(0,'+(-wrapped)+'px,0)'
 }
 function tick(){
  const diff=target-pos
  if(Math.abs(diff)<.25){pos=target;draw();raf=0;return}
  pos+=diff*damping[feel]
  draw()
  raf=requestAnimationFrame(tick)
 }
 function pushDelta(raw){
  const signed=revBox.checked?-raw:raw
  if(mode==='step'){
   const step=Math.sign(signed)*rowH
   target+=step
   pos=target
   draw()
  }else{
   target+=signed*1.15
   if(!raf)raf=requestAnimationFrame(tick)
  }
 }
 draw()

 ruler.addEventListener('keydown',e=>{
  if(e.metaKey||e.ctrlKey||e.altKey||e.isComposing||!['ArrowUp','ArrowDown'].includes(e.key))return
  e.preventDefault()
  pushDelta(e.key==='ArrowUp'?-rowH:rowH)
 })
 ruler.addEventListener('wheel',e=>{
  if(e.ctrlKey||!e.deltaY)return
  e.preventDefault()
  const delta=Math.abs(e.deltaY)<20?Math.sign(e.deltaY)*48:e.deltaY
  pushDelta(delta)
 },{passive:false})

 let dragY=null
 ruler.addEventListener('pointerdown',e=>{dragY=e.clientY;ruler.setPointerCapture(e.pointerId)})
 ruler.addEventListener('pointermove',e=>{
  if(dragY===null)return
  const dy=dragY-e.clientY
  dragY=e.clientY
  pushDelta(dy*1.4)
 })
 ruler.addEventListener('pointerup',()=>{dragY=null})
 ruler.addEventListener('pointercancel',()=>{dragY=null})

 modes.forEach(b=>b.addEventListener('click',()=>saveWheel(b.dataset.scrollMode,feel)))
 feels.forEach(b=>b.addEventListener('click',()=>saveWheel(mode,b.dataset.feel)))
 revBox.addEventListener('change',()=>saveWheel(mode,feel))
}

/* One modal at a time. Keep native links as the fallback. */
function openDialog(e,dialog){
 if(!dialog.showModal||e.metaKey||e.ctrlKey||e.shiftKey||e.altKey)return false
 e.preventDefault()
 if(qs('dialog[open]'))return false
 const opener=e.currentTarget
 closeDownload()
 dialog.showModal()
 // A pointer click in Safari need not focus the originating link.
 dialog.addEventListener('close',()=>{
  if(opener.isConnected&&!opener.closest('[hidden]')&&!qs('dialog[open]'))opener.focus({preventScroll:true})
 },{once:true})
 return true
}

/* Short film */
const videoDialog=qs('.video-dialog')
const film=videoDialog?.querySelector('video')
if(videoDialog&&film){
 film.addEventListener('error',()=>{
  if(!film.dataset.backup)return
  film.src=film.dataset.backup
  delete film.dataset.backup
  if(videoDialog.open)film.play().catch(()=>{})
 })
 qs('[data-play]')?.addEventListener('click',e=>{
  if(openDialog(e,videoDialog))film.play().catch(()=>{})
 })
 videoDialog.addEventListener('close',()=>film.pause())
 videoDialog.addEventListener('click',e=>{if(e.target===videoDialog)videoDialog.close()})
}

/* Screenshot viewer */
const lightbox=qs('.lightbox')
const lbImg=lightbox?.querySelector('.lb-img')
const lbCaption=lightbox?.querySelector('.lb-caption')
if(lightbox&&lbImg){
 all('[data-lightbox]').forEach(link=>{
  link.addEventListener('click',e=>{
   if(!openDialog(e,lightbox))return
   lbImg.removeAttribute('src')
   lbImg.src=link.getAttribute('href')
   lbImg.alt=link.dataset.lightbox||''
   if(lbCaption)lbCaption.textContent=link.dataset.lightbox||''
  })
 })
 lightbox.addEventListener('close',()=>{lbImg.removeAttribute('src')})
 lightbox.addEventListener('click',e=>{if(e.target===lightbox)lightbox.close()})
}

/* A link click tells us the requested format, not whether the transfer succeeded. */
const dlDrawer=qs('.dl-drawer')
let lastDownload
all('[data-dl]').forEach(link=>{
 link.addEventListener('click',()=>{
  if(!dlDrawer)return
  lastDownload=link
  const format=link.dataset.dl
  dlDrawer.querySelector('[data-open-package]').textContent=format==='zip'?'解压 ZIP':'打开 DMG'
  dlDrawer.querySelectorAll('[data-format]').forEach(btn=>{btn.hidden=btn.dataset.format!==format})
  dlDrawer.querySelector('.copy-fallback')?.remove()
  dlDrawer.hidden=false
 })
})
function closeDownload(){
 if(!dlDrawer||dlDrawer.hidden)return
 const restore=dlDrawer.contains(document.activeElement)
 dlDrawer.hidden=true
 if(restore)lastDownload?.focus({preventScroll:true})
}
all('[data-dl-close]').forEach(btn=>btn.addEventListener('click',closeDownload))
document.addEventListener('keydown',e=>{
 if(e.key==='Escape'&&!e.defaultPrevented&&!qs('dialog[open]'))closeDownload()
})

// Keep a selectable copy when the browser cannot write to the clipboard.
const copyAttempts=new WeakMap()
async function copyText(text,btn,okLabel){
 const prev=copyAttempts.get(btn)
 const attempt={label:prev?.label??btn.textContent}
 copyAttempts.set(btn,attempt)
 btn.parentElement.querySelector('.copy-fallback')?.remove()
 try{
  await navigator.clipboard.writeText(text)
  if(copyAttempts.get(btn)!==attempt)return
  btn.textContent=okLabel
 }catch{
  if(copyAttempts.get(btn)!==attempt||btn.closest('[hidden]'))return
  btn.textContent='请手动复制'
  const field=document.createElement('input')
  field.className='copy-fallback'
  field.readOnly=true
  field.value=text
  field.setAttribute('aria-label','请手动复制'+(btn.dataset.sha?'校验命令':'官网链接'))
  btn.after(field)
  field.select()
 }
 setTimeout(()=>{
  if(copyAttempts.get(btn)===attempt){
   btn.textContent=attempt.label
   copyAttempts.delete(btn)
  }
 },2200)
}

all('[data-copy-verify]').forEach(btn=>{
 btn.addEventListener('click',()=>{
  const file=btn.dataset.copyVerify
  const sha=btn.dataset.sha
  const cmd='(cd ~/Downloads && echo "'+sha+'  '+file+'" | shasum -a 256 -c -)'
  copyText(cmd,btn,'已复制命令')
 })
})

const nonMacTip=qs('.non-mac-tip')
const isMac=/Mac/i.test(navigator.platform||navigator.userAgent)&&!/iPhone|iPad|iPod/i.test(navigator.userAgent)
if(nonMacTip&&!isMac)nonMacTip.hidden=false
qs('[data-copy-url]')?.addEventListener('click',e=>{
 copyText(location.href,e.currentTarget,'链接已复制')
})
