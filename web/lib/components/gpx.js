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
    `${p.description || p.note ? `<desc>${esc(p.description || p.note)}</desc>` : ''}${p.icon ? `<sym>${esc(p.icon)}</sym>` : ''}<type>pin</type></wpt>\n`).join('');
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

// extra: what the run page's map shows besides the track, all worked out in
// the browser: callouts ([{lat, lon, icon, text}], findCallouts: top speed,
// best km ends, milestones, pins...), courseLines ([{kind, name, coords:
// [[lon, lat]...]}]), fastest (fastestKm's {startReading, endReading, kmh}),
// waves (findWaves'). Each goes in its own folder, so a map app can turn
// them on and off; numbers ride along as ExtendedData.
export function runKml(meta, points, pins = [], extra = {}) {
  const title = `${meta.start_beach ?? 'Unknown'} → ${meta.end_beach ?? 'Unknown'}`;
  const track = points.filter(d => d.lat != null && d.lon != null);
  const coords = ds => ds.map(d => `${d.lon},${d.lat}`).join(' ');
  const data = o => {
    const kv = Object.entries(o).filter(([, v]) => v != null && v !== '');
    return kv.length ? `<ExtendedData>${kv.map(([k, v]) => `<Data name="${esc(k)}"><value>${esc(v)}</value></Data>`).join('')}</ExtendedData>` : '';
  };
  const icons = [];
  const style = e => { if (!icons.includes(e)) icons.push(e); return `#i${icons.indexOf(e)}`; };
  const point = (name, icon, lat, lon, { desc, when, attrs = {} } = {}) => `   <Placemark><name>${esc(name)}</name>` +
    `${desc ? `<description>${esc(desc)}</description>` : ''}<styleUrl>${style(icon)}</styleUrl>` +
    `${when != null ? `<TimeStamp><when>${iso(when)}</when></TimeStamp>` : ''}${data(attrs)}` +
    `<Point><coordinates>${lon},${lat}</coordinates></Point></Placemark>\n`;
  const line = (name, styleId, ds, attrs = {}) => `   <Placemark><name>${esc(name)}</name><styleUrl>#${styleId}</styleUrl>${data(attrs)}` +
    `<LineString><tessellate>1</tessellate><coordinates>${ds}</coordinates></LineString></Placemark>\n`;
  const folder = (name, body) => (body ? `  <Folder><name>${esc(name)}</name>\n${body}  </Folder>\n` : '');

  const first = track[0], last = track.at(-1);
  const ends = first ? point(`Start: ${meta.start_beach ?? 'Unknown'}`, '🟢', first.lat, first.lon, { when: first.tsi }) +
    point(`End: ${meta.end_beach ?? 'Unknown'}`, '🔴', last.lat, last.lon, { when: last.tsi }) : '';
  const shownPins = pins.filter(p => !p.deleted && Number.isFinite(p.lat) && Number.isFinite(p.lon));
  const pinMarks = shownPins.map(p => point(pinTitle(p), p.icon || '📍', p.lat, p.lon,
    { desc: p.description || p.note, when: p.t, attrs: { title: p.note, description: p.description, icon: p.icon, added: p.added ? 'yes' : null } })).join('');
  // The callouts but the pins, which have their own folder.
  const notes = (extra.callouts ?? []).filter(c => !shownPins.some(p => p.lat === c.lat && p.lon === c.lon))
    .map(c => point(`${c.icon} ${c.text}`, c.icon, c.lat, c.lon, { desc: c.text })).join('');
  const f = extra.fastest;
  const fi = f ? track.indexOf(f.startReading) : -1, fj = f ? track.indexOf(f.endReading) : -1;
  const best = fi >= 0 && fj > fi ? line(`Best km: ${(3600 / f.kmh / 60 | 0)}:${String(Math.round(3600 / f.kmh % 60)).padStart(2, '0')}`, 'best',
    coords(track.slice(fi, fj + 1)), { kmh: f.kmh.toFixed(1), start: iso(f.startReading.tsi), end: iso(f.endReading.tsi) }) : '';
  const course = (extra.courseLines ?? []).map(l => line(`${l.kind === 'start' ? 'Start' : 'Finish'} line: ${l.name ?? ''}`.trim(),
    l.kind === 'start' ? 'startLine' : 'finishLine', l.coords.map(([lon, lat]) => `${lon},${lat}`).join(' '), { kind: l.kind })).join('');
  const waves = (extra.waves ?? []).map((w, i) => line(`Wave ${i + 1}: ${Math.round(w.sec)}s, ${w.top.toFixed(1)} km/h`, 'wave',
    coords(points.slice(w.start, w.end + 1).filter(d => d.lat != null)),
    { start: iso(w.t), seconds: Math.round(w.sec), meters: Math.round(w.meters), top_kmh: w.top.toFixed(1), paddling_kmh: w.pace.toFixed(1) })).join('');

  const body = folder('Start and end', ends) + folder('Pins', pinMarks) + folder('Highlights', notes + best) +
    folder('Course lines', course) + folder('Waves', waves);
  const styles = icons.map((e, i) => `  <Style id="i${i}"><IconStyle><scale>1.2</scale><Icon><href>${esc(emojiImage(e))}</href></Icon>` +
    '<hotSpot x="0.5" y="0" xunits="fraction" yunits="fraction"/></IconStyle></Style>\n').join('');
  return '<?xml version="1.0" encoding="UTF-8"?>\n<kml xmlns="http://www.opengis.net/kml/2.2"><Document>\n' +
    `  <name>${esc(title)}</name>\n` +
    // KML colors are aabbggrr.
    '  <Style id="track"><LineStyle><color>ffd28a1f</color><width>4</width></LineStyle></Style>\n' +
    '  <Style id="best"><LineStyle><color>ff00d7ff</color><width>7</width></LineStyle></Style>\n' +
    '  <Style id="wave"><LineStyle><color>ffc800ff</color><width>6</width></LineStyle></Style>\n' +
    '  <Style id="startLine"><LineStyle><color>ff7ae03c</color><width>3</width></LineStyle></Style>\n' +
    '  <Style id="finishLine"><LineStyle><color>ffffffff</color><width>3</width></LineStyle></Style>\n' + styles +
    line(title, 'track', coords(track), {
      date: meta.date ?? null, distance_km: meta.distance_km?.toFixed?.(2), max_kmh: meta.max_speed_kmh?.toFixed?.(1),
      activity: meta.activity, foil: meta.foil, board: meta.board,
    }).replace(/^ {3}/, '  ') + body + '</Document></kml>\n';
}

// Save it as a file: <yyyy-mm-dd>-<start beach>.gpx (or .kml).
export function downloadGpx(meta, points, pins, kind = 'gpx', extra = {}) {
  const blob = kind === 'kml'
    ? new Blob([runKml(meta, points, pins, extra)], { type: 'application/vnd.google-earth.kml+xml' })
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
