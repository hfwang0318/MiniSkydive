Arena.register('courier',g=>{
 const {root,level,t,rand}=g;
 const names=t(['小熊','小猫','小兔','小虎','小狗','小猪','小蛙','小牛'],['Bear','Cat','Bunny','Tiger','Pup','Pig','Frog','Calf']);
 function svg(body){return '<svg style="width:1.14em;height:1.14em;vertical-align:middle" viewBox="0 0 72 72" aria-hidden="true">'+body+'</svg>'}
 function dot(x,y,r,fill){return '<circle cx="'+x+'" cy="'+y+'" r="'+r+'" fill="'+fill+'"/>'}
 function path(d,c,s='none',w=2){return '<path d="'+d+'" fill="'+c+'" stroke="'+s+'" stroke-width="'+w+'" stroke-linecap="round" stroke-linejoin="round"/>'}
 const dark='#362a42',cream='#fffaf1',leaf='#37aa78';
 const faces=['#b87447','#fdaf53','#f0eeff','#ff963e','#ecd5a2','#ff9db4','#66c780','#f5f4ee'].map((color,k)=>{
  let e=k===2?path('M20 37Q4 -22 33 15L36 31Q49 -19 57 15L51 41',color,dark,2):k===1?path('M10 40L11 7 32 21H41L60 7 61 40',color,dark):k===4?path('M22 17Q-8 24 8 58L22 49M50 17Q80 24 64 58L50 49','#aa6445',dark):dot(16,21,12,dark)+dot(56,21,12,dark)+dot(16,21,10,color)+dot(56,21,10,color);
  e+=path('M8 44Q8 16 36 16Q64 16 64 44Q64 65 36 65Q8 65 8 44Z',color,dark);
  if(k===3)e+=path('M25 19L29 28 32 17H40L42 28 47 19M9 42L20 46 10 49M63 42L52 46 62 49',dark);
  if(k===7)e+=dot(22,35,10,'#504569')+dot(22,35,6,cream)+path('M13 20L15 5 25 18M47 18L58 5 59 23','#f7ca7b',dark);
  for(let x of [22,50]){
   if(k===6)e+=dot(x,27,9,cream);
   e+=dot(x,k===6?27:36,3.5,dark)+dot(x-1,k===6?26:35,1,'white');
  }
  if(k===5||k===7)e+=path('M21 50C21 35 51 35 51 50C51 63 21 63 21 50','#fa7e91',dark)+dot(30,49,2,dark)+dot(42,49,2,dark);
  else if(k===6)e+=path('M19 43Q36 62 53 43','none',dark,3);
  else e+=dot(36,49,10,cream)+path('M32 44H40L36 48Z M36 48V51Q35 55 31 53M36 51Q37 55 41 53',dark,dark);
  return svg(e)
 });
 const food=[
 svg(path('M36 28Q32 12 38 8','none',dark,5)+path('M36 15Q46 0 59 10Q49 23 36 15',leaf)+path('M36 24C-6 3 7 72 33 63C40 60 43 68 52 61C69 45 67 8 36 24','#fa4f5c',dark)+path('M19 38Q19 29 27 30','none',cream,4)),
 svg(path('M15 27L24 14V7H51V15L58 27V65H15Z','#eef8ff',dark)+path('M15 27H43L51 15 58 27V65H43V27M24 14V8H51V14Z','#6eb1ff',dark)+dot(30,46,9,'#4f96e8')),
 svg(path('M7 32L46 16 65 30V60H7Z','#ffb059',dark)+path('M7 45H65V53H7ZM7 31L46 16 65 30V38H7Z','#fff6f1',dark)+dot(43,17,9,'#ee4665')+path('M43 11Q47 3 53 3','none',leaf,3)),
 svg(path('M36 65Q-10 22 25 16H47Q82 22 36 65','#f54a69',dark)+path('M11 10L29 14 35 4 43 15 62 10 50 24 38 21 23 28 25 20Z',leaf,dark)+[23,36,49,30,42,36].map((x,i)=>dot(x,[32,30,32,42,42,52][i],2,cream)).join('')),
 svg(path('M14 61V37C-16 6 86 6 58 37V61Z','#d9833a',dark)+path('M21 54V34Q8 19 36 19Q64 19 51 34V54Z','#ffdc89')+dot(25,31,3,'#f6ba77')+dot(44,44,3,'#f6ba77')),
 svg(path('M49 28Q82 36 50 50','none','#743f42',6)+path('M9 25H53V44Q48 67 20 59Q9 54 9 25','#ebeeff',dark)+path('M10 26Q30 13 52 26Q32 39 10 26','#874633',dark)+path('M23 16Q18 10 24 5M36 15Q31 9 37 4','none','#b98663',3))
 ];
 const items=t(['苹果','牛奶','蛋糕','草莓','面包','咖啡'],['Apple','Milk','Cake','Strawberry','Bread','Coffee']);
 const mix=a=>{for(let i=a.length-1;i>0;i--){const k=Math.floor(rand()*(i+1));[a[k],a[i]]=[a[i],a[k]]}return a};
 const customers=mix(names.map((_,i)=>i)).slice(0,(g.advanced?[0,3,4,4,5,5]:[0,3,4,5,6,8])[level]);
 const changed=mix([...customers]).slice(0,level-1),orders={},answers={};
 customers.forEach(k=>orders[k]=Math.floor(rand()*6));
 const original={...orders};
 if(g.advanced){
   const picks=mix([0,1,2,3,4,5]);
   customers.forEach((k,i)=>original[k]=orders[k]=picks[i]);
   if(level===5)changed.push(changed[3]);
 }
 const delivery=mix([...customers]);if(delivery[0]===customers[0])delivery.push(delivery.shift());
 const length=(g.advanced?[0,9,15,24,34,44]:[0,9,15,24,38,60])[level],packages=length/2|0;
 const sequence=Array.from({length:packages},()=>Math.floor(rand()*3));
 root.innerHTML=`<style>
 .cour{height:100%;text-align:center;padding:32px;background:linear-gradient(140deg,#153446,#195052);color:#fff}
 .cour h2{font-size:26px}.cour .meta{color:#95e7d1;font-size:17px;margin:11px}
 .cour .rack{height:380px;display:flex;align-items:center;justify-content:center;gap:17px;flex-wrap:wrap;align-content:center}
 .cour .order{border-radius:20px;background:#fff6e5;color:#1a3652;padding:12px 8px;min-width:142px;box-shadow:0 7px 0 #102d37}
 .cour .face{font-size:42px;line-height:1.22}.cour .label{font-size:17px;font-weight:650}
 .cour .food{font-size:36px;border-top:2px dashed #1d455d33;margin:8px 5px 0;padding:5px 0 0}
 .cour .timer{height:6px;background:#fff3;border-radius:10px;overflow:hidden;margin-top:8px}.cour .timer i{display:block;height:100%;background:#acfab7}
 #stage .cour button{background:#ffffff15;border:2px solid #ffffff2b;border-radius:18px;padding:12px;min-width:119px;font-size:17px}
 #stage .cour button:hover{border-color:#a2f5cd;background:#ffffff24}
 .cour .desk{font-size:73px;height:155px;display:flex;align-items:center;justify-content:center;gap:46px}
 .cour .call{height:80px;font-size:24px;font-weight:bold;color:#ffe8a1;display:flex;align-items:center;justify-content:center;gap:15px}
 .cour .pick{display:flex;justify-content:center;gap:13px}.cour .pick strong{font-size:40px;display:block}
 .cour .packbox{width:183px;height:118px;box-shadow:inset 0 -9px 0 #0002;border-radius:20px;display:grid;place-items:center}
 </style><div class="cour"><h2></h2><div class="meta"></div><div class="inside"></div><div class="timer"><i></i></div></div>`;
 const q=s=>root.querySelector(s),board=q('.inside');
 const phase=(label,sub)=>{q('h2').textContent=label;q('.meta').textContent=sub};
 let until=0,total=0;
 function timer(ms){total=ms;until=performance.now()+ms}
 g.frame(now=>{q('.timer i').style.width=Math.max(0,Math.min(100,(until-now)*100/total))+'%'});
 let packed=0,errors=0,position=0,hits=0;
 function memorize(){
  const ms=4000+customers.length*1150;
  timer(ms);phase(t('记住他们的订单','Remember their orders'),t('稍后顾客会换位置','Customers will change places'));
  board.innerHTML='<div class="rack">'+customers.map((k,i)=>'<div class="order" style="min-width:'+(customers.length>5?186:150)+'px"><div class="face">'+faces[k]+'</div><div class="label">'+names[k]+'</div><div class="food">'+food[orders[k]]+'</div><div>'+items[orders[k]]+'</div></div>').join('')+'</div>';
  g.log('orders',{customers,orders:{...orders}});g.after(pack,ms)
 }
 function pack(){
  phase(t('按图案分拣包裹','Match the parcel symbol'),changed.length?t('听到改单，记住新订单','Listen for changes to the orders'):t('点下方对应的箱子','Choose the matching bin'));
  board.innerHTML='<div class="call"></div><div class="desk"></div><div class="pick"></div>';
  const colors=['#ef9c81','#74cadf','#c2a7ef'],shapes=['●','▲','★'];
  let available=true;
  function update(){
   q('.desk').innerHTML=position>=packages?'<span style="font-size:35px">✓ '+t('分拣结束','Sorted')+'</span>':'<div class="packbox" style="background:#daa268;color:#4b3120">'+shapes[sequence[position]]+'</div>';
  }
  q('.pick').innerHTML=shapes.map((s,k)=>'<button data-bin="'+k+'" style="background:'+colors[k]+';color:#142d3c"><strong>'+s+'</strong></button>').join('');
  q('.pick').onclick=e=>{
   const el=e.target.closest('[data-bin]');if(!el||!available||position>=packages)return;
   const good=sequence[position]===+el.dataset.bin;
   if(good)packed++;else errors++;
   g.log('bin',{position,good});position++;
   if(g.advanced&&position<packages){
    available=false;
    q('.desk').innerHTML='<span style="font-size:20px">'+t('下一件…','Next parcel…')+'</span>';
    q('.pick').querySelectorAll('button').forEach(b=>b.disabled=true);
    g.after(()=>{
     if(!q('[data-bin]'))return;
     available=true;update();
     q('.pick').querySelectorAll('button').forEach(b=>b.disabled=false);
    },Math.max(0,until-total+position*total/packages-performance.now()));
   }else update()
  };
  update();timer(length*1000);
  changed.forEach((k,j)=>g.after(()=>{
   if(g.advanced && (j===1||j===2||j===4)){
    const other=changed[0],swap=j===1||j===4;
    if(swap)[orders[k],orders[other]]=[orders[other],orders[k]];
    else orders[other]=original[other];
    const people=swap?[k,other]:[other];
    q('.call').innerHTML=people.map(i=>'<span style="font-size:40px">'+faces[i]+'</span>'+names[i]).join(' ↔ ');
    const ms=g.say(swap?'box_swap':'box_restore');
    g.log(swap?'swap':'restore',{people,orders:{...orders}});
    g.after(()=>{if(q('.call'))q('.call').textContent=''},ms+750);
    return
   }
   orders[k]=g.advanced?mix([0,1,2,3,4,5].filter(v=>!Object.values(orders).includes(v)))[0]:(orders[k]+1+Math.floor(5*rand()))%6;
   q('.call').innerHTML='<span style="font-size:46px">'+faces[k]+'</span> '+names[k]+'　◖ ))';
   const ms=g.say('box_'+orders[k]);g.log('change',{k,item:orders[k]});
   g.after(()=>{if(q('.call'))q('.call').textContent=''},ms+450)
  },Math.floor((j+1)*length*1000/(changed.length+1))));
  g.after(deliver,length*1000)
 }
 let finished=false;
 function finish(){
  if(finished)return;finished=true;
  const need=Math.ceil(packages*.65),ok=hits===customers.length&&packed>=need;
  const score=Math.round(800*hits/customers.length+200*packed/packages);
  phase(t('订单核对','Check the orders'),t('上方是订单，下方是你送出的物品','Order above, your delivery below'));
  board.innerHTML='<div class="rack">'+customers.map(k=>'<div class="order" style="min-width:96px;border:4px solid '+(answers[k]===orders[k]?'#86efbc':'#fd806c')+'"><div class="face">'+faces[k]+'</div><div class="food">'+food[orders[k]]+'</div><div class="food">'+(food[answers[k]]||'—')+'</div></div>').join('')+'</div>';
  g.after(()=>g.finish(score,{[t('派送正确','Delivered')]:hits+'/'+customers.length,[t('分拣正确','Sorted')]:packed+'/'+packages,[t('改单次数','Changes')]:changed.length},ok),3200)
 }
 function deliver(){
  let index=0;
  function next(){
   if(finished)return;
   const k=delivery[index];
   if(k===undefined)return finish();
   phase(t('这位顾客要什么？','What did they order?'),(index+1)+' / '+customers.length);
   board.innerHTML='<div class="desk">'+faces[k]+'</div><div class="call">'+names[k]+'</div><div class="pick">'+items.map((item,i)=>'<button data-id="'+i+'"><strong>'+food[i]+'</strong>'+item+'</button>').join('')+'</div>';
   board.querySelectorAll('button').forEach(b=>b.onclick=()=>{
    answers[k]=+b.dataset.id;if(answers[k]===orders[k])hits++;
    g.log('deliver',{k,choice:answers[k],order:orders[k]});index++;next()
   });
  }
  timer(customers.length*8500);g.after(finish,customers.length*8500);next()
 }
 memorize()
});
