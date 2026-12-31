import * as d3 from 'npm:d3';
import * as fmt from './formatters.js';
import {FOIL_THRESHOLD_KPH} from './color.js';

// The marks on a run's map (top speed, furthest from land, min foiling
// heart rate, the best km's ends, lifetime milestones, the rider's pins), kept apart from
// map.js so code without a map (publish's db/app-json.mjs) can use them.
//
// foiling: false for a run that isn't a foil downwind (dwp #118, the
// "foil downwind" group in relevance.js): no foiling heart rate or on-foil
// odometer marks.
export function findCallouts(runMeta, data, fastestSegments = [], {foiling = true} = {}) {
  const callouts = [];
  // An approximate route has no speeds or positions worth pointing at;
  // only the lifetime odometer milestones below still mean something.
  if (!data[0]?.approximate) {
    // The run's top speed leaves out GPS glitches (run_top_speed in
    // db/schema.sql), so mark the fastest point that isn't faster than it.
    const top = runMeta?.max_speed_kmh ?? Infinity;
    const maxSpeed = d3.greatest(data.filter(d => d.speed <= top + 1e-6), d => d.speed);
    const maxDist = d3.greatest(data, d => d.distance_to_land);
    if (maxSpeed) {
      callouts.push({
        lat: maxSpeed.lat,
        lon: maxSpeed.lon,
        icon: '🚀',
        text: `Top speed of ${fmt.speed(maxSpeed.speed)}`,
      });
    }
    if (maxDist) {
      callouts.push({
        lat: maxDist.lat,
        lon: maxDist.lon,
        icon: '🗺️',
        text: `Maximum distance from land of ${fmt.distanceKm(maxDist.distance_to_land / 1000, 2)}`,
      });
    }
  }

  if (foiling && runMeta.min_foiling_hr) {
    const firstPaddleUp = runMeta.distance_to_first_paddle_up || 0;
    let lastMinHrTs = null;
    for (const reading of data.filter(d => d.speed > FOIL_THRESHOLD_KPH && d.hr === runMeta.min_foiling_hr && d.distance >= firstPaddleUp)) {
      if (lastMinHrTs !== null && reading.ts - lastMinHrTs < 2 * 60 * 1000) continue;
      lastMinHrTs = reading.ts;
      callouts.push({
        lat: reading.lat,
        lon: reading.lon,
        icon: '🫀',
        text: `Min foiling heart rate of ${runMeta.min_foiling_hr} bpm`,
      });
    }
  }

  fastestSegments.forEach(fastestSegment => {
    if (fastestSegment) {
      callouts.push({
        lat: fastestSegment.startReading.lat,
        lon: fastestSegment.startReading.lon,
        icon: '🏁',
        text: `Start of best km (${fmt.time(fastestSegment.startTime)})`,
      });
      callouts.push({
        lat: fastestSegment.endReading.lat,
        lon: fastestSegment.endReading.lon,
        icon: '⏱️',
        text: `End of best km (${fmt.time(fastestSegment.endTime)})`,
      });
    }
  });

  for (let i = 1; i < data.length; i++) {
    const prevHundreds = Math.floor(data[i - 1].odometer / 100000);
    const currHundreds = Math.floor(data[i].odometer / 100000);
    for (let h = prevHundreds + 1; h <= currHundreds; h++) {
      const km = h * 100;
      const isThousand = h % 10 === 0;
      callouts.push({
        lat: data[i].lat,
        lon: data[i].lon,
        icon: isThousand ? '🎉' : '💯',
        text: isThousand
          ? `${km.toLocaleString()} km lifetime!`
          : `${km.toLocaleString()} km lifetime`,
      });
    }
  }

  // The on-foil odometer (foil_odometer, from fetchRun), every 100 km.
  for (let i = 1; foiling && i < data.length; i++) {
    if (data[i].foil_odometer == null || data[i - 1].foil_odometer == null) continue;
    const prev = Math.floor(data[i - 1].foil_odometer / 100000);
    const curr = Math.floor(data[i].foil_odometer / 100000);
    for (let h = prev + 1; h <= curr; h++) {
      const km = h * 100;
      const big = h % 10 === 0;
      callouts.push({
        lat: data[i].lat,
        lon: data[i].lon,
        icon: big ? '🎉' : '🏄',
        text: `${km.toLocaleString()} km on foil lifetime${big ? '!' : ''}`,
      });
    }
  }

  // Pins the rider dropped during the run (the watch's Action button):
  // runs.csv pins, JSON [{id, t, lat, lon, name, note, moved, added, icon}] from
  // run_pins_shown: the rider's note when they gave one (dwp #192), else
  // what the app named it when that says more than a press's "Marked
  // 10:42:07": a message sent or received during the run (#251).
  let pins = [];
  try { pins = runMeta?.pins ? JSON.parse(runMeta.pins) : []; } catch { pins = []; }
  for (const p of pins) {
    if (!Number.isFinite(p.lat) || !Number.isFinite(p.lon)) continue;
    const recorded = p.name?.trim() && !p.name.trim().startsWith('Marked ') ? p.name.trim() : null;
    const title = p.note || recorded;
    const at = fmt.time(new Date(p.t * 1000));
    callouts.push({
      lat: p.lat,
      lon: p.lon,
      icon: p.icon || (!p.note && recorded ? '💬' : '📍'),
      text: title ? `${title} (${at})` : `Marked at ${at}`,
      // Under the title in the tooltip (map.js), wrapped.
      detail: p.description || null,
    });
  }

  // Lifetime hours on the water, every 100 h (lifetime_sec, from fetchRun).
  for (let i = 1; i < data.length; i++) {
    const prev = Math.floor(data[i - 1].lifetime_sec / 360000);
    const curr = Math.floor(data[i].lifetime_sec / 360000);
    for (let h = prev + 1; h <= curr; h++) {
      const hours = h * 100;
      const big = hours % 500 === 0;
      callouts.push({
        lat: data[i].lat,
        lon: data[i].lon,
        icon: big ? '🎉' : '⏳',
        text: `${hours.toLocaleString()} hours lifetime${big ? '!' : ''}`,
      });
    }
  }

  return callouts;
}
