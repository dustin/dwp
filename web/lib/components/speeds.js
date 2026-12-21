// How the site averages a speed: distance over the time it took, never a
// mean of the speed samples (which would weigh a gap in the recording as
// nothing and a stretch recorded twice as often as twice as long). The
// bot (bot/common.py) and the achievements use the same.

// km/h over a stretch, or null when no time passed.
export function spanSpeed(meters, seconds) {
  return seconds > 0 ? 3.6 * meters / seconds : null;
}

// A run's average foiling speed in km/h from its dwlist row (run-stats.sql's
// distance_on_foil and duration_on_foil), or null when it never foiled.
export function foilingSpeed(run) {
  return run ? spanSpeed(run.distance_on_foil, run.duration_on_foil) : null;
}
