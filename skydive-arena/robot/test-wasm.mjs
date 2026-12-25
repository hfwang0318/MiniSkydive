// Run through compare.py to exercise the very same engine bundle as the HTML.
import {readFileSync} from 'node:fs';
import assert from 'node:assert/strict';
globalThis.window=globalThis;
for(const file of ['mujoco-bundle','scene','simulation'])await import('./'+file+'.js');
const {default:load}=await import('data:text/javascript;base64,'+Buffer.from(robotEngine.js.replaceAll('import.meta.url',JSON.stringify(import.meta.url))).toString('base64'));
const mj=await load({wasmBinary:Buffer.from(robotEngine.wasm,'base64')});
const create=robotSimulation(mj,robotScene);
for(const test of JSON.parse(readFileSync(0,'utf8'))){
  const game=await create(test);
  for(const key of ['rules','items','layout'])assert.deepEqual(game.info[key],test.plan[key]);
  assert.equal(game.priority,test.priority);
  for(const msg of test.controls){
    game.input(msg);
    for(let i=0;i<Math.round(test.interval/.01);i++)game.tick();
  }
  while(!game.report)game.tick();
  const r=game.report;
  console.log('L'+test.level, 'seed',test.seed, r.correct+'/'+r.n, r.score,'expected',test.report.score,r.reason);
  for(const key of ['reason','pass_','score','items','checks','lifts'])assert.deepEqual(r[key],test.report[key]);
  game.dispose();
}
