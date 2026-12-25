Arena.register('penguin', function (g) {
  'use strict';
  var W = 1000, H = 560, LV = Math.max(1, Math.min(5, g.level | 0)), K = (LV - 1) / 4;
  var rnd = g.rand, T = g.t, root = g.root, PI2 = Math.PI * 2;
  var FONT = 'system-ui,-apple-system,"Segoe UI",sans-serif';
  function mk(w, h) { var e = document.createElement('canvas'); e.width = Math.ceil(w); e.height = Math.ceil(h); return e; }
  function rr(a, b) { return a + (b - a) * rnd(); }
  function lerp(a, b, t) { return a + (b - a) * t; }
  function cl(v, a, b) { return v < a ? a : v > b ? b : v; }
  root.innerHTML = '';
  var cv = mk(W, H);
  cv.style.cssText = 'position:absolute;left:0;top:0;width:100%;height:100%;display:block;touch-action:none;cursor:crosshair;user-select:none';
  root.appendChild(cv);
  var c = cv.getContext('2d');

  // ---------- sound (WebAudio synth) ----------
  var A = g.sound, M = null, NB = null;
  if (A) { M = A.createGain(); M.gain.value = 0.55; M.connect(g.output || A.destination); g.cleanup(function () { try { M.disconnect(); } catch (e) {} }); }
  function tone(f, d, type, v, f2, dl) {
    if (!A) return; var t = A.currentTime + (dl || 0), o = A.createOscillator(), gn = A.createGain();
    o.type = type || 'sine'; o.frequency.setValueAtTime(f, t); if (f2) o.frequency.exponentialRampToValueAtTime(f2, t + d);
    gn.gain.setValueAtTime(0.0001, t); gn.gain.exponentialRampToValueAtTime(v || 0.1, t + 0.008); gn.gain.exponentialRampToValueAtTime(0.0001, t + d);
    o.connect(gn); gn.connect(M); o.start(t); o.stop(t + d + 0.03);
  }
  function noise(d, ff, v, type, f2, dl) {
    if (!A) return;
    if (!NB) { NB = A.createBuffer(1, A.sampleRate, A.sampleRate); var a = NB.getChannelData(0); for (var i = 0; i < a.length; i++) a[i] = Math.random() * 2 - 1; }
    var t = A.currentTime + (dl || 0), s = A.createBufferSource(), fl = A.createBiquadFilter(), gn = A.createGain();
    s.buffer = NB; fl.type = type || 'lowpass'; fl.frequency.setValueAtTime(ff, t); if (f2) fl.frequency.exponentialRampToValueAtTime(f2, t + d);
    gn.gain.setValueAtTime(v, t); gn.gain.exponentialRampToValueAtTime(0.0001, t + d);
    s.connect(fl); fl.connect(gn); gn.connect(M); s.start(t, Math.random() * 0.5); s.stop(t + d + 0.05);
  }

  // ---------- level generation ----------
  var WATER = 500, GR = 980, PR = 16, LW = 3.5;
  var SPEED = lerp(58, 88, K), DRIVE = 640;
  var LIVES = [5, 4, 4, 3, 3][LV - 1], TL = [75, 80, 85, 85, 90][LV - 1], NG = [3, 3, 4, 4, 5][LV - 1];
  var types = [], i;
  for (i = 0; i < NG; i++) types.push('plain');
  if (LV >= 3) types[1] = 'floe';
  if (LV >= 4) types[NG - 1] = 'floe';
  if (LV === 5) types[2] = 'lift';
  var plats = [], gaps = [], movers = [], icicles = [], fish = [];
  var gx = 380, gy = 390, need = 0;
  plats.push({ x: -400, w: 780, y: gy });
  for (i = 0; i < NG; i++) {
    var tp = types[i], gw, dy;
    if (tp === 'floe') { gw = rr(300, 345); dy = rr(-40, 30); }
    else if (tp === 'lift') { gw = rr(225, 250); dy = -rr(120, 140); }
    else { gw = rr(lerp(105, 165, K), lerp(140, 235, K)); dy = (rnd() * 2 - 1) * lerp(25, 100, K); }
    var ny = cl(gy + dy, 250, 440), top = Math.min(gy, ny);
    gaps.push({ x: gx, w: gw, y1: gy, y2: ny, type: tp });
    need += Math.max(gw, Math.max(0, gy - ny) / 0.5) * 1.1;
    for (var f = 0; f < 3; f++) { var fr = 0.3 + f * 0.2; fish.push({ x: gx + gw * fr, y: top - 58 - 20 * Math.sin(Math.PI * fr), got: false, ph: rnd() * 6 }); }
    if (tp === 'floe') movers.push({ kind: 'floe', horiz: true, a: gx + 12, b: gx + gw - 132, w: 120, h: 22, y0: WATER - 14, per: rr(5, 6.5), ph: rnd() });
    if (tp === 'lift') movers.push({ kind: 'lift', horiz: false, x0: gx + (gw - 110) / 2, a: Math.min(gy + 60, WATER - 40), b: ny, w: 110, h: 20, per: rr(4, 5), ph: rnd() });
    gx += gw;
    var pw = i === NG - 1 ? 470 : rr(210, 300);
    plats.push({ x: gx, w: pw, y: ny }); gy = ny; gx += pw;
  }
  var worldW = gx, lastP = plats[plats.length - 1], goalX = lastP.x + 150, iglooX = lastP.x + 260;
  var INK = Math.round(need * [3, 2.4, 1.9, 1.6, 1.4][LV - 1] + 160), ink = INK;
  plats.forEach(function (p) {
    p.cr = [];
    for (var n = 0; n < 3 + (p.w / 120 | 0); n++) {
      var cx = rr(14, Math.min(p.w, 1200) - 14), cy = rr(30, 70), pts = [[cx, cy]];
      for (var m = 0; m < 3; m++) { cx += rr(-14, 14); cy += rr(18, 40); pts.push([cx, cy]); }
      p.cr.push(pts);
    }
    if (p.x < 0) p.cr.forEach(function (q) { q.forEach(function (pt) { pt[0] += 400; }); });
  });
  if (LV >= 3) {
    var cand = plats.slice(1, plats.length - 1).filter(function (p) { return p.w >= 200; });
    for (i = 0; i < Math.min(LV - 2, cand.length); i++) {
      var pp = cand[(i * 2 + (rnd() * 2 | 0)) % cand.length];
      if (icicles.some(function (q) { return q.p === pp; })) pp = cand[i % cand.length];
      if (icicles.some(function (q) { return q.p === pp; })) continue;
      icicles.push({ p: pp, x: pp.x + pp.w * rr(0.42, 0.62), st: 'hang', t: 0, y: 0, vy: 0, len: 1 });
    }
  }
  var segs = [];
  plats.forEach(function (p) { segs.push([p.x, p.y, p.x + p.w, p.y, p], [p.x, p.y, p.x, H + 300, null], [p.x + p.w, p.y, p.x + p.w, H + 300, null]); });

  // ---------- state ----------
  var pg = { x: 150, y: gy, vx: 0, vy: 0, st: 'wait', gn: null, gt: 0, on: null, cp: plats[0], hold: 0, stun: 0, ph: 0, stuck: 0, ang: 0, blink: 3, stepD: 0, endT: 0 };
  pg.y = plats[0].y - PR; pg.gn = [0, -1]; pg.gt = 0.06;
  var strokes = [], cur = null, eraser = false, mode = null, hover = null, inkTick = 0, inkShake = 0;
  var parts = [], flakes = [], cam = 0, el = 0, acc = 0, simT = 0, last = 0, over = false, endWin = false, endWhy = '', endT = 0;
  var lives = LIVES, falls = 0, hits = 0, got = 0, maxX = pg.x, started = false, firstStroke = false;
  var startDelay = lerp(6, 3.5, K), warnSec = -1;
  for (i = 0; i < 90; i++) flakes.push({ x: rnd() * W, y: rnd() * H, r: rr(0.8, 2.6), s: rr(14, 40), ph: rnd() * 6 });
  movers.forEach(function (m) { updMover(m, 0); m.dx = m.dy = 0; });
  g.log('start', { level: LV, worldW: Math.round(worldW), gaps: gaps.map(function (q) { return q.type + ':' + Math.round(q.w); }), ink: INK, icicles: icicles.length });

  function updateFishCount() {
    cv.setAttribute('aria-label', T('已收集小鱼 ', 'Fish collected ') + got + '/' + fish.length);
  }
  updateFishCount();

  // ---------- prerendered backdrop ----------
  var sky = mk(W, H), s = sky.getContext('2d');
  var gr = s.createLinearGradient(0, 0, 0, H);
  gr.addColorStop(0, '#171640'); gr.addColorStop(0.32, '#4b3a86'); gr.addColorStop(0.55, '#c9689a'); gr.addColorStop(0.72, '#ffa384'); gr.addColorStop(0.9, '#ffd6a4'); gr.addColorStop(1, '#ffe6c0');
  s.fillStyle = gr; s.fillRect(0, 0, W, H);
  for (i = 0; i < 120; i++) { s.fillStyle = 'rgba(255,255,255,' + rr(0.2, 0.9) * (1 - i / 160) + ')'; s.beginPath(); s.arc(rnd() * W, rnd() * 190, rr(0.4, 1.4), 0, PI2); s.fill(); }
  gr = s.createRadialGradient(720, 330, 10, 720, 330, 360);
  gr.addColorStop(0, 'rgba(255,240,200,0.95)'); gr.addColorStop(0.12, 'rgba(255,200,150,0.6)'); gr.addColorStop(0.5, 'rgba(255,140,140,0.18)'); gr.addColorStop(1, 'rgba(255,120,150,0)');
  s.fillStyle = gr; s.fillRect(0, 0, W, H);
  s.fillStyle = '#fff4dc'; s.beginPath(); s.arc(720, 330, 38, 0, PI2); s.fill();
  function range(f, base, amp, c0, c1, snow, mist) {
    var w = W + (worldW - W) * f + 40, e = mk(w, H), x2 = e.getContext('2d'), pts = [], px = -60;
    pts.push([px, base]);
    while (px < w + 80) { px += rr(90, 190); pts.push([px, base - amp * rr(0.55, 1), 1]); px += rr(80, 170); pts.push([px, base - amp * rr(0, 0.3)]); }
    var gg = x2.createLinearGradient(0, base - amp, 0, H); gg.addColorStop(0, c0); gg.addColorStop(1, c1);
    x2.fillStyle = gg; x2.beginPath(); x2.moveTo(-60, H);
    pts.forEach(function (q) { x2.lineTo(q[0], q[1]); }); x2.lineTo(w + 200, H); x2.fill();
    for (var n = 1; n < pts.length - 1; n++) {
      var q = pts[n]; if (!q[2]) continue; var a = pts[n - 1], b = pts[n + 1];
      x2.fillStyle = 'rgba(20,10,60,0.22)'; x2.beginPath(); x2.moveTo(q[0], q[1]); x2.lineTo(a[0], a[1]); x2.lineTo(q[0] + 10, H); x2.fill();
      x2.fillStyle = 'rgba(255,180,160,0.13)'; x2.beginPath(); x2.moveTo(q[0], q[1]); x2.lineTo(b[0], b[1]); x2.lineTo(q[0] + 10, H); x2.fill();
      var k1 = rr(0.25, 0.42), k2 = rr(0.25, 0.42), lx = lerp(q[0], a[0], k1), ly = lerp(q[1], a[1], k1), rx = lerp(q[0], b[0], k2), ry = lerp(q[1], b[1], k2);
      x2.fillStyle = snow; x2.beginPath(); x2.moveTo(q[0], q[1]); x2.lineTo(lx, ly);
      for (var z = 1; z < 6; z++) { var zt = z / 6; x2.lineTo(lerp(lx, rx, zt), lerp(ly, ry, zt) - (z % 2 ? rr(4, 14) : -rr(2, 8))); }
      x2.lineTo(rx, ry); x2.closePath(); x2.fill();
      x2.fillStyle = 'rgba(120,90,180,0.25)'; x2.beginPath(); x2.moveTo(q[0], q[1]); x2.lineTo(lx, ly); x2.lineTo(lerp(lx, rx, 0.35), lerp(ly, ry, 0.35) - 6); x2.closePath(); x2.fill();
    }
    gg = x2.createLinearGradient(0, base - 40, 0, base + 60); gg.addColorStop(0, 'rgba(255,190,190,0)'); gg.addColorStop(1, mist);
    x2.fillStyle = gg; x2.fillRect(0, base - 40, w, H);
    return { c: e, f: f };
  }
  var layers = [range(0.08, 330, 200, '#a98bc9', '#d9a3c4', 'rgba(255,236,244,0.92)', 'rgba(255,190,190,0.55)'),
    range(0.22, 410, 180, '#6a5fa8', '#9e86bf', 'rgba(246,238,255,0.95)', 'rgba(240,160,190,0.45)'),
    range(0.42, 480, 140, '#33427e', '#56649f', 'rgba(232,242,255,0.96)', 'rgba(150,130,200,0.5)')];

  // ---------- physics ----------
  function updMover(m, t) {
    var k = (1 - Math.cos(PI2 * (t / m.per + m.ph))) / 2, nx, ny;
    if (m.horiz) { nx = lerp(m.a, m.b, k); ny = m.y0 + Math.sin(t * 2.1 + m.ph * 6) * 1.5; } else { nx = m.x0; ny = lerp(m.a, m.b, k); }
    if (m.x == null) { m.x = nx; m.y = ny; }
    m.dx = nx - m.x; m.dy = ny - m.y; m.x = nx; m.y = ny;
  }
  var gN = null, gO = null;
  function resolve(ax, ay, bx, by, rad, owner) {
    var dx = bx - ax, dy = by - ay, l2 = dx * dx + dy * dy, t = l2 ? ((pg.x - ax) * dx + (pg.y - ay) * dy) / l2 : 0;
    t = t < 0 ? 0 : t > 1 ? 1 : t;
    var ex = pg.x - ax - dx * t, ey = pg.y - ay - dy * t, d2 = ex * ex + ey * ey;
    if (d2 >= rad * rad) return;
    var d = Math.sqrt(d2); if (d < 1e-4) { ex = 0; ey = -1; d = 1e-4; } else { ex /= d; ey /= d; }
    pg.x += ex * (rad - d); pg.y += ey * (rad - d);
    var vn = pg.vx * ex + pg.vy * ey;
    if (vn < 0) { var b = vn < -380 ? 0.16 : 0; pg.vx -= ex * vn * (1 + b); pg.vy -= ey * vn * (1 + b); if (vn < -280) landFx(-vn); }
    // At a seam the flat bank and the uphill stroke can touch at once.
    // Drive along the rising surface first, but never walk up a vertical wall.
    if (ey < -0.29 && (!gN || ex < gN[0])) { gN = [ex, ey]; gO = owner; }
  }
  function strokeList() { return cur ? strokes.concat([cur]) : strokes; }
  function step(h) {
    simT += h;
    movers.forEach(function (m) { updMover(m, simT); });
    if (pg.st !== 'walk' && pg.st !== 'stun' && pg.st !== 'win') return;
    if (pg.on) { pg.x += pg.on.dx; pg.y += pg.on.dy; }
    pg.vy += GR * h;
    if (pg.gt > 0 && pg.gn) {
      var tx = -pg.gn[1], ty = pg.gn[0], vt = pg.vx * tx + pg.vy * ty, a;
      if (pg.st === 'walk' && pg.hold <= 0) {
        if (vt < SPEED) { a = Math.min((DRIVE + GR * Math.max(0, -ty)) * h, SPEED - vt); pg.vx += tx * a; pg.vy += ty * a; }
        else { a = Math.min(vt - SPEED, (vt - SPEED) * 3.5 * h); pg.vx -= tx * a; pg.vy -= ty * a; }
      } else { a = Math.min(Math.abs(vt), 520 * h) * (vt > 0 ? 1 : -1); pg.vx -= tx * a; pg.vy -= ty * a; }
    }
    var sp = Math.hypot(pg.vx, pg.vy); if (sp > 1000) { pg.vx *= 1000 / sp; pg.vy *= 1000 / sp; }
    pg.x += pg.vx * h; pg.y += pg.vy * h;
    gN = null; gO = null;
    for (var n = 0; n < segs.length; n++) { var q = segs[n]; if (Math.abs(q[0] - pg.x) < 1300) resolve(q[0], q[1], q[2], q[3], PR, q[4]); }
    movers.forEach(function (m) {
      resolve(m.x, m.y, m.x + m.w, m.y, PR, m); resolve(m.x, m.y, m.x, m.y + m.h, PR, null);
      resolve(m.x + m.w, m.y, m.x + m.w, m.y + m.h, PR, null); resolve(m.x, m.y + m.h, m.x + m.w, m.y + m.h, PR, null);
    });
    strokeList().forEach(function (st) { var p = st.pts; for (var j = 1; j < p.length; j++) resolve(p[j - 1].x, p[j - 1].y, p[j].x, p[j].y, PR + LW, 'line'); });
    if (gN) { pg.gn = gN; pg.gt = 0.06; pg.on = gO && gO.kind ? gO : null; if (gO && gO.w && !gO.kind) pg.cp = gO; }
    else { pg.gt -= h; pg.on = null; }
    if (pg.x < PR) { pg.x = PR; pg.vx = Math.max(0, pg.vx); }
  }

  // ---------- effects ----------
  function pt(x, y, vx, vy, l, r, col, gv, kind) { parts.push({ x: x, y: y, vx: vx, vy: vy, l: l, ml: l, r: r, col: col, g: gv, k: kind || 0 }); }
  function landFx(v) {
    for (var n = 0; n < 8; n++) pt(pg.x + rr(-10, 10), pg.y + PR, rr(-80, 80), -rr(20, 90), rr(0.3, 0.6), rr(2, 4), '#ffffff', 300);
    noise(0.12, 900, Math.min(0.25, v / 2000));
  }
  function splash() {
    pg.st = 'fall'; falls++; lives--; pg.vx = pg.vy = 0;
    for (var n = 0; n < 34; n++) pt(pg.x + rr(-12, 12), WATER, rr(-160, 160), -rr(120, 420), rr(0.5, 1.1), rr(2, 5), n % 3 ? '#bfe9ff' : '#ffffff', 900);
    pt(pg.x, WATER + 2, 0, 0, 1.2, 10, '#ffffff', 0, 'ring');
    noise(0.6, 2600, 0.35, 'lowpass', 300); tone(320, 0.3, 'sine', 0.12, 80);
    g.log('splash', { x: Math.round(pg.x), lives: lives, t: +el.toFixed(2) });
    if (lives <= 0) { g.after(function () { end(false, 'drown'); }, 900); return; }
    g.after(function () {
      if (over) return;
      var p = pg.cp; pg.x = p === plats[0] ? 150 : p.x + Math.min(60, p.w * 0.3); pg.y = p.y - PR - 130;
      pg.vx = pg.vy = 0; pg.st = 'walk'; pg.hold = lerp(2.4, 1, K); pg.gt = 0; pg.on = null;
      tone(1300, 0.08, 'sine', 0.06, 1700);
    }, 1100);
  }
  function star(x, y, r, rot) {
    c.beginPath();
    for (var n = 0; n < 10; n++) { var a = rot + n * Math.PI / 5, rad = n % 2 ? r * 0.45 : r; c.lineTo(x + Math.cos(a) * rad, y + Math.sin(a) * rad); }
    c.closePath(); c.fill();
  }
  function ell(x, y, rx, ry, rot) { c.beginPath(); c.ellipse(x, y, rx, Math.max(0.1, ry), rot || 0, 0, PI2); c.fill(); }

  // ---------- input ----------
  var BTN = [{ x: W - 128, y: H - 50, id: 'undo' }, { x: W - 54, y: H - 50, id: 'erase' }];
  function pos(e) { var r = cv.getBoundingClientRect(); return { x: (e.clientX - r.left) * W / r.width, y: (e.clientY - r.top) * H / r.height }; }
  function undo() {
    var st = strokes.pop(); if (!st) return;
    ink = Math.min(INK, ink + st.len); dust(st); tone(520, 0.14, 'triangle', 0.08, 300); g.log('undo', { ink: Math.round(ink) });
  }
  function dust(st) { st.pts.forEach(function (p, n) { if (n % 2 === 0) pt(p.x, p.y, rr(-30, 30), rr(-60, 10), rr(0.4, 0.8), rr(1.5, 3.5), '#dff7ff', 120); }); }
  function eraseAt(p) {
    var wx = p.x + cam, wy = p.y;
    for (var n = strokes.length - 1; n >= 0; n--) {
      var hit = strokes[n].pts.some(function (q) { return Math.hypot(q.x - wx, q.y - wy) < 20; });
      if (hit) { var st = strokes.splice(n, 1)[0]; ink = Math.min(INK, ink + st.len); dust(st); noise(0.18, 3200, 0.12, 'highpass'); g.log('erase', { ink: Math.round(ink) }); }
    }
  }
  function go() { if (started) return; started = true; pg.st = 'walk'; tone(1200, 0.08, 'sine', 0.08, 1600); tone(1500, 0.1, 'sine', 0.07, 1900, 0.12); g.log('go', { t: +el.toFixed(2) }); }
  g.on(cv, 'contextmenu', function (e) { e.preventDefault(); });
  g.on(cv, 'pointerdown', function (e) {
    e.preventDefault(); if (over) return; var p = pos(e);
    for (var n = 0; n < BTN.length; n++) if (Math.hypot(p.x - BTN[n].x, p.y - BTN[n].y) < 30) {
      if (BTN[n].id === 'undo') undo(); else { eraser = !eraser; tone(eraser ? 700 : 500, 0.08, 'triangle', 0.07); }
      BTN[n].pop = 1; return;
    }
    try { cv.setPointerCapture(e.pointerId); } catch (er) {}
    if (e.button === 2 || eraser) { mode = 'erase'; eraseAt(p); }
    else if (ink > 4) { mode = 'draw'; cur = { pts: [{ x: p.x + cam, y: p.y }], len: 0 }; }
    else { inkShake = 0.5; tone(160, 0.15, 'square', 0.05); }
  });
  g.on(cv, 'pointermove', function (e) {
    var p = pos(e); hover = p; if (over) return;
    if (mode === 'erase') eraseAt(p);
    else if (mode === 'draw' && cur) {
      var lp = cur.pts[cur.pts.length - 1], wx = p.x + cam, wy = cl(p.y, 0, H), d = Math.hypot(wx - lp.x, wy - lp.y);
      if (d < 9) return;
      if (d > ink) { var k = ink / d; wx = lp.x + (wx - lp.x) * k; wy = lp.y + (wy - lp.y) * k; d = ink; }
      cur.pts.push({ x: wx, y: wy }); cur.len += d; ink -= d; inkTick += d;
      if (rnd() < 0.5) pt(wx, wy, rr(-20, 20), rr(-30, 10), rr(0.3, 0.6), rr(1, 2.5), '#ffffff', 40, 'spark');
      if (inkTick > 36) { inkTick = 0; tone(rr(1700, 2500), 0.06, 'sine', 0.035); }
      if (ink <= 0.5) { ink = 0; inkShake = 0.5; tone(160, 0.15, 'square', 0.05); endStroke(); }
    }
  });
  // Give a hand-drawn arch a short approach where it meets the snow.
  // Only adjust the foot of the arch, leaving walls and free strokes alone.
  function joinBank(pts, i) {
    var point = pts[i], dir = i === 0 ? 1 : -1, far = pts[i === 0 ? pts.length - 1 : 0];
    var bank = plats.find(p => point.x >= p.x - 12 && point.x <= p.x + p.w + 12 && Math.abs(point.y - p.y) <= 17);
    if (!bank) return;
    point.y = bank.y;
    point.x = cl(point.x, bank.x, bank.x + bank.w);
    var sign = Math.sign(far.x - point.x);
    if (Math.abs(far.x - point.x) < 70) return;
    var foot = point.x;
    for (var j = i + dir; pts[j]; j += dir) {
      var rise = bank.y - pts[j].y, run = (pts[j].x - point.x) * sign;
      if (rise < 0 || run < -3 || run > 45 || rise > 65) break;
      foot -= sign * Math.max(0, rise * .8 - (pts[j].x - foot) * sign);
    }
    point.x = cl(foot, Math.max(bank.x, point.x - 32), Math.min(bank.x + bank.w, point.x + 32));
    // Spread the small shift over the first part of a rounded stroke.
    var prev = point;
    for (var k = i + dir; pts[k] && pts[k] !== far; k += dir) {
      var q = pts[k], gap = .58 * (prev.y - q.y) - (q.x - prev.x) * sign;
      if (gap <= 0 || gap > 16 || q.y < bank.y - 54) break;
      q.x += sign * gap; prev = q;
    }
  }
  function endStroke() {
    if (cur) {
      if (cur.pts.length > 1 && cur.len > 8) {
        joinBank(cur.pts, 0); joinBank(cur.pts, cur.pts.length - 1);
        strokes.push(cur); firstStroke = true; tone(880, 0.12, 'triangle', 0.06); tone(1320, 0.18, 'sine', 0.045, null, 0.05);
        g.log('stroke', { len: Math.round(cur.len), ink: Math.round(ink), n: cur.pts.length, x0: Math.round(cur.pts[0].x), t: +el.toFixed(2) });
        if (!started) g.after(go, 700);
      } else ink += cur.len;
    }
    cur = null; mode = null;
  }
  g.on(cv, 'pointerup', endStroke); g.on(cv, 'pointercancel', endStroke);
  g.on(cv, 'pointerleave', function () { hover = null; });
  g.on(window, 'keydown', function (e) {
    if (over || e.ctrlKey || e.metaKey || e.altKey) return; var k = (e.key || '').toLowerCase();
    if (k === 'z' || k === 'backspace') { e.preventDefault(); undo(); }
    else if (k === 'e') { eraser = !eraser; tone(eraser ? 700 : 500, 0.08, 'triangle', 0.07); }
  });

  // ---------- update ----------
  function groundAt(x) { for (var n = 0; n < plats.length; n++) { var p = plats[n]; if (x >= p.x && x <= p.x + p.w) return p.y; } return WATER; }
  function lineHit(x, y0, y1) {
    var sl = strokeList();
    for (var yy = y0; yy <= y1 + 0.1; yy += 4) for (var n = 0; n < sl.length; n++) {
      var p = sl[n].pts;
      for (var j = 1; j < p.length; j++) {
        var ax = p[j - 1].x, ay = p[j - 1].y, dx = p[j].x - ax, dy = p[j].y - ay, l2 = dx * dx + dy * dy || 1, t = cl(((x - ax) * dx + (yy - ay) * dy) / l2, 0, 1);
        if (Math.hypot(x - ax - dx * t, yy - ay - dy * t) < LW + 4) return yy;
      }
    }
    return null;
  }
  var iceNotice='',iceUntil=0;
  function shatter(ic, y) {
    ic.st = 'gone'; ic.t = 2.6;
    for (var n = 0; n < 16; n++) pt(ic.x + rr(-6, 6), y, rr(-150, 150), -rr(60, 260), rr(0.4, 0.9), rr(1.5, 3.5), n % 2 ? '#e6f8ff' : '#9fdcff', 800, 'shard');
    noise(0.25, 5000, 0.2, 'highpass'); tone(2600, 0.2, 'triangle', 0.05, 1700);
  }
  function update(dt) {
    if (!over) el += dt;
    if (!started && el > startDelay) go();
    pg.hold -= dt; pg.blink -= dt; if (pg.blink < -0.12) pg.blink = rr(2, 4.5);
    if (pg.st === 'stun') { pg.stun -= dt; if (pg.stun <= 0) pg.st = 'walk'; }
    acc += dt; while (acc >= 1 / 120) { step(1 / 120); acc -= 1 / 120; }
    var grounded = pg.gt > 0;
    pg.ph += dt * (grounded ? Math.abs(pg.vx) * 0.11 : 6);
    if (grounded && pg.st === 'walk' && Math.abs(pg.vx) > 20) { pg.stepD += Math.abs(pg.vx) * dt; if (pg.stepD > 26) { pg.stepD = 0; noise(0.05, 1900, 0.035, 'bandpass'); } }
    var tgtA = grounded && pg.gn ? Math.atan2(pg.gn[0], -pg.gn[1]) * 0.8 : cl(pg.vy * 0.0008, -0.4, 0.4);
    pg.ang += (tgtA - pg.ang) * Math.min(1, dt * 10);
    if ((pg.st === 'walk' || pg.st === 'stun') && pg.y + PR * 0.5 > WATER) splash();
    if (pg.st === 'walk') {
      maxX = Math.max(maxX, pg.x);
      if (grounded && pg.hold <= 0 && Math.abs(pg.vx) < 8) pg.stuck += dt; else pg.stuck = 0;
      if (pg.x >= goalX && grounded && !over) {
        pg.st = 'win'; pg.vx = 0; end(true, 'home');
      }
    }
    if (pg.st === 'win') { pg.endT += dt; if (pg.gt > 0 && pg.endT % 0.7 < dt) pg.vy = -260; }
    fish.forEach(function (f) {
      if (!f.got && (pg.st === 'walk' || pg.st === 'stun') && Math.hypot(pg.x - f.x, pg.y - f.y) < 27) {
        f.got = true; got++; updateFishCount(); var notes = [784, 880, 988, 1175, 1319, 1568];
        tone(notes[(got - 1) % 6], 0.18, 'sine', 0.12); tone(notes[(got - 1) % 6] * 2, 0.12, 'sine', 0.04, null, 0.04);
        for (var n = 0; n < 12; n++) pt(f.x, f.y, rr(-120, 120), rr(-140, 60), rr(0.4, 0.8), rr(2, 4), n % 2 ? '#ffd76a' : '#fff6c8', 120, 'spark');
        g.log('fish', { got: got, t: +el.toFixed(2) });
      }
    });
    icicles.forEach(function (ic) {
      if (ic.st === 'hang') {
        ic.len = Math.min(1, ic.len + dt * 0.7);
        var fallT = 0.5 + Math.sqrt(2 * Math.max(40, ic.p.y - 108) / GR);
        if (ic.len >= 1 && pg.st === 'walk' && pg.hold <= 0 && pg.x < ic.x + 6 && (ic.x - pg.x) / SPEED <= fallT + 0.08) { ic.st = 'shake'; ic.t = 0.5; tone(2400, 0.05, 'square', 0.02); tone(2200, 0.05, 'square', 0.02, null, 0.12); }
      } else if (ic.st === 'shake') {
        ic.t -= dt; if (rnd() < 0.3) pt(ic.x + rr(-14, 14), 30, 0, rr(10, 40), 0.6, rr(1, 2), '#ffffff', 300);
        if (ic.t <= 0) { ic.st = 'fall'; ic.y = 26; ic.vy = 0; }
      } else if (ic.st === 'fall') {
        ic.vy += GR * dt; var oy = ic.y; ic.y += ic.vy * dt; var tip = ic.y + 46, hy = lineHit(ic.x, oy + 46, tip);
        if (hy != null) { shatter(ic, hy);
          iceNotice=T('挡住了！','Ice blocked!');iceUntil=el+1;
          g.log('icicle_block', { x: Math.round(ic.x), t:+el.toFixed(2) }); }
        else if ((pg.st === 'walk' || pg.st === 'stun') && Math.abs(pg.x - ic.x) < PR + 5 && tip > pg.y - PR - 4 && ic.y < pg.y + PR) {
          shatter(ic, tip); iceNotice=T('被砸中了！下次提前在头顶画横线','Hit! Draw a roof before the next icicle falls.');iceUntil=el+1.7;hits++; pg.st = 'stun'; pg.stun = 1.3; pg.vx = -130; pg.vy = -220; pg.gt = 0;
          tone(220, 0.22, 'square', 0.07, 110); tone(420, 0.3, 'sine', 0.1, 760, 0.05); g.log('icicle_hit', { hits: hits, t: +el.toFixed(2) });
        } else if (tip >= groundAt(ic.x)) shatter(ic, groundAt(ic.x));
      } else if (ic.st === 'gone') { ic.t -= dt; if (ic.t <= 0) { ic.st = 'hang'; ic.len = 0; ic.warned=false; } }
    });
    for (var n = parts.length - 1; n >= 0; n--) { var p = parts[n]; p.l -= dt; if (p.l <= 0) { parts.splice(n, 1); continue; } p.vy += p.g * dt; p.x += p.vx * dt; p.y += p.vy * dt; }
    flakes.forEach(function (f) { f.y += f.s * dt; f.x += Math.sin(el * 0.8 + f.ph) * 12 * dt - 6 * dt; if (f.y > H + 4) { f.y = -4; f.x = rnd() * W; } if (f.x < -4) f.x = W + 4; });
    var tgt = started ? cl(pg.x - 300, 0, worldW - W) : 0;
    if (pg.st !== 'fall') cam += (tgt - cam) * Math.min(1, dt * 3.5);
    inkShake = Math.max(0, inkShake - dt);
    BTN.forEach(function (b) { b.pop = Math.max(0, (b.pop || 0) - dt * 4); });
    if (!over) {
      var rem = TL - el;
      if (rem <= 10 && Math.ceil(rem) !== warnSec) { warnSec = Math.ceil(rem); tone(1000, 0.05, 'square', 0.03); }
      if (rem <= 0) end(false, 'time');
    } else endT += dt;
  }

  // ---------- end / scoring ----------
  function end(win, why) {
    if (over) return; over = true; endWin = win; endWhy = why; endStroke();
    var used = (INK - ink) / INK, ideal = Math.min(0.9, need / INK), score, nf = fish.length || 1;
    if (win) {
      var minT = (goalX - 150) / SPEED + 2.5;
      var tS = 200 * cl(1 - (el - minT * 1.15) / Math.max(5, TL - minT * 1.15), 0, 1);
      var iS = 150 * cl((1 - used) / Math.max(0.1, 1 - ideal * 0.9), 0, 1);
      score = cl(Math.round(500 + tS + iS + 150 * got / nf - falls * 50 - hits * 25), 300, 1000);
      noteSeq([523, 659, 784, 1047, 1319], 0.11);
    } else {
      score = Math.round(cl(250 * cl((maxX - 150) / (goalX - 150), 0, 1) + 50 * got / nf, 0, 300));
      tone(420, 0.6, 'triangle', 0.1, 140);
    }
    var m = {};
    m[T('结果', 'Result')] = win ? T('平安到家', 'Home safe') : why === 'time' ? T('超时', 'Time up') : T('落水过多', 'Too many falls');
    m[T('用时', 'Time')] = el.toFixed(1) + 's';
    m[T('墨水消耗', 'Ink used')] = Math.round(used * 100) + '%';
    m[T('落水', 'Splashes')] = falls;
    m[T('小鱼', 'Fish')] = got + '/' + fish.length;
    if (icicles.length) m[T('冰锥命中', 'Icicle hits')] = hits;
    g.log('end', { win: win, why: why, score: score, time: +el.toFixed(2), inkUsed: +used.toFixed(3), falls: falls, hits: hits, fish: got, strokes: strokes.length });
    g.after(function () { g.finish(score, m, win); }, win ? 2600 : 1700);
  }
  function noteSeq(ns, gap) { ns.forEach(function (f, n) { tone(f, 0.3, 'triangle', 0.1, null, n * gap); tone(f * 2, 0.2, 'sine', 0.03, null, n * gap); }); }

  // ---------- drawing ----------
  function drawPlat(p) {
    var x = p.x - cam, w = p.w; if (x > W + 20 || x + w < -20) return;
    var gg = c.createLinearGradient(0, p.y, 0, H);
    gg.addColorStop(0, '#d8f3ff'); gg.addColorStop(0.18, '#8fd0f0'); gg.addColorStop(0.6, '#3f86bd'); gg.addColorStop(1, '#1b3f73');
    c.fillStyle = gg; c.beginPath(); c.moveTo(x, H); c.lineTo(x, p.y + 10); c.quadraticCurveTo(x, p.y, x + 10, p.y); c.lineTo(x + w - 10, p.y); c.quadraticCurveTo(x + w, p.y, x + w, p.y + 10); c.lineTo(x + w, H); c.fill();
    c.fillStyle = 'rgba(255,255,255,0.18)'; c.fillRect(x + w - 16, p.y + 10, 6, H - p.y);
    c.fillStyle = 'rgba(20,40,110,0.25)'; c.fillRect(x, p.y + 10, 8, H - p.y);
    c.strokeStyle = 'rgba(255,255,255,0.4)'; c.lineWidth = 1.4;
    var ox = p.x < 0 ? -400 : 0;
    p.cr.forEach(function (q) { c.beginPath(); q.forEach(function (a, n) { var X = x + a[0] + ox, Y = p.y + a[1]; n ? c.lineTo(X, Y) : c.moveTo(X, Y); }); c.stroke(); });
    // snow cap
    gg = c.createLinearGradient(0, p.y - 8, 0, p.y + 16); gg.addColorStop(0, '#ffffff'); gg.addColorStop(0.6, '#fdf3fb'); gg.addColorStop(1, '#d9e8ff');
    c.fillStyle = gg; c.beginPath(); c.moveTo(x - 6, p.y + 8); c.quadraticCurveTo(x - 8, p.y - 3, x + 6, p.y - 3);
    var bx = x + 6, n = 0;
    while (bx < x + w - 30) { var nx = Math.min(x + w - 6, bx + 44); c.quadraticCurveTo((bx + nx) / 2, p.y - 6 - (n++ % 3), nx, p.y - 3); bx = nx; }
    c.lineTo(x + w - 6, p.y - 3); c.quadraticCurveTo(x + w + 8, p.y - 3, x + w + 6, p.y + 8);
    for (bx = x + w + 6; bx > x - 6; bx -= 18) c.quadraticCurveTo(bx - 9, p.y + 16 + ((bx | 0) % 5), bx - 18, p.y + 9);
    c.closePath(); c.fill();
    c.strokeStyle = 'rgba(255,170,190,0.55)'; c.lineWidth = 1.5; c.beginPath(); c.moveTo(x + 4, p.y - 3); c.lineTo(x + w - 4, p.y - 3); c.stroke();
    c.fillStyle = 'rgba(230,248,255,0.95)';
    [x + 2, x + 11, x + w - 4, x + w - 13].forEach(function (ix, k) { var l = 10 + (k % 2) * 8; c.beginPath(); c.moveTo(ix - 3, p.y + 10); c.lineTo(ix + 3, p.y + 10); c.lineTo(ix, p.y + 10 + l); c.fill(); });
  }
  function drawMover(m) {
    var x = m.x - cam; if (x > W || x + m.w < 0) return;
    if (m.kind === 'lift') {
      c.strokeStyle = 'rgba(180,230,255,0.25)'; c.setLineDash([3, 7]); c.lineWidth = 2;
      c.beginPath(); c.moveTo(x + 12, m.b - 10); c.lineTo(x + 12, m.a + 24); c.moveTo(x + m.w - 12, m.b - 10); c.lineTo(x + m.w - 12, m.a + 24); c.stroke(); c.setLineDash([]);
      var gl = c.createRadialGradient(x + m.w / 2, m.y + 10, 4, x + m.w / 2, m.y + 10, 80); gl.addColorStop(0, 'rgba(140,230,255,0.45)'); gl.addColorStop(1, 'rgba(140,230,255,0)');
      c.fillStyle = gl; c.fillRect(x - 40, m.y - 60, m.w + 80, 140);
    }
    var gg = c.createLinearGradient(0, m.y, 0, m.y + m.h); gg.addColorStop(0, '#ffffff'); gg.addColorStop(0.4, '#c8ecff'); gg.addColorStop(1, '#6fb6e2');
    c.fillStyle = gg; c.beginPath(); c.moveTo(x + 6, m.y); c.lineTo(x + m.w - 6, m.y); c.quadraticCurveTo(x + m.w, m.y, x + m.w - 2, m.y + 8); c.lineTo(x + m.w - 10, m.y + m.h); c.lineTo(x + 10, m.y + m.h); c.lineTo(x + 2, m.y + 8); c.quadraticCurveTo(x, m.y, x + 6, m.y); c.fill();
    c.strokeStyle = 'rgba(255,255,255,0.8)'; c.lineWidth = 2; c.beginPath(); c.moveTo(x + 8, m.y + 2); c.lineTo(x + m.w - 8, m.y + 2); c.stroke();
    if (m.kind === 'lift') { c.fillStyle = '#9ff0ff'; for (var n = 0; n < 3; n++) star(x + m.w * (0.25 + n * 0.25), m.y + m.h * 0.55, 3.5, el * 2 + n); }
  }
  function drawStroke(st, live) {
    var p = st.pts; if (p.length < 2) return;
    c.lineCap = 'round'; c.lineJoin = 'round';
    function path(oy) { c.beginPath(); c.moveTo(p[0].x - cam, p[0].y + oy); for (var j = 1; j < p.length; j++) c.lineTo(p[j].x - cam, p[j].y + oy); c.stroke(); }
    c.strokeStyle = live ? 'rgba(170,235,255,0.5)' : 'rgba(140,220,255,0.35)'; c.lineWidth = 15; path(0);
    c.strokeStyle = '#d6f4ff'; c.lineWidth = LW * 2 + 1; path(0);
    c.strokeStyle = 'rgba(70,150,210,0.6)'; c.lineWidth = 2; path(2.5);
    c.strokeStyle = '#ffffff'; c.lineWidth = 2; path(-2);
  }
  function drawFish(f, t) {
    if (f.got) return; var x = f.x - cam, y = f.y + Math.sin(t * 2.4 + f.ph) * 4; if (x < -30 || x > W + 30) return;
    var gl = c.createRadialGradient(x, y, 2, x, y, 22); gl.addColorStop(0, 'rgba(255,220,120,0.55)'); gl.addColorStop(1, 'rgba(255,220,120,0)');
    c.fillStyle = gl; c.fillRect(x - 24, y - 24, 48, 48);
    c.save(); c.translate(x, y); c.rotate(Math.sin(t * 3 + f.ph) * 0.15);
    var gg = c.createLinearGradient(0, -6, 0, 6); gg.addColorStop(0, '#ffb347'); gg.addColorStop(1, '#ff7a3d');
    c.fillStyle = gg; ell(0, 0, 10, 6); c.beginPath(); c.moveTo(-7, 0); c.lineTo(-16, -6); c.lineTo(-14, 0); c.lineTo(-16, 6); c.fill();
    c.fillStyle = '#fff'; ell(5, -1.5, 2, 2); c.fillStyle = '#222'; ell(5.6, -1.5, 1, 1); c.restore();
  }
  function drawIcicle(ic, t) {
    var x = ic.x - cam; if (x < -80 || x > W + 80) return;
    var gg = c.createLinearGradient(0, 0, 0, 34); gg.addColorStop(0, '#5d79b8'); gg.addColorStop(1, '#bfe6ff');
    c.fillStyle = gg; c.beginPath(); c.moveTo(x - 56, -2);
    [[-46, 20], [-32, 14], [-20, 30], [-8, 22], [0, 30], [10, 22], [22, 32], [34, 16], [48, 24], [58, -2]].forEach(function (q) { c.lineTo(x + q[0], q[1]); });
    c.fill(); c.fillStyle = 'rgba(255,255,255,0.7)'; c.fillRect(x - 40, 2, 70, 3);
    var sx = x + (ic.st === 'shake' ? Math.sin(t * 70) * 2.5 : 0), sy = ic.st === 'fall' ? ic.y : 24, l = ic.st === 'gone' ? 0 : 46 * ic.len;
    if (l > 1) {
      gg = c.createLinearGradient(sx - 8, 0, sx + 8, 0); gg.addColorStop(0, '#9fd8ff'); gg.addColorStop(0.5, '#ffffff'); gg.addColorStop(1, '#7cc4f2');
      c.fillStyle = gg; c.beginPath(); c.moveTo(sx - 9, sy); c.lineTo(sx + 9, sy); c.lineTo(sx, sy + l); c.fill();
    }
    if (ic.st === 'fall') { c.strokeStyle = 'rgba(255,255,255,0.4)'; c.lineWidth = 2; c.beginPath(); c.moveTo(sx, sy - 30); c.lineTo(sx, sy); c.stroke(); }
  }
  function peng(x, y, sc, dir, mode, ph, ang, blink) {
    c.save(); c.translate(x, y); c.rotate(ang || 0); c.scale(sc * dir, sc);
    var wk = Math.sin(ph), flap = mode === 'air' || mode === 'happy' ? -1.2 + Math.sin(ph * 2.5) * 0.45 : wk * 0.25;
    if (mode === 'slide') { c.translate(0, 6); c.rotate(1.3); flap = 1.3; }
    if (mode === 'walk' || mode === 'idle' || mode === 'happy') c.translate(0, -Math.abs(wk) * 2);
    c.fillStyle = '#ff9a2a';
    if (mode !== 'slide') { ell(-5 + wk * 3, 15.5, 6, 3); ell(6 - wk * 3, 15.5, 6, 3); } else { ell(-4, 16, 3, 6, 0.3); ell(4, 16, 3, 6, -0.3); }
    c.fillStyle = '#ff5272'; c.beginPath(); c.moveTo(-12, -3); c.quadraticCurveTo(-22, -2 + Math.sin(ph * 2) * 3, -26, 4 + Math.sin(ph * 2 + 1) * 4); c.lineTo(-20, 6); c.quadraticCurveTo(-16, 2, -10, 2); c.fill();
    c.fillStyle = '#10142a'; c.save(); c.translate(-10, -2); c.rotate(0.35 + flap); ell(0, 7, 4.5, 10); c.restore();
    var gg = c.createLinearGradient(-15, -20, 15, 18); gg.addColorStop(0, '#34406a'); gg.addColorStop(1, '#0c1022');
    c.fillStyle = gg; ell(0, -2, 15.5, 19.5);
    c.fillStyle = '#fffaf2'; ell(4, 3, 10.5, 13.5); ell(6, -9, 8.5, 6.5);
    c.fillStyle = '#ff5272'; ell(0, -2.2, 15.4, 3.3); c.fillStyle = 'rgba(255,255,255,0.35)'; ell(2, -3.4, 10, 1);
    var bl = blink < 0 ? 0.15 : 1;
    c.fillStyle = '#14182b';
    if (mode === 'stun') {
      c.strokeStyle = '#14182b'; c.lineWidth = 1.6;
      [[4, -10], [12, -10]].forEach(function (e) { c.beginPath(); c.moveTo(e[0] - 2.5, e[1] - 2.5); c.lineTo(e[0] + 2.5, e[1] + 2.5); c.moveTo(e[0] + 2.5, e[1] - 2.5); c.lineTo(e[0] - 2.5, e[1] + 2.5); c.stroke(); });
    } else if (mode === 'happy') {
      c.strokeStyle = '#14182b'; c.lineWidth = 1.8; c.beginPath(); c.arc(4, -9, 2.8, Math.PI * 1.1, Math.PI * 1.9); c.stroke(); c.beginPath(); c.arc(12, -9, 2.5, Math.PI * 1.1, Math.PI * 1.9); c.stroke();
    } else {
      ell(4, -10, 3, 3.6 * bl); ell(12, -10, 2.7, 3.3 * bl);
      if (bl > 0.5) { c.fillStyle = '#fff'; ell(5, -11.4, 1.2, 1.2); ell(12.8, -11.2, 1, 1); }
    }
    c.fillStyle = 'rgba(255,120,150,0.55)'; ell(1, -4.5, 2.8, 1.7); ell(14, -4.8, 2.2, 1.5);
    c.fillStyle = '#ffab33';
    if (mode === 'air' || mode === 'stun') { c.beginPath(); c.moveTo(13, -8); c.lineTo(20, -8); c.lineTo(14, -6); c.fill(); c.beginPath(); c.moveTo(13, -4); c.lineTo(19, -2.5); c.lineTo(14, -5); c.fill(); }
    else { c.beginPath(); c.moveTo(13, -7.5); c.lineTo(20.5, -5.5); c.lineTo(13, -3.5); c.fill(); }
    c.fillStyle = '#1a2140'; c.save(); c.translate(-4, -1); c.rotate(0.22 - flap * 0.9); ell(0, 8, 4.6, 10.5); c.restore();
    c.restore();
    if (mode === 'stun') { c.fillStyle = '#ffe066'; for (var n = 0; n < 3; n++) { var a = ph * 3 + n * 2.1; star(x + Math.cos(a) * 16, y - 30 + Math.sin(a) * 5, 4, a); } }
  }
  function drawIgloo(t) {
    var x = iglooX - cam, y = lastP.y; if (x < -200 || x > W + 200) return;
    var gl = c.createRadialGradient(x, y - 20, 10, x, y - 20, 160); gl.addColorStop(0, 'rgba(255,200,120,0.35)'); gl.addColorStop(1, 'rgba(255,200,120,0)');
    c.fillStyle = gl; c.fillRect(x - 170, y - 180, 340, 200);
    var gg = c.createLinearGradient(0, y - 80, 0, y); gg.addColorStop(0, '#ffffff'); gg.addColorStop(1, '#c6dcf5');
    c.fillStyle = gg; c.beginPath(); c.arc(x, y, 78, Math.PI, 0); c.fill();
    c.strokeStyle = 'rgba(120,150,200,0.45)'; c.lineWidth = 1.5;
    for (var r = 1; r < 4; r++) { var yy = y - r * 20, hw = Math.sqrt(78 * 78 - (r * 20) * (r * 20)); c.beginPath(); c.moveTo(x - hw, yy); c.lineTo(x + hw, yy); c.stroke(); for (var b = -3; b <= 3; b++) { var bx = x + b * 26 + (r % 2) * 13; if (Math.abs(bx - x) < hw - 6) { c.beginPath(); c.moveTo(bx, yy); c.lineTo(bx, yy + 20); c.stroke(); } } }
    c.fillStyle = '#e8f2ff'; c.beginPath(); c.moveTo(x - 50, y); c.lineTo(x - 50, y - 30); c.arc(x - 30, y - 30, 20, Math.PI, 0); c.lineTo(x - 10, y); c.fill();
    gg = c.createRadialGradient(x - 30, y - 12, 2, x - 30, y - 12, 26); gg.addColorStop(0, '#ffe2a0'); gg.addColorStop(1, '#ff9a4a');
    c.fillStyle = gg; c.beginPath(); c.moveTo(x - 44, y); c.lineTo(x - 44, y - 26); c.arc(x - 30, y - 26, 14, Math.PI, 0); c.lineTo(x - 16, y); c.fill();
    c.strokeStyle = '#8a6a5a'; c.lineWidth = 2; c.beginPath(); c.moveTo(x + 40, y - 66); c.lineTo(x + 40, y - 112); c.stroke();
    c.fillStyle = '#ff5272'; c.beginPath(); c.moveTo(x + 40, y - 112); c.quadraticCurveTo(x + 56, y - 108 + Math.sin(t * 5) * 3, x + 66, y - 104); c.lineTo(x + 40, y - 96); c.fill();
    peng(x + 70, y - PR * 1.25, 1.25, -1, endWin ? 'happy' : 'idle', t * (endWin ? 7 : 2), 0, Math.sin(t * 1.3) > 0.97 ? -1 : 1);
  }
  function rrect(x, y, w, h, r) { c.beginPath(); c.moveTo(x + r, y); c.arcTo(x + w, y, x + w, y + h, r); c.arcTo(x + w, y + h, x, y + h, r); c.arcTo(x, y + h, x, y, r); c.arcTo(x, y, x + w, y, r); c.closePath(); }
  function glass(x, y, w, h, r) { rrect(x, y, w, h, r); c.fillStyle = 'rgba(25,20,60,0.38)'; c.fill(); c.strokeStyle = 'rgba(255,255,255,0.35)'; c.lineWidth = 1.5; c.stroke(); }
  function drawHUD(t) {
    var sh = inkShake > 0 ? Math.sin(t * 60) * 4 : 0, fr = ink / INK;
    glass(18 + sh, 16, 250, 40, 20);
    c.fillStyle = '#bff0ff'; c.save(); c.translate(42 + sh, 36); c.rotate(-0.6);
    c.beginPath(); c.moveTo(0, -12); c.lineTo(4, 6); c.lineTo(0, 11); c.lineTo(-4, 6); c.closePath(); c.fill(); c.restore();
    rrect(64 + sh, 29, 190, 14, 7); c.fillStyle = 'rgba(255,255,255,0.15)'; c.fill();
    if (fr > 0.005) { var gg = c.createLinearGradient(64, 0, 254, 0); gg.addColorStop(0, fr < 0.18 ? '#ff7a8a' : '#7fe0ff'); gg.addColorStop(1, fr < 0.18 ? '#ffc0c8' : '#ffffff'); rrect(64 + sh, 29, Math.max(14, 190 * fr), 14, 7); c.fillStyle = gg; c.fill(); }
    glass(280, 16, 92, 40, 20); drawFish({ x: 304 + cam, y: 36, ph: 0, got: false }, 0);
    c.fillStyle = '#fff'; c.font = '700 20px ' + FONT; c.textAlign = 'left'; c.textBaseline = 'middle'; c.fillText(got + '/' + fish.length, 322, 37);
    // progress
    var px0 = 410, px1 = 650, pr = cl((pg.x - 150) / (goalX - 150), 0, 1);
    c.strokeStyle = 'rgba(255,255,255,0.3)'; c.lineWidth = 4; c.lineCap = 'round'; c.beginPath(); c.moveTo(px0, 36); c.lineTo(px1, 36); c.stroke();
    c.strokeStyle = '#ffffff'; c.beginPath(); c.moveTo(px0, 36); c.lineTo(px0 + (px1 - px0) * pr, 36); c.stroke();
    c.fillStyle = '#fff'; c.beginPath(); c.arc(px1 + 14, 42, 12, Math.PI, 0); c.fill(); c.fillStyle = '#ffb060'; c.beginPath(); c.arc(px1 + 10, 42, 4, Math.PI, 0); c.fill();
    c.fillStyle = '#1b2140'; ell(px0 + (px1 - px0) * pr, 36, 6, 7.5); c.fillStyle = '#fff'; ell(px0 + (px1 - px0) * pr + 1.5, 37.5, 3.5, 5);
    // lives
    for (var n = 0; n < LIVES; n++) {
      var hx = W - 110 - n * 26, on = n < lives;
      c.fillStyle = on ? '#ff6b8a' : 'rgba(255,255,255,0.25)';
      c.beginPath(); c.moveTo(hx, 42); c.bezierCurveTo(hx - 12, 32, hx - 8, 22, hx, 29); c.bezierCurveTo(hx + 8, 22, hx + 12, 32, hx, 42); c.fill();
    }
    // timer ring
    var rem = Math.max(0, TL - el), tx = W - 44, ty = 36, warn = rem <= 10;
    c.fillStyle = 'rgba(25,20,60,0.4)'; c.beginPath(); c.arc(tx, ty, 24, 0, PI2); c.fill();
    c.strokeStyle = warn ? '#ff6b8a' : '#ffffff'; c.lineWidth = 4; c.beginPath(); c.arc(tx, ty, 21, -Math.PI / 2, -Math.PI / 2 + PI2 * rem / TL); c.stroke();
    c.fillStyle = warn ? '#ffd0d8' : '#fff'; c.font = '700 ' + (warn ? 18 + Math.abs(Math.sin(t * 6)) * 3 : 17) + 'px ' + FONT; c.textAlign = 'center'; c.fillText(Math.ceil(rem), tx, ty + 1);
    // buttons
    BTN.forEach(function (b) {
      var r = 26 + (b.pop || 0) * 4, act = b.id === 'erase' && eraser;
      c.fillStyle = act ? 'rgba(255,120,160,0.6)' : 'rgba(25,20,60,0.45)'; c.beginPath(); c.arc(b.x, b.y, r, 0, PI2); c.fill();
      c.strokeStyle = act ? '#ffd0e0' : 'rgba(255,255,255,0.5)'; c.lineWidth = 2; c.stroke();
      c.strokeStyle = '#fff'; c.fillStyle = '#fff'; c.lineWidth = 3.5; c.lineCap = 'round';
      if (b.id === 'undo') { c.beginPath(); c.arc(b.x + 2, b.y + 3, 10, Math.PI * 1.05, Math.PI * 2.4); c.stroke(); c.beginPath(); c.moveTo(b.x - 14, b.y - 2); c.lineTo(b.x - 7, b.y - 8); c.lineTo(b.x - 4, b.y + 2); c.fill(); }
      else { c.save(); c.translate(b.x, b.y); c.rotate(-0.6); c.fillStyle = '#ff9ab5'; rrect(-12, -7, 12, 14, 3); c.fill(); c.fillStyle = '#fff'; rrect(0, -7, 12, 14, 3); c.fill(); c.restore(); }
    });
    c.save(); c.fillStyle = '#fff'; c.font = '600 13px ' + FONT;
    c.textAlign = 'center'; c.textBaseline = 'middle';
    c.fillText(T('撤销 Z', 'Undo Z'), BTN[0].x, 548);
    c.fillText(eraser ? T('画笔 E', 'Draw E') : T('橡皮 E', 'Erase E'), BTN[1].x, 548); c.restore();
    if (eraser && hover) { c.strokeStyle = 'rgba(255,200,220,0.9)'; c.lineWidth = 2; c.setLineDash([4, 4]); c.beginPath(); c.arc(hover.x, hover.y, 20, 0, PI2); c.stroke(); c.setLineDash([]); }
  }
  // Pick the next threat in world coordinates, well before the short shake.
  function approachingIce(){
    if(pg.st !== 'walk')return null;
    var next=null;
    for(var ic of icicles){
      var dx=ic.x-pg.x;
      if(ic.st==='gone'||dx < -15||dx>5*SPEED||ic.x-cam>W-65)continue;
      if(!next||ic.x<next.x)next=ic;
    }
    return next;
  }
  function roofGuide(ic) {
    var x=ic.x-cam, y=Math.max(162,ic.p.y-132);
    var from=ic.st==='fall'?ic.y+46:72;
    var shield=lineHit(ic.x,from,ic.p.y-65);
    if(!ic.warned){
      ic.warned=true;
      g.log('icicle_warning',{x:Math.round(ic.x),t:+el.toFixed(2)});
    }
    if(shield!=null)return true;
    if(from>y+6)return false;
    c.save();
    c.lineCap='round';
    c.strokeStyle='#ffda9b';c.lineWidth=2;c.setLineDash([4,7]);
    c.beginPath();c.moveTo(x,from+3);c.lineTo(x,y-14);c.stroke();c.setLineDash([]);
    c.lineWidth=3;c.beginPath();c.moveTo(x-7,y-23);c.lineTo(x,y-15);c.lineTo(x+7,y-23);c.stroke();
    c.beginPath();c.moveTo(x-57,y);c.lineTo(x+57,y);
    c.strokeStyle='#471b22';c.lineWidth=9;c.stroke();
    c.setLineDash([9,8]);c.strokeStyle='#ffbe61';c.lineWidth=5;c.stroke();c.setLineDash([]);
    for(var edge of [-57,57]){
      c.fillStyle='#ffc265';ell(x+edge,y,6,6);c.strokeStyle='#693625';c.lineWidth=2;c.stroke();
    }
    var u=cl((el%1.65)/1.15,0,1);
    c.fillStyle='#fff4';ell(x-57+u*114,y,13,13);
    c.fillStyle='white';ell(x-57+u*114,y,5,5);
    c.restore();
    return false;
  }
  function drawHint() {
    if (over) return;
    c.save(); c.textAlign = 'center'; c.textBaseline = 'middle';
    var guide = LV === 1 && !firstStroke && pg.x < gaps[0].x;
    var stuck = pg.stuck > .85 && pg.st === 'walk' && pg.hold <= 0;
    function tip(text, y) {
      c.font = '650 20px ' + FONT;
      var w = c.measureText(text).width + 44;
      rrect((W - w) / 2, y - 20, w, 40, 20);
      c.fillStyle = 'rgba(15,23,55,.83)'; c.fill();
      c.fillStyle = '#fff'; c.fillText(text, W / 2, y);
    }
    var ice=approachingIce(), covered=ice && roofGuide(ice);
    if(ice && !covered && !eraser) {
      tip(T('小心落冰！沿橙色虚线横画一笔挡住冰锥','Falling ice! Draw across the orange line to block it.'),105);
    } else if (el<iceUntil) {
      tip(iceNotice,105);
    } else if (eraser) {
      tip(T('正在擦除 · 再点橡皮或按 E 切回画笔', 'Eraser on · Tap the eraser or press E to draw again'), 105);
    } else if (covered) {
      tip(T('挡冰线已架好，继续向前铺路','Roof in place. Keep drawing the path.'),105);
    } else if (stuck) {
      tip(T('卡住了？用橡皮擦掉陡坡，从脚边补一条缓坡', 'Stuck? Erase the steep stroke and draw a gentler ramp from the feet.'), 105);
    } else if (!started && !firstStroke) {
      var count = Math.max(1, Math.ceil(startDelay - el));
      tip((guide ? T('按住鼠标，沿虚线画桥', 'Drag along the dotted path') : T('按住鼠标，连接两岸', 'Drag to bridge the gap')) +
        T('   ·   还有 ' + count + ' 秒出发', '   ·   Starts in ' + count + 's'), 105);
    } else if (guide) {
      tip(T('从左边的圆点起笔，画到右边雪面', 'Drag from the left dot to the snow on the right'), 105);
    }
    if (guide && !eraser) {
      // A playable arch over the actual first gap. The penguin's centre is
      // above the stroke, so the path runs just below the fish.
      var gap = gaps[0], lift = 58 + Math.abs(gap.y1 - gap.y2) / 2;
      function at(u) {
        return [gap.x - 60 - cam + u * (gap.w + 120),
          lerp(gap.y1, gap.y2, u) - lift * Math.sin(Math.PI * u)];
      }
      c.lineCap = 'round'; c.setLineDash([6, 9]); c.beginPath();
      for (var i = 0; i <= 60; i++) c.lineTo(...at(i / 60));
      c.strokeStyle = '#21315a'; c.lineWidth = 6; c.stroke();
      c.strokeStyle = '#8effe5'; c.lineWidth = 3; c.stroke(); c.setLineDash([]);
      for (var edge of [0, 1]) {
        c.fillStyle = '#66ffce'; ell(...at(edge), 7, 7);
        c.strokeStyle = '#193555'; c.lineWidth = 2; c.stroke();
      }
      if (!cur) {
        var pos = at(Math.min(1, (el % 2.6) / 2));
        c.fillStyle = '#7dffda77'; ell(...pos, 15, 15);
        c.fillStyle = '#fff'; ell(...pos, 6, 6);
      }
    }
    c.restore();
  }
  function draw(t) {
    c.drawImage(sky, 0, 0);
    c.save(); c.globalCompositeOperation = 'lighter';
    for (var r = 0; r < 2; r++) {
      c.strokeStyle = r ? 'rgba(120,255,200,0.10)' : 'rgba(110,220,255,0.12)'; c.lineWidth = r ? 26 : 40; c.beginPath();
      for (var ax = -20; ax <= W + 20; ax += 25) { var ay = 70 + r * 40 + Math.sin(ax * 0.006 + t * 0.25 + r * 2) * 26 + Math.sin(ax * 0.017 - t * 0.4) * 8; ax < 0 ? c.moveTo(ax, ay) : c.lineTo(ax, ay); }
      c.stroke();
    }
    c.restore();
    layers.forEach(function (L) { c.drawImage(L.c, -cam * L.f, 0); });
    var gg = c.createLinearGradient(0, WATER, 0, H); gg.addColorStop(0, '#5c8fc4'); gg.addColorStop(0.15, '#2d5e93'); gg.addColorStop(1, '#0e2347');
    c.fillStyle = gg; c.fillRect(0, WATER, W, H - WATER);
    gg = c.createLinearGradient(640, 0, 800, 0); gg.addColorStop(0, 'rgba(255,190,140,0)'); gg.addColorStop(0.5, 'rgba(255,200,150,0.35)'); gg.addColorStop(1, 'rgba(255,190,140,0)');
    c.fillStyle = gg; for (var n = 0; n < 7; n++) c.fillRect(650 + Math.sin(t * 1.3 + n) * 12 + n * 3, WATER + 6 + n * 8, 110 - n * 10, 3);
    c.fillStyle = 'rgba(255,255,255,0.22)';
    for (n = 0; n < 26; n++) { var sx = (((n * 211 - cam + t * 14 * (1 + n % 3)) % 1100) + 1100) % 1100 - 50; c.fillRect(sx, WATER + 4 + (n % 6) * 9, 18 + (n % 4) * 8, 1.5); }
    movers.forEach(drawMover);
    plats.forEach(drawPlat);
    c.fillStyle = 'rgba(30,70,120,0.38)'; c.fillRect(0, WATER + 3, W, H - WATER);
    c.fillStyle = 'rgba(200,235,255,0.5)'; c.fillRect(0, WATER + 2, W, 1.5);
    drawIgloo(t);
    strokeList().forEach(function (st) { drawStroke(st, st === cur); });
    fish.forEach(function (f) { drawFish(f, t); });
    icicles.forEach(function (ic) { drawIcicle(ic, t); });
    if (pg.st !== 'fall' && !(pg.st === 'dead')) {
      var x = pg.x - cam, grounded = pg.gt > 0, sp = Math.hypot(pg.vx, pg.vy);
      if (grounded) { c.fillStyle = 'rgba(20,30,80,0.22)'; ell(x, pg.y + PR - 1, 15, 3.5); }
      var mode = pg.st === 'stun' ? 'stun' : pg.st === 'win' ? 'happy' : !started || pg.hold > 0 ? 'idle' : grounded ? (sp > SPEED * 1.9 ? 'slide' : 'walk') : 'air';
      peng(x, pg.y, 1, 1, mode, mode === 'idle' ? t * 2 : pg.ph, pg.ang, pg.blink);
      if (pg.stuck > 1.2 && !over) { var by = pg.y - 46 + Math.sin(t * 4) * 2; c.fillStyle = 'rgba(255,255,255,0.92)'; c.beginPath(); c.arc(x + 10, by, 13, 0, PI2); c.fill(); c.fillStyle = '#3a3f7a'; c.font = '800 18px ' + FONT; c.textAlign = 'center'; c.textBaseline = 'middle'; c.fillText('?', x + 10, by + 1); }
    }
    parts.forEach(function (p) {
      var a = p.l / p.ml, x = p.x - cam; c.globalAlpha = Math.min(1, a * 1.5);
      if (p.k === 'ring') { c.strokeStyle = '#fff'; c.lineWidth = 2; c.beginPath(); c.ellipse(x, p.y, p.r + (1 - a) * 50, (p.r + (1 - a) * 50) * 0.25, 0, 0, PI2); c.stroke(); }
      else if (p.k === 'spark') { c.fillStyle = p.col; star(x, p.y, p.r * 1.6, p.l * 6); }
      else if (p.k === 'shard') { c.fillStyle = p.col; c.save(); c.translate(x, p.y); c.rotate(p.l * 9); c.fillRect(-p.r, -p.r * 0.4, p.r * 2, p.r * 0.8); c.restore(); }
      else { c.fillStyle = p.col; c.beginPath(); c.arc(x, p.y, p.r, 0, PI2); c.fill(); }
    });
    c.globalAlpha = 1;
    c.fillStyle = 'rgba(255,255,255,0.85)';
    flakes.forEach(function (f) { c.globalAlpha = 0.35 + f.r * 0.2; c.beginPath(); c.arc(f.x, f.y, f.r, 0, PI2); c.fill(); });
    c.globalAlpha = 1;
    drawHUD(t); drawHint();
    if (over) {
      var a = Math.min(1, endT * 2);
      c.fillStyle = 'rgba(20,10,50,' + 0.35 * a + ')'; c.fillRect(0, 0, W, H);
      c.save(); c.globalAlpha = a; c.translate(W / 2, H / 2 - 40); var sc = 0.7 + 0.3 * Math.min(1, endT * 3) + (endWin ? Math.sin(t * 5) * 0.02 : 0); c.scale(sc, sc);
      c.font = '900 64px ' + FONT; c.textAlign = 'center'; c.textBaseline = 'middle';
      var msg = endWin ? T('到家啦！', 'Home safe!') : endWhy === 'time' ? T('时间到', 'Time up') : T('扑通……', 'Splash...');
      c.fillStyle = 'rgba(40,10,70,0.5)'; c.fillText(msg, 3, 4); c.fillStyle = endWin ? '#fff3c4' : '#ffffff'; c.fillText(msg, 0, 0); c.restore();
      if (endWin && endT < 2.2 && rnd() < 0.6) pt(cam + rnd() * W, -10, rr(-40, 40), rr(60, 160), 2.5, rr(2, 4), ['#ffd76a', '#ff9ab5', '#9ff0ff', '#ffffff'][rnd() * 4 | 0], 40, 'spark');
    }
  }

  g.frame(function (now) {
    var dt = last ? Math.min(0.05, (now - last) / 1000) : 1 / 60; last = now;
    update(dt); draw(now / 1000);
  });
});
