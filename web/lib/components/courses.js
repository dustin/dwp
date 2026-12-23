// Course times (dwp #138, #147) as the web shows them: a course is a start
// beach's start line to an end beach's finish line, timed by publish
// (runs.csv course_sec). Each course's best, median and runs come from the
// rider's runs list. The axis and trend-line rules match the apps'
// Course.axis / Course.rollingMedian (apps/apple DwpFeed Courses.swift,
// apps/android shared Courses.kt), so a graph reads the same everywhere.
//
// Free of npm imports so it runs under plain node (tests/courses-test.mjs);
// courseGraph takes Plot from the page.

/** The middle value (the mean of the middle two); 0 for none. */
export function median(xs) {
  const s = [...xs].sort((a, b) => a - b);
  if (!s.length) return 0;
  const m = s.length >> 1;
  return s.length % 2 ? s[m] : (s[m - 1] + s[m]) / 2;
}

const timed = r => r.course_sec != null && !isNaN(r.course_sec);
export const courseName = (start, end) => `${start} → ${end}`;

/** Every course with a timed run, most ridden first: {start, end, name,
 *  runs (fastest first), byDate (oldest first), best, median, last}. */
export function courses(runs) {
  const by = new Map();
  for (const r of runs.filter(timed)) {
    const k = courseName(r.start_beach, r.end_beach);
    if (!by.has(k)) by.set(k, {start: r.start_beach, end: r.end_beach, name: k, runs: []});
    by.get(k).runs.push(r);
  }
  return [...by.values()].map(c => {
    c.runs.sort((a, b) => a.course_sec - b.course_sec || a.ts - b.ts);
    c.byDate = [...c.runs].sort((a, b) => a.ts - b.ts);
    c.best = c.runs[0].course_sec;
    c.median = median(c.runs.map(r => r.course_sec));
    c.last = c.byDate[c.byDate.length - 1].ts;
    return c;
  }).sort((a, b) => b.runs.length - a.runs.length || b.last - a.last);
}

/** The course a run was timed on, from courses(runs); null for none. */
export const courseOf = (list, run) =>
  timed(run) ? list.find(c => c.start === run.start_beach && c.end === run.end_beach) ?? null : null;

/** The ids of the runs that were the best on their course when ridden
 *  (the first one on a course counts): what gets the 🏆 in the apps. */
export function bestsWhenRidden(runs) {
  const fastest = new Map(), out = new Set();
  for (const r of runs.filter(timed).sort((a, b) => a.ts - b.ts)) {
    const k = courseName(r.start_beach, r.end_beach);
    if (r.course_sec < (fastest.get(k) ?? Infinity)) {
      fastest.set(k, r.course_sec);
      out.add(r.id);
    }
  }
  return out;
}

/** The course page's address. */
export const courseHref = c =>
  `course.html?${new URLSearchParams({start: c.start, end: c.end})}`;

/** The graph's time axis in seconds: whole steps (10 min; 5 or 1 for short
 *  courses) from just under the best to as far above the median as the best
 *  is below it, so a few very slow runs don't squash the rest. Slower runs
 *  sit on its top edge. */
export function courseAxis(best, med) {
  const step = best >= 1200 ? 600 : best >= 300 ? 300 : 60;
  const lo = Math.floor(best / step) * step;
  const hi = Math.max(lo + step, Math.ceil((2 * med - lo) / step) * step);
  return {lo, hi, step};
}

/** Oldest first, each run with the median of its last 15 (it and the 14
 *  before it): the trend line. Starts at the 8th run. */
export function rollingMedian(byDate) {
  const rs = byDate.filter(timed);
  if (rs.length < 8) return [];
  return rs.slice(7).map((run, j) => {
    const i = j + 7;
    return {run, sec: median(rs.slice(Math.max(0, i - 14), i + 1).map(r => r.course_sec))};
  });
}

/** How a run did against its course: rank (1 = fastest) of n, and how far
 *  off the best and median (seconds, negative = faster). */
export function standing(course, run) {
  return {
    rank: course.runs.filter(r => r.course_sec < run.course_sec).length + 1,
    n: course.runs.length,
    vsBest: run.course_sec - course.best,
    vsMedian: run.course_sec - course.median,
  };
}

/** A course time as a clock: 34:52, or 1:02:03. */
export function clock(sec) {
  const s = Math.round(sec), h = Math.floor(s / 3600), m = Math.floor(s % 3600 / 60), x = s % 60;
  const pad = v => String(v).padStart(2, '0');
  return h ? `${h}:${pad(m)}:${pad(x)}` : `${m}:${pad(x)}`;
}

/** A difference in course time: +1:55, −7:47. */
export const diff = sec => `${sec < 0 ? '−' : '+'}${clock(Math.abs(sec))}`;

/** One or more riders' times on a course, as on the apps: a dot per run by
 *  date, lower is faster, runs slower than the axis top as ▲ on its edge, the
 *  rolling median as a line, the best ringed. series: [{name, course, color,
 *  line, ring, href(run)}]. One series gets the apps' green and orange.
 *  Hovering a dot shows the run; clicking it opens series.href(run). */
export function courseGraph(Plot, series, {width, height = 300, date = d => d.toISOString().slice(0, 10)} = {}) {
  const one = series.length === 1;
  const ax = courseAxis(Math.min(...series.map(s => s.course.best)), Math.min(...series.map(s => s.course.median)));
  const dots = series.flatMap(s => s.course.byDate.map(r => ({
    s, run: r, ts: r.ts, y: Math.min(r.course_sec, ax.hi), over: r.course_sec > ax.hi,
    best: r === s.course.runs[0],
  })));
  // Constant colors per series (the apps' green and orange for one rider).
  const look = s => one ? {dot: '#34c759', line: '#1c7c3a', ring: '#f08a24', alpha: 0.55}
                        : {dot: s.color, line: s.line ?? s.color, ring: s.ring ?? s.line ?? s.color, alpha: 0.3};
  const tipText = d => [
    `${one ? '' : `${d.s.name} · `}${date(d.ts)} · ${clock(d.run.course_sec)}`,
    `#${standing(d.s.course, d.run).rank} of ${d.s.course.runs.length}${d.best ? ' · best' : ` · ${diff(d.run.course_sec - d.s.course.best)} vs best`}`,
    d.run.foil || d.run.board || '',
  ].filter(Boolean).join('\n');
  const plot = Plot.plot({
    width, height, marginLeft: 40, marginRight: 12,
    x: {type: 'time', label: null},
    y: {domain: [ax.lo, ax.hi], ticks: Array.from({length: (ax.hi - ax.lo) / ax.step + 1}, (_, i) => ax.lo + i * ax.step),
        tickFormat: s => `${s / 60}′`, grid: true, label: null},
    marks: [
      ...series.flatMap(s => {
        const c = look(s), mine = dots.filter(d => d.s === s);
        return [
          Plot.dot(mine.filter(d => !d.over && !d.best), {x: 'ts', y: 'y', r: 3.5, fill: c.dot, fillOpacity: c.alpha}),
          Plot.dot(mine.filter(d => d.over), {x: 'ts', y: 'y', r: 4, symbol: 'triangle', fill: c.dot, fillOpacity: c.alpha + 0.05, dy: 4}),
          Plot.line(rollingMedian(s.course.byDate), {x: d => d.run.ts, y: d => Math.min(d.sec, ax.hi), stroke: c.line, strokeWidth: 2.2}),
        ];
      }),
      // Bests last, so they sit on top of everyone's dots.
      ...series.flatMap(s => {
        const c = look(s), best = dots.filter(d => d.s === s && d.best);
        return [
          Plot.dot(best, {x: 'ts', y: 'y', r: 7, stroke: c.ring, strokeWidth: 2}),
          Plot.dot(best, {x: 'ts', y: 'y', r: 4.5, fill: c.ring}),
        ];
      }),
      Plot.tip(dots, Plot.pointer({x: 'ts', y: 'y', title: tipText, maxRadius: 20})),
    ],
  });
  // The pointer's datum is the plot's value: a click opens that run.
  plot.style.cursor = 'pointer';
  plot.addEventListener('click', () => {
    const d = plot.value;
    if (d) location.href = d.s.href(d.run);
  });
  return plot;
}
