// Which parts of a run's page apply to it (dwp #118). Every element of
// the run page belongs to one of these groups:
//
//   always         date, time, map, total time, distance, max speed, best
//                  1k pace, furthest from land, conditions, speed chart,
//                  segments, wind, swell, speed and pace splits
//   when there's data   heart rate (zones, splits, HR vs. speed, overall
//                  average and max) and the phone's health extras: shown
//                  when the run has them, whatever it was
//   foil           the activity rides a foil (activities.csv kinds):
//                  foiling time and distance, longest foiling segment,
//                  average foiling speed, the on/off foil shading
//   downwind       the run was a downwind: compare with similar runs,
//                  experience going in (it counts downwinds)
//   foil downwind  both: first paddle up, paddle ups, dry, foiling heart
//                  rate
//
// The phone apps' run page (#104) should follow the same groups.

/** {foil, downwind, foilDownwind} for run, given fetchActivities()'s list.
 *  An activity the list doesn't have (or no list yet) is taken to ride a
 *  foil, as every run did before activities. */
export function runRelevance(run, activities = []) {
  const a = activities.find(x => x.slug === run.activity);
  const foil = a ? a.kinds.includes("foil") : true;
  const downwind = run.downwind !== false;
  return {foil, downwind, foilDownwind: foil && downwind};
}
