// Deadline Desk. All interaction times are in milliseconds on the audio output timeline.
function deskRevision(cue, history, correct) {
  const {targets, start, end} = cue;
  const edits = history.filter(e => targets.includes(e.cell) && e.input >= start);
  const attempted = new Set(edits.map(e=>e.cell));
  const timed = cue.prorate ? targets.filter(cell=>attempted.has(cell)) : targets;
  const weight = timed.length/targets.length;
  const attempt = edits[0];
  const first = edits.find(e => e.ok);
  const done = targets.every(correct);
  let settled = null;
  if (done && first) {
    // Reopening a correct cell is harmless. An incorrect overwrite resets completion.
    const last = timed.map(cell => {
      const writes = edits.filter(e => e.cell === cell);
      return writes.find((e, i) => e.ok && writes.slice(i).every(w => w.ok))?.commit;
    });
    if (last.every(Number.isFinite)) settled = Math.max(...last);
  }
  const responseMs = first ? first.input - end : null;
  const completeMs = settled === null ? null : settled - end;
  const fade = (ms, full, span) => Math.max(0, Math.min(1, 1 - (ms-full)/span));
  return {clip:cue.clip, targets, speechStartMs:start, speechEndMs:end, done,
    firstAttemptMs:attempt ? attempt.input-end : null, responseMs, completeMs, editMs:settled === null ? null : settled-first.input,
    timedCells:timed.length,responsePoints:settled === null ? 0 : fade(responseMs,2000,13000)*150*weight,
    completePoints:settled === null ? 0 : fade(completeMs,5000+3000*(timed.length-1),20000)*150*weight};
}

function deskSum(formula, n, col='B') {
  if(typeof formula!=='string')return false;
  const expr = (formula || '').replace(/[$\s]/g,'').toUpperCase();
  if (expr === '=SUM('+col+'2:'+col+(n+1)+')') return true;
  const args = expr.match(/^=SUM\(([^()]+)\)$/)?.[1].split(/[,;]/) ?? expr.slice(1).split('+');
  return expr.startsWith('=') && args.length === n &&
    Array.from({length:n},(_,i)=>col+(i+2)).every(s=>args.includes(s));
}

Arena.register('desk', ({root, level, lang, t, advanced, sound, output, rand, log, frame, cleanup, finish, invalidate})=>{
 const count = [3,4,5,5,6][level-1], limit = [60,80,95,110,120][level-1]*1000;
 const names = t(['日出','露营','海岛','花市','雪山','夜车'],['Sunrise','Camping','Island','Flowers','Summit','Night train']);
 const headers = t(['视频','播放量','点赞数','预算','平均时长 (秒)'],['Video','Views','Likes','Budget','Avg. sec']);
 if (level===1) headers.pop();
 const pick = n => Math.floor(rand()*n);
 const rows = names.slice(0,count).map((name,id)=>({id,name,views:1200+pick(7900),likes:80+pick(600),seconds:23+pick(153)}));
 for(let i=count-1;i>0;i--){const j=pick(i+1);[rows[i],rows[j]]=[rows[j],rows[i]]}
 const sheetRows=rows.slice();
 if(advanced){
  // Sattolo's algorithm moves every row without changing the dashboard order.
  for(let i=count-1;i>0;i--){const j=pick(i);[sheetRows[i],sheetRows[j]]=[sheetRows[j],sheetRows[i]]}
  const used=new Set();
  for(const row of rows){while(used.has(row.likes))row.likes++;used.add(row.likes)}
 }
 const first=pick(3), second=(first+1+pick(2))%3, changed=pick(count);
 const alternate=rand()>=.5;
 const updated=rows[changed].views+15+pick(115);
 const goals={}, keep={}, plan=[], history=[], totalCell='B'+(count+2);
 const address=(r,c)=>String.fromCharCode(65+c)+(r+1);
 const header = {bg:{rgb:'#196C61'},cl:{rgb:'#ffffff'},bl:1,ht:2,vt:2,fs:11};
 const normal = {ht:2,vt:2,fs:12};
 const cellData={0:{}};
 headers.forEach((v,i)=>{cellData[0][i]={v,s:header};keep[address(0,i)]=v});
 sheetRows.forEach((r,i)=>{
   const y=i+1;
   cellData[y]={};
   headers.forEach((_,c)=>{
     const v=c===0?r.name:c===3?100:undefined;
     cellData[y][c]={v,s:{...normal,bg:{rgb:c===0?'#E8F3EF':c===3?'#FFF4D9':i%2?'#F4F8FB':'#FFFFFF'},bl:c===0?1:0}};
   });
   keep[address(y,0)]=r.name;
   keep[address(y,3)]=100;
   goals[address(y,1)]=r.views;
   goals[address(y,2)]=r.likes;
 });
 if(level>=4){
   const title=t('合计','Total');
   cellData[count+1]={0:{v:title,s:header},1:{s:{...normal,bg:{rgb:'#DBF6ED'},bl:1}}};
   if(advanced&&level===5)cellData[count+1][2]={s:{...normal,bg:{rgb:'#DBF6ED'},bl:1}};
   keep[address(count+1,0)]=title;
 }
 const base=Object.keys(goals);
 function add(clip,gap,label,targets) {
   if(targets) Object.assign(goals,targets);
   plan.push({clip:'desk_'+clip,gap,label,prorate:advanced,targets:targets && Object.keys(targets)});
 }
 function budget(id,variant) {
   const cell='D'+(sheetRows.findIndex(r=>r.id===id)+2);
   delete keep[cell];
   add((variant?'more':'budget')+id,330,names[id]+t('预算',' budget'),{[cell]:(variant?[600,400,800]:[300,500,200])[id]});
 }
 add('brief',650);
 add('wait',level===1?3400:2100);
 budget(first,alternate);
 if(level>=2) add('time',3000,t('补时长','Watch time'),Object.fromEntries(sheetRows.map((r,i)=>['E'+(i+2),r.seconds])));
 if(level>=3) add('refresh',4300,t('刷新播放量','New views'),{['B'+(sheetRows.indexOf(rows[changed])+2)]:updated});
 if(level===5){add('again',2150);budget(second,!alternate)}
 if(advanced&&level>=3){
   const eligible=sheetRows.map((r,i)=>({likes:r.likes,cell:'D'+(i+2)})).filter(r=>r.cell in keep);
   const winner=eligible.sort((a,b)=>b.likes-a.likes)[0].cell;
   delete keep[winner];
   add('bonus',2400,t('追加预算','Budget bonus'),{[winner]:150});
 }
 if(level>=4) add('total',2750,t('播放量合计','Views total'),{[totalCell]:'sum'});
 if(advanced&&level===5)add('likes',2200,t('点赞合计','Likes total'),{['C'+(count+2)]:'likes'});
 const tasks=plan.filter(c=>c.targets);
 const report=t('运营周报','Weekly report');
 const model={id:'weekly',name:report,sheetOrder:['report'],sheets:{report:{
   id:'report',name:report,rowCount:30,columnCount:12,defaultRowHeight:level===5?35:39,
   columnData:{0:{w:117},1:{w:102},2:{w:96},3:{w:96},4:{w:133}},defaultColumnWidth:85,cellData
 }}};
 const $=s=>root.querySelector(s);
 root.innerHTML='<div class="dd"><header><div class="dd-face">M</div><div><b>'+t('米娅 · 内容组','Mia · Content')+'</b><div id="dd-status">'+t('正在打开周报…','Opening report…')+'</div></div><div class="dd-wave">'+
 Array.from({length:21},(_,i)=>'<i style="--i:'+i+'"></i>').join('')+'</div><time>--:--</time><button disabled id="dd-send">'+t('提交周报','Submit')+' ↗</button></header>'+
 '<div class="dd-grid"><section><h3><i></i>'+t('视频后台','Video analytics')+'<small id="dd-live">'+t('实时','Live')+'</small></h3>'+
 '<div class="dd-data"><div class="dd-row dd-label"><span>'+headers[0]+'</span><span>'+headers[1]+'</span><span>'+headers[2]+'</span><span>'+t('均时 / 秒','Avg. sec')+'</span></div>'+
 rows.map((r,i)=>'<div class="dd-row"><b><i class="dd-pic p'+r.id+'"></i>'+r.name+'</b><span id="dd-v'+i+'">'+r.views+'</span><span>'+r.likes+'</span><span>'+r.seconds+'</span></div>').join('')+
 '</div><footer id="dd-feed">'+t('数据同步正常','Dashboard synced')+'</footer></section>'+
 '<section><h3><span class="dd-file">▦</span>'+report+'<small>Univer Sheets</small></h3><iframe title="'+report+'" id="dd-sheet"></iframe></section></div>'+
 '<div class="dd-bottom"><span>'+t('单击输入　↵ 确认　Tab 向右','Click to type　↵ Confirm　Tab Next')+'</span><span id="dd-hint">'+t('通话结束后可提交','Submit after the call')+'</span></div></div>';
 const editor=$('#dd-sheet'), send=$('#dd-send');
 let closed=false, submitting=false, engine, epoch, refreshed=false;
 const sources=[];
 cleanup(()=>{closed=true;for(const src of sources)src.stop();engine?.dispose()});
 function fail(error){
   if(closed)return;
   console.error(error);invalidate();
   finish(0,{[t('编辑器或声音','Editor or audio')]:t('请用新版桌面浏览器重试','Retry with a current desktop browser')},false);
 }
 // Use the speaker clock where available. A background tab invalidates the round.
 function now(){
   const stamp=sound.getOutputTimestamp?.();
   const seconds=stamp?.performanceTime>0 ?
     stamp.contextTime+Math.max(0,performance.now()-stamp.performanceTime)/1000 :
     sound.currentTime-(sound.outputLatency||0)-(sound.baseLatency||0);
   return Math.round((seconds-epoch)*1000);
 }
 function schedule(){
   let cursor=0;
   for(const c of plan){
     const raw=atob(window.ArenaClips[lang][c.clip]);
     const pcm=new Int16Array(Uint8Array.from(raw,x=>x.charCodeAt(0)).buffer);
     const buffer=sound.createBuffer(1,pcm.length,24000), samples=buffer.getChannelData(0);
     for(let i=0;i<pcm.length;i++)samples[i]=pcm[i]/32768;
     const src=sound.createBufferSource();
     src.buffer=buffer;src.connect(output);sources.push(src);
     cursor+=c.gap;
     // Ignore leading padding and the synthesis tail, including the fade to silence.
     let a=0,b=pcm.length-1;
     while(a<b && Math.abs(pcm[a])<420)a++;
     while(b>a && Math.abs(pcm[b])<420)b--;
     c.at=cursor;c.start=Math.round(cursor+a/24);c.end=Math.round(cursor+b/24);
     cursor+=buffer.duration*1000;
   }
   epoch=sound.currentTime;
   sources.forEach((s,i)=>s.start(epoch+plan[i].at/1000));
   log('desk-plan',{epoch,clock:sound.getOutputTimestamp?'output':'context',plan,limit,sheetOrder:sheetRows.map(r=>r.name),rows:rows.map(r=>({...r})),updated,changed});
 }
 let current='', values={}, draft=null;
 const expressions={},formulaStarts={};
 const same=(a,b)=>b==='sum'?deskSum(a,count):b==='likes'?deskSum(a,count,'C'):typeof b==='number'?typeof a==='number' && a===b:a===b;
 const right=cell=>same(values[cell],goals[cell]);
 function scan(){
   const data=engine.sheet.getRange(0,0,count+2,headers.length).getCellDataGrid();
   const at=now();
   data.forEach((row,r)=>row.forEach((v,c)=>{
     const cell=address(r,c),expr=v?.f||'';
     // Grade arithmetic by its evaluated value. The two totals require actual references.
     const numeric=advanced&&typeof goals[cell]==='number';
     const value=numeric?(v?.v??null):(expr||(v?.v??null));
     if(values[cell]===value && expressions[cell]===expr)return;
     const start=draft?.cell===cell?draft.ms:at;
     if(expressions[cell]!==expr)formulaStarts[cell]=start;
     expressions[cell]=expr;
     const previous=values[cell];
     values[cell]=value;
     if(previous===undefined)return;
     const input=expr?formulaStarts[cell]:start;
     const event={cell,input,commit:Math.max(input,at),value,expr,ok:right(cell)};
     history.push(event); log('desk-write',event);
   }));
 }
 function observe(){
   const {api}=engine;
   scan();
   api.addEvent(api.Event.SheetEditChanging,e=>{
     const cell=address(e.row,e.column);
     if(draft?.cell===cell || e.value.toPlainText()===String(values[cell]??''))return;
     draft={cell,ms:now()};log('desk-input',draft);
   });
   api.addEvent(api.Event.SheetValueChanged,scan);
   if(advanced)api.getFormula().calculationResultApplied(()=>{if(!closed)scan()});
   api.addEvent(api.Event.SheetEditEnded,()=>{scan();draft=null});
 }
 function update(){
   if(submitting)return;
   const ms=now();
   if(ms>=limit){submit();return}
   const s=Math.ceil((limit-ms)/1000);
   const clock=Math.floor(s/60)+':'+String(s%60).padStart(2,'0');
   if($('time').textContent!==clock)$('time').textContent=clock;
   const cue=plan.find(c=>ms>=c.start && ms<c.end), ended=ms>=plan.at(-1).end;
   if(cue!==current){
     current=cue;
     if(cue)log('voice',{clip:cue.clip,start:cue.start,end:cue.end,observed:ms});
     $('.dd-wave').classList.toggle('talk',!!cue);
   }
   const status=ended?t('通话结束','Call ended'):cue?t('正在说话','Speaking'):t('通话中','On call');
   if($('#dd-status').textContent!==status)$('#dd-status').textContent=status;
   if(ended&&!submitting&&send.disabled){
     send.disabled=false;$('#dd-hint').textContent=t('核对后提交周报','Review and submit');
   }
   if(level>=3 && !refreshed && ms>=plan.find(c=>c.clip==='desk_refresh').start){
     refreshed=true;
     const label=$('#dd-v'+changed);
     label.textContent=updated;label.classList.add('dd-new');
     $('#dd-feed').textContent=rows[changed].name+' · '+rows[changed].views+' → '+updated;
     $('#dd-live').textContent=t('已刷新','Updated');
     log('desk-refresh',{ms,changed,updated});
   }
 }
 function grade(){
   const intact=Object.entries(keep).every(([cell,v])=>same(values[cell],v));
   const filled=base.filter(right).length;
   const results=tasks.map(c=>deskRevision(c,history,right));
   const done=results.filter(r=>r.done).length;
   const avg=field=>Math.round(results.reduce((sum,r)=>sum+r[field],0)/tasks.length);
   const response=avg('responsePoints'),completion=avg('completePoints');
   const accuracy=Math.round(500*filled/base.length+150*done/tasks.length+(intact?50:0));
   const score=accuracy+response+completion;
   const fmt=ms=>ms===null?'—':(ms/1000).toFixed(2);
   const metrics={
     [t('表格与改口','Accuracy')]:accuracy+' / 700',
     [t('基础数据','Data')]:filled+' / '+base.length,
     [t('改口完成','Revisions')]:done+' / '+tasks.length,
     [t('保留原表','Preserved')]:intact?'✓':'×',
     [t('响应速度','Response')]:response+' / 150',
     [t('完成速度','Completion')]:completion+' / 150',
     [t('改动项目','Change')]:t('起改 / 改完 / 用时（秒）','Start / Finish / Edit (s)')
   };
   results.forEach((r,i)=>metrics[tasks[i].label]=(r.done?'✓ ':'× ')+fmt(r.responseMs)+' / '+fmt(r.completeMs)+' / '+fmt(r.editMs));
   const wrong=Object.entries({...goals,...keep}).filter(([k,v])=>!same(values[k],v)).map(([k])=>k);
   if(wrong.length)metrics[t('需核对','Review')]=wrong.join(', ');
   log('desk-score',{accuracy,response,completion,results,values,goals,keep,wrong});
   finish(score,metrics,score>=700 && intact && filled/base.length>=.8 && done===tasks.length);
 }
 async function submit(){
   if(submitting||closed)return;
   submitting=true;send.disabled=true;
   try{
     if(engine.book.isCellEditing())await engine.book.endEditingAsync(true);
     if(closed)return;
     if(advanced)await engine.api.getFormula().onCalculationResultApplied(2500);
     if(!closed){scan();grade()}
   }catch(e){fail(e)}
 }
 async function open(){
   const bytes=Uint8Array.from(atob(window.DeskSheetGzip),x=>x.charCodeAt(0));
   const stream=new Blob([bytes]).stream().pipeThrough(new DecompressionStream('gzip'));
   const [js,css]=await new Response(stream).json();
   if(closed)return;
   const doc=editor.contentDocument;
   doc.open();
   doc.write('<!doctype html><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="default-src \x27none\x27; style-src \x27unsafe-inline\x27; script-src \x27unsafe-inline\x27; img-src data: blob:; font-src data:"><style>html,body,#editor{width:100%;height:100%;margin:0}</style><div id="editor"></div>');
   doc.close();
   for(const [tag,source] of [['style',css],['script',js]]){
     const el=doc.createElement(tag);el.textContent=source;doc.head.appendChild(el);
   }
   engine=editor.contentWindow.createDeskSheet(lang,model);
   await sound.resume();
   if(closed)return;
   schedule();observe();
   send.onclick=submit;frame(update);
 }
 open().catch(fail);
});
