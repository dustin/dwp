// A run as a GPX file from what the run page has (dwp #192): its track
// (data.csv, the kept part) and its pins as waypoints of type pin with the
// rider's note as desc, as the data export's gpx/ files (db/export) have
// them. Pins: runs.csv's, or the ones just saved and not yet published.

const esc = s => String(s).replace(/[<>&'"]/g, c => ({ '<': '&lt;', '>': '&gt;', '&': '&amp;', "'": '&apos;', '"': '&quot;' })[c]);
const iso = t => new Date(t * 1000).toISOString().replace('.000Z', 'Z');

// A waypoint's name: what map apps (Google My Maps, Gaia, ...) label it with,
// as they draw their own marker and ignore sym: its icon and note when the
// rider gave them ("🐋 Whale"), else the watch's name or "Pin".
export const pinTitle = p => [p.icon, p.note || p.name || (p.added ? 'Added pin' : 'Pin')].filter(Boolean).join(' ');

export function runGpx(meta, points, pins = []) {
  const title = `${meta.start_beach ?? 'Unknown'} → ${meta.end_beach ?? 'Unknown'}`;
  const wpts = pins.filter(p => !p.deleted && Number.isFinite(p.lat) && Number.isFinite(p.lon)).map(p =>
    `  <wpt lat="${p.lat}" lon="${p.lon}"><time>${iso(p.t)}</time><name>${esc(pinTitle(p))}</name>` +
    `${p.note ? `<desc>${esc(p.note)}</desc>` : ''}${p.icon ? `<sym>${esc(p.icon)}</sym>` : ''}<type>pin</type></wpt>\n`).join('');
  const trkpts = points.filter(d => d.lat != null && d.lon != null && d.tsi != null).map(d =>
    `    <trkpt lat="${d.lat}" lon="${d.lon}"><time>${iso(d.tsi)}</time>` +
    `${d.hr ? `<extensions><gpxtpx:TrackPointExtension><gpxtpx:hr>${Math.round(d.hr)}</gpxtpx:hr></gpxtpx:TrackPointExtension></extensions>` : ''}</trkpt>\n`).join('');
  return '<?xml version="1.0" encoding="UTF-8"?>\n' +
    '<gpx version="1.1" creator="downwind.pro" xmlns="http://www.topografix.com/GPX/1/1"' +
    ' xmlns:gpxtpx="http://www.garmin.com/xmlschemas/TrackPointExtension/v1">\n' +
    `  <metadata><name>${esc(title)}</name><time>${iso(+meta.ts / 1000)}</time></metadata>\n` + wpts +
    `  <trk><name>${esc(title)}</name><type>${esc(meta.activity || 'foil')}</type><trkseg>\n${trkpts}  </trkseg></trk>\n</gpx>\n`;
}

// Save it as a file: <yyyy-mm-dd>-<start beach>.gpx.
export function downloadGpx(meta, points, pins) {
  const blob = new Blob([runGpx(meta, points, pins)], { type: 'application/gpx+xml' });
  const a = document.createElement('a');
  a.href = URL.createObjectURL(blob);
  const day = new Date(+meta.ts).toLocaleDateString('sv-SE', { timeZone: 'Pacific/Honolulu' });
  a.download = `${day}-${String(meta.start_beach ?? 'run').normalize('NFKD').replace(/[^\w]+/g, '-').replace(/^-|-$/g, '')}.gpx`;
  document.body.append(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(a.href), 10000);
}
