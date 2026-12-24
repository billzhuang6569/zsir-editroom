// Canonical browser specimens for the native editor. The registry is fixed at build time.
// All preview interactions operate on the local specimen. No media or project is opened.
(() => {
  "use strict";
  const paths = __LINE_ICONS__;
  const extras = {
    add:"M8 2v12M2 8h12", minus:"M2 8h12", home:"M1 7 8 1l7 6M3 6v8h4v-4h2v4h4V6",
    folder:"M1 4V2h5l2 2h7v9H1zM1 6h14", book:"M1.5 4h13v10h-13zM3 2h10M5 8h6",
    clip:"M1 2h14v12H1zM4 2v12m8 0V2M1 5h3m8 0h3M1 8h14M1 11h3m8 0h3",
    text:"M2 5V2h12v3M8 2v12M5 14h6", edit:"M2 11 11 2l3 3-9 9H2zm7-7 3 3",
    cc:"M2 2h12a1 1 0 0 1 1 1v8a1 1 0 0 1-1 1H9l-3 2v-2H2a1 1 0 0 1-1-1V3a1 1 0 0 1 1-1ZM4 6h8M4 9h4m2 0h2",
    doc:"M3 1h6l4 4v10H3zM9 1v5h4M5.5 9h5m-5 3h5", pin:"M5 1h6l-1 6 3 3H3l3-3zM8 10v5",
    filter:"M1 4h9m3 0h2M1 8h3m3 0h8M1 12h7m3 0h4M10 3h3v2h-3zM4 7h3v2H4zM8 11h3v2H8z",
    search:"M12 7a5 5 0 1 1-10 0 5 5 0 1 1 10 0M11 11l4 4", close:"M3 3l10 10M13 3 3 13",
    drag:"M6 4v.4m4-.4v.4M6 8v.4m4-.4v.4M6 12v.4m4-.4v.4", undo:"M6 3 2 7l4 4M2 7h8a4 4 0 0 1 0 8",
    right:"M6 3l5 5-5 5",down:"M3 6l5 5 5-5", up:"M3 10l5-5 5 5", send:"M8 14V2m-5 5 5-5 5 5",
    stack:"M1 6h14v9H1zM3 3.5h10M5 1h6", list:"M1 3h1m3 0h10M1 8h1m3 0h10M1 13h1m3 0h10",
    bag:"M1 2h2l2 8h8l2-6H4M7 13a.75.75 0 1 1-1.5 0 .75.75 0 1 1 1.5 0M13 13a.75.75 0 1 1-1.5 0 .75.75 0 1 1 1.5 0",
    refresh:"M14 7a6 6 0 0 0-11-2M2 2v4h4M2 9a6 6 0 0 0 11 2m1 3v-4h-4",
    ok:"M2 8l4 4 8-9",spark:"M6 2Q7 8 13 9 7 10 6 16 5 10 0 9 5 8 6 2ZM13 0v5M10.5 2.5h5",
    play:"M4 2l10 6-10 6z", pause:"M4 3h2v10H4zM10 3h2v10h-2z",
    previous:"M3 3v10M13 3 6 8l7 5z", next:"M13 3v10M3 3l7 5-7 5z",
    more:"M3 8v.3M8 8v.3M13 8v.3"
  };
  const html = text => String(text).replace(/[&<>"']/g,c => ({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
  const ico = (name,size=16) => `<svg viewBox="0 0 16 16" width="${size}" height="${size}" aria-hidden="true" stroke="currentColor" stroke-width="${name==="drag"||name==="more"?2.6:1.3}" stroke-linejoin="round" stroke-linecap="round" fill="${["play","pause","previous","next","spark"].includes(name)?"currentColor":"none"}"><path d="${paths[name]||extras[name]||""}"/></svg>`;
  const btn=(op,label,icon="",cls="",body=null,attrs="")=>
    `<button type="button" class="${cls}" data-op="${op}" aria-label="${html(label)}" title="${html(label)}" ${attrs}>${icon?ico(icon):""}${body===null?html(label):body}</button>`;
  const tool=(op,label,icon,cls="")=>btn(op,label,icon,"er-tool "+cls,"");
  const toggle=(op,label,icon,active=false,show=false)=>btn(op,label,icon,show?"":"er-tool",show?html(label):"",`aria-pressed="${active}"`);
  const row=(body,cls="")=>`<div class="er-row ${cls}">${body}</div>`;
  const space='<i class="er-flex"></i>';
  const rule='<i class="er-rule"></i>';
  const mono=t=>`<span class="er-mono">${t}</span>`;
  const muted=t=>`<span class="er-muted">${t}</span>`;
  const seg=(items,i=0)=>row(items.map((a,j)=>btn("select",a,"","",null,`aria-pressed="${j===i}"`)).join(""),"er-seg");
  const sample=["我每天都要整理采访记录","以前要把录音从头再听一遍","现在只要找到这句话就能剪","半小时就能交出第一版"];
  const names=["采访原片","办公室 · 空镜","现场收音"];
  const times=["06:34","06:38","06:43","06:47"];
  // The artwork below is vector geometry, deliberately unrelated to any user's footage.
  function scene(n=0) {
    return `<svg class="er-scene" aria-hidden="true" preserveAspectRatio="xMidYMid slice" viewBox="0 0 320 180">
      <rect width="320" height="180" fill="var(--media-video)"/>
      <path fill="var(--media-clip-ink)" opacity=".7" d="M0 0h320v123H0z"/>
      <circle cx="${240-n*40}" cy="58" r="28" fill="var(--review)"/>
      <path fill="var(--media-video)" opacity=".42" d="M0 105 80 58 132 84 214 45 320 105V180H0z"/>
      <path fill="var(--media-video)" d="M0 98 95 75 173 115 320 82V180H0z"/>
      <path fill="var(--media-viewer)" opacity=".55" d="M0 111 79 101 168 136 256 98 320 91V180H0z"/>
      <path fill="var(--media-viewer)" opacity=".82" d="M0 131 85 137 192 161 320 117V180H0z"/>
      <g transform="translate(${88+n*43},0)" fill="var(--media-viewer)"><path d="M-4 146-2 104H2L4 146ZM-19 108 0 72 19 108ZM-17 94 0 60 17 94ZM-13 80 0 50 13 80Z"/></g>
    </svg>`;
  }
  const wave=()=>`<svg class="er-wave" aria-hidden="true" viewBox="0 0 360 32" preserveAspectRatio="none"><path stroke="currentColor" stroke-width="1.3" d="${Array.from({length:180},(_,i)=>{
    let h=1+Math.abs(Math.sin(i*.15)*Math.cos(i*.57)*Math.sin(i*1.31))*14;
    return "M"+(i*2)+" "+(16-h)+"v"+2*h;
  }).join("")}"/></svg>`;
  const fields=(key="搜索素材")=>row(ico("search")+`<input type="search" aria-label="${key}" placeholder="${key}" class="er-flex">`+'<output class="er-muted"></output>'+tool("clear","清空","close"),"er-field");
  const media=(name,i)=>btn("pick",name,"","er-item",`<span class="er-photo">${scene(i)}${i===0?'<i class="er-dot" aria-label="含选段"></i>':""}<span>${["07:56","01:04","08:14"][i]}</span></span><b>${html(name)}</b>`,`aria-pressed="${i===0}"`);
  const choice=(label,i,count,icon="folder",active=false)=>btn("choose",label,icon,"er-choice",html(label)+space+muted(count),`aria-pressed="${active}" data-index="${i}"`);
  function param(label="缩放",val=100,max=200,unit="%") {
    return row(`<span class="er-param-label">${label}</span><input aria-label="${label}" class="er-flex" type="range" min="0" max="${max}" value="${val}"><input type="number" value="${val}" min="0" max="${max}" aria-label="${label}数值">${unit}`+tool("reset","恢复默认值","undo"),"er-param")
  }
  const rail=()=>row(["属性","字幕","内容"].map((label,i)=>btn("select",label,"","er-rail",ico(["filter","cc","doc"][i],20)+label,`aria-pressed="${i===1}"`)).join(""),"er-tabs");
  const transport=()=>row(tool("prev","上一帧","previous")+tool("play","播放","play","er-action")+tool("next","下一帧","next"),"er-transport");
  const sourceLabel=()=>row(ico("clip")+"<b>采访原片</b>"+space+mono("07:56"),"er-head");
  const bar=()=>row(toggle("select","选择","cursorarrow",true)+toggle("select","切割","scissors")+rule+btn("cut","分割")+tool("undo","撤销","undo")+space+toggle("toggle","吸附","",true,true)+toggle("toggle","联动","",true,true)+tool("fit","缩放以适应","arrow.left.and.right"));
  function lanes(source=false,compact=false) {
    return `<div class="er-track" role="group" tabindex="0" aria-label="${source?"素材":"时间线"}浏览，使用方向键定位" data-domain="${source?"source":"timeline"}"><div class="er-window"><div class="er-ruler">${(source?["00:00","01:59","03:58","05:57"]:["06:34","06:38","06:42","06:46"]).map(mono).join("")}</div>
      ${!source?'<div class="er-band"><i></i><i></i></div>':""}
      ${!source||compact?row(["整理采访","从头听一遍","找到这句话"].map((a,i)=>`<span class="er-cue ${i===1?"er-changed":""}">${a}</span>`).join(""),"er-strip"):""}
      <div class="er-film">${Array.from({length:7},(_,i)=>scene(i%3)).join("")}</div>
      <div class="er-audio">${wave()}</div>
      <i class="er-bounds" hidden></i><i class="er-headline"></i></div></div>`;
  }
  const marks=()=>row(tool("outzoom","缩小","minus")+tool("fit","显示全部","arrow.left.and.right")+tool("inzoom","放大","add")+mono('<span data-zoom>1×</span>')+space+
     btn("in","标记入点","","er-tool","I")+btn("out","标记出点","","er-tool","O")+tool("unmark","清除入出点","close")+btn("add","加入时间线","add","er-primary"));
  const seekLabel=()=>'<output data-time class="er-mono">06:38</output>';
  const quote=()=>row(tool("grab","拖放片段","drag")+'<div class="er-flex er-copy"><b>以前要把录音从头再听一遍</b>'+muted("4.2 秒 · 采访原片")+'</div>'+tool("play","试听","play")+tool("ask","交给 Agent","spark")+btn("add","追加","add","er-primary"),"er-box er-quote");
  function picks(agent=false) {
    return `<div class="er-picks">${sample.slice(0,3).map((s,i)=>
       row(tool("grab","按住拖动，方向键排序","drag")+mono("0"+(i+1))+`<div class="er-flex er-copy">${html(s)}${agent?muted("采访原片　"+times[i]+"　→　00:0"+i*3):""}</div>`+tool("play","试听","play")+tool("add","添加这一段","add"),"er-pick").replace('<div class="er-row','<div draggable="true" class="er-row')).join("")}</div>`
  }
  const review=()=>`<div class="er-comparison">${row(ico("cc")+`<b>采访原片</b>`+space+mono("06:38"))}
    <div class="er-prose"><div class="er-muted"><s>以前要把路音从头再听一遍</s></div><div>以前要把<mark>录音</mark>从头再听一遍</div></div>
    ${row(muted("仅改这一处原话")+space+btn("apply","采用修改","ok","er-primary"))}</div>`;
  const events=()=>`<div class="er-options">${choice("全部素材",0,12,"stack",true)+choice("未分类",1,2,"folder")+choice("采访",2,6)+choice("空镜",3,4)}</div>`;
  const submit=()=>row(btn("dismiss","取消")+btn("start","开始识别","","er-primary"),"er-end");
  // Local specimen data only. The native client discovers its own CLI choices.
  const demoModels={"Codex":["GPT-6.3-Astra","GPT-6.2-Astra"],"Claude Code":["Opus 5.5","Fable 5.2"]};
  const picker=(kind,label,items)=>`<select class="er-${kind}" aria-label="${label}">${items.map(item=>`<option>${html(item)}</option>`).join("")}</select>`;
  const chatField=()=>title(ico("spark")+" Agent",picker("agent","选择 Agent",Object.keys(demoModels)))+`<div class="er-box er-composer"><textarea aria-label="描述剪辑" placeholder="描述你想要的剪辑…" rows="2"></textarea>${row(btn("mention","引用素材","","er-tool","@")+picker("model","选择模型",[])+space+ico("clip")+mono("00:06:38:04")+tool("send","发送","send","er-primary"))}</div>`;
  const title=(label,value)=>row("<b>"+label+"</b>"+space+value,"er-head");
  const c={
    Button:()=>row(btn("dismiss","取消")+btn("apply","更新此处","refresh")+btn("add","加入时间线","add","er-primary")+btn("export","导出","","",null,"disabled"),"er-center"),
    IconButton:()=>row(tool("undo","撤销","undo")+tool("edit","修改字幕","edit")+toggle("toggle","固定当前文稿","pin",true)+tool("shelf","加入悬挂清单","bag")+rule+tool("send","发送","send","er-primary"),"er-center"),
    LineIcon:()=>row(Object.keys(paths).map(k=>tool("identify",k,k)).join(""),"er-center er-wrap"),
    SegmentedControl:()=>row(seg(["文本","样式"])+rule+seg(["系统","浅色","深色"],2),"er-center"),
    TextField:()=>fields()+row(muted("采访原片、办公室 · 空镜、现场收音"),"er-help"),
    ParameterRow:()=>param()+param("不透明度",88,100),
    Status:()=>row(ico("refresh")+`<div class="er-flex">找不到采访原片<br>${muted("重新选择原文件即可恢复预览")}</div>`+btn("relink","重新链接")),
    HomeView:()=>title("项目",btn("new","新建项目","add","er-primary"))+row(media("人物访谈",0)+media("工作日记",1),"er-pool"),
    TabStrip:()=>row(tool("home","首页","home")+ico("book")+btn("rename","人物访谈","","er-tab")+rule+ico("clip")+btn("tab","访谈原版","","er-tab",null,'aria-pressed="true"')+btn("tab","精简版","","er-tab",null,'aria-pressed="false"')+tool("new","新建时间线","add"),"er-wrap"),
    EventTree:()=>`<details open><summary>${ico("book")} 人物访谈</summary>${events()}</details>`+btn("new","新建事件","add"),
    LibraryView:()=>fields()+row(media("采访原片",0)+media("办公室 · 空镜",1),"er-pool"),
    PreviewView:()=>`<div class="er-screen">${scene(1)}<span>采访原片　<output data-time>06:38</output></span><b>以前要把录音从头再听一遍</b></div>`+transport(),
    SourceFilmstrip:()=>sourceLabel()+lanes(true)+marks(),
    TimelinePanel:()=>bar(),
    TimelineCanvas:()=>bar()+lanes()+row(seekLabel()+space+transport()),
    TrackHeader:()=>row("<b>V1</b>"+toggle("toggle","显示轨道","eye",true)+toggle("toggle","锁定","lock")+space+muted("主画面"))+row("<b>A1</b>"+toggle("toggle","静音","",false,true).replace(">静音<",">M<")+toggle("toggle","独听","",false,true).replace(">独听<",">S<")+toggle("toggle","锁定声音","lock")+space+wave(),"er-trackhead"),
    InspectorRail:()=>rail(),
    InspectorView:()=>title("画面",seg(["适应","填充"]))+row(mono("1920 × 1080")+space+muted("29.97 帧/秒"))+'<details open><summary>变换</summary>'+param()+param("旋转",0,360,"°")+'</details>',
    TextInspector:()=>title("文字",seg(["常规","粗体"],1))+row('<input class="er-flex" aria-label="标题" value="让好故事自然发生">')+param("字号",64,144,"点")+row("文字颜色"+space+'<input type="color" aria-label="文字颜色" value="#ffffff">'),
    CaptionTable:()=>sourceLabel()+`<div class="er-lines">${sample.map((s,i)=>row(mono(times[i])+`<input aria-label="字幕 ${i+1}" value="${s}" class="er-flex">`,"er-line "+(i===1?"er-current":""))).join("")}</div>`,
    CaptionTrackChooser:()=>title("字幕轨",tool("new","新建字幕轨","add"))+choice("原声 · 中文",0,137,"cc",true)+choice("译文 · 英文",1,137,"cc"),
    CaptionReview:()=>row('<span class="er-cue er-changed">以前要把路音从头再听一遍</span>')+
      `<div class="er-comparison er-caption-diff"><div>以前要把<s>路</s><mark>录</mark>音从头再听一遍</div>
        ${row(btn("ignore","忽略")+space+btn("all","全部更新")+btn("apply","更新"))}</div>`,
    CaptionStyle:()=>title("样式预设",tool("new","保存为预设","add"))+row(["白字描边","半透明底","关键词"].map((v,i)=>btn("select",v,"","er-item",`<span class="er-photo er-preset">${scene(i)}<b>一起剪辑</b></span>${v}`,`aria-pressed="${i===0}"`)).join(""),"er-pool"),
    Recognition:()=>title("重新识别",seg(["本机","豆包"]))+muted("只识别时间线上能听到的声音，音频留在本机。")+'<label>参考文本（选填）<textarea rows="3" placeholder="人名、品牌或整篇稿件"></textarea></label>'+submit(),
    ContentWorkspace:()=>sourceLabel()+row(btn("select","正文")+toggle("toggle","加粗","",false,true).replace(">加粗<","><b>B</b><")+toggle("toggle","斜体","",false,true).replace(">斜体<","><em>I</em><")+space+tool("undo","撤销","undo"))+`<article class="er-prose">${mono("06:34")}<p><button data-op="seek">我每天都要整理采访记录。</button>以前要把录音从头再听一遍，现在只要找到这句话就能剪。</p>${mono("06:47")}<p>半小时就能交出第一版。</p></article>`,
    SelectionCard:()=>row(tool("edit","修改这条字幕","edit")+rule+tool("shelf","加入悬挂清单","bag"),"er-box er-center er-float")+quote(),
    ContentShelf:()=>title("悬挂选段",muted("3 段 · 12.8 秒")+btn("empty","清空"))+picks()+row(muted("拖购物车只加入可用的 2 段")+space+btn("prune","移除不可用项")),
    DocumentSearch:()=>row(ico("clip")+"<b>采访原片</b>"+space+toggle("toggle","固定当前文稿","pin")+tool("search","查找","search"))+'<div class="er-box er-pop">'+fields("查找文稿")+row(muted("搜到后按回车定位")+space+tool("prev","上一处","up")+tool("next","下一处","down"))+'</div>',
    AgentThread:()=>row('<span class="er-bubble">找出节省时间的原话</span>',"er-end")+'<div class="er-reading">这两句话说明了<b>前后变化</b>。</div>'+row(ico("stack")+"<b>2 个片段</b>"+space+btn("all","全部加入","add","er-primary"),"er-box")+row('<span class="er-bubble">只留第二句</span>',"er-end")+'<div class="er-reading">保留了他讲交付时间的这一句。</div>'+quote().replace("以前要把录音从头再听一遍","半小时就能交出第一版"),
    AssistantComposer:()=>chatField(),
    AgentMentions:()=>row('<div class="er-mention-left">'+choice("时间线",0,2,"clip",true)+choice("采访",1,1)+choice("空镜",2,1)+'</div><div class="er-options er-flex">'+media("采访原片",0)+choice("现场收音",1,"A1","clip")+'</div>',"er-mentions"),
    AgentSelectionList:()=>title("3 个片段 · 12.8 秒",seg(["堆叠","列表"],1))+picks(true)+row(muted("末尾　08:36")+space+btn("all","全部加入时间线","add","er-primary")),
    AgentSource:()=>sourceLabel()+lanes(true,true)+marks()+row(tool("play","预览","play")+muted("I 入点　O 出点")+space+seekLabel()),
    AgentRange:()=>title("访谈原版",seekLabel())+lanes(false,true)+row(tool("undo","撤销","undo")+btn("cut","切开","scissors")+space+transport()),
    AgentCorrection:()=>review(),
    Settings:()=>title("外观",seg(["深色","灰色","浅色","琥珀"]))+title("语言",seg(["中文","English"]))+title("减少动态效果",toggle("toggle","跟随系统","",true,true)),
    ExportSheet:()=>title("导出",seg(["视频","字幕","工程"]))+title("时间线",muted("访谈原版"))+row(ico("ok")+muted("素材全部在线，原声字幕可用"))+row(btn("dismiss","取消")+btn("export","导出","","er-primary"),"er-end"),
    ExportProgress:()=>title("访谈原版",mono("62%"))+row('<progress class="er-flex" aria-label="导出进度" value="62" max="100"></progress>'+btn("dismiss","取消"))
  };
  function specimen(name,options={}) {
    const root=document.createElement("section");
    root.className="er er-"+name;
    root.setAttribute("aria-label", String(options.label || name));
    root.innerHTML=c[name]()+'<output class="er-response" role="status" aria-live="polite"></output>';
    const one=selector=>root.querySelector(selector);
    const many=selector=>Array.from(root.querySelectorAll(selector));
    const report=(op,text)=>{
      one(".er-response").textContent=text;
      options.onAction?.(op,text);
    };
    if(name==="AssistantComposer") {
      const agent=one(".er-agent"),model=one(".er-model"),chosen=new Map();
      const loadModels=()=>{
        const entries=["默认模型",...demoModels[agent.value]];
        model.replaceChildren(...entries.map(label=>new Option(label,label)));
        model.value=chosen.get(agent.value)||entries[0];
        model.title=model.value;
      };
      agent.addEventListener("change", loadModels);
      model.addEventListener("change",()=>{chosen.set(agent.value,model.value);model.title=model.value});
      loadModels();
    }
    const target=one(".er-track"), source=target?.dataset.domain==="source";
    const length=source?476:16, initial=source?198:4;
    let zoom=1, t=initial, from=0, to=length, timer=0;
    const reduced=window.matchMedia?.("(prefers-reduced-motion: reduce)");
    const cuts=[];
    const clamp=(x,min,max)=>Math.max(min,Math.min(x,max));
    const stamp=v=>[Math.floor(v/60),Math.floor(v%60)].map(x=>String(x).padStart(2,"0")).join(":");
    function draw() {
      for(const out of many("[data-time]")) out.textContent=stamp(t+(source?0:394));
      if (!target) return;
      const pane=one(".er-window");
      pane.style.width=(zoom*100)+"%";
      one(".er-headline").style.left=(t/length*100)+"%";
      const bounds=one(".er-bounds");
      bounds.hidden=from===0&&to===length;
      bounds.style.left=(from/length*100)+"%";
      bounds.style.width=((to-from)/length*100)+"%";
      if(one("[data-zoom]")) one("[data-zoom]").textContent=zoom+"×";
      const x=target.clientWidth*zoom*t/length;
      if(x<target.scrollLeft || x>target.scrollLeft+target.clientWidth)
        target.scrollLeft=Math.max(0,x-target.clientWidth/2);
    }
    function halt(){
      clearInterval(timer);timer=0;
      for(const el of many('[data-op="play"][aria-pressed="true"]')) {
        el.innerHTML=ico("play");el.setAttribute("aria-pressed","false");el.setAttribute("aria-label",el.title);
      }
    }
    function transportAction(op,el) {
      if(["in","out","unmark"].includes(op) && !source) return false;
      switch(op) {
        case "inzoom": case "outzoom": case "fit":
          zoom=clamp(op==="fit"?1:zoom*(op==="inzoom"?2:0.5),1,16);break;
        case "in": from=Math.min(t,length-.04);if(from>=to) to=length;break;
        case "out": to=Math.max(.04,t);if(to<=from) from=0;break;
        case "unmark":from=0;to=length;break;
        case "prev":case "next":t=clamp(t+(op==="prev"?-1:1)/30,0,length);break;
        case "play":{
          const stop=el.getAttribute("aria-pressed")==="true";
          halt();if(stop)break;
          if(t>=to||t<from||!target)t=from;
          if(reduced?.matches){t=Math.min(to,t+4.2);report(op,"示例片段已定位到结尾");break}
          el.setAttribute("aria-pressed","true");el.setAttribute("aria-label","暂停");el.innerHTML=ico("pause");
          timer=setInterval(()=>{if(!root.isConnected||reduced?.matches){halt();return} t=Math.min(to,t+.1);draw();if(t>=to||(!target&&t>=4.2))halt()},100);
          break;
        }
        case "cut":{
          if(!target||t<=0||t>=length||cuts.some(k=>k.time===t))return false;
          const line=document.createElement("i");line.className="er-cut";line.style.left=t/length*100+"%";
          one(".er-window").append(line);cuts.push({line,time:t});report(op,"示例时间线已切开");break;
        }
        case "undo":if(!cuts.length)return false;cuts.pop().line.remove();report(op,"已撤销切割");break;
        default:return false
      }
      draw();return true
    }
    draw();
    let held=null;
    if(name==="ContentShelf") {
      const missing=many(".er-pick")[1],summary=one(".er-head .er-muted"),prune=one("[data-op=prune]");
      const clear=one("[data-op=empty]");
      const refresh=()=>{
        const remaining=many(".er-pick").length;
        summary.textContent=["0 段","","2 段 · 8.6 秒","3 段 · 12.8 秒"][remaining];
        prune.parentElement.hidden=!root.contains(missing);
        clear.disabled=!remaining;
      };
      missing.removeAttribute("draggable");
      missing.classList.add("er-missing");
      for(const b of missing.querySelectorAll("button"))b.disabled=true;
      missing.querySelector(".er-copy").insertAdjacentHTML("beforeend",muted("不可用 · 找不到原素材"));
      const remove=onlyInvalid=>{
        const entries=many(".er-pick");
        for(const item of entries)if(!onlyInvalid||item===missing)item.remove();
        clear.insertAdjacentHTML("beforebegin",btn("restore","撤销移除"));
        const restore=one("[data-op=restore]");
        restore.addEventListener("click",()=>{
          one(".er-picks").replaceChildren(...entries);
          restore.remove();clear.hidden=false;refresh();indexRows();clear.focus();
        });
        clear.hidden=true;refresh();indexRows();restore.focus();
      };
      clear.addEventListener("click",()=>remove(false));
      prune.addEventListener("click",()=>remove(true));
    }
    const indexRows=()=>many(".er-pick").forEach((el,i)=>{
      el.querySelector(".er-mono").textContent=("0"+(i+1)).slice(-2);
      if(name==="AgentSelectionList") {
        const tag=el.querySelector(".er-muted");
        tag.textContent=tag.textContent.split("→")[0]+"→　00:0"+i*3;
      }
    });
    function move(el,d) {
      const peer=d>0?el.nextElementSibling:el.previousElementSibling;
      if(!peer)return;
      if(d>0)peer.after(el);else peer.before(el);
      indexRows();el.querySelector("button").focus();
    }
    root.addEventListener("dragstart",e=>{
      held=e.target.closest(".er-pick,.er-quote");
      if(held&&e.dataTransfer)e.dataTransfer.setData("text/plain",held.querySelector(".er-copy").textContent);
    });
    root.addEventListener("dragover",e=>{
      const near=e.target.closest(".er-pick");
      if(!near||!held||held.parentElement!==near.parentElement)return;
      e.preventDefault();
      if(near!==held) {
        if(near.getBoundingClientRect().top+near.offsetHeight/2>e.clientY)near.before(held);else near.after(held);
        indexRows()
      }
    });
    root.addEventListener("dragend",()=>{held=null});
    one(".er-quote")?.setAttribute("draggable","true");
    const scrub=e=>{
      const rect=one(".er-window").getBoundingClientRect();
      if(rect.width) t=length*clamp((e.clientX-rect.left)/rect.width,0,1);
      draw();
    };
    target?.addEventListener("pointerdown",e=>{halt();target.focus();target.setPointerCapture(e.pointerId);scrub(e)});
    target?.addEventListener("pointermove",e=>{if(target.hasPointerCapture(e.pointerId))scrub(e)});
    const rename=el=>{
      if(el.hidden)return;
      const original=el.textContent;
      const edit=document.createElement("input");edit.value=original;edit.className="er-rename";
      edit.setAttribute("aria-label","重新命名");
      el.hidden=true;el.after(edit);edit.focus();edit.select();
      edit.addEventListener("keydown",e=>{if(e.isComposing)return;if(e.key==="Escape"){edit.value=original;edit.blur()}if(e.key==="Enter")edit.blur()});
      edit.addEventListener("blur",()=>{el.textContent=edit.value.trim()||original;el.hidden=false;el.title=el.textContent;el.setAttribute("aria-label",el.title);edit.remove();el.focus()},{once:true})
    };
    const search=el=>{
      const available=name==="DocumentSearch"?sample:names;
      const key=el.value.trim().toLowerCase();
      one(".er-field output").textContent=key?available.filter(x=>x.toLowerCase().includes(key)).length+" 条":"";
      for(const x of many(".er-pool button")) x.hidden=!x.textContent.toLowerCase().includes(key);
    };
    root.addEventListener("input",e=>{
      const el=e.target;
      if(el.type==="search")search(el);
      if(el.closest(".er-param")){
        for(const other of el.closest(".er-param").querySelectorAll("input"))
          if(el!==other)other.value=clamp(+el.value,+el.min,+el.max);
      }
      if(el.type==="color") one(".er-flex[type=text],input[aria-label=标题]").style.color=el.value;
    });
    root.addEventListener("dblclick",e=>{
      const el=e.target.closest('[data-op=tab]');if(el)rename(el);
      if(e.target.type==="number")e.target.closest(".er-param").querySelector("button").click()
    });
    root.addEventListener("keydown",e=>{
      if(e.isComposing)return;
      const el=e.target;
      const k=e.key;
      if(el.type==="search"&&k==="Escape"){el.value="";search(el);if(one(".er-pop"))one(".er-pop").hidden=true;return}
      if(el.tagName==="TEXTAREA"&&name==="AssistantComposer"&&k==="Enter"&&!e.shiftKey){e.preventDefault();one("[data-op=send]").click();return}
      if(el.closest(".er-line")&&k==="Enter"){
        e.preventDefault();
        const line=el.closest(".er-line"),p=el.selectionStart;
        if(!p||p>=el.value.length)return;
        const next=line.cloneNode(true),field=next.querySelector("input");
        field.value=el.value.slice(p);el.value=el.value.slice(0,p);
        const time=line.querySelector(".er-mono").textContent.split(":");
        next.querySelector(".er-mono").textContent=stamp(+time[0]*60+ +time[1]+2);
        line.after(next);line.classList.remove("er-current");field.focus();field.setSelectionRange(0,0);return
      }
      if(el.closest("input,textarea,select"))return;
      if(el.closest(".er-pick")&&["ArrowUp","ArrowDown"].includes(k)){e.preventDefault();move(el.closest(".er-pick"),k==="ArrowUp"?-1:1);return}
      if(el.closest(".er-seg")&&["ArrowLeft","ArrowRight"].includes(k)){
        const list=Array.from(el.parentElement.children),i=list.indexOf(el);
        e.preventDefault();const next=list[(i+(k==="ArrowLeft"?-1:1)+list.length)%list.length];next.focus();next.click();return
      }
      if(!target)return;
      const op=e.metaKey||e.ctrlKey?({"=":"inzoom","+":"inzoom","-":"outzoom",k:"cut"})[k.toLowerCase()]:
        ({i:"in",o:"out",arrowleft:"prev",arrowright:"next"," ":"play"})[k.toLowerCase()];
      if(op&&(op!=="play"||one("[data-op=play]"))&&transportAction(op,one("[data-op=play]"))) e.preventDefault()
    });
    function activate(el,op) {
      const label=el.title;
      if(["empty","prune","restore"].includes(op))return;
      if(transportAction(op,el)) return;
      if(name==="AgentSelectionList"&&(op==="add"||op==="all")) {
        const button=one("[data-op=all]");
        report(op,op==="add"?"已加入 1 段":"已加入 3 段");
        if(op==="all"){button.lastChild.textContent="再次全部加入";button.title="再次全部加入";button.setAttribute("aria-label",button.title)}
        return
      }
      if(["choose","pick","select","tab"].includes(op)){
        for(const peer of el.parentElement.children)if(peer.dataset.op===op)peer.setAttribute("aria-pressed",String(peer===el));
        if(name==="Recognition")one(".er-muted").textContent=label==="豆包"?"会把音频发给豆包，整篇参考稿留在本机。":"只识别时间线上能听到的声音，音频留在本机。";
        if(name==="Settings"&&["深色","灰色","琥珀","浅色"].includes(label))root.dataset.theme=({"深色":"dark","灰色":"grey","琥珀":"amber","浅色":"light"})[label];
        if(name==="AgentSelectionList"&&op==="select")one(".er-picks").classList.toggle("er-stacked",label==="堆叠");
        if(name==="AgentMentions"&&el.closest(".er-mention-left")){
          const i=+el.dataset.index;
          one(".er-mentions .er-options").innerHTML=media(names[i===2?1:0],i===2?1:0)+(i===0?choice("现场收音",1,"A1","clip"):"");
        }
        options.onAction?.(op,label);return
      }
      if(op==="toggle"){
        const on=el.getAttribute("aria-pressed")!=="true";
        el.setAttribute("aria-pressed",String(on));
        if(el.title==="固定当前文稿")report(op,on?"切换素材时保留当前文稿":"跟随当前选择");
        if(name==="ContentWorkspace")one("article").style[el.title==="加粗"?"fontWeight":"fontStyle"]=on?(el.title==="加粗"?"600":"italic"):"";
        return
      }
      if(op==="rename"){rename(el);return}
      if(op==="clear"){const input=one("input[type=search]");input.value="";search(input);input.focus();return}
      if(op==="reset"){for(const input of el.closest(".er-param").querySelectorAll("input"))input.value=input.defaultValue;return}
      if(op==="search"){const pop=one(".er-pop");pop.hidden=!pop.hidden;if(!pop.hidden)one("input").focus();return}
      if(op==="mention"){const t=one("textarea");t.value+="@采访原片 ";t.focus();return}
      if(op==="send"&&one("textarea")){const t=one("textarea");if(!t.value.trim()){t.focus();return}report(op,"示例消息 · "+t.value.trim());t.value="";return}
      if(op==="ignore"&&name==="CaptionReview"){
        one(".er-changed")?.classList.remove("er-changed");
        one(".er-comparison").innerHTML=row("保留原文"+space+btn("reset-demo","撤销","undo"));
        options.onAction?.(op,label);return
      }
      if((op==="apply"||op==="all")&&one(".er-comparison")){
        const changed=one(".er-changed");if(changed){changed.classList.remove("er-changed");changed.textContent="以前要把录音从头再听一遍"}
        one(".er-comparison").innerHTML=row(ico("ok")+"已更新示例字幕"+space+btn("reset-demo","撤销","undo"));
        if(one("[data-op=all]"))one("[data-op=all]").disabled=true;
        options.onAction?.(op,label);return
      }
      if(op==="reset-demo"){const next=specimen(name,options);root.replaceWith(next);return}
      if(op==="dismiss"&&name==="ExportProgress"){one("progress").value=0;one(".er-mono").textContent="已取消";el.disabled=true;return}
      if(op==="identify"){report(op,label);return}
      report(op,"示例 · "+label)
    }
    root.addEventListener("click",e=>{
      const el=e.target.closest("button[data-op]");
      if(el&&!el.disabled)activate(el,el.dataset.op);
      else if(e.target.closest(".er-stacked"))one(".er-seg button:last-child").click();
    });
    return root
  }
  window.Editroom=Object.freeze(Object.fromEntries(Object.keys(c).map(key=>[key,opts=>specimen(key,opts)])));
})();
