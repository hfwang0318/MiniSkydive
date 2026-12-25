Arena.register('studio', function (g) {
  var L = g.level, T = g.t, R = g.root, PW = 340, PH = 450;
  var tol = [0.2, 0.17, 0.14, 0.12, 0.1][L - 1];
  var limit = [100, 95, 85, 75, 65][L - 1] * 1000;
  var PAL = [
    { a: '#ff9a76', b: '#ffe1b0', o: '#fff4cf', gl: 'rgba(255,200,120,', c: '#ffb38a' },
    { a: '#5ab8f5', b: '#d9f2ff', o: '#ffffff', gl: 'rgba(255,255,220,', c: '#5ab8f5' },
    { a: '#6a3d9a', b: '#e0566b', o: '#ffd2a8', gl: 'rgba(255,170,140,', c: '#a44a85' },
    { a: '#0b1633', b: '#2b4d75', o: '#f3efd8', gl: 'rgba(210,225,255,', c: '#1b2c52' }
  ];
  var RAD = [24, 36, 50, 66, 84];
  var S = { bg: 1, ox: 0.5, oy: 0.64, os: 2, tx: 0.5, ty: 0.45, mount: false, stars: false, birds: false };
  var st = { correct: 0, total: 0, miss: 0, stale: 0, interv: 0, override: 0, fails: 0 };
  var phase = 'A', locked = false, ended = false, t0 = performance.now(), stepIdx = 0, snap = null;
  function near(x, y, tx, ty) { return Math.hypot(x - tx, y - ty) < tol * 1.5; }
  var steps = [
    { v: 'studio_s_bg', zh: '把背景换成晨光色', en: 'Make the background a sunrise', ck: function () { return S.bg === 0; } },
    { v: 'studio_s_orbUL', zh: '太阳挪到左上角', en: 'Move the sun to the upper left', ck: function () { return near(S.ox, S.oy, 0.25, 0.22); } }
  ];
  if (L >= 2) steps.push({ v: 'studio_s_titleBottom', zh: '标题放到底部', en: 'Put the title at the bottom', ck: function () { return near(S.tx, S.ty, 0.5, 0.86); } });
  if (L >= 4) steps.push({ v: 'studio_s_bigger', zh: '把太阳放大一点', en: 'Make the sun bigger', ck: function () { return S.os > snap.os; } });
  steps.push({ v: 'studio_s_night', theme: 1, zh: '改主意了：换成夜晚主题', en: 'Change of plan: night theme', ck: function () { return S.bg === 3; } });
  if (L >= 3) steps.push({ v: 'studio_s_moonUR', scope: 1, zh: '只动月亮：放到右上角', en: 'Only the moon: move it to the upper right', ck: function () { return near(S.ox, S.oy, 0.75, 0.2) && Math.abs(S.tx - snap.tx) < 0.02 && Math.abs(S.ty - snap.ty) < 0.02 && S.bg === snap.bg; } });
  steps.push({ take: 1 });
  steps.push({ v: 'studio_s_mount', zh: '加上远山', en: 'Add a mountain', ck: function () { return S.mount; } });
  if (L >= 2) steps.push({ v: 'studio_s_smaller', zh: '月亮缩小一点', en: 'Make the moon smaller', ck: function () { return S.os < snap.os; } });
  if (L >= 5) steps.push({ v: 'studio_s_birds', zh: '加一群飞鸟', en: 'Add a flock of birds', ck: function () { return S.birds; } });
  steps.forEach(function (s) { if (!s.take) st.total++; });

  R.innerHTML = '<style>' +
    '.sd{position:absolute;inset:0;font-family:system-ui;color:#f4ecff;background:radial-gradient(ellipse at 40% 30%,#3a2d55,#151024 70%);overflow:hidden;user-select:none}' +
    '.sd .lamp{position:absolute;left:330px;top:-120px;width:360px;height:420px;background:radial-gradient(ellipse at 50% 0,rgba(255,230,180,.25),transparent 70%)}' +
    '.sd .desk{position:absolute;left:0;right:0;bottom:0;height:70px;background:linear-gradient(#3b2a22,#24170f)}' +
    '.sd canvas{position:absolute;left:300px;top:40px;border-radius:6px;box-shadow:0 18px 50px rgba(0,0,0,.6);cursor:grab;transition:box-shadow .3s}' +
    '.sd canvas.ai{box-shadow:0 0 0 4px #b48cff,0 0 40px #8a5cff}' +
    '.sd .tools{position:absolute;left:40px;top:60px;width:200px;display:flex;flex-direction:column;gap:18px}' +
    '.sd .row{display:flex;gap:10px;flex-wrap:wrap}' +
    '.sd .sw{width:94px;height:60px;border-radius:13px;cursor:pointer;display:grid;align-items:end;padding:5px;border:3px solid rgba(255,255,255,.2);transition:transform .15s}' +
    '.sd .sw:hover,.sd .tb:hover{transform:scale(1.12)}.sd .on{border-color:#fff!important;box-shadow:0 0 14px #fff8}' +
    '.sd .tb{width:56px;height:56px;border-radius:14px;background:rgba(255,255,255,.08);border:2px solid rgba(255,255,255,.15);cursor:pointer;font-size:28px;display:flex;align-items:center;justify-content:center;transition:transform .15s}' +
    '.sd .card{position:absolute;left:680px;top:70px;width:280px;padding:26px;border-radius:20px;background:rgba(255,255,255,.08);backdrop-filter:blur(6px);border:1px solid rgba(255,255,255,.15);transition:transform .3s}' +
    '.sd .who{display:flex;align-items:center;gap:12px;font-size:18px;opacity:.8}.sd .av{width:44px;height:44px;border-radius:50%;background:linear-gradient(135deg,#b48cff,#5ad1ff);box-shadow:0 0 18px #8a5cff}' +
    '.sd .msg{font-size:24px;font-weight:700;line-height:1.35;margin-top:18px;min-height:76px}' +
    '.sd .ok{position:absolute;left:680px;top:330px;width:280px;height:70px;border-radius:35px;border:none;font:700 26px system-ui;color:#2a1640;background:linear-gradient(90deg,#ffd27a,#ff9ec4);cursor:pointer;box-shadow:0 8px 24px #ff9ec455}' +
    '.sd .ok:disabled{opacity:.45}.sd .ok:active{transform:scale(.96)}.sd .bar{margin:0;position:absolute;left:300px;top:506px;width:340px;height:6px;border-radius:3px;background:#ffffff22}.sd .bar i{display:block;height:100%;border-radius:3px;background:#ffd27a}' +
    '.sd .shake{animation:sdk .4s}@keyframes sdk{25%{transform:translateX(-10px)}75%{transform:translateX(10px)}}' +
    '.sd .cur{position:absolute;width:26px;height:26px;border-radius:50%;background:#b48cff;box-shadow:0 0 20px #b48cff;pointer-events:none;opacity:0;transition:opacity .3s}' +
    '.sd .flash{position:absolute;left:470px;top:250px;font-size:64px;font-weight:800;opacity:0;transition:all .5s;pointer-events:none;transform:translate(-50%,-50%)}' +
    '</style><div class="sd"><div class="lamp"></div><div class="desk"></div>' +
    '<div class="tools"><div class="row" id="sw"></div><div id="sizeLabel" style="font-size:16px;margin:0 0 -23px;color:#e6e0ff"></div><div class="row"><div class="tb" id="sm">−</div><div class="tb" id="bg">＋</div></div>' +
    '<div class="row"><div class="tb" id="dm"><svg width="34" height="32" viewBox="0 0 34 32"><path d="M1 26L11 10L16 17L23 6L33 26Z" fill="none" stroke="white" stroke-width="2.2"/></svg></div><div class="tb" id="ds">✦</div><div class="tb" id="db">︽</div></div></div>' +
    '<canvas width="340" height="450"></canvas><div class="bar"><i></i></div>' +
    '<div class="card"><div class="who"><div class="av"></div><span>' + T('同伴', 'Partner') + '</span></div><div class="msg"></div></div>' +
    '<button class="ok">' + T('完成这一步', 'Step done') + '</button><div class="cur"></div><div class="flash"></div></div>';
  var $ = function (q) { return R.querySelector(q); };
  var cv = $('canvas'), cx = cv.getContext('2d'), msg = $('.msg'), card = $('.card'), ok = $('.ok'), cur = $('.cur'), flash = $('.flash'), barI = $('.bar i');
  var swBox = $('#sw');
  var descriptions=[T('缩小','Smaller'),T('放大','Larger'),T('远山','Mountain'),T('星星','Stars'),T('飞鸟','Birds')];
  R.querySelectorAll('.tb').forEach(function(btn,i){btn.title=descriptions[i];btn.style.position='relative';var name=document.createElement('span');name.style.cssText='position:absolute;top:58px;white-space:nowrap;font-size:12px;color:#dfd3f8';name.textContent=descriptions[i];btn.appendChild(name)});
  $('.tools').style.gap='34px';
  PAL.forEach(function (p, i) {
    var d = document.createElement('button'); d.className = 'sw'; d.style.background = 'linear-gradient(135deg,' + p.b + ',' + p.a + ')';
    d.title=[T('晨光','Sunrise'),T('晴空','Day'),T('晚霞','Sunset'),T('夜晚','Night')][i];var label=document.createElement('span');
    label.textContent=d.title;label.style.cssText='font:650 14px/24px system-ui;color:white;border-radius:7px;background:#12182aab';
    d.appendChild(label);swBox.appendChild(d); g.on(d, 'pointerdown', function () { act('bg', function () { S.bg = i; }); });
  });
  g.on($('#sm'), 'pointerdown', function () { act('size', function () { S.os = Math.max(0, S.os - 1); }); });
  g.on($('#bg'), 'pointerdown', function () { act('size', function () { S.os = Math.min(4, S.os + 1); }); });
  g.on($('#dm'), 'pointerdown', function () { act('mount', function () { S.mount = !S.mount; }); });
  g.on($('#ds'), 'pointerdown', function () { act('stars', function () { S.stars = !S.stars; }); });
  g.on($('#db'), 'pointerdown', function () { act('birds', function () { S.birds = !S.birds; }); });

  function tone(f, d, type, v) {
    var a = g.sound; if (!a) return;
    var o = a.createOscillator(), gn = a.createGain(), n = a.currentTime;
    o.type = type || 'sine'; o.frequency.setValueAtTime(f, n); gn.gain.setValueAtTime(v || 0.15, n); gn.gain.exponentialRampToValueAtTime(0.001, n + d);
    o.connect(gn); gn.connect(g.output || a.destination); o.start(n); o.stop(n + d);
  }
  function act(kind, fn) {
    if (ended || (waiting && !locked)) return;
    if (locked) { st.interv++; g.log('intervene', { kind: kind }); card.classList.remove('shake'); void card.offsetWidth; card.classList.add('shake'); tone(140, 0.2, 'square', 0.08); return; }
    if (kind === 'bg' && phase !== 'A') { fn(); if (S.bg < 3 && S.bg !== 3) { st.stale++; g.log('stale', { bg: S.bg }); } sync(); tone(520, 0.08); return; }
    if (phase === 'C' && (kind === 'stars' || kind === 'title')) { st.override++; g.log('override', { kind: kind }); }
    fn(); sync(); tone(kind === 'size' ? 400 + S.os * 80 : 600, 0.08, 'triangle');
  }
  function sync() {
    $('#sizeLabel').textContent=(S.bg===3?T('月亮大小','Moon size'):T('太阳大小','Sun size'))+'　'+(S.os+1)+' / 5';
    var sws = swBox.children; for (var i = 0; i < 4; i++) sws[i].classList.toggle('on', S.bg === i);
    $('#dm').classList.toggle('on', S.mount); $('#ds').classList.toggle('on', S.stars); $('#db').classList.toggle('on', S.birds);
  }
  sync();

  // drag
  var drag = null;
  function pos(e) { var r = cv.getBoundingClientRect(); return { x: (e.clientX - r.left) / r.width, y: (e.clientY - r.top) / r.height }; }
  g.on(cv, 'pointerdown', function (e) {
    var p = pos(e);
    if(waiting && !locked)return;
    if (locked) { act('drag', function () {}); return; }
    var r = RAD[S.os] / PW;
    if (phase==='C' && Math.hypot(p.x - S.ox, (p.y-S.oy)*PH/PW)<r+.04) drag={k:'orb',dx:S.ox-p.x,dy:S.oy-p.y};
    else if (Math.abs(p.x - S.tx) < 0.4 && Math.abs(p.y - S.ty) < 0.07) drag = { k: 'title', dx: S.tx - p.x, dy: S.ty - p.y };
    else if (Math.hypot(p.x - S.ox, (p.y - S.oy) * PH / PW) < r + 0.04) drag = { k: 'orb', dx: S.ox - p.x, dy: S.oy - p.y };
    if (drag) { cv.setPointerCapture(e.pointerId); if (phase === 'C' && drag.k === 'title') act('title', function () {}); else tone(700, 0.06); }
  });
  g.on(cv, 'pointermove', function (e) {
    if (!drag || locked) return; var p = pos(e);
    var x = Math.min(0.95, Math.max(0.05, p.x + drag.dx)), y = Math.min(0.95, Math.max(0.05, p.y + drag.dy));
    if (drag.k === 'title') { S.tx = x; S.ty = y; } else { S.ox = x; S.oy = y; }
  });
  g.on(cv, 'pointercancel', function(){drag=null});
  g.on(cv, 'pointerup', function () { if (drag) { g.log('drag', { k: drag.k, x: +(drag.k === 'title' ? S.tx : S.ox).toFixed(2), y: +(drag.k === 'title' ? S.ty : S.oy).toFixed(2) }); tone(480, 0.06); } drag = null; });

  // render
  var stars = []; for (var i = 0; i < 40; i++) stars.push([g.rand(), g.rand() * 0.6, g.rand() * 1.5 + 0.6, g.rand() * 6]);
  var spark = [];
  g.frame(function (now) {
    var t = now / 1000, p = PAL[S.bg], W = PW, H = PH;
    var gr = cx.createLinearGradient(0, 0, 0, H); gr.addColorStop(0, p.a); gr.addColorStop(1, p.b);
    cx.fillStyle = gr; cx.fillRect(0, 0, W, H);
    if (S.stars) stars.forEach(function (s) { cx.globalAlpha = 0.5 + 0.5 * Math.sin(t * 2 + s[3]); cx.fillStyle = '#fff'; cx.beginPath(); cx.arc(s[0] * W, s[1] * H, s[2], 0, 7); cx.fill(); });
    cx.globalAlpha = 1;
    var ox = S.ox * W, oy = S.oy * H, r = RAD[S.os];
    var gg = cx.createRadialGradient(ox, oy, r * 0.5, ox, oy, r * 2.6); gg.addColorStop(0, p.gl + '0.6)'); gg.addColorStop(1, p.gl + '0)');
    cx.fillStyle = gg; cx.beginPath(); cx.arc(ox, oy, r * 2.6, 0, 7); cx.fill();
    cx.fillStyle = p.o; cx.beginPath(); cx.arc(ox, oy, r, 0, 7); cx.fill();
    if (S.bg === 3) { cx.fillStyle = 'rgba(150,160,190,.25)'; cx.beginPath(); cx.arc(ox - r * 0.3, oy - r * 0.2, r * 0.2, 0, 7); cx.arc(ox + r * 0.35, oy + r * 0.3, r * 0.13, 0, 7); cx.fill(); }
    if (S.mount) {
      [[0.62, 'rgba(0,0,0,.25)', 3], [0.72, 'rgba(0,0,0,.45)', 5]].forEach(function (m, k) {
        cx.fillStyle = m[1]; cx.beginPath(); cx.moveTo(0, H);
        for (var x = 0; x <= W; x += 10) cx.lineTo(x, H * m[0] + Math.sin(x / 40 + k * 2) * 22 + Math.sin(x / 13 + k) * 6);
        cx.lineTo(W, H); cx.fill();
      });
    }
    if (S.birds) { cx.strokeStyle = S.bg === 3 ? '#dfe6ff' : '#2a1f35'; cx.lineWidth = 2;
      for (var b = 0; b < 5; b++) { var bx = (b * 47 + t * 30) % (W + 40) - 20, by = 90 + b * 14 + Math.sin(t * 3 + b) * 5, w = 9 + Math.sin(t * 8 + b) * 3;
        cx.beginPath(); cx.moveTo(bx - w, by - 4); cx.quadraticCurveTo(bx - w / 2, by - 6, bx, by); cx.quadraticCurveTo(bx + w / 2, by - 6, bx + w, by - 4); cx.stroke(); } }
    cx.font = '800 54px system-ui'; cx.textAlign = 'center'; cx.textBaseline = 'middle';
    cx.shadowColor = 'rgba(0,0,0,.35)'; cx.shadowBlur = 12; cx.fillStyle = '#fff'; cx.fillText(T('微光','LUMEN'), S.tx * W, S.ty * H); cx.shadowBlur = 0;
    if (drag) { cx.setLineDash([6, 5]); cx.strokeStyle = '#fff'; cx.lineWidth = 2; if (drag.k === 'title') cx.strokeRect(S.tx * W - 110, S.ty * H - 32, 220, 64); else { cx.beginPath(); cx.arc(ox, oy, r + 8, 0, 7); cx.stroke(); } cx.setLineDash([]); }
    spark = spark.filter(function (s) { s.l -= 0.02; s.x += s.vx; s.y += s.vy; cx.globalAlpha = Math.max(0, s.l); cx.fillStyle = s.c; cx.fillRect(s.x, s.y, 4, 4); return s.l > 0; }); cx.globalAlpha = 1;
    var left = Math.max(0, 1 - (now - t0) / limit); barI.style.width = left * 100 + '%';
    if (!ended && left <= 0) { g.log('timeout', {}); end(false); }
  });
  function burst() { for (var i = 0; i < 40; i++) spark.push({ x: PW / 2, y: PH / 2, vx: (g.rand() - 0.5) * 8, vy: (g.rand() - 0.5) * 8, l: 1, c: ['#ffd27a', '#ff9ec4', '#9ee7ff'][i % 3] }); }
  function pop(txt, col) { flash.textContent = txt; flash.style.color = col; flash.style.opacity = 1; flash.style.top = '250px'; g.after(function () { flash.style.opacity = 0; flash.style.top = '220px'; }, 500); }
  var waiting=true, voiceUntil=0;
  function say(id, zh, en) { msg.textContent = T(zh, en); voiceUntil=performance.now()+g.say(id); card.style.transform = 'scale(1.05)'; g.after(function () { card.style.transform = ''; }, 250); }

  function show() {
    if(ended)return;waiting=false;ok.disabled=false;
    var s = steps[stepIdx];
    if (!s) { phase = 'D'; say('studio_show', '完成！展示你的作品', 'Done! Show your poster'); ok.textContent = T('展示作品', 'Showcase'); return; }
    if (s.take) return takeover();
    if (s.theme) { phase = 'B'; }
    // Compare a relative size request against the instant it was given.
    snap = { tx: S.tx, ty: S.ty, bg: S.bg, os: S.os };
    sync();
    say(s.v, s.zh, s.en); st.fails = 0; g.log('step', { i: stepIdx, v: s.v });
  }
  function tween(k1, k2, x, y, ms, cb) {
    var a = S[k1], b = S[k2], s0 = performance.now(), done = false;
    g.frame(function () {
      if (done) return;
      var q = Math.min(1, (performance.now() - s0) / ms), e = q * q * (3 - 2 * q);
      S[k1] = a + (x - a) * e; S[k2] = b + (y - b) * e;
      cur.style.left = 300 + S[k1] * PW + 'px'; cur.style.top = 40 + S[k2] * PH + 'px';
      if (q >= 1) { done = true; cb && cb(); }
    });
  }
  function takeover() {
    drag=null; locked = true; phase = 'T'; cv.classList.add('ai'); ok.style.opacity = 0.4;
    say('studio_take', '我来接手一下，你先别动', 'Let me take over — hands off');
    cur.style.opacity = 1; cur.style.left = 300 + S.tx * PW + 'px'; cur.style.top = 40 + S.ty * PH + 'px';
    g.after(function () {
      tween('tx', 'ty', 0.5, 0.14, 1200, function () {
        tone(660, 0.15, 'triangle');
        g.after(function () {
          cur.style.left = '480px'; cur.style.top = '120px';
          g.after(function () { S.stars = true; sync(); tone(880, 0.3, 'sine'); burst();
            g.after(function () {
              locked = false; phase = 'C'; cv.classList.remove('ai'); ok.style.opacity = 1; cur.style.opacity = 0;
              say('studio_back', '交还给你，保留我的改动', 'Back to you — keep my changes');
              g.log('handback', {}); stepIdx++;waiting=true;ok.disabled=true;g.after(show, Math.max(2150,voiceUntil-performance.now()+100));
            }, 1200);
          }, 700);
        }, 400);
      });
    }, 1400);
  }
  g.on(ok, 'pointerdown', function () {
    if (ended || (waiting && !locked)) return;
    if (locked) return act('ok', function () {}); if(waiting)return;
    if (phase === 'D') return end(true);
    var s = steps[stepIdx]; if (!s || s.take) return;
    if (s.ck()) {
      st.correct++; tone(660, 0.1, 'triangle'); g.after(function () { tone(990, 0.2, 'triangle'); }, 90); burst(); pop('✓', '#9effc1');
      g.log('pass', { v: s.v, beforeSize:snap.os+1, afterSize:S.os+1 }); stepIdx++;waiting=true;ok.disabled=true;g.after(show,Math.max(600,voiceUntil-performance.now()+150));
    } else {
      st.miss++; st.fails++; tone(160, 0.25, 'sawtooth', 0.1); pop('✕', '#ff7a8a'); card.classList.remove('shake'); void card.offsetWidth; card.classList.add('shake');
      g.log('miss', { v: s.v, S: JSON.parse(JSON.stringify(S)) });
      if (st.fails >= (L <= 2 ? 3 : 2)) { stepIdx++;waiting=true;ok.disabled=true;g.after(show,Math.max(600,voiceUntil-performance.now()+150)); }
    }
  });
  function end(done) {
    if (ended) return; ended = true; locked = true;
    var kept = S.stars && Math.abs(S.tx - 0.5) < 0.08 && Math.abs(S.ty - 0.14) < 0.08 && phase !== 'A' && phase !== 'B' && phase !== 'T';
    var el = (performance.now() - t0) / limit;
    var sc = 550 * st.correct / st.total + (kept ? 200 : 0) + (done ? Math.max(0, 1 - el) * 250 : 0) - st.miss * 30 - st.interv * 40 - st.stale * 30 - st.override * 50;
    sc = Math.round(Math.max(0, Math.min(1000, sc)));
    var pass = done && kept && !st.interv && S.bg===3 && S.mount && st.correct >= st.total - 1 && sc >= 550;
    var m = {}; m[T('完成步骤', 'Steps')] = st.correct + '/' + st.total; m[T('失误', 'Misses')] = st.miss;
    m[T('接管时干预', 'Interventions')] = st.interv; m[T('过时操作', 'Stale edits')] = st.stale;
    m[T('保留同伴改动', 'Kept partner edits')] = kept ? T('是', 'Yes') : T('否', 'No'); m[T('用时', 'Time')] = ((performance.now() - t0) / 1000).toFixed(1) + 's';
    if (done) {
      if(pass && performance.now()>voiceUntil)g.say('studio_good');
      R.querySelectorAll('.tools,.card,.ok,.bar').forEach(function (e) { e.style.transition = 'opacity .5s'; e.style.opacity = 0; });
      cv.style.transition = 'all .8s'; cv.style.left = '330px'; cv.style.transform = 'scale(1.1) rotate(-1deg)'; cv.style.boxShadow = '0 0 80px rgba(255,210,122,.6)';
      burst(); tone(523, 0.3); g.after(function () { tone(659, 0.3); }, 150); g.after(function () { tone(784, 0.5); burst(); }, 300);
      g.after(function () { g.finish(sc, m, pass); }, 2400);
    } else { pop(T('时间到', "Time's up"), '#ffd27a'); g.after(function () { g.finish(sc, m, false); }, 1200); }
  }
  g.after(show, 500);
});
