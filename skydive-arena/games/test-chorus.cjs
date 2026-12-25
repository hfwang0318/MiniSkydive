// Run with node games/test-chorus.cjs. Verify what is audible, independently of the score labels.
const assert = require('node:assert/strict');
const vm = require('node:vm');
const ctx = {Arena:{register(){}}};
vm.runInNewContext(require('node:fs').readFileSync(__dirname+'/chorus.js','utf8'),ctx);
const matches = (sample,notes)=>sample.every((v,i)=>v-sample[0]===notes[i]-notes[0]);
for(let seed=1;seed<=200;seed++){
  let x=seed;
  const rand=()=>((x=x*16807%2147483647)/2147483647);
  for(let level=1;level<=5;level++){
    let previous=null;
    for(let section=0;section<(level===5?2:1);section++){
      const {target,parts,stream}=ctx.chorusSection(level,rand,previous);
      assert.equal(target.length,level===1?5:7);
      const hits=parts.filter(p=>p.role==='hit');
      assert.equal(hits.length,level===5?2:level===4?4:3);
      if(level===1)assert.equal(new Set(hits.map(p=>p.type)).size,2);
      if(level>=3){
        const shifts=hits.map(p=>p.notes[0]-target[0]);
        assert(Math.min(...shifts)<0&&Math.max(...shifts)>0);
      }
      for(const p of parts){
        assert.equal(matches(target,p.notes),p.role==='hit');
        if(level===2)assert.equal(p.notes.filter((v,i)=>v!==target[i]).length,p.role==='hit'?0:1);
        if(level>=4)assert.deepEqual(stream.slice(p.onset,p.onset+7),p.notes);
      }
      if(previous){
        assert(!matches(previous,target));
        assert.equal(parts.filter(p=>p.role==='old').length,2);
      }
      for(let i=0;i+7<=stream.length;i++){
        const notes=stream.slice(i,i+7);
        const role=parts.find(p=>p.onset===i)?.role;
        assert.equal(matches(target,notes),role==='hit');
        if(previous)assert.equal(matches(previous,notes),role==='old');
      }
      previous=target;
    }
  }
}
console.log('OK · 200 seeds × 5 levels including both sides of the switch');
