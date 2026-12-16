const all=s=>Array.from(document.querySelectorAll(s))
const panels=all('.panel'),tabs=all('[data-select]'),area=document.querySelector('#features')
const counter=document.querySelector('.stepper output')
let current=0
function show(i,scroll=false){
 current=(i+panels.length)%panels.length
 panels.forEach((panel,n)=>{
   panel.hidden=n!==current
   if(n===current){
     tabs[n].setAttribute('aria-current','true')
     const template=panel.querySelector('template')
     if(template){
       const img=template.content.querySelector('img')
       img.addEventListener('error',()=>{img.src=img.dataset.backup},{once:true})
       template.replaceWith(img)
     }
   }
   else tabs[n].removeAttribute('aria-current')
 })
 counter.textContent='0'+(current+1)+' / 07'
 if(scroll)area.scrollIntoView({block:'start'})
}
function follow(){
 const i=panels.findIndex(p=>'#'+p.id===location.hash)
 if(i>=0)show(i,true)
 if(location.hash==='#feedback')document.querySelector('#feedback').open=true
}
show(0)
follow()
window.addEventListener('hashchange',follow)
function select(i,scroll){
 show(i,scroll)
 history.replaceState(null,'','#'+panels[current].id)
}
const hint=document.querySelector('.hint output'),initial=hint.textContent
all('[data-part]').forEach((piece,i)=>{
 for(const e of ['mouseenter','focus'])piece.addEventListener(e,()=>hint.textContent=tabs[i].textContent+' ↗')
 for(const e of ['mouseleave','blur'])piece.addEventListener(e,()=>hint.textContent=initial)
 piece.addEventListener('click',e=>{e.preventDefault();select(i,true)})
})
tabs.forEach((tab,i)=>tab.addEventListener('click',e=>{e.preventDefault();select(i,false)}))
all('[data-step]').forEach(b=>b.addEventListener('click',()=>select(current+Number(b.dataset.step),false)))
let start
const stage=document.querySelector('.panels')
stage.addEventListener('touchstart',e=>start=e.touches.length===1?e.touches[0]:null,{passive:true})
stage.addEventListener('touchend',e=>{
 if(!start)return
 const dx=e.changedTouches[0].clientX-start.clientX,dy=e.changedTouches[0].clientY-start.clientY
 if(Math.abs(dx)>55 && Math.abs(dx)>Math.abs(dy)*2)select(current+(dx<0?1:-1),false)
 start=null
},{passive:true})
const dialog=document.querySelector('dialog'),video=dialog.querySelector('video')
video.addEventListener('error',()=>{
 if(!video.dataset.backup)return
 video.src=video.dataset.backup
 delete video.dataset.backup
 if(dialog.open)video.play().catch(()=>{})
})
document.querySelector('[data-play]').addEventListener('click',e=>{
 if(!dialog.showModal)return
 e.preventDefault()
 dialog.showModal()
 video.play().catch(()=>{})
})
dialog.addEventListener('close',()=>video.pause())
dialog.addEventListener('click',e=>{if(e.target===dialog)dialog.close()})
