// What the rider page summarizes (dwp #101): one activity's runs, or all
// of them, downwinds only or every outing. The page offers only choices
// that change something, so a rider who has one activity and only
// downwinds sees the page as it always was, with no picker at all.
//
// Free of npm imports so it runs under plain node (tests/scope-test.mjs).

export const ALL = "all";
// The activity every run was before there was a choice.
export const DEFAULT_ACTIVITY = "sup_foil";

/** The choices runs offer: {downwindSwitch, activities: [{slug, count}]}
 *  for runs in scope (downwinds when downwindOnly). downwindSwitch is
 *  whether some runs are downwinds and some aren't, so the switch would
 *  change something; activities, most runs first, are offered (with All) only
 *  when there are two or more. */
export function scopeChoices(runs, downwindOnly) {
  const inScope = downwindOnly ? runs.filter(d => d.downwind !== false) : runs;
  const counts = new Map();
  for (const d of inScope) counts.set(d.activity, (counts.get(d.activity) || 0) + 1);
  return {
    downwindSwitch: runs.some(d => d.downwind === false) && runs.some(d => d.downwind !== false),
    total: inScope.length,
    activities: [...counts].map(([slug, count]) => ({slug, count}))
      .sort((a, b) => b.count - a.count || String(a.slug).localeCompare(String(b.slug))),
  };
}

/** The activity to show: the one asked for if it has runs in scope, else
 *  SUP foil, else the one with the most runs. ALL only when asked and
 *  there's more than one activity to sum. */
export function pickActivity(asked, choices) {
  const slugs = choices.activities.map(a => a.slug);
  if (asked === ALL && slugs.length > 1) return ALL;
  if (slugs.includes(asked)) return asked;
  if (slugs.includes(DEFAULT_ACTIVITY)) return DEFAULT_ACTIVITY;
  return slugs[0] ?? DEFAULT_ACTIVITY;
}

/** The runs in scope. */
export function scopeRuns(runs, activity, downwindOnly) {
  return runs.filter(d => (!downwindOnly || d.downwind !== false)
    && (activity === ALL || d.activity === activity));
}

/** Which of the page's groups apply (relevance.js's groups, for a set of
 *  runs rather than one): foil when every activity in scope rides a foil,
 *  downwind when every run is a downwind, and all when it's every
 *  activity at once (records then mean nothing: a SUP's top speed against
 *  a wing's). An activity activities doesn't list rides a foil. */
export function scopeRelevance(runs, activities, activity) {
  const takesFoil = slug => {
    const a = activities.find(x => x.slug === slug);
    return a ? a.kinds.includes("foil") : true;
  };
  const foil = runs.every(d => takesFoil(d.activity));
  const downwind = runs.every(d => d.downwind !== false);
  return {foil, downwind, foilDownwind: foil && downwind, all: activity === ALL};
}

// One color per activity, the same on every page (Observable 10).
const ACTIVITY_COLORS = {
  sup_foil: "#4269d0", sup: "#3ca951", wing: "#ff725c", parawing: "#a463f2",
  prone: "#6cc5b0", foildrive: "#efb118", kite: "#ff8ab7",
};
export function activityColor(slug) {
  return ACTIVITY_COLORS[slug] ?? "#9498a0";
}

/** Downwinds only, unless asked otherwise (downwindAsked false) where
 *  that changes something; a rider with no downwinds at all sees every
 *  outing, since downwinds only would show nothing. */
export function pickDownwindOnly(runs, downwindAsked = true) {
  if (!runs.some(d => d.downwind !== false)) return false;
  return scopeChoices(runs, true).downwindSwitch ? downwindAsked : true;
}
