// Deterministic illustrated postcards shared by the slideshow and photo printer.
function postcard(i) {
 const [sky,water,ink]=[['#ffb093','#d6536a','#532d57'],['#83def5','#3689bf','#1a3863'],['#9c8cfa','#7750ae','#362768'],['#85e5c9','#2e9c92','#175662'],['#ffda7b','#fd8d5c','#973f56'],['#ff8aa8','#c0569e','#493176']][i%6];
 const variant=Math.floor(i/6)%5, sun=[73,223,89,165,200][variant];
 const landmarks=[
 '<path d="M0 146L74 74 100 98 167 46 281 140 300 120V180H0Z"/><path fill="#fff5df" d="M126 78L167 46 207 79 169 67 151 83Z"/>',
 '<path d="M95 141V61H132V141M88 51L113 30 139 51V58H88M0 138L106 119 195 141V159H0Z"/><path fill="#fff9d7" d="M103 46H124V58H103Z"/><path fill="#fff9d7a0" d="M125 47L290 16V69L125 56Z"/>',
 '<path d="M24 147L55 58 89 148M58 150L87 39 124 150M174 150L225 25 274 150M128 154L169 74 203 154M230 150L274 51 306 150"/>',
 '<path d="M85 144H226L201 161H108ZM153 35V139H84ZM160 56L215 137H160Z"/><path fill="#fff4ca" d="M148 55V134H94Z"/>',
 '<path d="M46 148V92H98V148M102 146V71H156V147M162 146V35H203V147M208 148V81H261V148M181 22H184V35H181Z"/>'+Array.from({length:12},(_,n)=>'<rect x="'+(110+26*(n%4))+'" y="'+(91+16*Math.floor(n/4))+'" width="8" height="6" fill="#ffdc82"/>').join('')
 ][variant];
 return `<svg viewBox="0 0 300 200" width="100%" style="display:block" aria-hidden="true"><rect width="300" height="200" fill="${sky}"/><circle cx="${sun}" cy="66" r="34" fill="#fff2be"/><path fill="${water}" d="M0 89Q73 59 136 115T300 80V200H0Z"/><g fill="${ink}">${landmarks}</g><path d="M0 164Q90 142 182 164T300 148V200H0Z" fill="${ink}"/><path d="M28 37q8-5 17 3q7-9 17-7M57 30q5-4 12 2q6-8 14-5M132 181h85m-142-6h37" stroke="#fffaefaa" stroke-width="3" fill="none" stroke-linecap="round"/></svg>`;
}
Arena.register('that',g=>{
 const {root,t,level,rand}=g;
 const n=level+4,step=[0,1900,1550,1250,1000,780][level];
 let round=0,hits=0,busy=false,latency=0;
 const shuffle=a=>{for(let i=a.length-1;i>0;i--){const j=Math.floor(rand()*(i+1));[a[i],a[j]]=[a[j],a[i]]}return a};
 const cues=[
  [['that_pick',0],['that_prev',-1],['that_look',0]],
  [['that_pick',0],['that_prev',-1],['that_next',1]],
  [['that_pick',0],['that_fix',-1],['that_next',1]],
  [['that_fix',-1],['that_next',1],['that_back',-2]],
  [['that_fix',-1],['that_forward',2],['that_back',-2]]
 ];
 const calls=g.advanced?shuffle(cues[level-1]):null;
 function next(){
  const count=level<4?6:4;
  const deck=shuffle(Array.from({length:30},(_,k)=>k).filter(x=>x%6<count));
  const photos=deck.slice(0,n),choices=shuffle(photos.slice());
  const [cue,offset]=calls?.[round]||[round%2?'that_look':'that_pick',0];
  const lo=Math.max(1,-offset), hi=Math.min(n-2,n-1-offset);
  const anchor=lo+Math.floor(rand()*(hi-lo+1)),target=anchor+offset;
  const delay=g.advanced?Math.round(step*(.15+.15*rand())):Math.min(360,step*.22);
  let voiceEnd=0;
  round++;busy=false;
  root.innerHTML=`<style>
  .th{height:100%;text-align:center;background:radial-gradient(ellipse at center,#543352,#1b172d);padding:22px 50px;color:white}
  .th h2{font-size:23px;margin:0 auto 22px}.th .prints{display:flex;justify-content:center;align-items:center;flex-wrap:wrap;gap:16px;height:438px;align-content:center}
  .th .print{width:520px;background:#fff6e9;border-radius:6px;padding:14px 14px 30px;box-shadow:0 16px 25px #190d2440}
  .th button.print{width:${n>6?185:240}px;padding:7px 7px 15px;transition:transform .14s}
  .th button.print:hover{transform:scale(1.04)}.th .ticks{display:flex;justify-content:center;gap:8px}.th .ticks i{background:#ffffff42;border-radius:4px;width:32px;height:5px}
  </style><div class="th"><h2>${round} / 3　${g.advanced?t('开口时的照片是起点，听完整句再选','Count from voice onset. Listen for corrections.'):t('听到说话时，记住那张照片','Remember the photo when the voice starts')}</h2><div class="prints"></div><div class="ticks">${'<i></i>'.repeat(n)}</div></div>`;
  const area=root.querySelector('.prints'),head=root.querySelector('h2');
  function show(i){
   if(i===n){
    if(g.advanced && voiceEnd>performance.now()){
     area.innerHTML='';head.textContent=t('听完指令…','Listen…');
     g.after(choose,voiceEnd-performance.now()+100);
    }else choose();
    return
   }
   area.innerHTML='<div class="print">'+postcard(photos[i])+'</div>';
   root.querySelectorAll('i')[i].style.background='#ff98c8';
   g.log('photo',{round,index:i,id:photos[i]});
   if(i===anchor)g.after(()=>{voiceEnd=performance.now()+g.say(cue,g.advanced);g.log('target',{id:photos[target],index:target,anchor,offset,cue})},delay);
   g.after(()=>show(i+1),step);
  }
  function choose(){
   head.textContent=t('哪一张？','Which one?');
   const now=performance.now();
   area.innerHTML=choices.map(k=>'<button class="print" data-photo="'+k+'">'+postcard(k)+'</button>').join('');
   let closed=false;
   function pick(el){
    if(closed||busy)return;closed=busy=true;
    const ms=Math.round(performance.now()-now),good=!!el&&+el.dataset.photo===photos[target];
    if(good){hits++;latency+=ms}
    head.textContent=good?t('找到了！','You got it!'):t('这才是当时的照片','This was the photo');
    area.querySelector('[data-photo="'+photos[target]+'"]').style.outline='6px solid #98f4b4';
    if(!good&&el)el.style.outline='6px solid #ff6577';
    g.log('choice',{round,photo:el?.dataset.photo??null,good,ms});
    g.after(()=>round===3?g.finish((hits*300+Math.max(0,hits-latency/15000)*100/3),{[t('选对','Correct')]:hits+'/3',[t('每张时长','Exposure')]:step+' ms'},hits>=2):next(),1300);
   }
   area.querySelectorAll('button').forEach(el=>el.onclick=()=>pick(el));
   g.after(()=>pick(null),15000)
  }
  show(0)
 }
 next()
});

