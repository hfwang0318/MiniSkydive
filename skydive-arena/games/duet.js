Arena.register('duet', function (g) {
  var L = g.level, T = g.t, R = g.root;
  R.innerHTML = '';
  var css = document.createElement('style');
  css.textContent =
    '.dt-w{position:absolute;inset:0;font-family:system-ui;color:#fff;user-select:none;-webkit-user-select:none;touch-action:none}' +
    '.dt-w canvas{position:absolute;left:0;top:0}' +
    '.dt-pi{position:absolute;left:150px;top:400px;width:700px;height:150px;filter:drop-shadow(0 10px 24px rgba(0,0,0,.6))}' +
    '.dt-k{position:absolute;top:0;box-sizing:border-box;cursor:pointer;transition:transform .05s}' +
    '.dt-wk{width:70px;height:150px;background:linear-gradient(#fdfbf6,#e9e3d6 85%,#cfc7b6);border:1px solid #7a6f60;border-radius:0 0 9px 9px;box-shadow:inset 0 -8px 0 #d8d0c0}' +
    '.dt-bk{width:42px;height:92px;z-index:2;background:linear-gradient(#3a3440,#0d0b10 80%);border-radius:0 0 6px 6px;box-shadow:inset 0 -6px 0 #000,0 4px 6px rgba(0,0,0,.5)}' +
    '.dt-wk.on{background:linear-gradient(#bff6ff,#6fe0ff);box-shadow:0 0 30px #5ef,inset 0 -3px 0 #4bd;transform:translateY(2px)}' +
    '.dt-bk.on{background:linear-gradient(#5ef,#18a);box-shadow:0 0 24px #5ef;transform:translateY(2px)}' +
    '.dt-k.ai{background:linear-gradient(#ffe9a8,#ffbe3c)!important;box-shadow:0 0 28px #fb3!important}' +
    '.dt-lb{position:absolute;bottom:10px;width:100%;text-align:center;font-size:15px;font-weight:600;color:#9a8f7e;pointer-events:none}' +
    '.dt-bk .dt-lb{color:#777;bottom:8px;font-size:13px}' +
    '.dt-ov{position:absolute;inset:0;display:flex;flex-direction:column;align-items:center;justify-content:center;gap:26px;background:radial-gradient(circle at 50% 45%,rgba(30,10,50,.55),rgba(5,2,12,.9));z-index:5}' +
    '.dt-play{width:130px;height:130px;border-radius:50%;border:none;cursor:pointer;background:radial-gradient(circle at 35% 30%,#fff3c4,#ffb340 55%,#c2501a);box-shadow:0 0 60px rgba(255,180,60,.7);font-size:54px;color:#3a1500;padding-left:10px}' +
    '.dt-play:hover{transform:scale(1.06)}' +
    '.dt-msg{font-size:30px;font-weight:600;letter-spacing:1px;text-shadow:0 2px 12px #000}' +
    '.dt-sc{font-size:96px;font-weight:800;background:linear-gradient(#fff,#ffcf6a);-webkit-background-clip:text;color:transparent}' +
    '.dt-btn{font:600 24px system-ui;padding:14px 34px;border-radius:40px;border:2px solid #ffcf6a;background:rgba(255,200,90,.12);color:#ffe7b0;cursor:pointer;margin:0 10px}' +
    '.dt-btn:hover{background:rgba(255,200,90,.3)}';
  var W = document.createElement('div'); W.className = 'dt-w'; R.appendChild(W); W.appendChild(css);
  var cv = document.createElement('canvas'); cv.width = 1000; cv.height = 560; W.appendChild(cv);
  var c = cv.getContext('2d');

  // ---------- 场景背景（预渲染）----------
  var bg = document.createElement('canvas'); bg.width = 1000; bg.height = 560;
  (function () {
    var b = bg.getContext('2d');
    var gr = b.createLinearGradient(0, 0, 0, 560);
    gr.addColorStop(0, '#12062a'); gr.addColorStop(.6, '#2a0c3c'); gr.addColorStop(1, '#090410');
    b.fillStyle = gr; b.fillRect(0, 0, 1000, 560);
    for (var i = 0; i < 70; i++) { // 远处灯光散景
      var x = g.rand() * 1000, y = g.rand() * 300, r = 2 + g.rand() * 10;
      var rg = b.createRadialGradient(x, y, 0, x, y, r);
      var col = ['255,190,90', '255,90,170', '120,200,255'][i % 3];
      rg.addColorStop(0, 'rgba(' + col + ',.5)'); rg.addColorStop(1, 'rgba(' + col + ',0)');
      b.fillStyle = rg; b.beginPath(); b.arc(x, y, r, 0, 7); b.fill();
    }
    var fl = b.createLinearGradient(0, 380, 0, 560); // 舞台地板
    fl.addColorStop(0, '#3b1a2a'); fl.addColorStop(1, '#0a0508');
    b.fillStyle = fl; b.beginPath(); b.moveTo(0, 560); b.lineTo(80, 385); b.lineTo(920, 385); b.lineTo(1000, 560); b.fill();
    for (var s = 0; s < 2; s++) { // 天鹅绒幕布
      for (var f = 0; f < 6; f++) {
        var x0 = s ? 1000 - (f + 1) * 22 : f * 22;
        var cg = b.createLinearGradient(x0, 0, x0 + 22, 0);
        cg.addColorStop(0, '#4a0614'); cg.addColorStop(.5, '#b0162e'); cg.addColorStop(1, '#3a0410');
        b.fillStyle = cg; b.beginPath(); b.moveTo(x0, 0); b.lineTo(x0 + 22, 0);
        b.lineTo(x0 + 22 + (s ? 14 : -14) * (f / 6), 560); b.lineTo(x0 + (s ? 14 : -14) * (f / 6), 560); b.fill();
      }
    }
    var top = b.createLinearGradient(0, 0, 0, 46);
    top.addColorStop(0, '#7a0a1e'); top.addColorStop(1, '#3a0410');
    b.fillStyle = top; b.fillRect(0, 0, 1000, 40);
    b.fillStyle = '#e8b54a'; b.fillRect(0, 40, 1000, 3);
    for (var k = 0; k < 25; k++) { b.beginPath(); b.arc(20 + k * 40, 43, 12, 0, Math.PI); b.fillStyle = '#5a0716'; b.fill(); }
  })();

  // ---------- 琴键 ----------
  var WH = [60, 62, 64, 65, 67, 69, 71, 72, 74, 76], WKEY = 'ASDFGHJKL;';
  var BL = { 61: ['W', 0], 63: ['E', 1], 66: ['T', 3], 68: ['Y', 4], 70: ['U', 5], 73: ['O', 7], 75: ['P', 8] };
  var keyEl = {}, laneX = {}, kmap = {};
  var PI = document.createElement('div'); PI.className = 'dt-pi'; W.appendChild(PI);
  WH.forEach(function (m, i) {
    var e = document.createElement('div'); e.className = 'dt-k dt-wk'; e.style.left = i * 70 + 'px';
    e.innerHTML = '<div class="dt-lb">' + WKEY[i] + '</div>'; PI.appendChild(e);
    keyEl[m] = e; laneX[m] = 150 + i * 70 + 35; kmap[WKEY[i].toLowerCase()] = m;
  });
  Object.keys(BL).forEach(function (k) {
    var m = +k, e = document.createElement('div'); e.className = 'dt-k dt-bk';
    var x = (BL[k][1] + 1) * 70 - 21; e.style.left = x + 'px';
    e.innerHTML = '<div class="dt-lb">' + BL[k][0] + '</div>'; PI.appendChild(e);
    keyEl[m] = e; laneX[m] = 150 + x + 21; kmap[BL[k][0].toLowerCase()] = m;
  });
  kmap[';'] = 76;
  function isBlack(m) { return !!BL[m]; }

  // ---------- 声音 ----------
  var A = g.sound, master = null, rev = null;
  if (A) {
    master = A.createGain(); master.gain.value = .55; master.connect(g.output || A.destination);
    var dl = A.createDelay(); dl.delayTime.value = .21; var fb = A.createGain(); fb.gain.value = .32;
    var lp = A.createBiquadFilter(); lp.frequency.value = 2200;
    rev = A.createGain(); rev.gain.value = .35; rev.connect(dl); dl.connect(lp); lp.connect(fb); fb.connect(dl); lp.connect(master);
  }
  function hz(m) { return 440 * Math.pow(2, (m - 69) / 12); }
  function tone(m, kind, vel) {
    if (!A) return; var t = A.currentTime, f = hz(m), out = A.createGain();
    out.connect(master); out.connect(rev);
    var parts = kind === 'bass' ? [['sine', 1, 1], ['triangle', 2, .2]] :
      kind === 'pad' ? [['triangle', 1, .5], ['sine', 2, .2]] :
      kind === 'ai' ? [['sine', 1, 1], ['sine', 3, .18], ['triangle', 2, .15]] :
      kind === 'tick' ? [['sine', 1, 1]] : [['triangle', 1, .8], ['sine', 2, .35], ['sine', 4, .08]];
    var dec = kind === 'pad' ? 1.6 : kind === 'bass' ? .9 : kind === 'tick' ? .06 : 1.4;
    var att = kind === 'pad' ? .08 : .004;
    out.gain.setValueAtTime(0, t); out.gain.linearRampToValueAtTime(vel, t + att);
    out.gain.exponentialRampToValueAtTime(.0008, t + dec);
    parts.forEach(function (p) {
      var o = A.createOscillator(), gg = A.createGain(); o.type = p[0]; o.frequency.value = f * p[1];
      gg.gain.value = p[2]; o.connect(gg); gg.connect(out); o.start(t); o.stop(t + dec + .05);
    });
  }

  // ---------- 乐曲（原创）----------
  var P = {
    a: [[64, 1], [67, 1], [69, 1], [67, 1], [64, 1], [62, 1], [60, 2]],
    b: [[62, 1], [64, 1], [67, 1], [64, 1], [62, 1], [60, 1], [62, 2]],
    c: [[64, 1], [67, 1], [72, 1.5], [71, .5], [69, 1], [67, 1], [69, 2]],
    d: [[67, 1], [64, 1], [62, 1], [64, 1], [60, 4]],
    e: [[67, 1], [66, 1], [67, 1], [69, 1], [70, 1], [69, 1], [67, 2]],
    f: [[72, 1], [74, 1], [76, 1.5], [74, .5], [72, 1], [71, 1], [72, 2]]
  };
  var CH = { a: ['C', 'G'], b: ['G', 'C'], c: ['Am', 'F'], d: ['G', 'C'], e: ['D', 'G'], f: ['F', 'C'] };
  var CHN = { C: [48, 52, 55], G: [43, 47, 50], Am: [45, 48, 52], F: [41, 45, 48], D: [50, 54, 57] };
  // 段落: [乐句, 谁, 模式, bpm?]  模式 r=看谱 h=凭记忆
  var PLAN = [
    { bpm: 70, acc: 0, w: .32, s: [['a', 'u', 'r'], ['b', 'u', 'r'], ['d', 'u', 'r']] },
    { bpm: 86, acc: 1, w: .26, s: [['a', 'u', 'r'], ['b', 'u', 'r'], ['c', 'u', 'r'], ['d', 'u', 'r']] },
    { bpm: 88, acc: 1, w: .24, s: [['a', 'ai'], ['a', 'u', 'h'], ['b', 'ai'], ['b', 'u', 'h'], ['d', 'ai'], ['d', 'u', 'h']] },
    { bpm: 96, acc: 1, w: .2, s: [['a', 'ai'], ['b', 'u', 'r'], ['c', 'ai'], ['f', 'u', 'r'], ['b', 'ai'], ['b', 'u', 'h'], ['d', 'u', 'r']] },
    { bpm: 92, acc: 1, w: .17, s: [['a', 'u', 'r'], ['e', 'ai', 0, 116], ['e', 'u', 'r'], ['c', 'u', 'r'], ['f', 'ai', 0, 84], ['f', 'u', 'h'], ['d', 'u', 'r', 104]] }
  ][L - 1];
  if (g.advanced) {
    // 每个变奏仍占八拍，示范和复奏使用同一乐句。
    PLAN.bpm = [84, 102, 108, 120, 126][L-1];
    if (L >= 2) P.c = [[64,1],[67,.5],[69,.5],[72,1.5],[71,.5],[69,.5],[67,.5],[64,1],[69,2]];
    if (L >= 3) {
      P.b = [[62,1],[64,.5],[67,.5],[71,1.5],[67,.5],[64,1],[62,.5],[60,.5],[62,2]];
      P.a = [[64,1],[67,.5],[69,.5],[72,1],[67,1],[64,1.5],[62,.5],[60,2]];
    }
    if (L >= 4) {
      P.f = [[72,1],[74,.5],[76,.5],[74,.5],[72,1],[71,.5],[69,1],[71,.5],[74,.5],[72,2]];
      PLAN.s[3][3] = L===4 ? 132 : 118;
    }
    if (L===5) {
      P.e = [[67,.5],[66,.5],[67,1],[69,.5],[70,1],[69,.5],[66,1],[62,.5],[66,.5],[67,2]];
      PLAN.s[1][3]=144; PLAN.s[4][3]=110; PLAN.s[6][3]=150;
      PLAN.s.splice(6,0,['b','ai',0,132],['b','u','h']);
    }
    // 在看谱乐段中变换装饰音，保持四拍的起点和总时值。
    if(L>=2) P.d = [[67,1],[g.rand()<.5?64:69,.5],[67,.5],[62,1],[64,1],[60,4]];
  }
  var notes = [], secs = [], beat = 0;
  PLAN.s.forEach(function (s) {
    secs.push({ b: beat, who: s[1], mode: s[2], bpm: s[3], ch: CH[s[0]], shown: 0 });
    P[s[0]].forEach(function (n) {
      notes.push({ b: beat, m: n[0], d: n[1], ai: s[1] === 'ai', hide: s[2] === 'h', res: null, done: 0 });
      beat += n[1];
    });
  });
  if(g.advanced)g.log('score-plan',{bpm:PLAN.bpm,sections:PLAN.s,notes:notes.map(n=>[n.b,n.m,n.ai,n.hide])});
  var END = beat, you = notes.filter(function (n) { return !n.ai; });

  // ---------- 状态 ----------
  var bpm = PLAN.bpm, cur = -4, last = 0, running = false, ended = false;
  var lastBeatInt = -5, secIdx = -1, strays = 0, sum = 0, offs = [], combo = 0, best = 0;
  var parts = [], pops = [], caption = null, rec = [], t0 = 0, pulse = 0, aiGlow = 0;

  function flash(m, cls) {
    var e = keyEl[m]; if (!e) return; e.classList.add(cls);
    g.after(function () { e.classList.remove(cls); }, 160);
  }
  function burst(x, y, col, n) {
    for (var i = 0; i < n; i++) {
      var a = g.rand() * 6.28, v = 1 + g.rand() * 4;
      parts.push({ x: x, y: y, vx: Math.cos(a) * v, vy: Math.sin(a) * v - 2, l: 1, c: col });
    }
  }
  function pop(x, txt, col) { pops.push({ x: x, y: 370, t: txt, c: col, l: 1 }); }

  function press(m) {
    flash(m, 'on'); tone(m, 'you', .5);
    if (!running) return;
    rec.push([performance.now() - t0, m, 'you']);
    var best_ = null, bd = 1e9;
    notes.forEach(function (n) {
      if (n.ai || n.res !== null || n.m !== m) return;
      var d = Math.abs(cur - n.b) * 60 / bpm, win = PLAN.w * (n.hide ? 1.3 : 1);
      if (d < win && d < bd) { bd = d; best_ = n; }
    });
    if (best_) {
      var win = PLAN.w * (best_.hide ? 1.3 : 1), sc = bd < win * .4 ? 1 : .6;
      best_.res = sc; sum += sc; offs.push((cur - best_.b) * 60 / bpm * 1000);
      combo++; best = Math.max(best, combo);
      pop(laneX[m], sc === 1 ? T('完美', 'Perfect') : T('不错', 'Good'), sc === 1 ? '#7ff' : '#cf9');
      burst(laneX[m], 398, sc === 1 ? '120,240,255' : '200,255,150', sc === 1 ? 22 : 12);
      g.log('hit', { m: m, ms: Math.round(offs[offs.length - 1]), s: sc });
    } else {
      strays++; combo = 0;
      g.log('stray', { m: m, beat: +cur.toFixed(2) });
    }
  }
  g.on(window, 'keydown', function (e) {
    if(e.ctrlKey||e.altKey||e.metaKey)return;
    if (e.repeat) return;
    const key=e.code==='Semicolon'?';':/^Key[A-Z]$/.test(e.code)?e.code.slice(3):e.key;
    var m = kmap[key.toLowerCase()];
    if (m) { e.preventDefault(); press(m); }
  });
  Object.keys(keyEl).forEach(function (m) {
    g.on(keyEl[m], 'pointerdown', function (e) { e.preventDefault(); press(+m); });
  });

  // ---------- 开场 ----------
  var ov = document.createElement('div'); ov.className = 'dt-ov';
  var tips = [T('光点落到琴键时弹奏', 'Play when the light hits the key'),
    T('乐队加入了，跟上节拍', 'The band joins — keep the beat'),
    T('先听搭档弹，再凭记忆弹回', 'Listen to your partner, then play it back'),
    T('和搭档轮流演奏', 'Trade phrases with your partner'),
    T('搭档会变速，跟紧节拍', 'Your partner shifts tempo — stay with it')][L - 1];
  ov.innerHTML = '<button class="dt-play">▶</button><div class="dt-msg">' + tips + '</div>';
  W.appendChild(ov);
  g.on(ov.querySelector('.dt-play'), 'click', function () {
    ov.remove(); running = true; last = performance.now(); t0 = last;
    g.log('start', { level: L, notes: you.length });
  });
  if(g.automatic)ov.querySelector('.dt-play').click();
  g.after(function () { if (!ended) end(); }, 150000); // 超时

  // ---------- 主循环 ----------
  var HIT = 400, PPB = 92;
  g.frame(function (now) {
    var dt = Math.max(0,Math.min(.05, (now - last) / 1000)); last = now;
    if (running) {
      cur += dt * bpm / 60;
      while (secIdx + 1 < secs.length && cur >= secs[secIdx + 1].b - 1.5 && !secs[secIdx + 1].shown) {
        var s = secs[secIdx + 1]; s.shown = 1;
        caption = { t: s.who === 'ai' ? T('听', 'Listen') : s.mode === 'h' ? T('凭记忆弹回', 'Play it back') : T('轮到你', 'Your turn'), l: 1, ai: s.who === 'ai' };
        if (s.bpm) caption.sub = '♩ ' + s.bpm;
      }
      while (secIdx + 1 < secs.length && cur >= secs[secIdx + 1].b) {
        secIdx++; if (secs[secIdx].bpm) { bpm = secs[secIdx].bpm; g.log('tempo', { bpm: bpm }); }
      }
      var bi = Math.floor(cur);
      if (bi > lastBeatInt) {
        lastBeatInt = bi; pulse = 1;
        if (bi < 0) tone(bi === -1 ? 84 : 79, 'tick', .25);
        else if (PLAN.acc && bi < END) {
          var sc = secs.filter(function (s) { return s.b <= bi; }).pop();
          var ch = CHN[sc.ch[(bi - sc.b) % 8 < 4 ? 0 : 1]], ph = (bi - sc.b) % 4;
          if (ph === 0) ch.forEach(function (x) { tone(x + 12, 'pad', .07); });
          if (ph % 2 === 0) tone(ch[0] - 12 + (ph ? 7 : 0), 'bass', .3);
          tone(96, 'tick', ph === 0 ? .05 : .025);
        }
      }
      notes.forEach(function (n) {
        if (n.ai && !n.done && cur >= n.b) {
          n.done = 1; tone(n.m, 'ai', .45); flash(n.m, 'ai'); aiGlow = 1;
          rec.push([now - t0, n.m, 'ai']); burst(laneX[n.m], 398, '255,200,90', 10);
        }
        if (!n.ai && n.res === null && (cur - n.b) * 60 / bpm > PLAN.w * (n.hide ? 1.3 : 1)) {
          n.res = 0; combo = 0; pop(laneX[n.m], T('错过', 'Miss'), '#f88');
        }
      });
      if (cur > END + 2) end();
    }
    draw();
  });

  function rr(x, y, w, h, r) { c.beginPath(); c.moveTo(x + r, y); c.arcTo(x + w, y, x + w, y + h, r); c.arcTo(x + w, y + h, x, y + h, r); c.arcTo(x, y + h, x, y, r); c.arcTo(x, y, x + w, y, r); c.fill(); }

  function draw() {
    c.drawImage(bg, 0, 0);
    pulse *= .9; aiGlow *= .93;
    c.save(); c.globalCompositeOperation = 'lighter'; // 聚光灯
    [[230, '255,170,80'], [770, '255,80,180'], [500, '120,190,255']].forEach(function (s, i) {
      var sw = Math.sin(last / 1400 + i * 2) * 60, a = .08 + pulse * .06;
      var gr = c.createLinearGradient(0, 40, 0, 400);
      gr.addColorStop(0, 'rgba(' + s[1] + ',' + (a + .08) + ')'); gr.addColorStop(1, 'rgba(' + s[1] + ',0)');
      c.fillStyle = gr; c.beginPath(); c.moveTo(s[0] - 15, 40); c.lineTo(s[0] + 15, 40);
      c.lineTo(s[0] + sw + 170, 400); c.lineTo(s[0] + sw - 170, 400); c.fill();
    });
    c.restore();
    // 轨道
    c.fillStyle = 'rgba(10,4,20,.45)'; c.fillRect(150, 50, 700, 350);
    c.strokeStyle = 'rgba(255,255,255,.06)'; c.lineWidth = 1;
    for (var i = 0; i <= 10; i++) { c.beginPath(); c.moveTo(150 + i * 70, 50); c.lineTo(150 + i * 70, 400); c.stroke(); }
    for (var b = Math.ceil(cur); b < cur + 4; b++) { // 节拍线
      var yb = HIT - (b - cur) * PPB; if (yb < 50) continue;
      c.fillStyle = 'rgba(255,255,255,' + (b % 4 === 0 ? .12 : .05) + ')'; c.fillRect(150, yb, 700, 1);
    }
    // 音符
    notes.forEach(function (n) {
      var yb = HIT - (n.b - cur) * PPB, h = Math.max(16, n.d * PPB - 8), x = laneX[n.m];
      if (yb < 50 || yb - h > 410) return;
      if (n.hide) { // 记忆段：只显示时间，不显示音高
        if (n.res === null) { c.fillStyle = 'rgba(200,160,255,.45)'; c.fillRect(150, yb - 2, 700, 3); }
        return;
      }
      if (n.res !== null && n.res > 0) return;
      var w = isBlack(n.m) ? 32 : 52;
      c.save(); c.shadowBlur = 18;
      var col = n.ai ? ['#ffe39a', '#ff9d2e'] : n.res === 0 ? ['#866', '#544'] : ['#8ff6ff', '#c26bff'];
      c.shadowColor = col[1];
      var gr = c.createLinearGradient(0, yb - h, 0, yb); gr.addColorStop(0, col[1]); gr.addColorStop(1, col[0]);
      c.fillStyle = gr; c.globalAlpha = Math.min(1, (yb - 50) / 60) * (n.ai && n.done ? .35 : 1);
      rr(x - w / 2, yb - h, w, h, 8); c.restore();
    });
    // 判定线
    var hg = c.createLinearGradient(150, 0, 850, 0);
    hg.addColorStop(0, 'rgba(120,240,255,0)'); hg.addColorStop(.5, 'rgba(160,240,255,' + (.6 + pulse * .4) + ')'); hg.addColorStop(1, 'rgba(120,240,255,0)');
    c.fillStyle = hg; c.fillRect(140, HIT - 2, 720, 4);
    // AI 搭档
    var ax = 75, ay = 230, r = 34 + aiGlow * 10;
    var ag = c.createRadialGradient(ax, ay, 0, ax, ay, r * 2);
    ag.addColorStop(0, 'rgba(255,230,150,' + (.9) + ')'); ag.addColorStop(.35, 'rgba(255,160,60,' + (.5 + aiGlow * .4) + ')'); ag.addColorStop(1, 'rgba(255,120,40,0)');
    c.fillStyle = ag; c.beginPath(); c.arc(ax, ay, r * 2, 0, 7); c.fill();
    c.fillStyle = '#3a1500'; c.font = '700 22px system-ui'; c.textAlign = 'center'; c.fillText('AI', ax, ay + 8);
    // 粒子
    c.save(); c.globalCompositeOperation = 'lighter';
    parts = parts.filter(function (p) {
      p.x += p.vx; p.y += p.vy; p.vy += .12; p.l -= .025;
      c.fillStyle = 'rgba(' + p.c + ',' + p.l + ')'; c.beginPath(); c.arc(p.x, p.y, 3 * p.l + 1, 0, 7); c.fill();
      return p.l > 0;
    });
    c.restore();
    pops = pops.filter(function (p) {
      p.y -= .8; p.l -= .02; c.globalAlpha = Math.max(0, p.l); c.fillStyle = p.c;
      c.font = '700 24px system-ui'; c.fillText(p.t, p.x, p.y); c.globalAlpha = 1; return p.l > 0;
    });
    if (g.advanced && running) {
      // 当前段落和下一段的速度显示在琴道外，提示不挡音符。
      const next = secs[secIdx+1];
      const upcoming = next && next.b-cur<=1.5;
      const phrase = upcoming ? next : secs[Math.max(0,secIdx)];
      c.fillStyle='#140e27e6';rr(858,85,134,108,15);
      c.font='600 15px system-ui';c.fillStyle='#d0c9e0';
      c.fillText(upcoming?T('即将','Next'):T('当前','Now'),925,108);
      c.font='800 21px system-ui';c.fillStyle=phrase.who==='ai'?'#ffd27a':'#bdf6ff';
      c.fillText(phrase.who==='ai'?T('听搭档','Listen'):phrase.mode==='h'?T('记忆复奏','Echo'):T('看谱弹奏','Play'),925,138);
      c.font='650 17px system-ui';c.fillStyle='#fff';c.fillText((phrase.bpm||bpm)+' BPM',925,169);
    } else if (caption && !g.advanced) {
      caption.l -= .008; c.globalAlpha = Math.max(0, Math.min(1, caption.l * 2));
      c.fillStyle = caption.ai ? '#ffd27a' : '#bdf6ff'; c.font = '800 54px system-ui';
      c.shadowColor = '#000'; c.shadowBlur = 20; c.fillText(caption.t, 500, 200);
      if (caption.sub) { c.font = '700 34px system-ui'; c.fillStyle = '#ff9de0'; c.fillText(caption.sub, 500, 250); }
      c.shadowBlur = 0; c.globalAlpha = 1; if (caption.l <= 0) caption = null;
    }
    if (running && cur < 0) {
      c.fillStyle = '#fff'; c.font = '800 80px system-ui'; c.globalAlpha = .9;
      c.fillText(String(Math.ceil(-cur)), 500, 250); c.globalAlpha = 1;
    }
    if (combo >= 4) { c.fillStyle = '#ffe7b0'; c.font = '700 26px system-ui'; c.fillText('×' + combo, 925, 230); }
    c.fillStyle = 'rgba(255,255,255,.15)'; c.fillRect(150, 50, 700, 3); // 进度
    c.fillStyle = '#ffcf6a'; c.fillRect(150, 50, 700 * Math.max(0, Math.min(1, cur / END)), 3);
  }

  // ---------- 结算 ----------
  var final = null;
  function end() {
    if (ended) return; ended = true; running = false;
    you.forEach(function (n) { if (n.res === null) n.res = 0; });
    var acc = sum / you.length, hits = you.filter(function (n) { return n.res > 0; }).length;
    var pen = Math.min(.7, strays / you.length * .45);
    var score = Math.round(1000 * acc * (1 - pen));
    var mo = offs.length ? Math.round(offs.reduce(function (a, b) { return a + Math.abs(b); }, 0) / offs.length) : 0;
    var m = {}; m[T('命中', 'Hits')] = hits + '/' + you.length; m[T('时机偏差', 'Timing')] = offs.length ? mo + " ms" : "—";
    m[T('乱按', 'Strays')] = strays; m[T('最高连击', 'Best combo')] = best;
    if(g.advanced)m[T('最高速度','Peak tempo')]=Math.max(PLAN.bpm,...secs.map(s=>s.bpm||0))+' BPM';
    final = [score, m, score >= 600 && strays <= you.length];
    g.log('end', { score: score, acc: +acc.toFixed(3), strays: strays });
    if(g.automatic){done();return}
    var o = document.createElement('div'); o.className = 'dt-ov';
    o.innerHTML = '<div class="dt-sc">' + score + '</div><div><button class="dt-btn dt-l">▶ ' + T('听我的演奏', 'Hear my take') +
      '</button><button class="dt-btn dt-f">' + T('完成', 'Done') + '</button></div>';
    W.appendChild(o);
    g.on(o.querySelector('.dt-l'), 'click', function () {
      g.log('replay', { n: rec.length });
      if(this.disabled)return; this.disabled=true; var st = rec.length ? rec[0][0] : 0; g.after(()=>this.disabled=false,rec.length ? rec[rec.length-1][0]-st+700:800);
      rec.forEach(function (r) {
        g.after(function () { tone(r[1], r[2] === 'ai' ? 'ai' : 'you', .45); flash(r[1], r[2] === 'ai' ? 'ai' : 'on'); }, r[0] - st);
      });
    });
    g.on(o.querySelector('.dt-f'), 'click', done);
    g.after(done, 90000);
  }
  var fin = false;
  function done() { if (fin) return; fin = true; g.finish(final[0], final[1], final[2]); }
});
