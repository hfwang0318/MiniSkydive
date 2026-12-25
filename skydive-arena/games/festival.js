Arena.register('festival', function (g) {
  const L = g.level, R = g.rand, T = g.t;
  const C = {
    st: [2, 2, 3, 3, 3][L - 1], sl: [2, 3, 3, 4, 4][L - 1], n: [3, 4, 5, 7, 8][L - 1],
    two: [0, 0, .3, .55, .85][L - 1], gap: [5000, 4600, 4300, 3900, 3500][L - 1],
    vis: [4200, 3600, 3200, 2700, 2300][L - 1], posters: [3, 3, 4, 5, 5][L - 1],
    lamps: [4, 4, 5, 6, 6][L - 1], change: L >= 2, fail: L >= 3, rel: L >= 4,
    plan: [45, 55, 65, 75, 90][L - 1]
  };
  if(g.advanced){
    C.n=[3,4,5,6,6][L-1];C.gap=4700;C.vis=4000;
    C.two=[0,.3,.55,.8,1][L-1];
  }
  const ST = [{ ic: '☀️', c: '#ffb347' }, { ic: '🌙', c: '#7f9cff' }, { ic: '⭐', c: '#ff6fb5' }].slice(0, C.st);
  const TIMES = ['18:00', '20:00', '22:00', '00:00'].slice(0, C.sl);
  const POOL = [['🎸', '#ff5d73'], ['🎹', '#5de0ff'], ['🥁', '#ffc94d'], ['🎤', '#b77dff'], ['🎻', '#ff9a4d'], ['🎷', '#4dffa6'], ['🎺', '#ff7ad9'], ['📯', '#9fd0ff']];
  const shuf = a => { for (let i = a.length - 1; i > 0; i--) { const j = Math.floor(R() * (i + 1)); [a[i], a[j]] = [a[j], a[i]]; } return a; };
  const say = id => { try { g.say && g.say(id); } catch (e) { } };
  function tone(f, d, type, v) {
    const s = g.sound; if (!s) return;
    const o = s.createOscillator(), gn = s.createGain(); o.type = type || 'triangle'; o.frequency.value = f;
    gn.gain.setValueAtTime(v || .12, s.currentTime); gn.gain.exponentialRampToValueAtTime(.001, s.currentTime + d);
    o.connect(gn); gn.connect(g.output || s.destination); o.start(); o.stop(s.currentTime + d);
  }
  const good = () => { tone(660, .15); g.after(() => tone(990, .2), 80); }, bad = () => tone(150, .3, 'sawtooth', .08);

  // ---------- 生成解与约束 ----------
  const cells = []; for (let s = 0; s < C.st; s++) for (let t = 0; t < C.sl; t++) cells.push({ st: s, sl: t });
  shuf(cells);
  const pool = shuf(POOL.slice());
  const A = []; for (let i = 0; i < C.n; i++) A.push({ id: i, ic: pool[i][0], c: pool[i][1], pos: cells[i], cons: [] });
  const empties = cells.slice(C.n);
  A.forEach(a => {
    const types = ['stage', 'slot', 'not'];
    const later = A.filter(b => b !== a && b.pos.sl > a.pos.sl);
    if (C.rel && later.length) types.push('before', 'before');
    shuf(types);
    const k = R() < C.two ? 2 : 1, used = {};
    for (const ty of types) {
      if (a.cons.length >= k) break; const base = ty; if (used[base]) continue;
      if ((ty === 'slot' && used.not) || (ty === 'not' && used.slot)) continue;
      used[base] = 1;
      if (ty === 'stage') a.cons.push({ ty, v: a.pos.st });
      else if (ty === 'slot') a.cons.push({ ty, v: a.pos.sl });
      else if (ty === 'not') { let v; do v = Math.floor(R() * C.sl); while (v === a.pos.sl); a.cons.push({ ty, v }); }
      else a.cons.push({ ty, v: later[Math.floor(R() * later.length)].id });
    }
  });
  let chg = null, failCell = null;
  if (C.change) {
    chg = A.find(a => a.cons.some(c => c.ty === 'stage'));
    if (!chg) { chg = A[Math.floor(R() * C.n)]; chg.cons[0] = { ty: 'stage', v: chg.pos.st }; }
    const sc = chg.cons.find(c => c.ty === 'stage');
    sc.wrong = (sc.v + 1 + Math.floor(R() * (C.st - 1))) % C.st;
  }
  if(g.advanced && L>=4){
    // 从已知可行的排期抽出精确间隔，避免无解。
    const ordered=A.slice().sort((a,b)=>a.pos.sl-b.pos.sl);
    for(let i=0;i<L-3;i++){
      const first=ordered[i],last=ordered[A.length-1-i];
      // 每档最多 3 人，6 人排序后第 2 位和第 5 位一定分属不同时段。
      first.cons=first.cons.filter(c=>c.ty!=='before');
      first.cons.push({ty:'gap',v:last.id,delta:last.pos.sl-first.pos.sl});
    }
  }
  if (C.fail) failCell = empties[Math.floor(R() * empties.length)];
  g.log('setup', { level: L, artists: A.map(a => ({ ic: a.ic, pos: a.pos, cons: a.cons })), failCell });

  // ---------- DOM ----------
  g.root.innerHTML = '';
  const W = document.createElement('div'); W.className = 'fvx'; g.root.appendChild(W);
  W.innerHTML = `<style>
.fvx{position:absolute;inset:0;font-family:ArenaSymbols,system-ui;color:#fff;user-select:none;-webkit-user-select:none;overflow:hidden}
.fvx canvas{position:absolute;inset:0}
.fvx .ui{position:absolute;inset:0}
.fvx .ban{position:absolute;left:50%;top:34px;transform:translate(-50%,-20px);opacity:0;transition:.4s;background:rgba(20,10,45,.82);border:2px solid rgba(255,255,255,.25);border-radius:22px;padding:12px 28px;font-size:28px;font-weight:700;display:flex;gap:14px;align-items:center;pointer-events:none;z-index:50;box-shadow:0 10px 40px #0008;white-space:nowrap}
.fvx .ban.on{opacity:1;transform:translate(-50%,0)}
.fvx .ban.warn{background:rgba(120,20,30,.9);border-color:#ff8a8a}
.fvx .av{display:inline-flex;align-items:center;justify-content:center;border-radius:50%;box-shadow:0 0 0 3px #fff3,0 6px 18px #0007;flex:none}
.fvx .ch{display:inline-flex;align-items:center;gap:6px;padding:6px 14px;border-radius:14px;background:#ffffff22;font-size:26px;font-weight:700;position:relative}
.fvx .ch.no::after{content:'';position:absolute;left:6px;right:6px;top:50%;height:4px;background:#ff4d4d;transform:rotate(-14deg);border-radius:2px}
.fvx .card{position:absolute;left:50%;top:150px;transform:translate(-50%,0) scale(.3);opacity:0;transition:.35s cubic-bezier(.3,1.6,.5,1);display:flex;flex-direction:column;align-items:center;gap:16px}
.fvx .card.on{transform:translate(-50%,0) scale(1);opacity:1}
.fvx .bub{background:#fff;color:#222;border-radius:24px;padding:14px 20px;display:flex;gap:12px;align-items:center;position:relative;box-shadow:0 12px 30px #0008}
.fvx .bub .ch{background:#eee;color:#222}
.fvx .bub::after{content:'';position:absolute;bottom:-14px;left:50%;margin-left:-12px;border:12px solid transparent;border-top-color:#fff;border-bottom:0}
.fvx .van{position:absolute;top:448px;left:-260px;font-size:84px;transition:left 1.1s cubic-bezier(.2,.8,.3,1);transform:scaleX(-1);filter:drop-shadow(0 8px 6px #0009)}
.fvx .panel{position:absolute;left:110px;top:100px;width:780px;height:420px;border-radius:28px;background:linear-gradient(160deg,rgba(40,20,80,.88),rgba(15,10,35,.92));border:2px solid #ffffff2a;box-shadow:0 20px 60px #000a;animation:fvin .4s}
@keyframes fvin{from{transform:translateY(30px);opacity:0}}
@keyframes fvsh{25%{transform:translateX(-8px)}75%{transform:translateX(8px)}}
@keyframes fvpop{50%{transform:scale(1.25)}}
.fvx .shake{animation:fvsh .25s 2}
.fvx .pop{animation:fvpop .3s}
.fvx .frame{position:absolute;width:110px;height:150px;border:3px dashed #ffffff55;border-radius:12px;display:flex;align-items:center;justify-content:center;font-size:54px;filter:grayscale(1);opacity:.55}
.fvx .frame.ok{border-style:solid;opacity:1;filter:none}
.fvx .poster{position:absolute;width:100px;height:140px;border-radius:10px;display:flex;align-items:center;justify-content:center;font-size:54px;cursor:grab;box-shadow:0 8px 20px #0009;touch-action:none;z-index:5;transition:transform .15s}
.fvx .poster.drag{transform:scale(1.08) rotate(-3deg);transition:none;z-index:20;cursor:grabbing}
.fvx .lamp{position:absolute;width:74px;height:74px;border-radius:50%;cursor:pointer;border:4px solid #222;transition:background .15s,box-shadow .15s}
.fvx .tgt{position:absolute;width:34px;height:34px;border-radius:50%;border:3px solid #0006}
.fvx .memo .ch{font:600 16px ArenaSymbols,system-ui;flex-wrap:wrap;justify-content:center;color:white}
.fvx .cell{position:absolute;border-radius:14px;background:#ffffff14;border:2px solid #ffffff22;display:flex;align-items:center;justify-content:center;cursor:pointer;transition:background .15s}
.fvx .cell:hover{background:#ffffff26}
.fvx .cell.okc{background:#2ecc7155;border-color:#2ecc71}.fvx .cell.bad{background:#e74c3c55;border-color:#e74c3c}
.fvx .tok{cursor:pointer;transition:transform .15s,box-shadow .15s}
.fvx .tok.sel{transform:scale(1.18);box-shadow:0 0 0 4px #fff,0 0 24px #fff}
.fvx .btn{position:absolute;border-radius:30px;background:linear-gradient(#ffcf5a,#ff8a3c);color:#3a1600;font-size:34px;font-weight:900;display:flex;align-items:center;justify-content:center;cursor:pointer;box-shadow:0 6px 0 #a4481a,0 10px 24px #0008}
.fvx .btn:active{transform:translateY(4px);box-shadow:0 2px 0 #a4481a}
.fvx .tm{position:absolute;right:24px;top:20px;width:160px;height:12px;border-radius:6px;background:#ffffff22;overflow:hidden;z-index:40}
.fvx .tm i{display:block;height:100%;background:linear-gradient(90deg,#ff5d73,#ffcf5a);width:100%}
</style><canvas width="1000" height="560"></canvas><div class="ui"></div><div class="ban"></div>`;
  const cv = W.querySelector('canvas'), ctx = cv.getContext('2d'), ui = W.querySelector('.ui'), ban = W.querySelector('.ban');
  const mk = (cls, css, html, par) => { const e = document.createElement('div'); if (cls) e.className = cls; if (css) e.style.cssText = css; if (html != null) e.innerHTML = html; (par || ui).appendChild(e); return e; };
  const av = (a, s) => `<span class="av" style="width:${s}px;height:${s}px;font-size:${s * .55}px;background:radial-gradient(circle at 35% 30%,#fff8,${a.c} 60%)">${a.ic}</span>`;
  const stChip = v => `<span class="ch" style="background:${ST[v].c}">${ST[v].ic}</span>`;
  function chip(c, wrongView) {
    if (c.ty === 'stage') return stChip(wrongView && c.wrong != null ? c.wrong : c.v);
    if (c.ty === 'slot') return `<span class="ch">🕐 ${TIMES[c.v]}</span>`;
    if (c.ty === 'not') return `<span class="ch no">🕐 ${TIMES[c.v]}</span>`;
    if(c.ty==='gap')return '<span class="ch">'+T('比 ','Exactly ')+
      T(av(A[c.v],34)+' 早 '+c.delta+' 档',c.delta+' slot(s) before '+av(A[c.v],34))+'</span>';
    return '<span class="ch">'+T('早于','Before')+' '+av(A[c.v],40)+'</span>';
  }
  let banT = 0;
  function banner(html, ms, warn) {
    ban.innerHTML = html; ban.className = 'ban on' + (warn ? ' warn' : '');
    clearTimeout(banT); banT = setTimeout(() => ban.className = 'ban' + (warn ? ' warn' : ''), ms);
  }
  g.cleanup(() => clearTimeout(banT));

  // ---------- 场景绘制 ----------
  const stars = Array.from({ length: 90 }, () => [R() * 1000, R() * 230, R() * 1.6 + .3, R() * 6]);
  const crowd = Array.from({ length: 150 }, (_, i) => [R() * 1020 - 10, 455 + R() * 70, R() * 6, 8 + R() * 5, ['#1b0f2e', '#24123a', '#2c1747'][i % 3]]);
  let mood = 0; // 0 正常 1 欢呼 -1 故障
  const stX = ST.map((_, i) => 1000 * (i + 1) / (C.st + 1));
  g.frame(now => {
    const t = now / 1000;
    let gr = ctx.createLinearGradient(0, 0, 0, 420);
    gr.addColorStop(0, '#0d0726'); gr.addColorStop(.55, '#3d1a5e'); gr.addColorStop(1, '#ff7e5f');
    ctx.fillStyle = gr; ctx.fillRect(0, 0, 1000, 560);
    stars.forEach(s => { ctx.globalAlpha = .4 + .6 * Math.abs(Math.sin(t + s[3])); ctx.fillStyle = '#fff'; ctx.fillRect(s[0], s[1], s[2], s[2]); });
    ctx.globalAlpha = 1;
    ctx.fillStyle = '#ffe9c4'; ctx.shadowColor = '#ffd'; ctx.shadowBlur = 40; ctx.beginPath(); ctx.arc(860, 80, 30, 0, 7); ctx.fill(); ctx.shadowBlur = 0;
    // 山丘
    [['#2a1240', 330, 60, .004], ['#1a0b2c', 370, 40, .007]].forEach(([c, y, a, f]) => {
      ctx.fillStyle = c; ctx.beginPath(); ctx.moveTo(0, 560);
      for (let x = 0; x <= 1000; x += 20) ctx.lineTo(x, y - a * Math.sin(x * f + y));
      ctx.lineTo(1000, 560); ctx.fill();
    });
    // 舞台与光柱
    ST.forEach((s, i) => {
      const x = stX[i], y = 390, w = 190 - C.st * 10;
      const broken = mood < 0 && failCell && failCell.st === i;
      ctx.globalCompositeOperation = 'lighter';
      for (let k = 0; k < 3; k++) {
        if (broken && Math.sin(t * 30 + k) > 0) continue;
        const ang = Math.sin(t * (.6 + k * .2) + i * 2 + k) * .5;
        ctx.save(); ctx.translate(x + (k - 1) * w * .35, y - 90); ctx.rotate(ang);
        const bg = ctx.createLinearGradient(0, 0, 0, -330); bg.addColorStop(0, s.c + 'aa'); bg.addColorStop(1, s.c + '00');
        ctx.fillStyle = bg; ctx.beginPath(); ctx.moveTo(-6, 0); ctx.lineTo(6, 0); ctx.lineTo(45, -330); ctx.lineTo(-45, -330); ctx.fill(); ctx.restore();
      }
      ctx.globalCompositeOperation = 'source-over';
      ctx.fillStyle = '#120820'; ctx.fillRect(x - w / 2, y - 90, 8, 90); ctx.fillRect(x + w / 2 - 8, y - 90, 8, 90);
      ctx.beginPath(); ctx.moveTo(x - w / 2 - 14, y - 88); ctx.lineTo(x, y - 120); ctx.lineTo(x + w / 2 + 14, y - 88); ctx.fill();
      const sg = ctx.createLinearGradient(0, y - 85, 0, y); sg.addColorStop(0, s.c + (broken ? '22' : '88')); sg.addColorStop(1, '#0000');
      ctx.fillStyle = sg; ctx.fillRect(x - w / 2 + 8, y - 85, w - 16, 85);
      ctx.fillStyle = '#1c0d30'; ctx.fillRect(x - w / 2 - 10, y, w + 20, 14);
      ctx.font = '26px ArenaSymbols,system-ui'; ctx.textAlign = 'center'; ctx.fillText(s.ic, x, y - 128);
    });
    // 彩灯串
    for (let r = 0; r < 2; r++) {
      ctx.strokeStyle = '#0006'; ctx.lineWidth = 1.5; ctx.beginPath();
      for (let x = 0; x <= 1000; x += 10) { const y = 12 + r * 18 + 26 * Math.sin(Math.PI * ((x + r * 250) % 500) / 500); x ? ctx.lineTo(x, y) : ctx.moveTo(x, y); } ctx.stroke();
      for (let x = 15; x < 1000; x += 38) {
        const y = 12 + r * 18 + 26 * Math.sin(Math.PI * ((x + r * 250) % 500) / 500);
        ctx.fillStyle = ['#ff5d73', '#ffd24d', '#5de0ff', '#7dff9a'][(x / 38 + r + Math.floor(t * 2)) % 4 | 0];
        ctx.shadowColor = ctx.fillStyle; ctx.shadowBlur = 10; ctx.beginPath(); ctx.arc(x, y + 4, 4, 0, 7); ctx.fill();
      }
      ctx.shadowBlur = 0;
    }
    // 人群
    ctx.fillStyle = '#0c0618'; ctx.fillRect(0, 470, 1000, 90);
    crowd.forEach(c => {
      const j = mood > 0 ? Math.abs(Math.sin(t * 9 + c[2])) * 14 : Math.abs(Math.sin(t * 3 + c[2])) * 3;
      ctx.fillStyle = c[4]; ctx.beginPath(); ctx.arc(c[0], c[1] - j, c[3], 0, 7); ctx.fill();
      ctx.fillRect(c[0] - c[3], c[1] - j + 4, c[3] * 2, 40);
      if (mood > 0 && c[2] > 4) { ctx.fillRect(c[0] + c[3] - 2, c[1] - j - 22, 4, 22); }
    });
  });

  // ---------- 阶段 1：艺人到达 ----------
  const stats = { posterErr: 0, posterDone: 0, lampClicks: 0, lampOk: false, lampMin: 0 };
  function arrivals(done) {
    say('festival_intro');
    banner('🚐 ' + T('记住每位艺人的要求', 'Remember every request'), 2600);
    let i = 0;
    const van = mk('van', '', '🚐');
    const next = () => {
      if (i >= C.n) { van.style.left = '1100px'; g.after(done, 900); return; }
      const a = A[i++];
      van.style.transition = 'none'; van.style.left = '-260px'; void van.offsetWidth;
      van.style.transition = ''; van.style.left = '420px';
      tone(520, .1); g.after(() => tone(780, .15), 120);
      const card = mk('card', '', `<div class="bub">${a.cons.map(c => chip(c, true)).join('')}</div>${av(a, 96)}`);
      if(g.advanced&&a.id===0)mk('', 'font:bold 20px system-ui;background:#2e164a;padding:6px 15px;border-radius:14px',T('记住我 · 无备忘','Remember me · No notes'),card);
      g.after(() => card.classList.add('on'), 700);
      g.after(() => { card.classList.remove('on'); van.style.left = '1100px'; }, 700 + C.vis);
      g.after(() => card.remove(), 1200 + C.vis);
      g.log('arrive', { artist: a.ic });
      g.after(next, C.gap);
    };
    g.after(next, 2400);
  }

  // ---------- 阶段 2a：贴海报 ----------
  function posters(done) {
    say('festival_posters'); const early=performance.now()+(chg?8200:2200);
    banner('🖼️ ' + T('把海报挂到对应框里', 'Hang each poster'), 2200);
    const P = mk('panel'), n = C.posters;
    const items = shuf(POOL.slice()).slice(0, n);
    const fx = i => 390 - n * 70 + i * 140 + 20;
    const frames = items.map((it, i) => { const f = mk('frame', `left:${fx(i)}px;top:40px`, it[0], P); f.k = it[0]; return f; });
    const order = shuf(items.map((_, i) => i));
    let drag = null, ended = false;
    order.forEach((k, j) => {
      const it = items[k], p = mk('poster', `left:${fx(j) + 5}px;top:250px;background:linear-gradient(160deg,${it[1]},#2a1240)`, it[0], P);
      p.k = it[0]; p.home = [fx(j) + 5, 250];
      g.on(p, 'pointerdown', e => { if (p.done || ended) return; e.preventDefault(); const q = loc(e); drag = { p, dx: q[0] - p.offsetLeft, dy: q[1] - p.offsetTop }; p.classList.add('drag'); });
    });
    function loc(e) { const r = P.getBoundingClientRect(); return [(e.clientX - r.left) * 780 / r.width, (e.clientY - r.top) * 420 / r.height]; }
    g.on(window, 'pointermove', e => { if (!drag) return; const q = loc(e); drag.p.style.left = q[0] - drag.dx + 'px'; drag.p.style.top = q[1] - drag.dy + 'px'; });
    g.on(window, 'pointerup', () => {
      if (!drag||ended) return; const p = drag.p; drag = null; p.classList.remove('drag');
      const cx = p.offsetLeft + 50, cy = p.offsetTop + 70;
      const f = frames.find(f => cx > f.offsetLeft && cx < f.offsetLeft + 110 && cy > f.offsetTop && cy < f.offsetTop + 150);
      if (!f) { p.style.left = p.home[0] + 'px'; p.style.top = p.home[1] + 'px'; return; }
      if (f.k === p.k && !f.ok) {
        f.ok = 1; p.done = 1; f.classList.add('ok'); p.style.left = f.offsetLeft + 5 + 'px'; p.style.top = f.offsetTop + 5 + 'px';
        p.style.cursor = 'default'; p.classList.add('pop'); good(); stats.posterDone++;
        if (stats.posterDone === n) fin();
      } else { stats.posterErr++; bad(); p.classList.add('shake'); g.after(() => p.classList.remove('shake'), 520); p.style.left = p.home[0] + 'px'; p.style.top = p.home[1] + 'px'; }
    });
    if (chg) g.after(() => {
      say('festival_change'); tone(880, .1, 'square', .06);
      banner(`⚠️ ${T('改令', 'Change')} ${av(chg, 52)} ➜ ${stChip(chg.cons.find(c => c.ty === 'stage').v)}`, 3600, true);
      g.log('change', { artist: chg.ic });
    }, 4500);
    const to = g.after(() => fin(), 22000);
    function fin() { if (ended) return; ended = true; g.log('posters', { done: stats.posterDone, err: stats.posterErr }); g.after(() => { P.remove(); done(); }, Math.max(700,early-performance.now())); }
  }

  // ---------- 阶段 2b：调灯 ----------
  function lights(done) {
    say('festival_lights'); const early=performance.now()+(failCell?6900:2300);
    banner('💡 ' + T('点击灯泡，匹配上方颜色', 'Tap lights to match the row above'), 2200);
    const P = mk('panel'), n = C.lamps, COL = ['#ff4d6d', '#4dd2ff', '#ffd24d'];
    const tgt = Array.from({ length: n }, () => Math.floor(R() * 3));
    const cur = tgt.map(v => (v + 1 + Math.floor(R() * 2)) % 3);
    stats.lampMin = tgt.reduce((s, v, i) => s + (v - cur[i] + 3) % 3, 0);
    mk('', 'position:absolute;left:50%;top:40px;transform:translateX(-50%);display:flex;gap:14px;padding:14px 22px;background:#0006;border-radius:20px', tgt.map(v => `<div class="tgt" style="position:static;background:${COL[v]}"></div>`).join(''), P);
    mk('', 'position:absolute;left:60px;right:60px;top:180px;height:14px;background:#555;border-radius:7px;box-shadow:0 4px 0 #222', null, P);
    let ended = false;
    const lamps = cur.map((v, i) => {
      const x = 390 - n * 55 + i * 110 + 18;
      const l = mk('lamp', `left:${x}px;top:210px`, null, P);
      const paint = () => { l.style.background = `radial-gradient(circle at 40% 35%,#fff,${COL[cur[i]]} 55%)`; l.style.boxShadow = `0 0 30px ${COL[cur[i]]},0 0 70px ${COL[cur[i]]}88`; };
      paint();
      g.on(l, 'pointerdown', () => {
        if (ended) return; cur[i] = (cur[i] + 1) % 3; stats.lampClicks++; paint(); tone(300 + cur[i] * 150, .08);
        l.classList.remove('pop'); void l.offsetWidth; l.classList.add('pop');
        if (cur.every((v, k) => v === tgt[k])) { stats.lampOk = true; good(); mood = 1; g.after(() => mood = 0, 1500); fin(); }
      });
      return l;
    });
    if (failCell) g.after(() => {
      say('festival_fail'); mood = -1; bad();
      banner(`⚡ ${stChip(failCell.st)} <span class="ch">🕐 ${TIMES[failCell.sl]}</span> ✖`, 3600, true);
      g.after(() => { if (mood < 0) mood = 0; }, 3600);
      g.log('failure', failCell);
    }, 3000);
    g.after(() => fin(), 20000);
    function fin() { if (ended) return; ended = true; g.log('lights', { ok: stats.lampOk, clicks: stats.lampClicks, min: stats.lampMin }); g.after(() => { P.remove(); done(); }, Math.max(900,early-performance.now())); }
  }

  // ---------- 阶段 3：排演出表 ----------
  function plan() {
    say('festival_plan');
    banner('📋 ' + T('点选艺人，再点演出时段', 'Pick an artist, then a slot'), 2800);
    const P = mk('panel', 'left:60px;top:90px;width:880px;height:450px');
    const cw = Math.min(170, 560 / C.st), ch = Math.min(80, 300 / C.sl), gx = 120 + (600 - cw * C.st) / 2, gy = 70;
    ST.forEach((s, i) => mk('', `position:absolute;left:${gx + i * cw}px;top:16px;width:${cw - 10}px;height:44px;border-radius:12px;background:${s.c};display:flex;align-items:center;justify-content:center;font-size:28px`, s.ic, P));
    TIMES.forEach((tm, j) => mk('', `position:absolute;left:${gx - 110}px;top:${gy + j * ch}px;width:100px;height:${ch - 10}px;display:flex;align-items:center;justify-content:flex-end;font-size:22px;font-weight:700;opacity:.85`, tm, P));
    const memo=g.advanced?mk('memo','position:absolute;left:676px;top:42px;width:192px;pointer-events:none;text-align:center;display:grid;gap:12px;font:16px system-ui;justify-items:center',null,P):null;
    const place = {}; let sel = null, ended = false;
    const cellEl = {};
    for (let s = 0; s < C.st; s++) for (let t = 0; t < C.sl; t++) {
      const c = mk('cell', `left:${gx + s * cw}px;top:${gy + t * ch}px;width:${cw - 10}px;height:${ch - 10}px`, null, P);
      cellEl[s + ',' + t] = c;
      g.on(c, 'pointerdown', () => {
        if (ended) return; const occ = A.find(a => place[a.id] && place[a.id].st === s && place[a.id].sl === t);
        if (sel == null) { if (occ) { sel = occ.id; render(); } return; }
        if (occ && occ.id !== sel) delete place[occ.id];
        place[sel] = { st: s, sl: t }; sel = null; tone(600, .08); render();
      });
    }
    const tray = mk('', 'position:absolute;left:0;right:0;bottom:22px;height:76px', null, P);
    g.on(tray, 'pointerdown', e => { if (e.target === tray && sel != null && !ended) { delete place[sel]; sel = null; render(); } });
    const toks = A.map(a => {
      const tk = document.createElement('div'); tk.className = 'tok'; tk.style.cssText = 'position:absolute;transition:left .25s,top .25s,transform .15s'; tk.innerHTML = av(a, 58);
      P.appendChild(tk);
      g.on(tk, 'pointerdown', e => { if (ended) return; e.stopPropagation(); sel = sel === a.id ? null : a.id; tone(450, .05); render(); });
      return tk;
    });
    function render() {
      if(memo){
        memo.innerHTML=sel==null?T('点艺人查看入场备忘','Select an act for arrival notes'):
          sel===0?T('首位艺人无备忘','First act · No notes'):
          '<b>'+T('入场备忘 · 改令优先','Arrival notes · Updates override')+'</b>'+A[sel].cons.map(c=>chip(c,true)).join('');
      }
      let k = 0; const free = A.filter(a => !place[a.id]);
      A.forEach((a, i) => {
        const tk = toks[i], p = place[a.id];
        if (p) { tk.style.left = gx + p.st * cw + (cw - 10) / 2 - 29 + 'px'; tk.style.top = gy + p.sl * ch + (ch - 10) / 2 - 29 + 'px'; }
        else { tk.style.left = 440 - free.length * 36 + (k++) * 72 + 7 + 'px'; tk.style.top = 450 - 22 - 66 + 'px'; }
        tk.classList.toggle('sel', sel === a.id);
      });
    }
    render();
    const btn = mk('btn', 'right:30px;bottom:24px;width:110px;height:64px', '✓', P);
    const tm = mk('tm', '', '<i></i>'), bar = tm.firstChild, t0 = performance.now(), lim = C.plan * 1000;
    const tick = g.every(() => { const f = 1 - (performance.now() - t0) / lim; bar.style.width = Math.max(0, f * 100) + '%'; if (f <= 0) judge(true); }, 200);
    g.on(btn, 'pointerdown', () => judge(false));

    function judge(timeout) {
      if (ended) return; ended = true; sel = null; render();
      const remain = Math.max(0, 1 - (performance.now() - t0) / lim);
      let tot = 0, sat = 0; const artistOk = {};
      A.forEach(a => {
        const p = place[a.id]; let ok = !!p;
        a.cons.forEach(c => {
          tot++; let s = false;
          if (p) {
            if (c.ty === 'stage') s = p.st === c.v; else if (c.ty === 'slot') s = p.sl === c.v;
            else if (c.ty === 'not') s = p.sl !== c.v; else { const q = place[c.v]; s = !!q && (c.ty==='gap'?q.sl-p.sl===c.delta:p.sl<q.sl); }
          }
          if (s) sat++; else ok = false;
        });
        artistOk[a.id] = ok;
      });
      let failOk = true;
      if (failCell) { tot++; failOk = !A.some(a => place[a.id] && place[a.id].st === failCell.st && place[a.id].sl === failCell.sl); if (failOk) sat++; }
      const placed = A.filter(a => place[a.id]).length, mem = sat / tot;
      A.forEach(a => { const p = place[a.id]; if (p) cellEl[p.st + ',' + p.sl].classList.add(artistOk[a.id] ? 'okc' : 'bad'); });
      if (failCell && !failOk) cellEl[failCell.st + ',' + failCell.sl].classList.add('bad');
      const pS = stats.posterDone / C.posters * Math.max(0, 1 - stats.posterErr * .15);
      const lS = stats.lampOk ? Math.min(1, stats.lampMin / Math.max(1, stats.lampClicks)) * .5 + .5 : 0;
      const memPart = Math.max(0, (mem - .4) / .6) * (placed / C.n);
      const score = Math.round(Math.min(1000, 700 * memPart + 80 * pS + 70 * lS + (mem >= .75 ? 150 * remain : 0)));
      const pass = placed === C.n && mem >= (g.advanced?1:.75) && failOk && stats.posterDone === C.posters && stats.lampOk;
      g.log('judge', { place, sat, tot, placed, timeout, score });
      mood = pass ? 1 : -1; say(pass ? 'festival_good' : 'festival_bad'); pass ? good() : bad();
      g.after(() => g.finish(score, {
        [T('约束满足', 'Constraints met')]: sat + '/' + tot,
        [T('已排艺人', 'Artists placed')]: placed + '/' + C.n,
        [T('海报失误', 'Poster mistakes')]: stats.posterErr,
        [T('调灯', 'Lights')]: stats.lampOk ? '✓' : '✗',
        [T('超时', 'Timed out')]: timeout ? T('是', 'Yes') : T('否', 'No')
      }, pass), 2600);
    }
  }

  arrivals(() => posters(() => lights(plan)));
});
