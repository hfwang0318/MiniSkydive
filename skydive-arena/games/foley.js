Arena.register('foley', function (g) {
  var L = g.level, T = g.t, R = g.rand, A = g.sound;
  var TYPES = ['jump', 'crash', 'meow', 'bell', 'splash'];
  var LABEL={jump:T('跳跃','Jump'),crash:T('碰撞','Crash'),meow:T('猫叫','Meow'),bell:T('铃声','Bell'),splash:T('水花','Splash')};var ICON = { jump: '🦘', crash: '💥', meow: '🐱', bell: '🔔', splash: '💦' };
  var types = TYPES.slice(0, [3, 4, 5, 5, 5][L - 1]);
  var N = [5, 6, 8, 9, 11][L - 1], timing = g.foleyTiming;
  var early=timing.early, late=timing.late, lead=timing.lead;
  var actionLength=[1.12,1.05,.96,.88,.8][L-1];
  var GAP = [[4.1, 5.0], [3.6, 4.5], [3.1, 4.0], [2.65, 3.5], [2.25, 3.05]][L - 1];
  var ev = [], t = 2.5, prev = '';
  for (var i = 0; i < N; i++) {
    var ty; do { ty = types[Math.floor(R() * types.length)]; } while (ty === prev && R() < 0.7);
    prev = ty; ev.push({ type: ty, t: t, judged: false, hit: false, dt: 0 });
    t += GAP[0] + R() * (GAP[1] - GAP[0]);
  }
  // Give every sound at least one appearance in each take.
  types.filter(ty=>!ev.some(e=>e.type===ty)).forEach(ty=>{
    const extra=ev.find(e=>ev.filter(x=>x.type===e.type).length>1);
    extra.type=ty;
  });
  if(g.advanced){
    // Pair a separate prop with the main action. Never ask the cat to jump and meow together.
    const extra=[], pairs=[1,2,3,4,5][L-1];
    for(let k=0;k<pairs;k++){
      const i=Math.floor((k+.5)*N/pairs),e=ev[i];
      const type=e.type==='crash'?(L>=2?'bell':'meow'):e.type==='bell'?'crash':
        L>=2&&R()<.5?'bell':'crash';
      extra.push({type,t:e.t+[.95,.78,.64,.49,.36][L-1]+R()*.11,judged:false,hit:false,dt:0});
    }
    ev.push(...extra);ev.sort((a,b)=>a.t-b.t);N=ev.length;
  }
  var END = ev[N - 1].t + 2.5, decoys = [];
  for (i = 0; i < Math.max(0, L - 2); i++) { var k = 1 + Math.floor(R() * (N - 1)); decoys.push((ev[k - 1].t + ev[k].t) / 2); }
  var bld = []; for (i = 0; i < 60; i++) bld.push([R(), R(), R()]);
  g.log('setup', { level: L, timing:timing, events: ev.map(function (e) { return [e.type, +e.t.toFixed(2)]; }), decoys: decoys });

  // ---------- DOM ----------
  var root = g.root;
  root.innerHTML = '<style>.fl{position:absolute;inset:0;background:#120e0a;font-family:ArenaSymbols,system-ui;color:#f3e6cc;user-select:none}' +
    '.fl canvas{position:absolute;left:0;top:0}.fl .pads{position:absolute;left:0;right:0;bottom:0;height:120px;display:flex;gap:18px;justify-content:center;align-items:center;background:linear-gradient(#1c150e,#0d0a07)}' +
    '.fl .pad{position:relative;width:132px;height:92px;border-radius:18px;border:2px solid #6b5536;background:radial-gradient(circle at 50% 35%,#4a3a26,#241a10);font-size:35px;padding-bottom:14px;display:flex;align-items:center;justify-content:center;cursor:pointer;transition:transform .08s,box-shadow .2s}' +
    '.fl .pad:hover{border-color:#c9a56a}.fl .pad.on{transform:scale(.92);box-shadow:0 0 30px #ffcf7a;border-color:#ffe2a8}' +
    '.fl .pad b{position:absolute;top:6px;left:10px;font-size:16px;color:#c9a56a}' +
    '.fl .ov{position:absolute;left:0;top:0;width:1000px;height:440px;display:flex;flex-direction:column;align-items:center;justify-content:center;gap:22px;background:rgba(10,7,4,.55)}' +
    '.fl h1{margin:0;font-size:64px;letter-spacing:6px;font-weight:800;color:#f6e3bb;text-shadow:0 4px 20px #000}.fl p{margin:0;font-size:26px;color:#d9c29a}' +
    '.fl .btn{font-size:28px;padding:14px 40px;border-radius:40px;border:none;background:#e8b765;color:#2a1c0c;font-weight:700;cursor:pointer;box-shadow:0 6px 24px rgba(232,183,101,.4)}.fl .btn.s{background:#3b2d1c;color:#f3e6cc}</style>' +
    '<div class="fl"><canvas width="1000" height="440"></canvas><div class="pads"></div><div class="ov"></div></div>';
  var cv = root.querySelector('canvas'), c = cv.getContext('2d'), padsEl = root.querySelector('.pads'), ov = root.querySelector('.ov');
  var padMap = {};
  types.forEach(function (ty, j) {
    var b = document.createElement('div'); b.className = 'pad'; b.innerHTML = '<b>' + (j + 1) + '</b>' + ICON[ty]+'<span style="position:absolute;bottom:5px;font:600 15px system-ui">'+LABEL[ty]+'</span>';
    padsEl.appendChild(b); padMap[ty] = b;
    g.on(b, 'pointerdown', function (e) { e.preventDefault(); press(ty); });
  });
  g.on(window, 'keydown', function (e) { if(e.repeat||e.ctrlKey||e.metaKey||e.altKey)return;var j = parseInt(e.key, 10) - 1; if (j >= 0 && j < types.length) { e.preventDefault(); press(types[j]); } });

  // ---------- audio ----------
  var nbuf = null;
  if (A) { nbuf = A.createBuffer(1, A.sampleRate, A.sampleRate); var d = nbuf.getChannelData(0); for (i = 0; i < d.length; i++) d[i] = Math.random() * 2 - 1; }
  function gain(t0, peak, dur, att) { var gn = A.createGain(); gn.gain.setValueAtTime(0.0001, t0); gn.gain.exponentialRampToValueAtTime(peak, t0 + (att || 0.01)); gn.gain.exponentialRampToValueAtTime(0.0001, t0 + dur); gn.connect(g.output || A.destination); return gn; }
  function osc(type, f, t0, dur, out) { var o = A.createOscillator(); o.type = type; o.frequency.setValueAtTime(f, t0); o.connect(out); o.start(t0); o.stop(t0 + dur + 0.05); return o; }
  function noise(t0, dur, out) { var s = A.createBufferSource(); s.buffer = nbuf; s.connect(out); s.start(t0); s.stop(t0 + dur); }
  function sfx(ty) {
    if (!A) return; var n = A.currentTime + 0.005, o, gn, f;
    if (ty === 'meow') {
      gn = gain(n, 0.35, 0.6, 0.06); f = A.createBiquadFilter(); f.type = 'bandpass'; f.frequency.value = 1400; f.Q.value = 2; f.connect(gn);
      o = osc('sawtooth', 480, n, 0.6, f); o.frequency.linearRampToValueAtTime(820, n + 0.18); o.frequency.linearRampToValueAtTime(430, n + 0.55);
      f.frequency.linearRampToValueAtTime(2200, n + 0.2); f.frequency.linearRampToValueAtTime(900, n + 0.55);
    } else if (ty === 'jump') {
      gn = gain(n, 0.35, 0.35); o = osc('sine', 180, n, 0.35, gn); o.frequency.exponentialRampToValueAtTime(760, n + 0.18); o.frequency.exponentialRampToValueAtTime(520, n + 0.33);
      var g2 = gain(n, 0.1, 0.3); osc('triangle', 360, n, 0.3, g2).frequency.exponentialRampToValueAtTime(1500, n + 0.18);
    } else if (ty === 'bell') {
      [0, 0.16].forEach(function (dl) { var gg = gain(n + dl, 0.22, 0.9, 0.003); osc('sine', 2100, n + dl, 0.9, gg); osc('sine', 2650, n + dl, 0.9, gg); osc('sine', 4200, n + dl, 0.3, gain(n + dl, 0.05, 0.3, 0.003)); });
    } else if (ty === 'crash') {
      gn = gain(n, 0.6, 0.5, 0.003); f = A.createBiquadFilter(); f.type = 'highpass'; f.frequency.value = 1800; f.connect(gn); noise(n, 0.5, f);
      var th = gain(n, 0.5, 0.18, 0.002); osc('sine', 140, n, 0.18, th).frequency.exponentialRampToValueAtTime(50, n + 0.15);
      for (var q = 0; q < 6; q++) { var tt = n + 0.04 + Math.random() * 0.3; osc('square', 2500 + Math.random() * 3000, tt, 0.03, gain(tt, 0.08, 0.04, 0.002)); }
    } else if (ty === 'splash') {
      gn = gain(n, 0.55, 0.6, 0.01); f = A.createBiquadFilter(); f.type = 'lowpass'; f.frequency.setValueAtTime(4000, n); f.frequency.exponentialRampToValueAtTime(300, n + 0.55); f.connect(gn); noise(n, 0.6, f);
      for (q = 0; q < 5; q++) { tt = n + 0.1 + Math.random() * 0.35; var b = osc('sine', 900 + Math.random() * 900, tt, 0.06, gain(tt, 0.1, 0.06, 0.003)); b.frequency.exponentialRampToValueAtTime(2200, tt + 0.05); }
    }
  }
  function tick() { if (!A) return; var n = A.currentTime; var gn = gain(n, 0.03, 0.03, 0.002); noise(n, 0.03, gn); }

  // ---------- state ----------
  var state = 'intro', t0 = 0, presses = [], pops = [], replayIdx = 0, lastTick = 0;
  var response=null;
  function press(ty) {
    if(state!=='intro' && state!=='play')return;
    sfx(ty); const pad = padMap[ty]; pad.classList.add('on'); g.after(function () { pad.classList.remove('on'); }, 120);
    if (state === 'play') {
      var tt = (performance.now() - t0) / 1000 - 3;
      if (tt < 0) return;
      var p={type:ty,t:tt,used:false};
      presses.push(p);pops.push(p);g.log('press',{type:ty,t:+tt.toFixed(3)});
      const active=ev.filter(e=>tt>=e.t-early && tt<=e.t+late);
      const target=active.find(e=>!e.judged && e.type===ty)||active[0];
      if(target && !target.judged && target.type===ty){
        p.used=true;
        judge(target,p);
      }else{
        const tooSoon=g.advanced&&ev.some(e=>e.type===ty && !e.judged && tt>=e.t-lead && tt<e.t-early);
        const msg=tooSoon?T('太早了','Too early'):target ? (target.hit?T('重复按键','Already matched'):T('音效不对','Wrong sound'))
          : ev.some(e=>tt<e.t && tt>=e.t-lead)?T('太早了','Too early'):T('错过时机','Outside the window');
        response={until:tt+.72,text:msg,good:false};
      }
    }
  }
  function judge(e,press) {
    e.judged=true;
    if(press){e.hit=true;e.dt=press.t-e.t}
    const error=Math.round(e.dt*1000);
    response={until:(press?press.t:e.t+late)+.85,good:e.hit,
      text:e.hit?(Math.abs(error)<=180?T('精准','Perfect'):T('命中','Hit'))+'  '+(error>0?'+':'')+error+' ms':
      T('漏配 · ','Miss · ')+LABEL[e.type]};
    g.log('judge',{type:e.type,hit:e.hit,dt:e.hit?error:null});
  }
  function overlay(html) { ov.innerHTML = html; ov.style.display = html ? 'flex' : 'none'; }
  overlay('<h1>' + T('无声片场', 'SILENT REEL') + '</h1><p>' + T('先试试下方音效，然后播放短片，跟着动作配音。', 'Try the sounds below. Then play the film and dub it live.') + '</p><button class="btn">▶</button>');
  g.on(ov, 'click', function (e) {
    var a = e.target.getAttribute && e.target.getAttribute('data-a');
    if (e.target.tagName !== 'BUTTON') return;
    if (state === 'intro') { state = 'play'; t0 = performance.now(); overlay(''); }
    else if (a === 'replay') { state = 'replay'; t0 = performance.now(); replayIdx = 0; pops = []; overlay(''); }
    else if (a === 'done') done();
  });
  if(g.automatic){state='play';t0=performance.now();overlay('')}
  var finished = false, endSerial = 0;
  function done() {
    if (finished) return; finished = true;
    var hits = ev.filter(function (e) { return e.hit; }), sum = 0, adt = 0;
    hits.forEach(function (e) { sum += 1 - .25 * Math.max(0,Math.abs(e.dt)-.18) / ((e.dt<0?early:late)-.18); adt += Math.abs(e.dt); });
    var extra = presses.filter(function (p) { return !p.used; }).length;
    var score = Math.max(0, Math.min(1000, Math.round(1000 * sum / N - extra * (1000 / N) * 0.5)));
    var m = {}; m[T('命中', 'Hits')] = hits.length + '/' + N; m[T('平均时差(毫秒)', 'Avg offset (ms)')] = hits.length ? Math.round(1000 * adt / hits.length) : '-';
    m[T('多余按键', 'Extra presses')] = extra; m[T('漏配', 'Missed')] = N - hits.length;
    g.finish(score, m, g.advanced ? hits.length/N >= .8 && score >= 700 : hits.length / N >= 0.6 && score >= 500);
  }

  // ---------- drawing ----------
  var CX = 330, GY = 392;
  var vig = c.createRadialGradient(500, 220, 180, 500, 220, 620); vig.addColorStop(0, 'rgba(0,0,0,0)'); vig.addColorStop(1, 'rgba(0,0,0,.85)');
  function sx(wx, tt) { return wx - tt * 90 + CX; }
  function win(e, tt, a, b) { return tt > e.t - a && tt < e.t + b; }
  function drawCat(x, y, tt, mode, mp) {
    c.save(); c.translate(x, y); c.fillStyle = '#1a120a';
    // Readable silhouettes before takeoff and before a call, even without sound.
    var ph = tt * 11, crouch=mode==='crouch'?mp:0, inhale=mode==='inhale'?mp:0;
    var sq = 1 - .45*crouch + .23*inhale;
    c.scale(1.18,1.18);
    if(crouch||inhale){
      c.save();c.strokeStyle='#ffdf95';c.lineWidth=2.8;c.lineCap='round';
      if(crouch){
        for(let j=0;j<2;j++){
          let y=-92-j*15+Math.sin(tt*10)*3;
          c.beginPath();c.moveTo(-14,y+10);c.lineTo(0,y);c.lineTo(14,y+10);c.stroke();
        }
      }else{
        for(let j=-1;j<=1;j++){
          let dx=95+Math.sin(tt*9)*6;
          c.beginPath();c.moveTo(dx,-60+20*j);c.lineTo(67,-60+9*j);c.stroke();
        }
      }
      c.restore();
    }
    c.scale(1+.16*crouch,1);
    c.scale(1, sq);
    c.lineWidth = 7; c.lineCap = 'round'; c.strokeStyle = '#1a120a';
    if (mode !== 'air') for (var l = 0; l < 4; l++) { var lx = -26 + l * 17, sw = Math.sin(ph + l * 1.6) * 7; c.beginPath(); c.moveTo(lx, -14); c.lineTo(lx + sw, 0); c.stroke(); }
    else { c.beginPath(); c.moveTo(-26, -14); c.lineTo(-40, -6); c.moveTo(24, -14); c.lineTo(40, -20); c.stroke(); }
    c.beginPath(); c.ellipse(0, -28, 38, 17, 0, 0, 7); c.fill();
    c.beginPath(); c.moveTo(-34, -32); c.quadraticCurveTo(-62, -40 + Math.sin(ph * 0.5) * 8, -58, -78); c.stroke();
    c.beginPath(); c.moveTo(22,-28); c.lineTo(38,-46-inhale*8); c.lineWidth=19; c.stroke();
    c.save(); c.translate(0,-inhale*8); c.beginPath(); c.arc(38, -46, 16, 0, 7); c.fill();
    c.beginPath(); c.moveTo(28, -56); c.lineTo(30, -76); c.lineTo(40, -60); c.moveTo(42, -60); c.lineTo(52, -76); c.lineTo(52, -54); c.fill();
    c.fillStyle = '#f4d58a'; c.beginPath(); c.arc(45, -49, 3.4, 0, 7); c.fill();
    if (mode === 'meow') {
      c.fillStyle = '#ff8c75'; c.beginPath(); c.ellipse(50, -38, 5, 4 + mp * 4, 0, 0, 7); c.fill();
      c.strokeStyle = 'rgba(246,227,187,' + (1 - mp) + ')'; c.lineWidth = 3;
      for (var r = 0; r < 3; r++) { c.beginPath(); c.arc(60, -40, 14 + r * 12 + mp * 30, -0.7, 0.7); c.stroke(); }
    }
    c.restore();c.restore();
  }
  function draw(tt) {
    var gr = c.createLinearGradient(0, 0, 0, 440); gr.addColorStop(0, '#3b2e1f'); gr.addColorStop(1, '#8a7150');
    c.fillStyle = gr; c.fillRect(0, 0, 1000, 440);
    c.fillStyle = '#efdcae'; c.beginPath(); c.arc(820, 80, 42, 0, 7); c.fill();
    c.fillStyle = 'rgba(239,220,174,.12)'; c.beginPath(); c.arc(820, 80, 80, 0, 7); c.fill();
    var off = tt * 90 * 0.3;
    c.fillStyle = '#5a4730';
    for (var i = 0; i < 30; i++) { var bx = i * 80 - (off % 2400), h = 90 + bld[i][0] * 140; if (bx < -100) bx += 2400; c.fillRect(bx, GY - h - 40, 74, h + 40); }
    var off2 = tt * 90;
    for (i = 0; i < 60; i++) {
      var w = 130 + bld[i][1] * 60, bx2 = i * 200 - off2 - 300, h2 = 170 + bld[i][2] * 110;
      if (bx2 < -220 || bx2 > 1020) continue;
      c.fillStyle = '#3a2c1c'; c.fillRect(bx2, GY - h2, w, h2);
      for (var wy = GY - h2 + 18; wy < GY - 40; wy += 38) for (var wx = bx2 + 14; wx < bx2 + w - 24; wx += 34) {
        var lit = ((i * 7 + wx * 3 + wy) % 5) < 2; c.fillStyle = lit ? 'rgba(247,214,140,.85)' : '#271d12'; c.fillRect(wx, wy, 18, 22);
      }
    }
    c.fillStyle = '#2a2014'; c.fillRect(0, GY, 1000, 48);
    c.fillStyle = '#4b3b26'; for (i = 0; i < 12; i++) c.fillRect(((i * 110 - off2 * 1) % 1320 + 1320) % 1320 - 160, GY + 20, 60, 5);
    var mode = 'walk', cy = GY, mp = 0;
    ev.forEach(function (e) {
      var p = tt - e.t;
      if (e.type === 'splash' && win(e, tt, 3, 2)) {
        var px = sx(e.t * 90 + 12, tt); c.fillStyle = 'rgba(120,140,140,.6)'; c.beginPath(); c.ellipse(px, GY + 6, 60, 10, 0, 0, 7); c.fill();
        c.strokeStyle = 'rgba(240,230,200,.5)'; c.lineWidth = 2; c.beginPath(); c.ellipse(px, GY + 6, 40 + Math.max(0, p) * 80, 6 + Math.max(0, p) * 8, 0, 0, 7); if (p > 0) c.stroke();
        if (p > 0 && p < 0.7) { c.fillStyle = '#e8e0c8'; for (var k = 0; k < 10; k++) { var a = -Math.PI * (0.1 + 0.08 * k), v = 160 + (k % 3) * 60; c.beginPath(); c.arc(px + Math.cos(a) * v * p, GY - 5 + Math.sin(a) * v * p + 400 * p * p, 4, 0, 7); c.fill(); } }
      }
      if (e.type === 'crash' && win(e, tt, 3, 2)) {
        var lx = sx(e.t * 90, tt) + 20; c.fillStyle = '#5c4630'; c.fillRect(lx - 40, 150, 80, 10);
        if (p < -.55*lead) { var wb = p > -lead ? Math.sin(tt * 40) * 0.2 : 0; c.save(); c.translate(lx, 150); c.rotate(wb); potShape(); c.restore(); }
        else if (p < 0) { var q = 1+p/(.55*lead); c.save(); c.translate(lx, 150 + q * q * (GY - 150)); c.rotate(q * 2); potShape(); c.restore(); }
        else if (p < 1.2) { c.fillStyle = '#b5703f'; for (k = 0; k < 8; k++) { var a2 = -Math.PI * (0.1 + 0.1 * k); c.save(); c.translate(lx + Math.cos(a2) * 120 * p, GY + Math.min(0, Math.sin(a2) * 120 * p + 300 * p * p)); c.rotate(k + p * 8); c.fillRect(-6, -4, 12, 8); c.restore(); }
          if (p < 0.15) { c.fillStyle = 'rgba(255,240,200,' + (1 - p / 0.15) + ')'; c.beginPath(); c.arc(lx, GY - 10, 50, 0, 7); c.fill(); } }
      }
      if (e.type === 'bell' && win(e, tt, 2.2, 2)) {
        var bxx = CX + 90 - p * 420; bike(bxx, GY - 2, tt);
        if (p>=0 && p<.7) { c.strokeStyle = 'rgba(255,236,180,' + (1-p/.7) + ')'; c.lineWidth = 3; for (k = 0; k < 3; k++) { c.beginPath(); c.arc(bxx - 30, GY - 108, 12 + k * 12, 0, 7); c.stroke(); } }
      }
      if (e.type === 'jump') { if(p>=-lead && p<0){mode='crouch';mp=Math.min(1,1.7*(p+lead)/lead)}else if(p>=0 && p<actionLength){mode='air';cy=GY-145*Math.sin(Math.PI*p/actionLength)} }
      if(e.type==='meow' && p>=-lead && p<actionLength){
        mode=p<0?'inhale':'meow';mp=p<0?Math.min(1,1.7*(p+lead)/lead):p/actionLength;
      }
    });
    decoys.forEach(function (d) {
      var p = tt - d; if (p < -0.4 || p > 1.6) return;
      var x = 620 + p * 260, y = GY - 20 - Math.max(0, p) * 220, f = Math.sin(tt * 30) * 14;
      c.fillStyle = '#2a1e12'; c.beginPath(); c.ellipse(x, y, 16, 9, 0, 0, 7); c.fill(); c.beginPath(); c.arc(x + 14, y - 6, 6, 0, 7); c.fill();
      if (p > 0) { c.beginPath(); c.moveTo(x - 6, y); c.lineTo(x - 18, y - f - 10); c.lineTo(x + 6, y); c.fill(); }
    });
    drawCat(CX, cy, tt, mode, mp);
    pops.forEach(function (q) { var a = tt - q.t; if (a < 0 || a > 0.9) return; c.globalAlpha = 1 - a / 0.9; c.font = '40px ArenaSymbols,system-ui'; c.textAlign = 'center'; c.fillText(ICON[q.type], CX - 100, GY - 155 - a * 60); c.globalAlpha = 1; });
  }
  function potShape() { c.fillStyle = '#9a5b32'; c.beginPath(); c.moveTo(-18, -30); c.lineTo(18, -30); c.lineTo(12, 0); c.lineTo(-12, 0); c.fill(); c.fillStyle = '#3d5a2a'; c.beginPath(); c.arc(-6, -38, 10, 0, 7); c.arc(8, -42, 11, 0, 7); c.fill(); }
  function bike(x, y, tt) {
    c.save(); c.translate(x, y); c.strokeStyle = '#1e150c'; c.lineWidth = 4;
    [-38, 38].forEach(function (wx) { c.beginPath(); c.arc(wx, -24, 24, 0, 7); c.stroke(); c.beginPath(); var a = -tt * 12; c.moveTo(wx + Math.cos(a) * 24, -24 + Math.sin(a) * 24); c.lineTo(wx - Math.cos(a) * 24, -24 - Math.sin(a) * 24); c.stroke(); });
    c.beginPath(); c.moveTo(-38, -24); c.lineTo(-8, -60); c.lineTo(28, -60); c.lineTo(38, -24); c.moveTo(-8, -60); c.lineTo(0, -24); c.lineTo(-38, -24); c.moveTo(-30, -70); c.lineTo(-24, -96); c.stroke();
    c.fillStyle = '#1e150c'; c.beginPath(); c.ellipse(20, -100, 14, 30, 0.2, 0, 7); c.fill(); c.beginPath(); c.arc(14, -142, 13, 0, 7); c.fill(); c.fillRect(0, -160, 30, 8);
    c.restore();
  }
  function film(now, tt) {
    for (var i = 0; i < 120; i++) { c.fillStyle = Math.random() < 0.5 ? 'rgba(0,0,0,.25)' : 'rgba(255,240,210,.18)'; c.fillRect(Math.random() * 1000, Math.random() * 440, 2, 2); }
    if (Math.random() < 0.35) { c.fillStyle = 'rgba(240,225,190,.25)'; c.fillRect(Math.random() * 1000, 0, 1.5, 440); }
    c.fillStyle = vig; c.fillRect(0, 0, 1000, 440);
    c.fillStyle = 'rgba(0,0,0,' + (Math.random() * 0.08) + ')'; c.fillRect(0, 0, 1000, 440);
    c.fillStyle = '#0a0705'; c.fillRect(0, 0, 1000, 26); c.fillRect(0, 414, 1000, 26);
    c.fillStyle = '#2c2116'; for (i = 0; i < 26; i++) { var x = (i * 40 - (now / 4) % 40); c.fillRect(x, 8, 20, 10); c.fillRect(x, 422, 20, 10); }
    if (tt != null) { // reel progress with judged marks
      c.fillStyle = 'rgba(240,220,170,.25)'; c.fillRect(200, 398, 600, 4); c.fillStyle = '#e8b765'; c.fillRect(200, 398, 600 * Math.max(0, Math.min(1, tt / END)), 4);
      ev.forEach(function (e) { if (!e.judged) return; c.fillStyle = e.hit ? '#9fe07a' : '#e0584a'; c.beginPath(); c.arc(200 + 600 * e.t / END, 400, 6, 0, 7); c.fill(); });
    }
  }
  function cue(tt){
    const active=ev.filter(x=>tt>=x.t-lead && tt<=x.t+late && (!g.advanced||!x.judged));
    if(g.advanced){
      // Each action has its own clock. A second preview does not authorize a second press.
      c.save();c.textAlign='center';c.textBaseline='middle';
      active.forEach((event,i)=>{
        const ready=tt<event.t, x=active.length===1?500:362+i*276;
        c.fillStyle='rgba(21,12,5,.91)';c.beginPath();c.roundRect(x-123,45,246,58,16);c.fill();
        c.fillStyle=ready?'#ffda8b':'#a4f6de';c.font='700 20px system-ui';
        c.fillText(ready?T('准备','Ready'):T('现在配音','Play now'),x,67);
        const fraction=ready?1+(tt-event.t)/lead:1-(tt-event.t)/late;
        c.fillRect(x-96,86,192*fraction,5);
      });
      if(response&&tt<response.until){
        c.fillStyle='#211805';c.beginPath();c.roundRect(775,47,211,45,14);c.fill();
        c.fillStyle=response.good?'#baf3b2':'#ffa989';c.font='700 17px system-ui';c.fillText(response.text,880,70,200);
      }
      c.restore();return;
    }
    const e=active[0];
    const ready=e&&tt<e.t;
    // The clock shows when to play, never the correct button.
    const result=response && tt<response.until;
    if(!result&&!e)return;
    let text=result?response.text:ready?T('准备','Ready'):T('现在配音','Play now');
    let color=result?(response.good?'#baf3b2':'#ffa989'):ready?'#ffda8b':'#a4f6de';
    c.save(); c.translate(500,76);
    c.fillStyle='rgba(21,12,5,.9)';c.beginPath();c.roundRect(-145,-30,290,60,18);c.fill();
    c.fillStyle=color;c.textAlign='center';c.textBaseline='middle';c.font='700 22px system-ui';
    c.fillText(text,0,result?0:-5);
    if(!result){
      c.fillStyle='#6e5842';c.fillRect(-113,14,226,5);c.fillStyle=color;
      c.fillRect(-113,14,226*(ready?1+(tt-e.t)/lead:1-(tt-e.t)/late),5);
    }
    c.restore();
  }
  function leader(p) {
    c.fillStyle = '#8a7150'; c.fillRect(0, 0, 1000, 440);
    var n = Math.ceil(3 - p), a = (p % 1) * Math.PI * 2;
    c.fillStyle = '#5a4730'; c.beginPath(); c.moveTo(500, 220); c.arc(500, 220, 260, -Math.PI / 2, -Math.PI / 2 + a); c.fill();
    c.strokeStyle = '#efdcae'; c.lineWidth = 5; c.beginPath(); c.arc(500, 220, 140, 0, 7); c.stroke(); c.beginPath(); c.arc(500, 220, 120, 0, 7); c.stroke();
    c.beginPath(); c.moveTo(0, 220); c.lineTo(1000, 220); c.moveTo(500, 0); c.lineTo(500, 440); c.lineWidth = 2; c.stroke();
    c.fillStyle = '#f6e3bb'; c.font = 'bold 150px system-ui'; c.textAlign = 'center'; c.textBaseline = 'middle'; c.fillText(n, 500, 228);
  }
  function endCard() { c.fillStyle = '#120e0a'; c.fillRect(0, 0, 1000, 440); c.strokeStyle = '#c9a56a'; c.lineWidth = 3; c.strokeRect(300, 120, 400, 200); c.fillStyle = '#f6e3bb'; c.font = 'bold 80px system-ui'; c.textAlign = 'center'; c.textBaseline = 'middle'; c.fillText(T('完', 'FIN'), 500, 222); }

  draw(0.5); film(0, null);
  g.frame(function (now) {
    if (state === 'intro' || state === 'end') return;
    var tt = (now - t0) / 1000 - 3;
    if (now - lastTick > 90) { lastTick = now; tick(); }
    if (tt < 0) { leader(tt + 3); film(now, null); return; }
    if (state === 'play') ev.forEach(function (e) { if (!e.judged && tt > e.t + late) judge(e); });
    if (state === 'replay') while (replayIdx < presses.length && presses[replayIdx].t <= tt) { var p = presses[replayIdx++]; sfx(p.type); pops.push(p); var pd = padMap[p.type]; pd.classList.add('on'); (function (q) { g.after(function () { q.classList.remove('on'); }, 120); })(pd); }
    if (tt > END) {
      ev.forEach(function (e) { if (!e.judged) judge(e); });
      var was = state; state = 'end'; if(g.automatic){done();return} endCard();
      var b = '<button class="btn s" data-a="replay">↺ ' + T('回看我的配音', 'Watch my dub') + '</button><button class="btn" data-a="done">' + T('查看成绩', 'Results') + '</button>';
      overlay(b);
      var serial=++endSerial; g.after(function(){if(state==='end'&&serial===endSerial)done()},was==='replay'?15000:25000);
      return;
    }
    draw(tt); film(now, tt); if(state==='play')cue(tt);
  });
});
