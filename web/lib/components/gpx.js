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

// The same as KML, for map apps that show a point's own icon (Google My
// Maps, Google Earth): each pin's icon is its emoji as a picture (Twemoji,
// from the CDN the site already uses), named and described as in the GPX.
const TWEMOJI = 'https://cdn.jsdelivr.net/gh/jdecked/twemoji@15.1.0/assets/72x72/';
export const emojiImage = e => TWEMOJI + [...e].map(c => c.codePointAt(0))
  // Twemoji's files leave out the emoji presentation selector, except in ZWJ sequences.
  .filter((c, _, all) => c !== 0xfe0f || all.includes(0x200d)).map(c => c.toString(16)).join('-') + '.png';

export function runKml(meta, points, pins = []) {
  const title = `${meta.start_beach ?? 'Unknown'} → ${meta.end_beach ?? 'Unknown'}`;
  const shown = pins.filter(p => !p.deleted && Number.isFinite(p.lat) && Number.isFinite(p.lon));
  const icons = [...new Set(shown.map(p => p.icon || '📍'))];
  const styles = icons.map((e, i) => `  <Style id="pin${i}"><IconStyle><scale>1.2</scale><Icon><href>${esc(emojiImage(e))}</href></Icon>` +
    '<hotSpot x="0.5" y="0" xunits="fraction" yunits="fraction"/></IconStyle></Style>\n').join('');
  const marks = shown.map(p => `  <Placemark><name>${esc(pinTitle(p))}</name>` +
    `${p.note ? `<description>${esc(p.note)}</description>` : ''}<styleUrl>#pin${icons.indexOf(p.icon || '📍')}</styleUrl>` +
    `<TimeStamp><when>${iso(p.t)}</when></TimeStamp><Point><coordinates>${p.lon},${p.lat}</coordinates></Point></Placemark>\n`).join('');
  const coords = points.filter(d => d.lat != null && d.lon != null).map(d => `${d.lon},${d.lat}`).join(' ');
  return '<?xml version="1.0" encoding="UTF-8"?>\n<kml xmlns="http://www.opengis.net/kml/2.2"><Document>\n' +
    `  <name>${esc(title)}</name>\n` +
    '  <Style id="track"><LineStyle><color>ffd28a1f</color><width>4</width></LineStyle></Style>\n' + styles +
    `  <Placemark><name>${esc(title)}</name><styleUrl>#track</styleUrl><LineString><tessellate>1</tessellate>` +
    `<coordinates>${coords}</coordinates></LineString></Placemark>\n` + marks + '</Document></kml>\n';
}

// Save it as a file: <yyyy-mm-dd>-<start beach>.gpx (or .kml).
export function downloadGpx(meta, points, pins, kind = 'gpx') {
  const blob = kind === 'kml'
    ? new Blob([runKml(meta, points, pins)], { type: 'application/vnd.google-earth.kml+xml' })
    : new Blob([runGpx(meta, points, pins)], { type: 'application/gpx+xml' });
  const a = document.createElement('a');
  a.href = URL.createObjectURL(blob);
  const day = new Date(+meta.ts).toLocaleDateString('sv-SE', { timeZone: 'Pacific/Honolulu' });
  a.download = `${day}-${String(meta.start_beach ?? 'run').normalize('NFKD').replace(/[^\w]+/g, '-').replace(/^-|-$/g, '')}.${kind}`;
  document.body.append(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(a.href), 10000);
}
