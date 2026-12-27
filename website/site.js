const all=s=>Array.from(document.querySelectorAll(s))
const qs=s=>document.querySelector(s)

/* 1. Sticky Header */
const header=qs('.site-header')
const syncHeader=()=>{if(header)header.dataset.scrolled=window.scrollY>12?'true':'false'}
syncHeader()
window.addEventListener('scroll',syncHeader,{passive:true})

/* 2. Dual Theme (夜幕 / 晴白) */
const themeBtn=qs('[data-theme-toggle]')
const themeMeta=qs('meta[name="theme-color"]')
function applyTheme(theme){
 const light=theme==='light'
 document.documentElement.dataset.theme=light?'light':'dark'
 if(themeMeta)themeMeta.content=light?'#faf7f2':'#0b0c11'
 if(themeBtn){
  themeBtn.querySelector('.theme-icon').textContent=light?'☾':'☀'
  themeBtn.querySelector('.theme-label').textContent=light?'夜幕':'晴白'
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

/* 3. Living Tangram Bird: Hover Preview + 4-Formation Morph */
const bird=qs('.bird')
const preview=qs('.bird-preview')
const hint=qs('.hint output')
const initialHint=hint?hint.textContent:''
const formations=[
 ['bird','飞鸟'],
 ['burst','散作七器'],
 ['boat','扬帆'],
 ['peak','山峰']
]
let formIdx=0
const morphBtn=qs('[data-morph]')
if(morphBtn&&bird){
 morphBtn.addEventListener('click',()=>{
  formIdx=(formIdx+1)%formations.length
  const [key,label]=formations[formIdx]
  bird.dataset.formation=key
  morphBtn.textContent=formIdx===0?'↻ 换个阵型':'↻ '+label
  if(hint)hint.textContent=formIdx===0?initialHint:'当前阵型：'+label+' · 点拼片探索工具'
 })
}

/* 4. 7-Tool Demo Stage + Mini Bird + MP4 Controls + Keyboard */
const panels=all('.panel')
const tabs=all('[data-select]')
const miniParts=all('[data-mini-part]')
const dots=all('[data-dot]')
const area=qs('#features')
const counter=qs('.stepper output')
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
  if(btn)btn.textContent='播放'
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
  video.addEventListener('play',()=>{if(toggle)toggle.textContent='暂停'})
  video.addEventListener('pause',()=>{if(toggle)toggle.textContent='播放'})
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
  for (const control of [miniParts[n], dots[n]]){
   if(active)control.setAttribute('aria-current','true')
   else control.removeAttribute('aria-current')
  }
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
 if(counter)counter.textContent='0'+(current+1)+' / 07'
}

function select(i,scroll){
 show(i)
 remember(panels[current].id,{tool:current+1})
 if(scroll)area.scrollIntoView({block:'start'})
}

/* Bird pieces hover preview + click */
const bpImgs=preview?Array.from(preview.querySelectorAll('[data-bp-img]')):[]
const bpTitle=preview?.querySelector('.bp-title')
const bpKey=preview?.querySelector('.bp-key')
const bpSlogan=preview?.querySelector('.bp-slogan')
all('[data-part]').forEach((piece,i)=>{
 const enter=()=>{
  if(hint)hint.textContent=(piece.dataset.title||tabs[i].textContent)+' · 点击探索 ↗'
  if(preview&&bpImgs.length&&bpTitle&&bpKey&&bpSlogan){
   bpImgs.forEach((img,idx)=>{img.dataset.active=String(idx===i)})
   bpTitle.textContent=piece.dataset.title||''
   bpKey.textContent=piece.dataset.key||''
   bpSlogan.textContent=piece.dataset.slogan||''
   preview.dataset.visible='true'
  }
 }
 const leave=()=>{
  if(hint)hint.textContent=formIdx===0?initialHint:'当前阵型：'+formations[formIdx][1]+' · 点拼片探索工具'
  if(preview)preview.dataset.visible='false'
 }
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

bindChoices(miniParts,i=>select(i,false))
bindChoices(dots,i=>select(i,false))
all('[data-step]').forEach(b=>b.addEventListener('click',()=>select(current+Number(b.dataset.step),false)))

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

/* 5. Desktop Playground Tabs */
const pgTabs=all('[data-pg]')
const pgPanes=all('[data-pg-pane]')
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

/* Playground 1: Notch Menu Bar Cleanup */
const macScreen=qs('.mac-screen')
const barToggle=qs('[data-bar-toggle]')
const barPeek=qs('[data-bar-peek]')
const barStrip=qs('[data-bar-strip]')
const barNote=qs('[data-bar-note]')
if(macScreen&&barToggle&&barStrip){
 const setBarClean=clean=>{
  macScreen.dataset.barState=clean?'clean':'messy'
  barToggle.textContent=clean?'恢复杂乱原样':'让七巧收起来'
  if(!clean)barStrip.dataset.open='false'
  if(barNote){
   barNote.textContent=clean
    ?'清爽了！6 个图标已收进小鸟，点击或悬停顶部小鸟可展开玻璃浮条'
    :'当前状态：6 个第三方图标正挤在刘海旁'
  }
 }
 barToggle.addEventListener('click',()=>setBarClean(macScreen.dataset.barState!=='clean'))
 if(barPeek){
  barPeek.addEventListener('click',()=>{
   if(macScreen.dataset.barState!=='clean')setBarClean(true)
   const open=barStrip.dataset.open==='true'
   barStrip.dataset.open=open?'false':'true'
  })
  barPeek.addEventListener('mouseenter',()=>{
   if(macScreen.dataset.barState==='clean')barStrip.dataset.open='true'
  })
 }
}

/* Playground 2: Shake-to-Summon Floating Shelf */
const desk=qs('[data-shelf-desk]')
const tray=qs('[data-tray]')
const trayItems=qs('[data-tray-items]')
const trayCount=qs('[data-tray-count]')
const traySend=qs('[data-tray-send]')
const mailDrop=qs('[data-mail-drop]')
const mailStatus=qs('[data-mail-status]')
const shelfHint=qs('[data-shelf-hint]')
const collected=new Set()

function renderTray(){
 if(!trayItems||!trayCount||!traySend)return
 trayCount.textContent=collected.size+' 项'
 trayItems.innerHTML=''
 if(collected.size===0){
  const empty=document.createElement('span')
  empty.className='tray-empty'
  empty.textContent='把文件松手放这里'
  trayItems.appendChild(empty)
  traySend.hidden=true
 }else{
  for(const name of collected){
   const chip=document.createElement('span')
   chip.className='tray-chip'
   chip.textContent=name
   trayItems.appendChild(chip)
  }
  traySend.hidden=false
 }
}

function summonTray(reason){
 if(!tray)return
 tray.hidden=false
 if(shelfHint&&reason)shelfHint.textContent=reason
}

function collectFile(el){
 const name=el.dataset.file
 if(!name||collected.has(name))return
 collected.add(name)
 el.dataset.collected='true'
 summonTray('已稳稳接住「'+name+'」，可继续放入其他文件或一次拖进邮件')
 renderTray()
}

if(desk&&tray){
 qs('[data-shelf-summon]')?.addEventListener('click',()=>summonTray('暂存架已就位！点选或拖入左侧文件即可暂存'))
 qs('[data-shelf-reset]')?.addEventListener('click',()=>{
  collected.clear()
  all('.desk-file').forEach(f=>delete f.dataset.collected)
  tray.hidden=true
  delete mailDrop?.dataset.sent
  if(mailStatus)mailStatus.textContent='等待接收附件…'
  if(shelfHint)shelfHint.textContent='按住左侧文件拖着左右轻晃，或点右上角按钮直接体验'
  renderTray()
 })
 traySend?.addEventListener('click',()=>{
  if(!collected.size)return
  const n=collected.size
  collected.clear()
  renderTray()
  tray.hidden=true
  if(mailDrop)mailDrop.dataset.sent='true'
  if(mailStatus)mailStatus.textContent='✓ 已一次发出 '+n+' 份附件'
  if(shelfHint)shelfHint.textContent='丝滑送达！点「重置桌面」可以再玩一次'
 })

 all('.desk-file').forEach(file=>{
  file.addEventListener('click',()=>{
   if(!tray.hidden)collectFile(file)
  })
  file.addEventListener('pointerdown',e=>{
   if(file.dataset.collected==='true')return
   e.preventDefault()
   file.setPointerCapture(e.pointerId)
   file.dataset.dragging='true'
   const rect=desk.getBoundingClientRect()
   const ghost=document.createElement('div')
   ghost.className='drag-ghost'
   ghost.textContent=file.dataset.file
   ghost.style.left=(e.clientX-rect.left)+'px'
   ghost.style.top=(e.clientY-rect.top)+'px'
   desk.appendChild(ghost)

   let lastX=e.clientX,dir=0,flips=0,moved=0,flipTime=Date.now()
   const onMove=ev=>{
    const x=ev.clientX-rect.left
    const y=ev.clientY-rect.top
    ghost.style.left=x+'px'
    ghost.style.top=y+'px'
    const dx=ev.clientX-lastX
    if(Math.abs(dx)>8){
     const nextDir=dx>0?1:-1
     moved+=Math.abs(dx)
     if(dir!==0&&nextDir!==dir){
      const now=Date.now()
      flips=now-flipTime<800?flips+1:1
      flipTime=now
      if(flips>=2&&moved>32&&tray.hidden){
       summonTray('✨ 晃出成功！松手把文件放进暂存架')
      }
     }
     dir=nextDir
     lastX=ev.clientX
    }
    if(!tray.hidden){
     const tr=tray.getBoundingClientRect()
     const over=ev.clientX>=tr.left-18&&ev.clientX<=tr.right+18&&ev.clientY>=tr.top-18&&ev.clientY<=tr.bottom+18
     tray.dataset.hot=over?'true':'false'
    }
   }
   const onUp=ev=>{
    file.removeEventListener('pointermove',onMove)
    file.removeEventListener('pointerup',onUp)
    file.removeEventListener('pointercancel',onUp)
    delete file.dataset.dragging
    ghost.remove()
    if(!tray.hidden){
     const tr=tray.getBoundingClientRect()
     const over=ev.clientX>=tr.left-24&&ev.clientX<=tr.right+24&&ev.clientY>=tr.top-24&&ev.clientY<=tr.bottom+24
     tray.dataset.hot='false'
     if(over||moved>24)collectFile(file)
    }
   }
   file.addEventListener('pointermove',onMove)
   file.addEventListener('pointerup',onUp)
   file.addEventListener('pointercancel',onUp)
  })
 })
}

/* Playground 3: Mouse Scroll Ruler Tape */
const ruler=qs('[data-ruler]')
const rulerTrack=qs('[data-ruler-track]')
const rulerReadout=qs('[data-ruler-readout]')
const modes=all('[data-scroll-mode]')
const feels=all('[data-feel]')
const revBox=qs('[data-scroll-reverse]')
const damping={soft:.08,standard:.15,snappy:.28}
let mode='smooth',feel='standard'

function setWheel(nextMode,nextFeel,reverse){
 mode=nextMode==='step'?'step':'smooth'
 feel=feels.some(b=>b.dataset.feel===nextFeel)?nextFeel:'standard'
 revBox.checked=reverse
 modes.forEach(b=>b.setAttribute('aria-pressed',String(b.dataset.scrollMode===mode)))
 feels.forEach(b=>b.setAttribute('aria-pressed',String(b.dataset.feel===feel)))
 syncReadout()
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

const feelName={soft:'轻柔',standard:'标准',snappy:'跟手'}
function syncReadout(){
 if(!rulerReadout)return
 const revText=revBox.checked?'滚轮已反向，触控板保持原样':'保持系统滚轮方向'
 rulerReadout.textContent=mode==='smooth'
  ?'当前：七巧平滑（'+feelName[feel]+'）· '+revText
  :'当前：系统普通滚轮（咯噔跳格）· '+revText
}
follow()
window.addEventListener('hashchange',follow)
window.addEventListener('popstate',follow)
if(ruler&&rulerTrack){
 const scenes=['湖面 · 拂晓','湖面 · 晨光','湖面 · 正午','湖面 · 黄昏','湖面 · 入夜','湖面 · 星野']
 const rowH=46,totalRows=36,loopH=rowH*18
 for(let i=0;i<totalRows;i++){
  const row=document.createElement('div')
  row.className='ruler-row'
  const label=document.createElement('strong')
  label.textContent=scenes[i%scenes.length]
  const num=document.createElement('span')
  num.textContent=String(10+(i%18))
  row.append(label,num)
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
 feels.forEach(b=>b.addEventListener('click',()=>saveWheel('smooth',b.dataset.feel)))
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

/* 8. A link click tells us the requested format, not whether the transfer succeeded. */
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
  copyText(cmd,btn,'✓ 已复制命令')
 })
})

const nonMacTip=qs('.non-mac-tip')
const isMac=/Mac/i.test(navigator.platform||navigator.userAgent)&&!/iPhone|iPad|iPod/i.test(navigator.userAgent)
if(nonMacTip&&!isMac)nonMacTip.hidden=false
qs('[data-copy-url]')?.addEventListener('click',e=>{
 copyText(location.origin+location.pathname,e.currentTarget,'✓ 链接已复制')
})

/* 9. Keep the burst local. Only the repository can confirm a Star. */
const starCard=qs('[data-star-card]')
const starThanks=qs('[data-star-thanks]')
if(starCard){
 all('[data-star-link]').forEach(link=>{
  link.addEventListener('mouseenter',()=>{starCard.dataset.hovering='true'})
  link.addEventListener('mouseleave',()=>{starCard.dataset.hovering='false'})
  link.addEventListener('click',()=>{
   const site=link.dataset.starLink==='gitee'?'Gitee':'GitHub'
   if(starThanks)starThanks.textContent='在 '+site+' 仓库里点一下 Star，就能给小鸟添一颗星。'
   starCard.dataset.visited='true'
   starCard.dataset.burst='false'
   void starCard.offsetWidth
   starCard.dataset.burst='true'
  })
 })
}
