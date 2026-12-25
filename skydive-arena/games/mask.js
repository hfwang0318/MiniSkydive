// A simulated live feed. The rectangles drawn here are also the source of truth for scoring.
Arena.register('mask',({root,level,t,rand,frame,on,say,log,finish})=>{
 const cv=document.createElement('canvas');
 cv.width=1000;cv.height=560;cv.style.cssText='display:block;touch-action:none;cursor:crosshair';
 cv.setAttribute('aria-label',t('直播画面，按住拖动遮挡','Live feed. Hold and drag to mask.'));
 root.append(cv);
 const c=cv.getContext('2d');
 const labels=t(['电话号码','收件地址','验证码','全部放行'],['Phone number','Address','Access code','Show everything']);
 const clips=['mask_phone','mask_address','mask_pin','mask_clear'];
 const values=['555-01'+(10+Math.floor(rand()*90)),t('星河路 28 号','28 Nova Rd'),String(100000+Math.floor(rand()*900000))];
 const shuffle=a=>{for(let i=a.length-1;i>0;i--){let j=Math.floor(rand()*(i+1));[a[i],a[j]]=[a[j],a[i]]}return a};
 const lanes=shuffle([0,1,2]),offset=lanes.map(()=>rand()*Math.PI*2);
 const seq=shuffle([0,1,2]);
 const plan=seq.slice();
 plan.splice(1+Math.floor(rand()*2),0,3);
 for(let i=0;i<level-1;i++){
  const choices=[0,1,2].filter(k=>k!==plan.at(-1));
  plan.push(i===2?3:choices[Math.floor(rand()*choices.length)]);
 }
 const speed=[.41,.59,.78,.96,1.13][level-1],hold=[5,4.7,4.5,4,3.65][level-1];
 const margin=[1.2,.95,.8,.65,.55][level-1];
 const mw=224,mh=70,tw=164,th=38;
 let tool=null,phase=-1,go=0,end=0,last=0,start=null;
 let total=0,covered=0,spill=0,clear=0,blocked=0;
 const rounds=[];
 log('mask-plan',{lanes,offset,plan,speed,hold,margin,values});
 function position(i,s){
  const a=s*speed*(1+i*.08)+offset[i];
  const x=500+(level<4?285:236)*Math.sin(a)+(level>=4?57*Math.sin(2.45*a):0);
  // Change lanes only during the unscored handoff, never while a field needs masking.
  const turn=level>=4?Math.max(0,phase):0;
  const lane=(lanes[i]+turn)%3;
  const prev=(lane+2)%3;
  const u=turn?Math.min(1,(s-rounds[phase].start)/.78):1;
  const y=157+(prev+(lane-prev)*u*u*(3-2*u))*137+(level>1?13*Math.sin(a*1.8):0);
  return {x,y};
 }
 function move(e){
  if(tool?.id!==e.pointerId)return;
  const r=cv.getBoundingClientRect();
  tool.x=(e.clientX-r.left)*1000/r.width;tool.y=(e.clientY-r.top)*560/r.height;
 }
 on(cv,'pointerdown',e=>{
  if(e.button!==0||tool)return;
  cv.setPointerCapture(e.pointerId);tool={id:e.pointerId};move(e);
 });
 on(cv,'pointermove',move);
 for(const type of ['lostpointercapture','pointerup','pointercancel'])on(cv,type,e=>{if(tool?.id===e.pointerId)tool=null});
 function box(x,y,w,h,r,fill){
  c.fillStyle=fill;c.beginPath();c.roundRect(x,y,w,h,r);c.fill();
 }
 function label(text,x,y,size,color='#fff',weight=650){
  c.fillStyle=color;c.font=weight+' '+size+'px system-ui,sans-serif';c.textAlign='center';c.textBaseline='middle';c.fillText(text,x,y);
 }
 function card(i,{x,y}){
  c.save();c.translate(x,y);
  const tint=['#e4defe','#ffd4a0','#99eed8'][i],dark=['#523d8c','#985128','#106052'][i];
  c.shadowColor='#07162e88';c.shadowOffsetY=7;c.shadowBlur=15;
  box(-122,-57,244,96,14,tint);
  c.shadowColor='transparent';
  if(i===0){
   box(-122,-57,244,96,14,'#bbaaff');box(-113,-51,226,84,10,tint);
   box(-25,-55,50,7,4,dark);
  }else if(i===1){
   for(const x of [-112,96])box(x,-57,16,96,1,'#d98e54');
  }else{
   for(const x of [-122,122]){c.fillStyle='#1c3841';c.beginPath();c.arc(x,-2,10,0,7);c.fill()}
   for(let j=-45;j<35;j+=9)box(-99,j,2,5,1,'#318e7b');
  }
  label(labels[i],0,-33,16,dark,750);
  box(-82,-19,164,38,6,'#fffdf6');label(values[i],0,0,21,'#18253f',750);
  c.restore();
 }
 function publicLabel(positions){
  if(level<3)return null;
  const p=positions[phase%3];
  const side=phase%2?1:-1;
  const x=500+side*Math.max(338,552+side*(p.x-500));
  return {x,y:p.y};
 }
 function draw(s,positions){
  const bg=c.createLinearGradient(0,60,980,550);bg.addColorStop(0,'#164659');bg.addColorStop(1,'#142033');
  c.fillStyle=bg;c.fillRect(0,0,1000,560);
  for(let x=0;x<1000;x+=32)for(let y=78;y<488;y+=32)box(x,y,2,2,1,'#82d6cb28');
  for(let i=0;i<3;i++){
   box(26,92+i*137,948,114,18,'#0b142538');
   label('0'+(i+1),56,149+i*137,14,'#91b9bd');
  }
  const ad=publicLabel(positions);
  if(ad){
   box(ad.x-104,ad.y-51,208,84,10,'#ffd9e2');
   label(t('公开优惠码','Public coupon'),ad.x,ad.y-32,16,'#8f405e');
   box(ad.x-82,ad.y-19,164,38,6,'#fffdf6');label('SALE-25',ad.x,ad.y,20,'#492439');
  }
  positions.forEach((point,i)=>card(i,point));
  const pending=s<go,idx=plan[phase];
  box(0,0,1000,67,0,'#091524');box(20,16,94,35,12,'#eb4864');label(t('● 直播','● LIVE'),67,34,17);
  const header=pending?t('听指令 · 准备切换','Listen · Get ready'):t('正在播出','On air');
  label(level<=2?header+'   /   '+labels[idx]:header,500,34,21);
  label((phase+1)+'  /  '+plan.length,932,33,19,'#c2d9f5');
  const progress=pending?(go-s)/(go-rounds[phase].start):(end-s)/hold;
  box(0,64,1000*Math.min(1,Math.max(0,progress)),4,0,pending?'#ffd26a':'#7cf2cc');
  box(0,502,1000,58,0,'#091524');
  label(t('按住拖动马赛克　·　松开即移除','Hold and drag to mask   ·   Release to remove'),500,532,17,'#c7d8ee');
  if(tool){
   const x=tool.x-mw/2,y=tool.y-mh/2;
   c.save();box(x,y,mw,mh,9,'#37455f');c.clip();
   for(let j=0;j<5;j++)for(let i=0;i<16;i++)box(x+i*14,y+j*14,14,14,0,['#526379','#273951','#394d60','#47546a'][(i*7+j*13+i*j)%4]);
   c.restore();c.strokeStyle='#ffeaad';c.lineWidth=2;c.beginPath();c.roundRect(x,y,mw,mh,9);c.stroke();
  }
 }
 function overlap(p){
  if(!tool)return 0;
  const w=Math.max(0,Math.min(tw,(mw+tw)/2-Math.abs(tool.x-p.x)));
  const h=Math.max(0,Math.min(th,(mh+th)/2-Math.abs(tool.y-p.y)));
  return w*h/(tw*th);
 }
 function finishGame(){
  const coverage=total?covered/total:0,wrong=total?spill/total:0,release=clear?1-blocked/clear:0;
  const score=Math.round(Math.max(0,850*coverage+150*release*Math.min(1,coverage/.7)-400*wrong));
  const pct=x=>Math.round(x*100)+'%';
  log('mask-results',{rounds,coverage,wrong,release});
  finish(score,{[t('遮挡覆盖','Coverage')]:pct(coverage),[t('等效暴露','Exposure')]:((total-covered)).toFixed(2)+' s',
    [t('误遮其他信息','Wrong field')]:pct(wrong),[t('按时放行','Clear time')]:pct(release)},
    score>=700&&coverage>=.7&&release>=.75&&wrong<=.15);
 }
 frame(now=>{
  if(start===null)start=now;
  const s=(now-start)/1000;
  const positions=lanes.map((_,i)=>position(i,s));
  if(phase>=0 && s>go){
   const dt=Math.max(0,Math.min(end,s)-Math.max(go,last));
   const r=rounds[phase],idx=plan[phase];
   if(idx===3){clear+=dt;if(tool){blocked+=dt;r.blocked+=dt}}
   else{
    const ad=publicLabel(positions);
    const amount=overlap(positions[idx]),other=Math.max(ad?overlap(ad):0,...positions.map((p,i)=>i===idx?0:overlap(p)));
    total+=dt;covered+=dt*amount;spill+=dt*other;r.covered+=dt*amount;r.spill+=dt*other;
    if(amount>=.9&&r.firstMs===null)r.firstMs=Math.round(1000*(s-go));
   }
  }
  last=s;
  if(s>=end){
   if(++phase===plan.length){finishGame();return}
   const type=plan[phase];
   go=s+say(clips[type])/1000+margin;end=go+hold;
   rounds.push({type,start:s,go,end,firstMs:null,covered:0,spill:0,blocked:0});
   log('mask-cue',{phase,type,go,end});
  }
  draw(s,lanes.map((_,i)=>position(i,s)));
 });
});
