// A match is the complete interval pattern. Exclude accidental matches across joins.
function chorusSection(level,rand,previous=null){
 const pick=n=>Math.floor(rand()*n);
 function shuffle(items){
  for(let i=items.length-1;i>0;i--){const j=pick(i+1);[items[i],items[j]]=[items[j],items[i]]}
  return items;
 }
 const tunes=[
  [0,4,7,12,7,4,2],[12,7,4,7,12,9,7],[7,5,4,0,7,9,5],[0,7,5,4,0,2,7],
  [4,5,9,7,2,5,4],[9,7,2,4,5,0,4]
 ].map(notes=>level===1?notes.slice(0,5):notes);
 const equal=(a,b)=>a.every((x,i)=>x-a[0]===b[i]-b[0]);
 const pool=tunes.filter(m=>!previous||!equal(m,previous));
 const target=pool.splice(pick(pool.length),1)[0];
 const n=target.length,continuous=level>=4;
 const hits=level===5?2:level===4?4:3;
 const count=level===5?(previous?6:5):6+level;
 const roles=shuffle(Array.from({length:count},(_,i)=>i<hits?'hit':previous&&i<hits+2?'old':'miss'));
 const shifts=shuffle([-5,5,0,5].slice(0,hits));
 const timbres=shuffle(['sine','triangle','sine']);
 const edits=shuffle(Array.from({length:n},(_,i)=>i));
 const scale=[0,2,4,5,7,9,12];
 const parts=[],stream=[];
 let onset=0,hitIndex=0;
 for(const role of roles){
  let notes=(role==='old'?previous:target).slice();
  if(role==='miss'){
   if(level===1)notes=pool[pick(pool.length)];
   else{
    const index=edits.pop();
    const options=scale.filter(p=>p!==notes[index]&&p!==notes[index-1]&&p!==notes[index+1]);
    notes[index]=options[pick(options.length)];
   }
  }
  const shift=level<3||role==='old'?0:role==='hit'?shifts[hitIndex]:[-5,0,5][pick(3)];
  notes=notes.map(p=>p+shift);
  if(continuous){
   // Keep the lead line going for a variable number of beats between phrases.
   const length=1+pick(4);
   let bridge;
   for(let attempt=0;attempt<16;attempt++){
    bridge=Array.from({length},()=>scale[pick(scale.length)]);
    const join=stream.slice(1-n).concat(bridge,notes.slice(0,n-1));
    const ambiguous=join.some((_,i)=>{
     if(i+n>join.length)return false;
     const run=join.slice(i,i+n);
     return equal(run,target)||(previous&&equal(run,previous));
    });
    if(!ambiguous)break;
    // The large interval on either side of this fallback cannot occur in a target.
    bridge=Array(length).fill(-15);
   }
   stream.push(...bridge);
   onset=stream.length;
  }
  const type=continuous?'triangle':role==='hit'?timbres[hitIndex]:pick(2)?'sine':'triangle';
  parts.push({onset,notes,role,type});
  if(role==='hit')hitIndex++;
  if(continuous)stream.push(...notes);
  else onset+=n+2;
 }
 return {target,parts,stream,beats:continuous?stream.length:onset};
}

Arena.register('chorus',g=>{
 const {root,rand,t,sound:a,level}=g;
 root.innerHTML=`<style>.chorus{position:relative;height:100%;text-align:center;background:linear-gradient(#0c143e,#412f78 60%,#bd6c9b);color:white}
 .chorus canvas{position:absolute;inset:0}.chorus .hud{position:absolute;top:28px;width:100%;font-size:24px;font-weight:650}.chorus .note{position:absolute;top:88px;width:100%;color:#f1d8fd;font-size:18px}
 #stage .chorus button{position:absolute;bottom:44px;left:50%;transform:translateX(-50%);font-size:22px;font-weight:700;border-radius:24px;color:#371c47;background:#ffcc73;padding:19px 37px;box-shadow:0 6px 0 #ad6242}#stage .chorus button:active{bottom:40px}
 #stage .chorus button:disabled{opacity:.55;filter:grayscale(1)}.chorus .fill{position:absolute;bottom:0;height:6px;background:#ffcc73}.chorus .cue{position:absolute;bottom:138px;width:100%;font-size:25px;font-weight:700}</style>
 <div class="chorus"><canvas width="1000" height="560"></canvas><div class="hud"></div><div class="note"></div><div class="cue"></div><button disabled>${t('点亮烟花','Fireworks')}　${t('空格','Space')}</button><div class="fill"></div></div>`;
 const q=s=>root.querySelector(s),ctx=q('canvas').getContext('2d');
 const advanced=g.advanced,continuous=advanced&&level>=4;
 const length=advanced&&level>1?7:5;
 const first=advanced?chorusSection(level,rand):null;
 const target=first?.target??[[0,4,7,12,7],[12,7,4,7,12],[7,5,4,0,7],[0,7,5,4,0]][Math.floor(rand()*4)];
 const count=6+level,beat=.46-level*.032,parts=[],answers=[],noise=[[9,7,4,5,2],[4,0,2,5,7],[7,9,12,16,12],[12,9,5,4,2]];
 let off=0,hits=0,errors=0,bursts=[],started=false,last=-5;
 function note(when,pitch,len,kind='sine',vol=.18){
  const osc=a.createOscillator(),gain=a.createGain();
  osc.type=kind;osc.frequency.value=329.63*2**(pitch/12);
  gain.gain.setValueAtTime(.0001,when);gain.gain.exponentialRampToValueAtTime(vol,when+.025);
  gain.gain.exponentialRampToValueAtTime(.0001,when+len);
  osc.connect(gain);gain.connect(g.output || a.destination);osc.start(when);osc.stop(when+len+.01)
 }
 const start=a.currentTime+.65;
 function phrase(when,melody,speed,type){melody.forEach((pitch,i)=>{
  note(when+i*speed,pitch,speed*1.4,type);
  note(when+i*speed,pitch+12,speed*.7,'sine',.035)
 })}
 const retired=[],sections=[];
 let begin,cursor,switchAt=Infinity,newSample=Infinity,resume=Infinity;
 if(!advanced){
  const ids=Array.from({length:count},(_,i)=>i);
  for(let i=count-1;i>0;i--){const j=Math.floor(rand()*(i+1));[ids[i],ids[j]]=[ids[j],ids[i]]}
  const matches=ids.slice(0,3+(level>3?1:0));
  phrase(start,target,beat,'sine');
  begin=start+beat*5+1.6;
  cursor=begin;
  for(let i=0;i<count;i++){
   const good=matches.includes(i),speed=level>=4?beat*(.88+rand()*.24):beat;
   let melody=good?target:noise[Math.floor(rand()*noise.length)];
   if(!good&&level>=3&&rand()<.7){melody=target.slice();melody[4]+=5}
   const type=level>1&&rand()<.5?'triangle':'sine';
   phrase(cursor,melody,speed,type);
   for(let k=0;k<7;k++)note(cursor+speed*k,[-24,-17,-12,-17][k%4],speed*.95,'sine',.075);
   if(level===5)for(let k=0;k<4;k++)note(cursor+speed*(k+.5),[-5,0,-3,0][k],speed,'triangle',.065);
   parts.push({time:cursor,speed});if(good)answers.push({time:cursor+4*speed,hit:false});
   cursor+=speed*7+.4;
  }
 }else{
  function schedule(section,at){
   const playAt=at+beat*length+1.6;
   phrase(at,section.target,beat,'sine');
   if(continuous)phrase(playAt,section.stream,beat,'triangle');
   for(const part of section.parts){
    const time=playAt+part.onset*beat;
    if(!continuous){
     phrase(time,part.notes,beat,part.type);
     parts.push({time,speed:beat});
    }
    const endNote=time+(length-1)*beat;
    if(part.role==='hit')answers.push({time:endNote,hit:false,section:sections.length});
    if(part.role==='old')retired.push(endNote);
   }
   // The accompaniment follows the global meter, not target boundaries.
   for(let k=0;k<section.beats;k++){
    const time=playAt+k*beat;
    note(time,[-24,-17,-12,-17][k%4],beat*.95,'sine',.075);
    if(level===5&&k%2===0)note(time+beat/2,[-12,-5,-8,-5][(k/2)%4],beat,'triangle',.045);
   }
   sections.push({...section,sampleAt:at,playAt});
   cursor=playAt+section.beats*beat+1.1;
   return playAt;
  }
  begin=schedule(first,start);
  if(level===5){
   switchAt=cursor;
   const voiceMs=g.say('chorus_switch',false,switchAt);
   newSample=switchAt+voiceMs/1000+.45;
   resume=schedule(chorusSection(level,rand,first.target),newSample);
  }
 }
 const end=cursor+.35;
 const ms=time=>Math.round((time-start)*1000);
 g.log('music',{target,answers:answers.map(v=>ms(v.time)),origin:start,
  ...(advanced?{beat,sections,oldCuesMs:retired.map(ms),switchMs:level===5?ms(switchAt):null}:{})});
 const stars=Array.from({length:100},()=>[rand()*1000,rand()*370,rand()*2]);
 const buildings=Array.from({length:32},(_,i)=>[i*32,355+rand()*96,rand()*60]);
 const say=(text,color)=>{q('.cue').textContent=text;q('.cue').style.color=color;last=a.currentTime};
 const late=1.14-level*.09;
 const learning=now=>now<begin||(now>=switchAt&&now<resume);
 let phase='',oldErrors=0;
 function update(now){
  const next=now<begin?'sample':now<switchAt?'play':now<newSample?'voice':now<resume?'new':'second';
  if(phase===next)return;
  phase=next;started=!learning(now);q('button').disabled=!started;
  const messages={
   sample:[length===5?t('记住这五个音','Remember these five notes'):t('记住这七个音','Remember these seven notes'),t('先听示范，不用按','Listen first. No input yet.')],
   play:[t('旋律重现时，点亮夜空','Light up the sky on a match'),advanced&&level>=3?t('整体升降调也算，听准最后一音','A change of key counts. Play on the last note.'):t('听准最后一个音','Listen for the full phrase')],
   voice:[t('听新指令','Listen for a change'),t('暂时不用按','No input yet')],
   new:[t('记住新的七个音','Remember the new seven notes'),t('听新示范，不用按','Listen to the new sample. No input yet.')],
   second:[t('现在只认新旋律','Follow only the new tune'),t('听到旧旋律不要按','Ignore the old tune')]
  };
  [q('.hud').textContent,q('.note').textContent]=messages[next];
  g.log('chorus-phase',{phase,atMs:ms(now)});
 }
 update(a.currentTime);
 function tap(){
  const now=a.currentTime;if(learning(now)||now>=end||now-last<.16)return;
  const inWindow=time=>now>=time-.09&&now<=time+late;
  const match=answers.find(x=>!x.hit&&inWindow(x.time));
  const old=retired.some(inWindow);
  if(old)oldErrors++;
  g.log('fire',{delta:match?Math.round((now-match.time)*1000):null,old});
  if(!match){errors++;say(old?t('这是旧旋律','Old tune'):t('没有匹配','No match'),'#ffbcb6');return}
  match.hit=true;hits++;off+=Math.abs(now-match.time);
  say(t('命中！','Matched!'),'#baffef');
  for(let i=0;i<5;i++)bursts.push({x:120+rand()*760,y:130+rand()*180,born:now+i*.125,hue:rand()*360})
 }
 q('button').onclick=tap;g.on(window,'keydown',e=>{if(e.code==='Space'){e.preventDefault();if(!e.repeat)tap()}});
 g.frame(()=>{
  const now=a.currentTime;
  update(now);
  if(now>last+.9)q('.cue').textContent='';
  const C=ctx;C.clearRect(0,0,1000,560);
  for(const [x,y,r] of stars){C.fillStyle='rgba(255,255,255,'+(.55+Math.sin(now*3+x)*.28)+')';C.fillRect(x,y,r,r)}
  for(const [x,y,w] of buildings){C.fillStyle='#191d49';C.fillRect(x,y,35,250);C.fillStyle='#ffdea566';for(let j=0;j<8;j++)if(Math.sin(w+j)>0)C.fillRect(x+7,y+j*12+9,6,4)}
  if(!continuous){
   const current=started?parts.filter(p=>p.time<=now).at(-1):{time:start,speed:beat};
   for(let i=0;i<length;i++){
    const active=current&&Math.floor((now-current.time)/current.speed)===i;
    C.fillStyle=active?'#ffeb9c':'#f5e7ff5c';C.beginPath();C.arc(500+64*(i-(length-1)/2),260,active?19:10,0,Math.PI*2);C.fill()
   }
  }
  bursts=bursts.filter(b=>now-b.born<1.6);
  for(const b of bursts){
   const d=now-b.born;if(d<0)continue;
   for(let i=0;i<48;i++){
    const angle=i*Math.PI/24,r=(1-Math.exp(-4*d))*(i%2?95:66);
    C.strokeStyle='hsla('+(b.hue+i)+',98%,76%,'+(1-d/1.6)+')';C.lineWidth=3;C.beginPath();
    for(let f of [.85,1])C.lineTo(b.x+Math.cos(angle)*r*f,b.y+Math.sin(angle)*r*f+40*d*d);C.stroke();
   }
  }
  q('.fill').style.width=Math.max(0,(now-start)/(end-start)*100)+'%';
  if(now>=end){
   const metrics={[t('旋律命中','Hits')]:hits+'/'+answers.length,[t('误放','False alarms')]:errors,[t('平均偏差','Mean error')]:hits?Math.round(1000*off/hits)+' ms':'—'};
   if(advanced&&level===5){
    metrics[t('换曲前命中','Before switch')]=answers.filter(v=>v.section===0&&v.hit).length+'/2';
    metrics[t('换曲后命中','After switch')]=answers.filter(v=>v.section===1&&v.hit).length+'/2';
    metrics[t('旧曲误放','Old tune errors')]=oldErrors;
   }
   g.finish(Math.max(0,(hits*1000-errors*420-off*120)/answers.length),metrics,hits>=answers.length-1&&errors<=1);
  }
 })
});
