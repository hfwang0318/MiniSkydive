// Serialized into a worker so a local file needs no fetch or HTTP origin.
window.robotSimulation = function robotSimulation(mj, scene) {
  const L = scene.layout, bins = 'ABC', pi = Math.PI;
  const bodyNames = ['link1','link2','link3','link4','link5','palm','fingerL','fingerR'];
  const clamp = (x, low, high) => Math.min(high, Math.max(low, x));
  const round = (x, scale=1000) => Math.round(x * scale) / scale;

  // Mirror CPython random.Random(str) so the same Arena seed still selects the
  // same colors, order, shapes, rotations and spoken changes on both backends.
  async function randomStream(text) {
    const bytes = new TextEncoder().encode(text);
    const hash = new Uint8Array(await crypto.subtle.digest('SHA-512', bytes));
    const key = [], input = [...bytes, ...hash].reverse();
    input.forEach((b,i) => key[i>>2] = (key[i>>2] || 0) | (b << (8*(i%4))));
    const mt = new Uint32Array(624);
    const mix = (x,k) => Math.imul(x ^ (x>>>30), k);
    mt[0] = 19650218;
    for(let i=1;i<624;i++) mt[i] = mix(mt[i-1],1812433253)+i;
    let i=1;
    for(let j=0;j<624+623;j++){
      if(j<624) mt[i] = (mt[i]^mix(mt[i-1],1664525))+key[j%key.length]+j%key.length;
      else mt[i] = (mt[i]^mix(mt[i-1],1566083941))-i;
      if(++i===624){mt[0]=mt[623];i=1}
    }
    mt[0] = 0x80000000;
    i=624;
    function next(){
      if(i===624){
        for(let j=0;j<624;j++){
          const y = (mt[j]&0x80000000) | (mt[(j+1)%624]&0x7fffffff);
          mt[j] = mt[(j+397)%624] ^ (y>>>1) ^ ((y&1)?0x9908b0df:0);
        }
        i=0;
      }
      let y=mt[i++];
      y ^= y>>>11;
      y ^= (y<<7)&0x9d2c5680;
      y ^= (y<<15)&0xefc60000;
      return (y^(y>>>18))>>>0;
    }
    function index(n){
      let x;
      do{x=next()>>>Math.clz32(n)}while(x>=n);
      return x;
    }
    function shuffle(a){
      for(let j=a.length-1;j>0;j--){
        const k=index(j+1);
        [a[j],a[k]]=[a[k],a[j]];
      }
      return a;
    }
    return {index,shuffle,uniform:()=>((next()>>>5)*67108864+(next()>>>6))/9007199254740992};
  }

  async function plan(level,seed){
    const cfg=scene.levels[level], rng=await randomStream('robot-'+level+'-'+seed);
    const names=Object.keys(scene.colors).slice(0,cfg.colors), boxes=rng.shuffle([...bins]);
    const rules=Object.fromEntries(names.map((c,i)=>[c,boxes[i<3?i:rng.index(3)]]));
    const colors=names.slice();
    while(colors.length<cfg.n) colors.push(names[rng.index(names.length)]);
    rng.shuffle(colors);
    const items=colors.map(color=>({color,shape:['box','cyl'][rng.index(2)]}));
    const p=cfg.flash;
    let priority=null;
    if(p!=null){
      const duplicated=c=>colors.indexOf(c)!==colors.lastIndexOf(c);
      if(!duplicated(colors[p+1])){
        const extra=colors.findIndex((c,j)=>j!==p && j!==p+1 && duplicated(c));
        items[extra].color=colors[p+1];
      }
      items[p+1]={...items[p]};
      priority=p+(await randomStream('flash-'+seed+'-'+level)).index(2);
    }
    const yaw=items.map(()=>level>=4?-.2+.4*rng.uniform():0);
    const changes=await Promise.all(cfg.reroute.map(async k=>({
      k,choice:(await randomStream('reroute-'+seed+'-'+k)).index(2),
      item:null,bin:null,early:false,next:null,released:null,resume:null
    })));
    return {level,seed,cfg,rules,items,yaw,priority,changes};
  }

  function ik([x,y,z],psi,prev){
    const dx=x-L.base[0],dy=y-L.base[1], r=Math.hypot(dx,dy),h=z+L.l3-L.shoulder_z;
    const d=Math.min(Math.hypot(r,h),L.l1+L.l2-.001);
    const q1=Math.atan2(dy,dx);
    const q3=Math.acos(clamp((d*d-L.l1*L.l1-L.l2*L.l2)/(2*L.l1*L.l2),-1,1));
    const q2=Math.atan2(r,h)-Math.atan2(L.l2*Math.sin(q3),L.l1+L.l2*Math.cos(q3));
    let q5=q1-psi;
    if(prev!=null) q5+=pi*Math.round((prev-q5)/pi);
    return [q1,q2,q3,pi-q2-q3,q5];
  }

  class Game {
    constructor(task,voice){
      Object.assign(this,task);
      this.voice={...scene.voice,...voice};
      const xml=scene.xml.replace('@items@',this.items.map(({shape,color},i)=>
        scene.parts[shape][i].replace(/rgba="[^"]+"/,'rgba="'+scene.colors[color].join(' ')+' 1"')
      ).join(''));
      const m=this.model=mj.MjModel.from_xml_string(xml);
      const d=this.data=new mj.MjData(m);
      const id=(kind,name)=>mj.mj_name2id(m,mj.mjtObj['mjOBJ_'+kind].value,name);
      const joint=name=>id('JOINT',name);
      this.q=['j1','j2','j3','j4','j5','fL','fR'].map(n=>m.jnt_qposadr[joint(n)]);
      this.beltQ=m.jnt_qposadr[joint('belt')];
      this.beltV=m.jnt_dofadr[joint('belt')];
      this.pads=['padL','padR'].map(n=>id('GEOM',n));
      this.gripSite=id('SITE','grip');
      this.bodyIds=bodyNames.map(n=>id('BODY',n));
      this.parts=this.items.map((_,i)=>{
        const name='item'+i,j=joint(name);
        return {q:m.jnt_qposadr[j],v:m.jnt_dofadr[j],body:id('BODY',name),geom:id('GEOM',name)};
      });
      this.target=[-.15,L.belt_y-.02,.30];
      this.psi=0;
      const pose=[...ik(this.target,0),.056,.056];
      pose.forEach((v,i)=>d.qpos[this.q[i]]=v);
      d.ctrl.set(pose);
      mj.mj_forward(m,d);
      this.commands={};this.lastInput=0;this.closed=false;
      this.spawned=0;this.lastSpawn=-99;this.held=null;this.lost=null;this.lifts=[];
      this.where=[];this.since=[];this.settled=[];
      this.flash=null;
      this.pending=[];this.busy=0;this.events=[];
      this.endAt=null;this.report=null;
      const {level,seed,rules,items,cfg}=this;
      const {reroute,flash,limit,speed,show,n}=cfg;
      this.info={level,seed,rules,items,n,limit,speed,show,colors:scene.colors,
        layout:L,bodies:bodyNames,reroutes:reroute.length,flash:flash!=null,
        engine:'MuJoCo WASM',version:mj.mj_versionString()};
      this.log('plan',{level,seed,rules,items,reroute,flash,limit,speed});
    }
    dispose(){this.data.delete();this.model.delete()}
    get t(){return this.data.time}
    log(type,fields={}){this.events.push({t:round(this.t),type,...fields})}
    input(msg){this.commands=msg;this.lastInput=this.t}
    position(i){
      const a=this.parts[i].q;
      return this.data.qpos.subarray(a,a+3);
    }
    classify(i){
      if(i>=this.spawned)return 'unspawned';
      if(this.held===i)return 'held';
      const [x,y,z]=this.position(i);
      const bin=L.bin_x.findIndex(b=>Math.abs(x-b)<L.bin_half+.004);
      if(bin>=0 && Math.abs(y-L.bin_y)<L.bin_half+.004 && z<.25)return bins[bin];
      if(x>L.reject_x[0]-.03 && x<L.reject_x[1] && Math.abs(y-L.belt_y)<.14 && z<.30)return 'missed';
      if(Math.abs(x)<.6 && Math.abs(y-L.belt_y)<.1 && z>L.belt_top)return 'belt';
      return z<L.bin_wall+2*L.item?'dropped':'air';
    }
    say(clip,at=this.t,fields={}){
      at=Math.max(at,this.busy);
      this.busy=at+this.voice[clip]/1000+.25;
      this.pending.push({at,clip,...fields});
      return at;
    }
    control(){
      const d=this.data,cmd=this.commands,active=this.t-this.lastInput<=.6;
      const dt=scene.dt*scene.steps*(cmd.slow ? .35 : 1);
      let [x,y,z]=this.target;
      if(active && cmd.drag){
        const dx=cmd.drag[0]-x,dy=cmd.drag[1]-y;
        const factor=Math.min(1,.55*dt/Math.hypot(dx,dy));
        x+=dx*factor;y+=dy*factor;
      }
      const [vx,vy,vz]=active && cmd.v || [0,0,0];
      x=clamp(x+vx*.28*dt,-.62,.78);
      y=clamp(y+vy*.28*dt,-.5,.12);
      const dx=x-L.base[0],dy=y-L.base[1],r=Math.hypot(dx,dy);
      const factor=clamp(r,.2,.70)/Math.max(r,1e-6);
      x=L.base[0]+dx*factor;y=L.base[1]+dy*factor;
      const floor=Math.abs(y-L.belt_y)<.1 && Math.abs(x)<.6?L.belt_top:0;
      this.target=[x,y,clamp(z+vz*.22*dt,floor+.022,.42)];
      this.psi+=(active && cmd.yaw || 0)*1.6*dt;
      this.psi-=pi*Math.floor((this.psi+pi/2)/pi);
      d.ctrl.set(ik(this.target,this.psi,d.ctrl[4]));
      if(Boolean(cmd.grip)!==this.closed){
        this.closed=Boolean(cmd.grip);
        this.log('grip',{closed:this.closed});
        if(!this.closed && this.held!=null){
          for(const c of this.changes)if(c.item===this.held && this.t<c.say+scene.binWord)c.early=true;
        }
      }
      d.ctrl[5]=d.ctrl[6]=this.closed?0:.056;
      d.qvel[this.beltV]=this.cfg.speed;
      if(d.qpos[this.beltQ]>L.belt_wrap/2)d.qpos[this.beltQ]-=L.belt_wrap;
    }
    contacts(){
      // MuJoCo's JS binding allocates a snapshot and one handle per contact.
      const touched=[],contacts=this.data.contact;
      try{
        for(let j=0;j<contacts.size();j++){
          const c=contacts.get(j),a=c.geom1,b=c.geom2;
          c.delete();
          const side=this.pads.includes(a)?a:b;
          if(!this.pads.includes(side))continue;
          const i=this.parts.findIndex(p=>p.geom===(side===a?b:a));
          if(i>=0)touched[i]|=side===this.pads[0]?1:2;
        }
      }finally{contacts.delete()}
      return touched;
    }
    spawn(){
      const group=[this.spawned];
      if(this.spawned===this.cfg.flash)group.push(this.spawned+1);
      for(const [j,i] of group.entries()){
        const {q,v}=this.parts[i],a=this.yaw[i]/2;
        this.data.qpos.set([L.spawn_x+.11*(group.length-1-j),L.belt_y,L.belt_top+L.item+.002,
          Math.cos(a),0,0,Math.sin(a)],q);
        this.data.qvel.set([this.cfg.speed,0,0,0,0,0],v);
        this.where[i]='belt';this.since[i]=this.t;
      }
      this.spawned+=group.length;this.lastSpawn=this.t;
      mj.mj_forward(this.model,this.data);
      this.log('spawn',{items:group,colors:group.map(i=>this.items[i].color),shapes:group.map(i=>this.items[i].shape)});
      if(group.length===2){
        const item=this.priority,clip='robot_flash';
        const start=this.say(clip,this.t+.8,{item})+.75*this.voice[clip]/1000;
        this.flash={item,group,start,end:start+1.5,first:null};
      }
    }
    lift(i){
      this.lifts.push(i);
      this.log('lift',{item:i,order:this.lifts.length});
      const f=this.flash;
      if(f && f.group.includes(i) && f.first==null){f.first=i;f.after=this.t>=f.start}
      for(const c of this.changes){
        if(c.item!=null && c.released!=null && c.next==null && c.item!==i)c.next=i;
        if(c.k!==this.lifts.length)continue;
        c.item=i;
        c.dest=[...bins].filter(b=>b!==this.rules[this.items[i].color])[c.choice];
        const hold=this.say('robot_hold',this.t,{item:i});
        const clip='robot_'+c.dest.toLowerCase();
        c.say=this.say(clip,hold+this.voice.robot_hold/1000+.35,{item:i,bin:c.dest});
        c.end=c.say+this.voice[clip]/1000;
        this.log('reroute',{item:i,bin:c.dest,hold:round(hold),say:round(c.say)});
      }
    }
    release(){
      this.log('release',{item:this.held});
      for(const c of this.changes)if(c.item===this.held){
        if(c.released==null && this.lost<c.say+scene.binWord)c.early=true;
        c.released=this.t;
      }
      this.held=null;this.lost=null;
    }

    tick(){
      if(this.report)return;
      this.control();
      for(let k=0;k<scene.steps;k++)mj.mj_step(this.model,this.data);
      const {t,cfg}=this;
      const busy=this.where.some(w=>['belt','held','air'].includes(w));
      if(this.spawned<cfg.n && (this.spawned===0?t>=(cfg.show||2):
          t-this.lastSpawn>=cfg.interval || (!busy && this.held==null && t-this.lastSpawn>=3)))this.spawn();
      if(this.closed || this.held!=null){
        const touch=this.contacts();
        if(this.held!=null){
          if(touch[this.held]===3)this.lost=null;
          else if(this.lost==null)this.lost=t;
          else if(t-this.lost>.15)this.release();
        }
        const picked=touch.indexOf(3);
        if(this.held==null && picked>=0){
          this.held=picked;this.liftZ=this.position(picked)[2];
          this.log('grasp',{item:picked});
        }
        if(this.held!=null && !this.lifts.includes(this.held) &&
           this.position(this.held)[2]>this.liftZ+.02)this.lift(this.held);
      }
      const f=this.flash;
      if(f && t>=f.start && !f.started){f.started=true;this.log('flash',{item:f.item,on:true})}
      if(f && t>=f.end && !f.ended){f.ended=true;this.log('flash',{item:f.item,on:false})}
      for(const c of this.changes){
        if(c.item==null)continue;
        if(t>=c.say+scene.binWord)c.bin=c.dest;
        if(c.bin && c.resume==null && c.released!=null && this.held!==c.item && t>=Math.max(c.end,c.released)+1)
          c.resume=this.say('robot_resume');
      }
      for(let i=0;i<this.spawned;i++){
        const w=this.classify(i);
        if(w!==this.where[i]){
          this.where[i]=w;this.since[i]=t;this.settled[i]=null;
        }else if(t-this.since[i]>.5 && this.settled[i]!==w && w!=='held' && w!=='air'){
          this.settled[i]=w;
          if(w!=='belt')this.log('settle',{item:i,where:w});
        }
      }
      while(this.pending.length && this.pending[0].at<=t+1e-9){
        const {at,...ev}=this.pending.shift();
        this.log('voice',ev);
      }
      const resolved=this.spawned===cfg.n && this.where.every((w,i)=>
        ['A','B','C','missed','dropped'].includes(w) && this.settled[i]===w);
      if(resolved && this.held==null && !this.pending.length && !this.changes.some(c=>c.bin && c.resume==null)){
        if(this.endAt==null)this.endAt=t+1;
        if(t>=this.endAt)this.finish('done');
      }else this.endAt=null;
      if(!this.report && t>=cfg.limit)this.finish('time');
    }
    finish(reason){
      const {level,seed,rules,cfg}=this, {limit,n}=cfg;
      const items=this.items.map(({color,shape},item)=>{
        const where=this.classify(item);
        const expected=this.changes.find(c=>c.item===item)?.dest || rules[color];
        let result='pending';
        if(['A','B','C'].includes(where) && this.settled[item]===where && this.t-this.since[item]>=.5)
          result=where===expected?'correct':'wrong';
        if(['missed','dropped','unspawned'].includes(where))result=where;
        return {item,color,shape,expected,where,result};
      });
      const count=k=>items.filter(it=>it.result===k).length;
      const correct=count('correct'),acc=correct/n,checks=[];
      for(const {item,bin,early,next} of this.changes){
        checks.push({kind:'reroute',item,bin,ok:bin!=null && items[item].result==='correct'},
          {kind:'hold',item,ok:bin!=null && !early},
          {kind:'resume',item:next,ok:next!=null && items[next].result==='correct'});
      }
      if(this.flash){
        const {item,first,after}=this.flash;
        checks.push({kind:'flash',item,first,ok:!!after && first===item});
      }
      const cue=checks.length?checks.filter(c=>c.ok).length/checks.length:null;
      const used=Math.min(this.t,limit);
      const timing=acc*clamp((limit-used)/(.5*limit),0,1);
      const raw=level<=2?850*acc+150*timing:650*acc+250*cue+100*timing;
      const score=raw%2===.5?Math.floor(raw):Math.round(raw);
      const passed=score>=700 && acc>=.7 && (level<=2 ||
        (cue>=.6 && checks.every(c=>c.kind!=='reroute'||c.ok)));
      this.report={score,pass_:passed,level,seed,reason,seconds:round(used,100),limit,correct,n,
        wrong:count('wrong'),missed:count('missed'),dropped:count('dropped'),
        pending:count('pending')+count('unspawned'),cue:cue==null?null:round(cue),
        timing:round(timing),checks,items,rules,lifts:this.lifts};
      this.log('end',{score,passed,reason});
    }
    state(){
      const d=this.data,p=d.xpos,q=d.xquat,site=this.gripSite*3,f=this.flash;
      const pose=b=>[...p.subarray(3*b,3*b+3),...q.subarray(4*b,4*b+4)];
      return {time:round(this.t),belt:d.qpos[this.beltQ],bodies:this.bodyIds.map(pose),
        items:this.parts.slice(0,this.spawned).map(({body},i)=>[i,...pose(body)]),
        target:this.target.slice(),grip:Array.from(d.site_xpos.subarray(site,site+3)),
        psi:this.psi,closed:this.closed,open:d.qpos[this.q[5]]+d.qpos[this.q[6]],
        held:this.held,flash:f?.started && !f.ended?f.item:null,where:this.where.slice()};
    }
  }
  return async ({level,seed,voice})=>new Game(await plan(level,seed),voice);
};

// The animation frame rate never controls the number of physics substeps.
window.robotThread = function robotThread(load, simulation) {
  let game, timer, last, next, cursor=0, budget=0;
  function error(e){
    clearInterval(timer);
    postMessage({t:'error',message:String(e)});
  }
  function run(){
    try{
      const now=performance.now();
      budget=Math.min(budget+now-last,100);
      last=now;
      while(budget>=10 && !game.report){game.tick();budget-=10}
      while(cursor<game.events.length)postMessage({t:'ev',ev:game.events[cursor++]});
      if(now>=next){
        next=Math.max(next+1000/30,now);
        postMessage({t:'s',...game.state()});
      }
      if(game.report){
        clearInterval(timer);
        postMessage({t:'end',report:game.report,events:game.events});
        game.dispose();game=null;
      }
    }catch(e){error(e)}
  }
  self.onmessage=async ({data:m})=>{
    try{
      if(m.t==='start'){
        const mj=await load({locateFile:name=>name,wasmBinary:Uint8Array.from(atob(m.wasm),c=>c.charCodeAt(0))});
        game=await simulation(mj,m.scene)(m);
        postMessage({t:'init',...game.info});
        postMessage({t:'s',...game.state()});
      }else if(m.t==='ready' && game && !timer){
        last=next=performance.now();
        timer=setInterval(run,8);
      }else if(m.t==='in')game?.input(m);
    }catch(e){error(e)}
  };
};
