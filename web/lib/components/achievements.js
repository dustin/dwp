// Records and milestones: every run that beat or matched the previous best
// in some category. Shared by the achievements page and the index card.
//
// Records are per activity (dwp #122): a run is compared only with runs of
// its own activity, so a wing's top speed never beats or blocks a SUP
// foil's. Which categories a run can set follow relevance.js's groups
// (`needs` below: none = every activity). With every activity at once
// (`all`), only the activity-neutral milestones count (`all: true`).
import * as d3 from "npm:d3";
import * as fmt from "./formatters.js";
import {foilingSpeed} from "./speeds.js";
import * as hst from "./hst.js";
import {runRelevance} from "./relevance.js";
import {DEFAULT_ACTIVITY} from "./scope.js";

const km = m => `${(m / 1000).toFixed(2)} km`;
const bpm = v => `${Math.round(v)} bpm`;

// Each category: how to read it off a run, how to show it, and a score
// (higher wins) at the precision shown, so a record has to beat the old
// one by enough to see, and a tie counts as matching it.
// Runs shorter than this can't set the lightest-wind record, which a short
// paddle would otherwise win.
const fullRun = d => d.distance_km >= 10;
const days = v => `${v} day${v === 1 ? "" : "s"}`;
const years = v => `${v} year${v === 1 ? "" : "s"}`;
const shortDate = hst.timeFormat("%b %-d, %Y");
const milestones = [100, 250, 500, ...d3.range(1000, 100001, 500)];

export const categories = [
  {key: "run_dist", label: "Longest run", color: "#59a14f",
   value: d => d.distance_km, score: v => Math.round(v * 100), fmt: v => `${v.toFixed(2)} km`},
  {key: "seg_dist", needs: "foil", label: "Longest foil (distance)", color: "#4269d0",
   value: d => d.longest_segment_distance, score: v => Math.round(v / 10), fmt: km},
  {key: "seg_time", needs: "foil", label: "Longest foil (time)", color: "#6cc5b0",
   value: d => (d.longest_segment_end - d.longest_segment_start) / 1000, score: v => Math.round(v), fmt: fmt.seconds},
  {key: "foil_dist", needs: "foil", label: "Most foiling in a run", color: "#3ca951",
   value: d => d.distance_on_foil, score: v => Math.round(v / 10), fmt: km},
  {key: "avg_hr", needs: "foilDownwind", label: "Lowest avg foiling HR", color: "#ff725c",
   value: d => d.avg_foiling_hr, score: v => -Math.round(v), fmt: bpm},
  {key: "min_hr", needs: "foilDownwind", label: "Lowest min foiling HR", color: "#ff8ab7",
   value: d => d.min_foiling_hr, score: v => -Math.round(v), fmt: bpm},
  {key: "max_speed", label: "Top speed", color: "#efb118",
   value: d => d.max_speed_kmh, score: v => Math.round(v * 10), fmt: fmt.speed},
  {key: "best_1k", label: "Best km", color: "#a463f2",
   value: d => d.max_speed_1k, score: v => -Math.round(3600 / v), fmt: fmt.paceNoUnit},
  {key: "foil_speed", needs: "foil", label: "Best avg foiling speed", color: "#97bbf5",
   value: foilingSpeed,
   score: v => Math.round(v * 10), fmt: fmt.speed},
  // Per course, start beach to end beach (dwp #138, #144): from the start
  // beach's start line to the end beach's finish line.
  {key: "course", label: "Fastest course", color: "#e7ba52",
   group: d => `${d.start_beach} → ${d.end_beach}`,
   value: d => d.course_sec, score: v => -Math.round(v), fmt: fmt.seconds},
  // Mostly on foil, so a day that never got going doesn't count.
  {key: "light_wind", needs: "foilDownwind", label: "Lightest wind foiled", color: "#9498a0",
   eligible: d => fullRun(d) && d.pct_dist_on_foil >= 0.8,
   value: d => d.avg_wavg, score: v => -Math.round(v), fmt: v => `${Math.round(v)} kn`},
  // Dry as the rest of the dashboard defines it (data.js isDry).
  {key: "dry", needs: "foilDownwind", label: "Longest dry run", color: "#e45756",
   value: d => d.dry ? d.distance_km * 1000 : null, score: v => Math.round(v / 10), fmt: km},
  // Tracked per region: open-ocean runs would otherwise swamp the rest.
  {key: "max_dist", label: "Furthest from land", color: "#9c6b4e", group: d => d.region,
   value: d => d.max_distance, score: v => Math.round(v / 10), fmt: km},
  // Consecutive days with at least one downwind. With every activity at
  // once it's the streak of whatever's in scope: a downwind streak when
  // they're all downwinds, else days on the water (water_streak).
  {key: "streak", needs: "downwind", all: true, label: "Downwind streak", color: "#17becf", ties: false,
   value: (d, ctx) => ctx.streak.get(d), score: v => v, fmt: days},
  {key: "water_streak", allOnly: true, all: true, label: "Days on the water streak", color: "#17becf", ties: false,
   value: (d, ctx) => ctx.streak.get(d), score: v => v, fmt: days},
  // Consecutive days with at least one dry run (other runs that day don't
  // break it). The day's first dry run is the one that extends the streak.
  {key: "dry_streak", needs: "foilDownwind", label: "Dry run streak", color: "#b07aa1", ties: false,
   value: (d, ctx) => ctx.dryStreak.get(d), score: v => v, fmt: days},
  // Most dry runs in a calendar month, counted as of each dry run.
  {key: "dry_month", needs: "foilDownwind", label: "Driest month", color: "#d37295", ties: false,
   value: (d, ctx) => ctx.dryMonth.get(d), score: v => v,
   fmt: v => `${v} dry run${v === 1 ? "" : "s"}`},
  // Not a best, a milestone: the run that carried the odometer past it.
  // The odometer is the runs' own (ctx.km), so it's per activity.
  {key: "odometer", all: true, label: "Total distance", color: "#6b6ecf", ties: false,
   value: (d, ctx) => d3.max(milestones.filter(m => m <= ctx.km.get(d))),
   score: v => v, fmt: v => `${d3.format(",")(v)} km`},
  // The same milestones counting only distance on foil.
  {key: "foil_odometer", needs: "foil", label: "Total on foil", color: "#393b79", ties: false,
   value: (d, ctx) => d3.max(milestones.filter(m => m <= ctx.foilKm.get(d))),
   score: v => v, fmt: v => `${d3.format(",")(v)} km`},
  // Every 100 hours on the water, counting the run that got there.
  {key: "hours", all: true, label: "Total time", color: "#8c6bb1", ties: false,
   value: (d, ctx) => Math.floor(ctx.hours.get(d) / 100) * 100,
   score: v => v, fmt: v => `${d3.format(",")(v)} hours`},
  // Events rather than bests: they show as badges on the run but stay out
  // of the summaries, and never count as beaten. `note` is the hover text.
  {key: "anniversary", label: "Anniversary", color: "#f28e2b", ties: false, event: true,
   value: (d, ctx) => yearsSince(ctx.first, d.ts), score: v => v, fmt: years,
   note: (r, ctx) => `First run after ${years(r.value)} of ${r.run.downwind !== false ? "downwinding" : ctx.activityName} (since ${shortDate(ctx.first)})`},
  {key: "dry_anniversary", needs: "foilDownwind", label: "Dry anniversary", color: "#e15759", ties: false, event: true,
   value: (d, ctx) => yearsSince(ctx.firstDry, d.ts), score: v => v, fmt: years,
   note: (r, ctx) => `First run ${years(r.value)} after my first dry run (${shortDate(ctx.firstDry)})`},
  {key: "foil_dry", needs: "foilDownwind", label: "First dry run", color: "#59a14f", ties: false, event: true,
   group: d => d.foil, eligible: d => d.dry, value: () => 1, score: v => v, fmt: () => "",
   note: r => `First dry run on the ${r.group}`},
  {key: "region_dry", needs: "foilDownwind", label: "First dry run in region", color: "#4e79a7", ties: false, event: true,
   group: d => d.region, eligible: d => d.dry, value: () => 1, score: v => v, fmt: () => "",
   note: r => `First dry run in ${r.group}`},
  // Not for a run away from any known beach: those aren't a route.
  {key: "route", label: "New route", color: "#76b7b2", ties: false, event: true,
   eligible: d => d.beaches_known !== false,
   group: d => d.start_beach === d.end_beach ? d.start_beach : `${d.start_beach} → ${d.end_beach}`,
   value: () => 1, score: v => v, fmt: () => "", note: r => `First run ${r.group.includes("→") ? "" : "at "}${r.group}`},
];

// Whole years from the day of `start` to `t`.
function yearsSince(start, t) {
  if (!start) return null;
  const day = hst.timeDay(start);
  let n = hst.timeYear.count(day, t);
  if (hst.timeYear.offset(day, n) > t) n--;
  return n;
}

// Every run that set or matched a record, newest first, as {run, records}.
// runs are the ones in scope (the page's activity, downwinds or every
// outing); each activity among them keeps its own records. activities is
// fetchActivities()'s list (which ones ride a foil); all compares
// everything at once, on the activity-neutral milestones only. Each record
// links to the record it beat or matched (prevRecord) and, once beaten,
// the record that beat it (beatenBy).
export function computeAchievements(runs, {activities = [], all = false} = {}) {
  const buckets = all ? [runs] : d3.groups(runs, d => d.activity ?? DEFAULT_ACTIVITY).map(([, v]) => v);
  return d3.sort(buckets.flatMap(b => activityAchievements(b, activities, all)), d => -d.run.ts);
}

// One activity's runs (or, with all, everything), oldest to newest,
// tracking the best so far in each category.
function activityAchievements(allRuns, activities, all) {
  const downwinds = allRuns.filter(d => d.downwind !== false);
  const dry = downwinds.filter(d => d.dry);
  const allDownwind = downwinds.length === allRuns.length;
  const ctx = {
    streak: streaks(all ? allRuns : downwinds), dryStreak: streaks(dry),
    dryMonth: monthCounts(dry),
    hours: cumulative(allRuns, d => (d.duration_sec || 0) / 3600),
    // The odometers count downwinds, as runs.csv's odometer_km and the run
    // page's do (#156); a run that wasn't one passes no milestone.
    km: cumulative(downwinds, d => d.distance_km || 0),
    foilKm: cumulative(downwinds, d => (d.distance_on_foil || 0) / 1000),
    first: d3.min(allRuns, d => d.ts), firstDry: d3.min(dry, d => d.ts),
    activityName: activities.find(a => a.slug === allRuns[0]?.activity)?.name ?? allRuns[0]?.activity ?? "riding",
  };
  const applies = (c, run) => {
    if (all) return c.all && (c.key === "streak" ? allDownwind : c.key === "water_streak" ? !allDownwind : true);
    return !c.allOnly && (!c.needs || runRelevance(run, activities)[c.needs]);
  };
  const best = new Map();
  const out = [];
  for (const run of d3.sort(allRuns.filter(d => d.has_track), d => d.ts)) {
    const records = [];
    for (const c of categories) {
      if (!applies(c, run)) continue;
      if (c.eligible && !c.eligible(run)) continue;
      const v = c.value(run, ctx);
      if (v == null || !Number.isFinite(v) || v <= 0) continue;
      const group = c.group?.(run);
      const k = group == null ? c.key : `${c.key}:${group}`;
      const prevRecord = best.get(k);
      const prev = prevRecord?.value;
      const delta = prev == null ? 1 : c.score(v) - c.score(prev);
      if (delta > 0 || (delta === 0 && c.ties !== false)) {
        const r = {category: c, group, value: v, prev, matched: delta === 0, run, prevRecord};
        if (c.note) r.note = c.note(r, ctx);
        records.push(r);
        if (delta > 0) {
          if (prevRecord) prevRecord.beatenBy = r;
          best.set(k, r);
        }
      }
    }
    if (records.length) out.push({run, records});
  }
  return out;
}

// The streak of consecutive days with a run (in days) as of each day's
// first run.
function streaks(runs) {
  const streaks = new Map();
  let lastDay = null, streak = 0;
  for (const run of d3.sort(runs, d => d.ts)) {
    const day = hst.timeDay(run.ts);
    if (+day === +lastDay) continue;
    streak = lastDay && +hst.timeDay.offset(lastDay, 1) === +day ? streak + 1 : 1;
    lastDay = day;
    streaks.set(run, streak);
  }
  return streaks;
}

// A running total of f through each run, the run included (hours on the
// water, km, km on foil).
function cumulative(runs, f) {
  const totals = new Map();
  let sum = 0;
  for (const run of d3.sort(runs, d => d.ts)) {
    sum += f(run);
    totals.set(run, sum);
  }
  return totals;
}

// How many runs so far in the run's calendar month, as of each run.
function monthCounts(runs) {
  const counts = new Map(), seen = new Map();
  for (const run of d3.sort(runs, d => d.ts)) {
    const month = +hst.timeMonth(run.ts);
    const n = (seen.get(month) ?? 0) + 1;
    seen.set(month, n);
    counts.set(run, n);
  }
  return counts;
}

// computeAchievements' result as plain JSON, for the bot (bot/achievements.mjs)
// and the phone apps (db/app-json.mjs's summary.json). Each run is
//   {run_id, ts, records: [{category, label, group, value, display,
//    matched, event, note, prev: {value, display, run_id, ts},
//    beaten_by: {run_id, ts}}]}
// with ts in ISO 8601; prev and beaten_by are null when there's none.
export function achievementsJson(achievements) {
  const ref = r => r && { run_id: String(r.run.id), ts: r.run.ts.toISOString() };
  return achievements.map(({ run, records }) => ({
    run_id: String(run.id),
    ts: run.ts.toISOString(),
    records: records.map(r => ({
      category: r.category.key,
      label: r.category.label,
      group: r.group ?? null,
      value: r.value,
      display: r.category.fmt(r.value),
      matched: r.matched,
      event: !!r.category.event,
      note: r.note ?? null,
      prev: r.prevRecord ? { value: r.prev, display: r.category.fmt(r.prev), ...ref(r.prevRecord) } : null,
      beaten_by: ref(r.beatenBy) ?? null,
    })),
  }));
}
