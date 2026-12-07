/* 指标学习页面的共用代码：配置、示意数据、与 engine/analysis.py 对齐的计算、绘图工具。
   Fourier 在页面加载前注入 window.FOURIER = {ui, params}，内容取自当前工作区的 tamon.toml。 */
const FX = (() => {
  const F = window.FOURIER || {};
  const DEF = {
    stage: {ma_weeks: 30, short_weeks: 10, long_weeks: 40, slope_lookback: 4, slope_flat_pct: 0.15, confirm_weeks: 2, base_min_weeks: 13, rs_ma_weeks: 52, rs_min_weeks: 26, rs_change_weeks: 13, breakout_vol_ratio: 2.0, volume_weeks: 10, event_weeks: 4},
    trend: {fast: 50, mid: 150, slow: 200, rising_days: 21, year: 252, low_multiple: 1.3, high_multiple: 0.75, neutral_score: 6},
    avwap: {year: 252, test_pct: 1.0, event_days: 5},
    profile: {window: 252, bins: 60, value_area: 0.7, nodes: 3},
    chan: {bi_strict: true, bs_type: '1,1p,2,2s,3a,3b', divergence_rate: 1.0, macd_algo: 'full_area', daily_window: 1000, recent_daily: 10, recent_weekly: 3},
    levels: {merge_pct: 1.0, nearby: 2},
    playbook: {template_min: 7, risk_max_pct: 8.0, extended_pct: 20.0, template_weak: 6, warn_many: 3},
  };
  const P = {};
  for (const k in DEF) P[k] = Object.assign({}, DEF[k], (F.params || {})[k] || {});
  const UI = Object.assign({
    up_color: '#1a9a5b', down_color: '#d23f31', red_up: false, accent: '#495AA6', positive: '#395988', neutral: '#687785',
    caution: '#A8580A', negative: '#9A3B5C', ink: '#383838', background: '#F4F4F5', theme: 'light',
    method_colors: {summary: '#2F6FDB', stage: '#6E56CF', trend_template: '#2F9E5E', avwap: '#E2711D', volume_profile: '#1A9BA6', chan_d: '#D9467E', chan_w: '#5C6B80', levels: '#B07A1A', environment: '#5F8A2E'},
    scenario_colors: {entry: '#2F9E5E', add: '#2F6FDB', reduce: '#E2711D', pass: '#2F9E5E', fail: '#E2711D', warn: '#D64545'},
  }, F.ui || {});
  const MC = Object.assign({}, {summary: '#2F6FDB', stage: '#6E56CF', trend_template: '#2F9E5E', avwap: '#E2711D', volume_profile: '#1A9BA6', chan_d: '#D9467E', chan_w: '#5C6B80', levels: '#B07A1A', environment: '#5F8A2E'}, UI.method_colors || {});

  function theme(method) {
    const r = document.documentElement, st = r.style;
    const dark = UI.theme === 'dark';
    if (dark) r.dataset.theme = 'dark';
    const up = UI.red_up ? UI.down_color : UI.up_color, dn = UI.red_up ? UI.up_color : UI.down_color;
    const set = {'--up': up, '--dn': dn, '--acc': UI.accent, '--pos': UI.positive, '--neu': UI.neutral, '--cau': UI.caution, '--neg': UI.negative, '--page': MC[method] || UI.accent};
    Object.assign(set, {'--bg': UI.background, '--ink': UI.ink});
    if (dark && UI.panel) Object.assign(set, {'--card': UI.panel});
    for (const k in set) if (set[k]) st.setProperty(k, set[k]);
    for (const k in MC) st.setProperty('--m-' + k, MC[k]);
  }

  // ---------- 示意数据：一只经历完整四个阶段的股票，加一个基准指数 ----------
  function rng(seed) { let s = seed; const u = () => (s = s * 16807 % 2147483647) / 2147483647; return {u, n: () => { const a = u() || 1e-9, b = u(); return Math.sqrt(-2 * Math.log(a)) * Math.cos(2 * Math.PI * b); }}; }
  function path(kn, t) { for (let i = 1; i < kn.length; i++) if (t <= kn[i][0]) { const [a, pa] = kn[i - 1], [b, pb] = kn[i]; return Math.exp(Math.log(pa) + (Math.log(pb) - Math.log(pa)) * (t - a) / (b - a)); } return kn[kn.length - 1][1]; }
  const KN = [[0, 100], [110, 64], [150, 58], [200, 64], [250, 59], [300, 63], [328, 62], [345, 76], [420, 100], [455, 112], [490, 100], [560, 138], [610, 152], [640, 138], [670, 150], [700, 136], [715, 146], [760, 110], [800, 96]];
  const N = 800;
  const EARN = [30, 93, 156, 219, 282, 345, 408, 471, 534, 597, 660, 723, 786];
  const TIMING = ['amc', 'bmo', 'unknown'];
  const GAP = [-0.05, -0.04, 0.03, -0.03, 0.04, 0.06, 0.05, 0.04, 0.06, -0.03, -0.05, -0.06, 0.02];
  function dates() { const out = [], d = new Date(Date.UTC(2023, 0, 2)); while (out.length < N) { const w = d.getUTCDay(); if (w > 0 && w < 6) out.push(d.toISOString().slice(0, 10)); d.setUTCDate(d.getUTCDate() + 1); } return out; }
  let cached = null;
  function data() {
    if (cached) return cached;
    const D = dates(), r = rng(20261203), s = [];
    const earnings = EARN.map((a, k) => ({announce: a, timing: TIMING[k % 3], gap: GAP[k]}));
    const gapDay = {};
    earnings.forEach(e => { gapDay[e.timing === 'bmo' ? e.announce : e.announce + 1] = e.gap; if (e.timing === 'unknown') gapDay[e.announce] = e.gap / 4; });
    let c = 100;
    for (let t = 0; t < N; t++) {
      const T = path(KN, t);
      const g = gapDay[t] || 0;
      const o = c * Math.exp(0.004 * r.n() + g);
      const base = g ? o : c;
      const nc = base * Math.exp(0.12 * (Math.log(T) - Math.log(base)) * (g ? 0.3 : 1) + 0.017 * r.n());
      const h = Math.max(o, nc) * Math.exp(Math.abs(r.n()) * 0.008), l = Math.min(o, nc) * Math.exp(-Math.abs(r.n()) * 0.008);
      let v = 1e6 * Math.exp(0.35 * r.n()) * (1 + 8 * Math.abs(nc / c - 1));
      if (t >= 328 && t <= 339) v *= 1.8;
      if (t >= 340 && t <= 352) v *= 3.6;
      if (t >= 715) v *= 1.3;
      if (g) v *= 2.2;
      s.push({t: D[t], o, h, l, c: nc, v});
      c = nc;
    }
    const rb = rng(777); let b = 100; const bench = [];
    for (let t = 0; t < N; t++) { const T = path([[0, 100], [400, 128], [700, 150], [800, 138]], t); b = b * Math.exp(0.05 * (Math.log(T) - Math.log(b)) + 0.009 * rb.n()); bench.push(b); }
    const w = [];
    for (let i = 0; i + 5 <= N; i += 5) { const k = s.slice(i, i + 5); w.push({t: k[4].t, o: k[0].o, h: Math.max(...k.map(x => x.h)), l: Math.min(...k.map(x => x.l)), c: k[4].c, v: k.reduce((a, x) => a + x.v, 0), end: i + 4, start: i}); }
    cached = {D, s, bench, w, earnings, cl: s.map(x => x.c)};
    return cached;
  }

  // ---------- 与引擎一致的计算 ----------
  function sma(a, n) { const out = new Array(a.length).fill(null); let sum = 0, cnt = 0; for (let i = 0; i < a.length; i++) { const v = a[i]; if (v == null) { sum = 0; cnt = 0; continue; } sum += v; cnt++; if (cnt > n) { sum -= a[i - n]; cnt = n; } if (cnt === n) out[i] = sum / n; } return out; }
  function rollMax(a, n) { return a.map((_, i) => i < n - 1 ? null : Math.max(...a.slice(i - n + 1, i + 1))); }
  function rollMin(a, n) { return a.map((_, i) => i < n - 1 ? null : Math.min(...a.slice(i - n + 1, i + 1))); }

  /** Studies.stage (Stage.swift): weekly closes, MA slope, range breaks, confirmation, MRS, volume ratio. */
  function stage(upto, opt = {}) {
    const X = data(), p = P.stage;
    let w = X.w.filter(k => upto == null || k.end <= upto);
    if (opt.bench) w = w.map(k => { const seg = X.bench.slice(k.start, k.end + 1); return Object.assign({}, k, {o: seg[0], h: Math.max(...seg), l: Math.min(...seg), c: seg[seg.length - 1], v: 0}); });
    const c = w.map(k => k.c), ma = sma(c, p.ma_weeks), short = sma(c, p.short_weeks), long = sma(c, p.long_weeks);
    const lag = p.slope_lookback;
    const slope = ma.map((m, i) => m != null && i >= lag && ma[i - lag] != null ? (m / ma[i - lag] - 1) * 100 / lag : null);
    const rs = w.map(k => opt.bench ? 1 : k.c / X.bench[k.end]);
    const rsma = sma(rs, p.rs_ma_weeks);
    const mrs = rs.map((x, i) => rsma[i] == null ? null : (x / rsma[i] - 1) * 100);
    const vols = w.map(k => k.v), vavg = sma(vols, p.volume_weeks);
    const vr = vols.map((v, i) => i > 0 && vavg[i - 1] ? v / vavg[i - 1] : null);
    const rows = [], events = [];
    let active = 0, candidate = 0, streak = 0, duration = 0, prev = 0, recent = null, moved = false;
    const entry = {}, flat = p.slope_flat_pct;
    // Range of the current base or top before week `end`: from the decline low (1) or advance high (3).
    const box = (st, end) => {
      const start = st === 3 ? (entry[2] ?? entry[3]) : st === 1 ? (entry[4] ?? entry[1]) : null;
      if (start == null || start >= end) return null;
      let a = start;
      for (let q = start; q < end; q++) if (st === 3 ? w[q].h > w[a].h : w[q].l < w[a].l) a = q;
      const seg = w.slice(a, end);
      return {anchor: a, low: Math.min(...seg.map(k => k.l)), high: Math.max(...seg.map(k => k.h))};
    };
    for (let i = 0; i < w.length; i++) {
      const s = slope[i];
      if (s == null) { rows.push({i, active: 0, raw: null}); continue; }
      const v = c[i], avg = ma[i];
      const raw = s > flat ? (v > avg ? 2 : 3) : s < -flat ? (v < avg ? 4 : 1)
        : active === 2 && !moved ? (v > avg ? 2 : 1) : active === 4 && !moved ? (v < avg ? 4 : 3)
        : ([2, 3].includes(prev) ? 3 : 1);
      const b = box(active, i);
      let broken = 0, level = null;
      if (b && v > b.high && v > avg && s >= -flat && (active === 3 || i - b.anchor >= p.base_min_weeks)) { broken = 2; level = b.high; }
      else if (b && v < b.low && v < avg && s <= flat) { broken = 4; level = b.low; }
      const next = broken || raw;
      if (next !== candidate) { candidate = next; streak = 0; }
      streak++; prev = raw;
      if (next !== active && (broken || streak >= p.confirm_weeks)) {
        if (broken) streak = Math.max(streak, p.confirm_weeks);
        events.push({i, type: 'stage_change', label: `阶段 ${active || '—'}→${next}`, tone: next, detail: broken ? `收盘${broken === 2 ? '突破区间上沿' : '跌破区间下沿'} ${level.toFixed(2)}` : '', broken, level});
        active = next; entry[next] = i; moved = false; duration = 0;
        if (next === 3) delete entry[4];
        if (next === 1) delete entry[2];
        if (next === 2) { recent = vr[i]; if (recent >= p.breakout_vol_ratio) events.push({i, type: 'breakout', label: '放量突破', detail: recent.toFixed(2) + ' 倍'}); }
      }
      if ((active === 2 && s > flat) || (active === 4 && s < -flat)) moved = true;
      if (active) duration++;
      const r = box(active, i + 1);
      rows.push({i, raw, active, candidate, streak, duration, slope: s, ma: avg, above: v > avg, vr: vr[i], mrs: mrs[i], recent, broken, range: r});
    }
    const span = Math.max(1, p.rs_ma_weeks - 1);
    for (let i = 1; i < w.length; i++) {
      if (mrs[i] != null && mrs[i - 1] != null) {
        if (mrs[i] > 0 && mrs[i - 1] <= 0) events.push({i, type: 'mrs_up', label: 'MRS 上穿 0'});
        if (mrs[i] < 0 && mrs[i - 1] >= 0) events.push({i, type: 'mrs_down', label: 'MRS 下穿 0'});
      }
      if (i > span) { const hi = Math.max(...rs.slice(i - span, i)); if (rs[i] > hi) events.push({i, type: 'rs_high', label: 'RS 创窗口新高'}); }
    }
    return {w, c, ma, short, long, slope, rs, rsma, mrs, vr, rows, events};
  }

  /** Daily Mansfield RS used by trend rule 8 (engine/studies.py). */
  function dailyMRS() {
    const X = data(), n = P.stage.rs_ma_weeks;
    const ratio = X.s.map((k, i) => k.c / X.bench[i]);
    const wk = X.w.map(k => ratio[k.end]);
    return ratio.map((r, i) => { const j = Math.floor(i / 5); if (j < n - 1) return null; let sum = 0; for (let q = j - n + 1; q < j; q++) sum += wk[q]; return (r / ((sum + r) / n) - 1) * 100; });
  }

  let trendCache = null;
  /** engine/analysis.py trend(): eight rules, evaluated every day. */
  function trend() {
    if (trendCache) return trendCache;
    const X = data(), p = P.trend, c = X.cl;
    const a = sma(c, p.fast), b = sma(c, p.mid), z = sma(c, p.slow);
    const lo = rollMin(X.s.map(k => k.l), p.year), hi = rollMax(X.s.map(k => k.h), p.year);
    const m = dailyMRS();
    const rule = (i) => {
      const prior = i >= p.rising_days ? z[i - p.rising_days] : null;
      const mx = b[i] != null && z[i] != null ? Math.max(b[i], z[i]) : null;
      const r = [
        [`收盘高于 SMA${p.mid} 与 SMA${p.slow}`, c[i], mx, '>'],
        [`SMA${p.mid} 高于 SMA${p.slow}`, b[i], z[i], '>'],
        [`SMA${p.slow} 较前月上行`, z[i], prior, '>'],
        [`SMA${p.fast} 高于两条长均线`, a[i], mx, '>'],
        [`收盘高于 SMA${p.fast}`, c[i], a[i], '>'],
        ['收盘较年内低点抬升', c[i], lo[i] == null ? null : lo[i] * p.low_multiple, '≥'],
        ['收盘接近年内高点', c[i], hi[i] == null ? null : hi[i] * p.high_multiple, '≥'],
        ['Mansfield RS 为正', m[i], m[i] == null ? null : 0, '>'],
      ];
      return r.map(([name, x, y, op]) => ({name, x, y, op, ok: x == null || y == null ? null : op === '≥' ? x >= y : x > y}));
    };
    const rules = c.map((_, i) => rule(i));
    const score = rules.map(r => r.filter(q => q.ok).length);
    const events = [];
    for (let i = 1; i < c.length; i++) {
      if (score[i] === 8 && score[i - 1] < 8) events.push({i, label: '模板成立', tone: 'pos'});
      if (score[i] <= p.neutral_score && score[i - 1] === 8) events.push({i, label: '模板破坏', tone: 'neg'});
    }
    trendCache = {a, b, z, lo, hi, m, rules, score, events};
    return trendCache;
  }
  function trendTone(rules, n) { const p = P.trend; if (rules[0].ok === false) return ['negative', 'neg']; if (n === 8) return ['positive', 'pos']; if (n >= p.neutral_score) return ['neutral', 'neu']; return ['caution', 'cau']; }

  /** Anchored VWAP from index a to index e, with the volume-weighted standard deviation. */
  function avwap(a, e) {
    const s = data().s; let pv = 0, v = 0, p2 = 0; const m = [], sd = [];
    for (let i = a; i <= e; i++) { const k = s[i], tp = (k.h + k.l + k.c) / 3; pv += tp * k.v; p2 += tp * tp * k.v; v += k.v; const mm = pv / v; m.push(mm); sd.push(Math.sqrt(Math.max(0, p2 / v - mm * mm))); }
    return {m, sd};
  }
  /** engine/analysis.py reaction(): which session starts an earnings anchor. */
  function reaction(e, upto) {
    const s = data().s, i = e.announce;
    if (e.timing === 'amc') return i + 1 <= upto ? {day: i + 1, why: '盘后公告后的首个交易日'} : null;
    if (e.timing === 'bmo') return i <= upto ? {day: i, why: '盘前公告后的首个交易日'} : null;
    if (i + 1 > upto) return null;
    const g0 = Math.abs(s[i].o / s[i - 1].c - 1), g1 = Math.abs(s[i + 1].o / s[i].c - 1);
    return {day: g1 > g0 ? i + 1 : i, why: `公告日与次日绝对跳空 ${(g0 * 100).toFixed(2)}% / ${(g1 * 100).toFixed(2)}%，取较大者`, g0, g1};
  }
  /** Anchors the engine draws for a decision date: two earnings, 52-week high/low, year start. */
  function anchors(upto) {
    const X = data(), s = X.s, p = P.avwap, out = [];
    const seen = new Set();
    for (const e of X.earnings.slice().reverse()) {
      if (e.announce > upto) continue;
      const r = reaction(e, upto); if (!r || seen.has(r.day)) continue;
      out.push({k: seen.size ? 'prev' : 'earn', name: seen.size ? '上次财报' : '最近财报', i: r.day, why: r.why, e});
      seen.add(r.day); if (seen.size === 2) break;
    }
    const st = Math.max(0, upto - p.year + 1); let hi = st, lo = st;
    for (let i = st; i <= upto; i++) { if (s[i].h > s[hi].h) hi = i; if (s[i].l < s[lo].l) lo = i; }
    out.push({k: 'high', name: '52 周高点', i: hi}, {k: 'low', name: '52 周低点', i: lo});
    const yr = s[upto].t.slice(0, 4); let y0 = upto; while (y0 > 0 && s[y0 - 1].t.slice(0, 4) === yr) y0--;
    out.push({k: 'year', name: '年初', i: y0});
    return out;
  }

  /** engine/analysis.py profile(): overlap allocation, POC, value area, HVN / LVN. */
  function profile(end, start, opt = {}) {
    const p = Object.assign({}, P.profile, opt), s = data().s;
    const y = s.slice(start, end + 1);
    const low = Math.min(...y.map(k => k.l)), high = Math.max(...y.map(k => k.h)), n = p.bins;
    const edges = Array.from({length: n + 1}, (_, i) => low + (high - low) * i / n);
    const v = new Array(n).fill(0);
    for (const k of y) {
      if (k.h === k.l) { let j = edges.findIndex((e, q) => q < n && k.h < edges[q + 1]); v[j < 0 ? n - 1 : j] += k.v; continue; }
      for (let j = 0; j < n; j++) v[j] += Math.max(0, Math.min(k.h, edges[j + 1]) - Math.max(k.l, edges[j])) / (k.h - k.l) * k.v;
    }
    const tot = v.reduce((a, b) => a + b, 0);
    let poc = 0; v.forEach((x, i) => { if (x > v[poc]) poc = i; });
    let a = poc, b = poc, acc = v[poc]; const steps = [[a, b, acc / tot]];
    while (acc < tot * p.value_area && (a || b < n - 1)) {
      if (b < n - 1 && (!a || v[b + 1] > v[a - 1])) { b++; acc += v[b]; } else { a--; acc += v[a]; }
      steps.push([a, b, acc / tot]);
    }
    const ctr = i => (edges[i] + edges[i + 1]) / 2;
    const nodes = (hiNode) => { const c = []; for (let i = 0; i < n; i++) { const L = i === 0 || (hiNode ? v[i] >= v[i - 1] : v[i] <= v[i - 1]); const R = i === n - 1 || (hiNode ? v[i] > v[i + 1] : v[i] < v[i + 1]); if (L && R) c.push(i); } c.sort((x, z) => hiNode ? v[z] - v[x] : v[x] - v[z]); return c.slice(0, p.nodes); };
    const close = y[y.length - 1].c, val = edges[a], vah = edges[b + 1];
    return {start, end, low, high, edges, v, tot, poc, a, b, steps, pocP: ctr(poc), val, vah, hvn: nodes(true).map(ctr), lvn: nodes(false).map(ctr), close, where: close > vah ? '上方' : close < val ? '下方' : '内部', ctr};
  }

  /** engine/studies.py levels: merge sorted levels within merge_pct on the same side of the close. */
  function ladder(items, close) {
    const p = P.levels, groups = [];
    for (const v of items.filter(x => x.price != null && isFinite(x.price)).sort((x, y) => x.price - y.price)) {
      const g = groups[groups.length - 1];
      if (g && (v.price / g[0].price - 1) * 100 < p.merge_pct && (v.price >= close) === (g[0].price >= close)) g.push(v); else groups.push([v]);
    }
    return groups.map(g => { const price = g.map(z => z.price).reduce((x, y) => Math.abs(y - close) < Math.abs(x - close) ? y : x); return {price, members: g, distance: (price / close - 1) * 100, kind: price < close ? 'support' : 'resistance'}; });
  }

  /** Every level the methods report on a decision date, as engine/studies.py collects them (except chan). */
  function levelsAt(d, src = {stage: true, trend: true, avwap: true, profile: true}) {
    const X = data(), S = stage(d), T = trend(), last = S.rows[S.rows.length - 1], ps = P.stage, pt = P.trend;
    const items = [], add = (label, price, source) => items.push({label, price, source});
    if (src.stage) { add(`MA${ps.ma_weeks} 周`, S.ma[S.ma.length - 1], 'stage'); add(`MA${ps.short_weeks} 周`, S.short[S.short.length - 1], 'stage'); }
    if (src.trend) { add(`SMA${pt.fast}`, T.a[d], 'trend_template'); add(`SMA${pt.slow}`, T.z[d], 'trend_template'); add('52 周高点', T.hi[d], 'trend_template'); add('52 周低点', T.lo[d], 'trend_template'); }
    const A = anchors(d), av = {};
    for (const a of A) { const m = avwap(a.i, d).m; av[a.k] = {name: a.name, i: a.i, value: m[m.length - 1], curve: m}; if (src.avwap) add(a.name + ' AVWAP', m[m.length - 1], 'avwap'); }
    const pr = profile(d, Math.max(0, d - P.profile.window + 1));
    if (src.profile) { add('POC', pr.pocP, 'volume_profile'); add('VAH', pr.vah, 'volume_profile'); add('VAL', pr.val, 'volume_profile'); pr.hvn.forEach((v, k) => add('HVN' + (k + 1), v, 'volume_profile')); }
    const close = X.cl[d], groups = ladder(items, close);
    return {d, close, items, groups, stage: S, last, trend: T, anchors: A, av, profile: pr, below: groups.filter(g => g.price < close).reverse(), above: groups.filter(g => g.price > close)};
  }

  // ---------- 绘图工具 ----------
  const $ = id => document.getElementById(id);
  const f1 = v => v == null || !isFinite(v) ? '—' : v.toFixed(1), f2 = v => v == null || !isFinite(v) ? '—' : v.toFixed(2);
  const pct = v => v == null || !isFinite(v) ? '—' : (v >= 0 ? '+' : '') + v.toFixed(1) + '%';
  const sc = (a, b, r0, r1) => v => r0 + (v - a) / (b - a) * (r1 - r0);
  function ticks(lo, hi, n) { const raw = (hi - lo) / n, p = Math.pow(10, Math.floor(Math.log10(raw))), m = raw / p, st = (m < 1.5 ? 1 : m < 3.5 ? 2 : m < 7.5 ? 5 : 10) * p; const out = []; for (let v = Math.ceil(lo / st) * st; v <= hi + 1e-9; v += st) out.push(+v.toFixed(6)); return out; }
  function yax(y, lo, hi, x, n) { return ticks(lo, hi, n || 4).map(v => `<line x1="0" x2="${x}" y1="${y(v)}" y2="${y(v)}" stroke="var(--rule)"/><text x="${x + 6}" y="${y(v) + 4}">${+v.toFixed(2)}</text>`).join(''); }
  function candles(arr, i0, i1, x, y, cw) { let s = ''; for (let i = i0; i <= i1; i++) { const k = arr[i]; if (!k) continue; const col = k.c >= k.o ? 'var(--up)' : 'var(--dn)'; const t = y(Math.max(k.o, k.c)), b = y(Math.min(k.o, k.c)); s += `<line x1="${x(i)}" x2="${x(i)}" y1="${y(k.h)}" y2="${y(k.l)}" stroke="${col}"/><rect x="${x(i) - cw / 2}" y="${t}" width="${cw}" height="${Math.max(1, b - t)}" fill="${col}"/>`; } return s; }
  function line(vals, i0, i1, x, y, off = 0) { let d = '', pen = false; for (let i = i0; i <= i1; i++) { const v = vals[i - off]; if (v == null || !isFinite(v)) { pen = false; continue; } d += (pen ? 'L' : 'M') + x(i).toFixed(1) + ' ' + y(v).toFixed(1); pen = true; } return d; }
  /** Redraws an svg at its real pixel size whenever its box changes. */
  const draws = [];
  const observer = new ResizeObserver(es => { for (const e of es) { const d = draws.find(q => q.el === e.target); if (d) d.fn(); } });
  function canvas(id, fn) { const el = $(id); const run = () => { const W = el.clientWidth, H = el.clientHeight; if (W && H) el.innerHTML = fn(W, H) || ''; }; draws.push({el, fn: run}); observer.observe(el); run(); return run; }
  function params(section, rows) { return `<div class="scroll"><table><thead><tr><th>tamon.toml [${section}]</th><th>当前值</th><th>作用</th></tr></thead><tbody>${rows.map(([k, d]) => `<tr><td><code>${k}</code></td><td class="n">${P[section][k]}</td><td>${d}</td></tr>`).join('')}</tbody></table></div>`; }
  function esc(s) { return String(s).replace(/[&<>"']/g, c => ({'&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'}[c])); }
  const LESSONS = [['stage', '阶段与相对强度'], ['trend_template', '趋势模板'], ['avwap', '锚定 VWAP'], ['volume_profile', '成交量分布'], ['chan', '缠论'], ['levels', '关键价位梯'], ['playbook', '组合使用：场景要点']];
  /** Header crumb and the previous / next links (fourier://<key> is handled by the app). */
  function chrome(key) {
    const k = LESSONS.findIndex(x => x[0] === key);
    const c = document.querySelector('.crumb'); if (c) c.innerHTML = `<i></i>指标学习 · 第 ${k + 1} 篇，共 ${LESSONS.length} 篇`;
    const n = $('next'); if (!n) return;
    const prev = LESSONS[k - 1], next = LESSONS[k + 1];
    n.innerHTML = `<span>${prev ? `<a href="fourier://${prev[0]}">← ${prev[1]}</a>` : ''}</span><span>${next ? `<a href="fourier://${next[0]}">${next[1]} →</a>` : ''}</span>`;
  }
  return {LESSONS, chrome, levelsAt, P, UI, MC, theme, data, sma, stage, trend, trendTone, avwap, reaction, anchors, profile, ladder, dailyMRS, rng, $, f1, f2, pct, sc, ticks, yax, candles, line, canvas, params, esc};
})();
