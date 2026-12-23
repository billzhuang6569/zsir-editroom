import { Schema } from "prosemirror-model"
import { EditorState, TextSelection } from "prosemirror-state"
import { EditorView, Decoration, DecorationSet } from "prosemirror-view"
import { schema as base, MarkdownSerializer, defaultMarkdownSerializer } from "prosemirror-markdown"

const schema = new Schema({nodes:base.spec.nodes,marks:base.spec.marks.append({
  highlight:{toDOM:()=>["mark",0]},strike:{toDOM:()=>["s",0]}
})})
const writer = new MarkdownSerializer(defaultMarkdownSerializer.nodes,{
  ...defaultMarkdownSerializer.marks,highlight:{open:"==",close:"==",mixable:true},
  strike:{open:"~~",close:"~~",mixable:true}
})
const root=document.getElementById("document")
let view, words=[], offsets=[], runs=[], scope="", ticket="", picked=null, query="", hits=[], hit=0, active=null, down=null
function send(event,data={}) { window.webkit.messageHandlers.content.postMessage({ticket,event,...data}) }
function clock(t) {
  return [Math.floor(t/3600),Math.floor(t/60)%60,Math.floor(t)%60].map(n=>String(n).padStart(2,"0")).join(":")
}
// The actual ProseMirror document is a layout of the immutable speech. A
// timestamp or hard break has no media ID. Even a split inside one ASR word
// resolves back to that word for selection, audition, dragging and seeking.
function layout() {
  const groups=[]
  runs=[]
  for(let i=0;i<words.length;i++){
    const w=words[i], points=w.breaks||[]
    let a=0,paragraph=w.paragraph,line=points[0]?.offset===0&&points[0].kind==="line"
    function add(b) {
      if(b<=a)return
      const space=!a&&w.space&&!line&&runs.at(-1)?.paragraph===paragraph
      const run={i,a,b,paragraph,line,space}
      runs.push(run)
      const group=groups[paragraph]??=[]
      group.push(run)
    }
    for(const point of points)if(point.offset>0){
      add(point.offset)
      a=point.offset;line=point.kind==="line"
      if(!line)paragraph++
    }
    add(w.text.length)
  }
  return groups
}
function block(group){
  // A paragraph may begin with the tail of a word from another block.
  const head=group.find(r=>r.a===0)??group[0]
  const style=words[head.i].marks
  const heading=style.find(m=>/^h[123]$/.test(m))
  const text=[]
  for(const r of group) {
    const w=words[r.i]
    const marks=w.marks.flatMap(m=>{
      const name=({bold:"strong",italic:"em",highlight:"highlight",strike:"strike"})[m]
      return name?[schema.mark(name)]:[]
    })
    if(r.line)text.push(schema.node("hard_break",null,null,marks))
    text.push(schema.text((r.space?" ":"")+w.text.slice(r.a,r.b),marks))
  }
  if(heading)return schema.node("heading",{level:Number(heading[1])},text)
  const p=schema.node("paragraph",null,text)
  if(style.includes("quote"))return schema.node("blockquote",null,p)
  if(style.includes("list"))return schema.node("bullet_list",{tight:true},schema.node("list_item",null,p))
  return p
}
let baseDecorations
function makeBase(doc){
  let deco=[],start=null
  const used=root.classList.contains("source")?{
    class:"used",
    title:document.documentElement.lang==="en"
      ?"Click to seek the source. ⌘-click to find it in the timeline."
      :"点击定位原素材，⌘ 点击定位时间线。"
  }:{class:"used"}
  for(let i=0;i<runs.length;i++){
    const o=runs[i], w=words[o.i]
    if(!i||runs[i-1].paragraph!==o.paragraph){
      deco.push(Decoration.widget(o.from,()=>{
        const e=document.createElement("span")
        e.className="meta";e.textContent=clock(w.start);e.contentEditable="false";return e
      },{side:-1,key:"time"+w.start+"/"+o.i+"/"+o.a,ignoreSelection:true}))
    }
    if(w.uses.length&&start===null)start=o.from
    if(start!==null&&(runs[i+1]?.paragraph!==o.paragraph||!words[runs[i+1].i].uses.length)){
      deco.push(Decoration.inline(start,o.to,used));start=null
    }
  }
  return DecorationSet.create(doc,deco)
}
function draw(state){
  let deco=[]
  const span=(a,b,cls)=>deco.push(Decoration.inline(a,b,{class:cls}))
  hits.forEach(([a,b],i)=>span(a,b,i===hit?"match current":"match"))
  if(picked)span(offsets[picked[0]].from,offsets[picked[1]].to,"picked")
  if(active!==null)span(offsets[active].from,offsets[active].to,"playing")
  return baseDecorations.add(state.doc,deco)
}
function refresh(){view.updateState(view.state);paintCaret()}
function reveal(cls){root.querySelector(cls)?.scrollIntoView({block:"nearest"})}
// Navigation is independent of the selection. A search must never create a clip.
function search(text,step=0,move=true){
  if(query!==text||!step){
    query=text;hits=[];hit=0
    if(query) {
      // A visual newline must not make a word impossible to find. Map the
      // flattened query back through the actual ProseMirror block positions.
      const pieces=runs.map(r=>(!r.a&&words[r.i].space?" ":"")+words[r.i].text.slice(r.a,r.b))
      const s=pieces.join("")
      const needle=new RegExp(query.replace(/[.*+?^${}()|[\]\\]/g,"\\$&"),"giu")
      let index=0,base=0
      function position(offset) {
        while(index+1<runs.length && offset>=base+pieces[index].length)base+=pieces[index++].length
        const r=runs[index]
        return Math.max(r.from,r.to-pieces[index].length+offset-base)
      }
      for(const match of s.matchAll(needle)){
        hits.push([position(match.index),position(match.index+match[0].length-1)+1])
      }
    }
  }else if(hits.length)hit=(hit+step+hits.length)%hits.length
  refresh()
  if(hits.length&&move)reveal(".match.current")
  send("matches",{query,count:hits.length,index:hits.length?hit+1:0})
  reportAnchor()
}
// Programmatic selection by phrase remains available to the native editor.
function find(text,next=false,move=true){
  search(text,next?1:0,move)
  if(hits.length&&move){
    const pair=hits[hit]
    hits=[];query=""
    choose(...pair,true)
  }
}

// WebKit owns line wrapping, the native overlay owns the actions. Only report
// the first visible selected line, even across pages or split formatting.
function reportAnchor(){
  if(!picked)return
  const spans=root.getElementsByClassName("picked")
  let lead=spans[0],rect=lead?.getClientRects()[0]
  if(rect && rect.bottom<=0){
    // A quote may cover an hour of transcript. Skip the runs above the
    // viewport without measuring every paragraph on each scroll event.
    let lo=0,hi=spans.length
    while(lo<hi){
      const mid=(lo+hi)>>>1
      if(spans[mid].getBoundingClientRect().bottom<=0)lo=mid+1
      else hi=mid
    }
    lead=spans[lo]
    rect=lead && Array.from(lead.getClientRects()).find(r=>r.bottom>0)
  }
  if(!rect||rect.top>=innerHeight){
    send("anchor",{pair:picked});return
  }
  let left=rect.left,right=rect.right
  const block=lead.closest("p,h1,h2,h3")
  if(block)outer:for(const el of block.querySelectorAll(".picked")){
    for(const r of el.getClientRects()){
      if(r.top>=rect.bottom)break outer
      if(r.bottom<=rect.top)continue
      left=Math.min(left,r.left);right=Math.max(right,r.right)
    }
  }
  let x=(left+right)/2
  const time=block?.querySelector(".meta")
  if(time){
    const r=document.createRange()
    r.selectNodeContents(time)
    const stamp=r.getBoundingClientRect()
    if(rect.top-stamp.bottom<40)x=Math.max(x,stamp.right+48)
  }
  send("anchor",{pair:picked,x,y:rect.top,bottom:rect.bottom})
}
let lastHeight=innerHeight
window.addEventListener("resize",()=>{
  // The selection card takes some height at the bottom. Keep the first
  // selected line on screen if it was visible before that layout change.
  if(picked&&lastHeight>innerHeight){
    const line=root.querySelector(".picked")?.getClientRects()[0]
    if(line&&line.top<lastHeight&&line.bottom>innerHeight)window.scrollBy(0,line.bottom-innerHeight+14)
  }
  lastHeight=innerHeight
  reportAnchor()
})
new ResizeObserver(()=>{reportAnchor();paintCaret()}).observe(root)
function render(data){
  const y=window.scrollY
  const same=ticket===data.ticket
  const restore=scope===data.scope&&!data.selection ? caret : null
  const keep=!!restore
  scope=data.scope;caret=null;down=null
  ticket=data.ticket;words=data.words;offsets=[];picked=null;active=null;hits=[];query=""
  root.className=data.timeline?"timeline":"source"
  const groups=layout()
  const doc=schema.node("doc",null,groups.map(block))
  let p=0
  doc.descendants((n,pos)=>{
    if(!n.isTextblock)return
    let a=pos+1
    for(const r of groups[p++]){
      if(r.line)a++
      r.from=a;r.textFrom=a+(r.space?1:0);r.to=r.textFrom+r.b-r.a
      if(!r.a)offsets.push({from:a,to:r.to})
      else offsets[r.i].to=r.to
      a=r.to
    }
    return false
  })
  baseDecorations=makeBase(doc)
  const state=EditorState.create({doc})
  if(view)view.updateState(state)
  else view=new EditorView(root,{state,editable:()=>false,decorations:draw,
    attributes:{role:"document",tabindex:"0","aria-label":document.documentElement.lang==="en"?"Transcript":"内容文稿"}})
  select(data.selection,false)
  window.scrollTo(0,same||keep?y:data.scroll)
  if(restore) {
    const i=words.findIndex(w=>w.id===restore.id)
    if(i>=0&&words[i].text===restore.text)caret={...restore,i}
  }
  paintCaret(!!restore?.reveal)
  if(caret)caret.reveal=false
  if(data.query)search(data.query,0,false)
  if(data.reveal)reveal(".picked")
  reportAnchor()
}
function select(pair,notify){
  if(caret){caret=null;paintCaret()}
  picked=pair
  const tr=view.state.tr
  if(pair)tr.setSelection(TextSelection.create(view.state.doc,offsets[pair[0]].from,offsets[pair[1]].to))
  else {
    getSelection()?.removeAllRanges()
    if(offsets.length)tr.setSelection(TextSelection.create(view.state.doc,offsets[0].from))
  }
  view.dispatch(tr)
  if(notify){
    send("select",{pair:pair||[]})
    if(pair){
      const top=root.querySelector(".picked")?.getBoundingClientRect().top
      if(top<40&&top>=0)window.scrollBy(0,top-40)
      reportAnchor()
    }
  }
}
function choose(a,b,notify){
  const first=offsets.findIndex(o=>o.to>a)
  if(first===-1||offsets[first].from>=b)return
  let last=first
  while(offsets[last+1]?.from<b)last++
  select([first,last],notify)
}
// The speech stays read-only. A non-editable, focusable editor gives us text
// navigation without making IME, paste or browser history a second writer.
const indicator=document.getElementById("caret")
const graphemes=new Intl.Segmenter(undefined,{granularity:"grapheme"})
let caret=null,hasCaret=false
function stops(text) {return [...Array.from(graphemes.segment(text),s=>s.index),text.length]}
function caretRun(){
  const {i,offset}=caret
  let j=runs.findIndex(r=>r.i===i&&r.a<=offset&&offset<r.b)
  if(j<0)return runs.at(-1)
  if(caret.left&&j&&runs[j].a===offset)return runs[j-1]
  return runs[j]
}
function paintCaret(reveal=false){
  const active=!!caret&&document.activeElement===view?.dom&&!picked
  if(active!==hasCaret){hasCaret=active;send("caret",{active})}
  indicator.hidden=!active
  if(!active)return
  const r=caretRun()
  const end=r.i!==caret.i||caret.offset===r.b
  const pos=end?r.to:r.textFrom+caret.offset-r.a
  const rect=view.coordsAtPos(pos,end||caret.left?-1:1)
  const top=rect.top+scrollY
  Object.assign(indicator.style,{left:rect.left+scrollX+"px",top:top+"px",height:Math.max(12,rect.bottom-rect.top)+"px"})
  if(reveal&&(rect.top<4||rect.bottom>innerHeight-4))indicator.scrollIntoView({block:"nearest"})
}
function position(i,offset,left=false) {
  const w=words[i]
  if(offset===w.text.length&&i+1<words.length)return position(i+1,0,true)
  caret={i,id:w.id,text:w.text,offset,left}
}
function placeCaret(i,pos,y){
  const r=runs.find(r=>r.i===i&&r.from<=pos&&pos<=r.to)
  if(!r)return
  const at=r.a+Math.max(0,pos-r.textFrom)
  const nearest=stops(words[i].text).reduce((x,y)=>Math.abs(y-at)<Math.abs(x-at)?y:x)
  // A soft-wrapped line end and the beginning of the next line share
  // the same text offset. Keep the caret on the line that was clicked.
  const left=nearest>r.a&&y<=view.coordsAtPos(pos,-1).bottom
  position(i,nearest,left)
  view.dom.focus({preventScroll:true})
  paintCaret()
}
function boundary(){
  const {i,offset}=caret,w=words[i]
  const point=w.breaks?.find(b=>b.offset===offset)
  if(point)return point.kind==="join"?null:point.kind
  if(offset||!i)return null
  const prev=words[i-1]
  const last=prev.paragraph+(prev.breaks||[]).filter(b=>b.offset&&b.kind==="paragraph").length
  return w.paragraph===last?null:"paragraph"
}
function move(right){
  const {i,offset,left}=caret
  if(left===right&&boundary())caret.left=!left
  else if(right){
    const next=stops(words[i].text).find(n=>n>offset)
    if(next!==undefined)position(i,next,true)
  }else if(offset)position(i,stops(words[i].text).filter(n=>n<offset).at(-1))
  else if(i>0)position(i-1,stops(words[i-1].text).at(-2))
  paintCaret(true)
}
function key(name,shift,t){
  if(ticket!==t||!view||composing)return
  if(name==="ArrowLeft"||name==="ArrowRight"){
    if(caret)move(name==="ArrowRight")
    return
  }
  const enter=name==="Enter"
  if(picked&&enter) {
    // A selection is a media reference. Never replace or delete its text.
    const last=picked[1]
    select(null,true)
    position(last,words[last].text.length,true)
    view.dom.focus({preventScroll:true})
    paintCaret()
  }
  if(!caret){if(!enter)send("locked");return}
  const {i,offset,id}=caret
  const current=boundary(),kind=enter?(shift?"line":"paragraph"):"join"
  if(!enter&&(!current||(name==="Delete")!==caret.left)){send("locked");return}
  if(offset>=words[i].text.length||(!i&&!offset))return
  caret.left=false
  if(current===kind){paintCaret(true);return}
  caret.reveal=true
  send("break",{index:i,offset,word:id,kind,y:scrollY})
}
let composing=false
document.addEventListener("compositionstart",()=>{composing=true})
document.addEventListener("compositionend",()=>{composing=false})
root.addEventListener("focusin",()=>paintCaret())
root.addEventListener("focusout",()=>{composing=false;paintCaret()})
// posAtCoords clamps whitespace to the nearest character. Check actual text
// runs first so the margin, space below the last line and paragraph gaps clear.
function overText(e){
  const block=e.target.closest("p,h1,h2,h3")
  if(!block||e.target.closest(".meta"))return false
  const texts=document.createTreeWalker(block,NodeFilter.SHOW_TEXT),r=document.createRange()
  for(let n=texts.nextNode();n;n=texts.nextNode()){
    if(n.parentElement.closest(".meta"))continue
    r.selectNodeContents(n)
    for(const box of r.getClientRects())if(e.clientX>=box.left&&e.clientX<box.right&&
      e.clientY>=box.top&&e.clientY<box.bottom)return true
  }
  return false
}
// WebKit reports a caret, not the glyph under the mouse. At the right
// half of a single Han character the caret is already in the next word.
function clickedWord(e,pos){
  const i=offsets.findIndex(o=>o.to>pos&&o.from<=pos)
  if(i<0)return offsets.findIndex(o=>o.to===pos)
  if(!i||pos!==offsets[i].from||pos!==offsets[i-1].to)return i
  const {node,offset}=view.domAtPos(pos,-1)
  if(node.nodeType===Node.TEXT_NODE&&offset>0){
    const r=document.createRange()
    r.setStart(node,offset-1);r.setEnd(node,offset)
    for(const b of r.getClientRects()){
      if(e.clientX>=b.left&&e.clientX<b.right&&e.clientY>=b.top&&e.clientY<b.bottom)return i-1
    }
  }
  return i
}
document.addEventListener("mousedown",e=>{
  if(e.button!==0||!view){down=null;return}
  const start=overText(e)?view.posAtCoords({left:e.clientX,top:e.clientY})?.pos:null
  down=[e.clientX,e.clientY,start]
})
document.addEventListener("mouseup",e=>{
  if(!down||!view)return
  const [x,y,start]=down;down=null
  const click=Math.hypot(e.clientX-x,e.clientY-y)<=4
  if(click&&!overText(e)){select(null,true);return}
  const s=getSelection()
  if(!s.isCollapsed && s.rangeCount && root.contains(s.anchorNode) && root.contains(s.focusNode)){
    const range=s.getRangeAt(0)
    const a=view.posAtDOM(range.startContainer,range.startOffset)
    const b=view.posAtDOM(range.endContainer,range.endOffset)
    if(a>=0&&b>a){s.removeAllRanges();choose(a,b,true);return}
  }
  if(!root.contains(e.target))return
  const point=view.posAtCoords({left:e.clientX,top:e.clientY})
  if(!point)return
  const a=point.pos
  // An unfocused WebKit view can receive the entire gesture while its native
  // Selection stays collapsed. Resolve both ends against the same editor.
  if(!click){
    if(start!=null&&a!==start)choose(Math.min(a,start),Math.max(a,start),true)
    return
  }
  let i=clickedWord(e,a)
  if(i>=0&&!words[i].uses.length&&e.target.closest(".used"))i=offsets.findIndex(o=>o.to===a)
  if(i<0)return
  if(!e.metaKey&&!e.ctrlKey&&!e.altKey) {
    select(null,true)
    placeCaret(i,a,e.clientY)
  }
  if(root.classList.contains("source")){
    if(picked)select(null,true)
    send("jump",{index:i,timeline:e.metaKey&&words[i].uses.length>0})
    return
  }
  if(e.target.closest(".used")&&words[i].uses.length){send("jump",{index:i});return}
  let left=i,right=i
  while(words[left-1]?.paragraph===words[i].paragraph)left--
  while(words[right+1]?.paragraph===words[i].paragraph)right++
  select([left,right],true)
})
document.addEventListener("keydown",e=>{
  if(e.isComposing||e.keyCode===229)return
  if(e.key==="Escape"){select(null,true);return}
  if(!e.metaKey&&!e.ctrlKey&&!e.altKey&&view?.dom.contains(e.target)&&
      ["Enter","Backspace","Delete","ArrowLeft","ArrowRight"].includes(e.key)){
    e.preventDefault();key(e.key,e.shiftKey,ticket);return
  }
  if(!e.metaKey&&!e.ctrlKey)return
  const action=({b:"bold",i:"italic",f:"search",c:"copy",a:"all"})[e.key.toLowerCase()]
  if(action){e.preventDefault();if(action==="all")select([0,words.length-1],true);else send(action)}
})
let timer
window.addEventListener("scroll",()=>{
  reportAnchor()
  clearTimeout(timer);timer=setTimeout(()=>send("scroll",{y:scrollY}),120)
})
window.contentEditor={
  render,find,search,reportAnchor,key,
  clear(notify=true){select(null,notify)},
  selectAll(){select([0,words.length-1],true)},
  theme(values,lang){
    document.documentElement.lang=lang||"zh-CN"
    if(view)view.setProps({attributes:{role:"document",tabindex:"0","aria-label":lang==="en"?"Transcript":"内容文稿"}})
    for(const [k,v] of Object.entries(values))document.documentElement.style.setProperty("--"+k,v)
    if(caret)requestAnimationFrame(()=>paintCaret())
  },
  time(index,follow){
    const i=index<0?null:index
    if(active===i)return
    active=i;refresh();if(follow)reveal(".playing")
  },
  markdown(){return writer.serialize(view.state.doc)}
}
send("ready")
