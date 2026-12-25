Arena.register('stop',g=>{
 const {root,level,rand,t}=g;
 const count=3+level,interval=5200-level*380,go=! (level>=3&&rand()<.22);
 const start=1800,order=['stop_sam','stop_keep','stop_quote','stop_train','stop_radio','stop_check'];
 for(let i=order.length-1;i>0;i--){const j=Math.floor(rand()*(i+1));[order[i],order[j]]=[order[j],order[i]]}
 const commands=Array.from({length:count},(_,i)=>order[i%6]);
 const at=go?2+Math.floor(rand()*(count-2)):-1;
 if(go)commands[at]=rand()<.5?'stop_nova':'stop_wait';
 const cueTime=i=>start+i*interval,duration=cueTime(count);
 const prints=Array.from({length:Math.ceil(duration/1150)+1},()=>Math.floor(rand()*30));
 root.innerHTML=`<style>
 .lab{height:100%;padding:24px 50px;background:linear-gradient(125deg,#101f3f,#293e6e);text-align:center}
 .lab .stats{display:flex;align-items:center;justify-content:space-between;font-size:20px}
 .lab .notice{color:#b2d1ff;font-size:19px}.lab .desk{height:345px;position:relative}
 .lab .machine{position:absolute;top:32px;left:50%;transform:translateX(-50%);width:410px;height:96px;background:linear-gradient(#708ac4,#475f9a);border-radius:24px;box-shadow:inset 0 6px 0 #ffffff17,0 24px 30px #07142a40}
 .lab .machine:after{content:'';display:block;background:#131c36;width:350px;height:18px;border-radius:12px;margin:56px auto}
 .lab .machine:before{content:'';position:absolute;top:23px;right:36px;width:13px;height:13px;background:#91f7cf;border-radius:100%}
 .lab .paper{position:absolute;top:98px;left:50%;width:284px;margin-left:-142px;background:#fff9ee;padding:9px 9px 21px;box-shadow:0 16px 32px #0004;border-radius:3px;animation:eject .25s}
 @keyframes eject{from{transform:translateY(-18px);opacity:.2}}
 .lab .controls{display:flex;gap:22px;justify-content:center}
 #stage .lab button{background:#abf5db;color:#142d49;font-weight:700;font-size:22px;padding:18px 45px;border-radius:18px;box-shadow:0 5px 0 #05112a66}
 #stage .lab .halt{background:#ff8d8c;color:#411b2b}
 .lab button:disabled{opacity:.45}.lab .meter{height:6px;border-radius:7px;background:#ffffff22;overflow:hidden;margin-top:26px}
 .lab .meter i{display:block;height:100%;background:#9fdbff}.lab .message{height:38px;margin:10px 0;font-size:18px}
 </style><div class="lab"><div class="stats"><b>${t('小诺的冲印店','Nova’s photo lab')}</b><div class="notice">${t('继续打印，直到有人叫小诺停下','Keep printing until Nova is told to stop')}</div><b id="printed">0</b></div><div class="desk"><div class="machine"></div><div id="tray"></div></div><div class="controls"><button id="print">${t('打印下一张','Print next')}　↵</button><button id="halt" class="halt">${t('停机','Stop')}　${t('空格','Space')}</button></div><div class="message"></div><div class="meter"><i></i></div></div>`;
 const q=s=>root.querySelector(s),printer=q('#print'),halt=q('#halt'),tray=q('#tray');
 const t0=performance.now();let ready=true,n=0,done=false,threshold=Infinity,late=0;
 function card(){tray.innerHTML='<div class="paper">'+postcard(prints[n%prints.length])+'</div>'}
 card();
 function print(){
  if(!ready||done)return;
  ready=false;printer.disabled=true;
  const time=performance.now()-t0;
  if(time>threshold+320)late++;
  g.log('print',{n,late:time>threshold+320});
  q('#printed').textContent=++n;card();
  g.after(()=>{ready=true;printer.disabled=false},1150)
 }
 function finish(stopped){
  if(done)return;done=true;
  const ms=performance.now()-t0,delta=Math.round(ms-threshold),match=go?stopped&&delta>=0:!stopped;
  const needed=Math.max(1,Math.floor((go&&isFinite(threshold)?threshold:duration)/1550));
  const progress=Math.min(1,Math.max(0,n-late)/needed),fast=!go||delta<1000;
  const ok=match&&progress>=.65&&late<=1&&(!go||delta<=2400);
  const score=progress*(match?800+200*(fast?1:Math.max(0,1-(delta-1000)/1500)):260)*Math.max(0,1-late*.2);
  q('.message').textContent=!match?(stopped?t('这句不该停','No stop requested'):t('错过了停令','Missed the cue')):ok?t('处理正确！','Well played!'):t('记得持续打印','Keep the printer busy');
  g.log('decision',{stopped,match,go,delta:go?delta:null,late});printer.disabled=halt.disabled=true;
  g.after(()=>g.finish(score,{[t('打印张数','Prints')]:n,[t('判断','Decision')]:match?'✓':'×',[t('停令后多印','Extra prints')]:late,[t('停令后反应','Response')]:go&&match?delta+' ms':'—'},ok),1100)
 }
 printer.onclick=print;halt.onclick=()=>finish(true);
 g.on(window,'keydown',e=>{if(e.repeat||!['Enter','Space'].includes(e.code))return;e.preventDefault();if(e.code==='Enter')print();else finish(true)});
 commands.forEach((key,i)=>g.after(()=>{
  if(done)return;
  const length=g.say(key);
  // Estimated word onsets in the frozen audio. Re-align after changing either take.
  if(i===at)threshold=performance.now()-t0+(key==='stop_nova'?t(820,760):t(640,720));
  g.log('cue',{key,length,stop:i===at,decisionMs:i===at?Math.round(threshold):null})
 },cueTime(i)));
 g.frame(now=>{q('.meter i').style.width=Math.min(100,100*(now-t0)/duration)+'%'});
 g.after(()=>finish(false),duration)
});
