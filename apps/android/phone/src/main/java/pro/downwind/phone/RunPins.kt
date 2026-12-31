package pro.downwind.phone

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Slider
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import org.maplibre.android.camera.CameraUpdateFactory
import org.maplibre.android.geometry.LatLng
import org.maplibre.android.geometry.LatLngBounds
import org.maplibre.android.maps.MapLibreMap
import org.maplibre.android.style.layers.CircleLayer
import org.maplibre.android.style.expressions.Expression
import org.maplibre.android.style.layers.LineLayer
import org.maplibre.android.style.layers.Property
import org.maplibre.android.style.layers.PropertyFactory
import org.maplibre.android.style.sources.GeoJsonSource
import pro.downwind.wear.feed.RunPin
import pro.downwind.wear.feed.PinEdits
import pro.downwind.wear.feed.PinPoint
import pro.downwind.wear.feed.RunSummary
import pro.downwind.wear.feed.Track
import pro.downwind.wear.feed.TrackPoint
import java.util.Locale
import kotlin.math.abs
import kotlin.math.roundToInt
import pro.downwind.wear.feed.Units

// The run page's pins (dwp #192): the ones the watch dropped and the ones
// added here, with notes. Tap one for its sheet (a note, a move along the
// track or, for an added pin, on the map, delete); Add pin places a new one
// anywhere on the map. Changes go through the edit queue (Edits.kt) and
// show at once (PinEdits.shown). As apps/apple/Phone/RunPins.swift.

private fun pinTrack(track: List<TrackPoint>) = track.filter { !it.synthetic }.map { PinPoint(it.t, it.lat, it.lon) }

/** "10:51:03 · 6.8 km", or the time alone when the km isn't known. */
private fun pinWhen(p: RunPin) = RunText.clockSeconds(p.t) + (p.km?.let { " · " + Units.current.distanceKm(it, 1) } ?: "")

@Composable
fun PinsSection(run: RunSummary, pins: List<RunPin>, track: List<TrackPoint>) {
    val log by EditQueue.log.collectAsState()
    val points = remember(track) { pinTrack(track) }
    val shown = PinEdits.shown(pins, run.id, log, points)
    var open by remember(run.id) { mutableStateOf<RunPin?>(null) }
    var adding by remember(run.id) { mutableStateOf(false) }
    Row(verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.weight(1f)) { SectionHeading("Pins") }
        if (track.isNotEmpty()) TextButton(onClick = { adding = true }) { Text("📍 Add pin") }
    }
    if (shown.isEmpty()) {
        Text("No pins on this run. The watch's button drops one; Add pin puts one anywhere.", color = Secondary, fontSize = 13.sp)
    }
    shown.forEach { p ->
        Row(Modifier.fillMaxWidth().clickable { open = p }.padding(vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(p.shownIcon + " " + pinWhen(p), fontSize = 14.sp)
            Spacer(Modifier.width(12.dp))
            Text(p.title ?: "Add a title", color = if (p.title == null) Secondary.copy(alpha = 0.6f) else Secondary, fontSize = 14.sp,
                maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
            Text("›", color = Secondary)
        }
    }
    open?.let { p -> PinSheet(run, p, track) { open = null } }
    if (adding) {
        PinPlacer("Add a pin", track, null, close = { adding = false }) { lat, lon ->
            // Put near the track: on it.
            EditQueue.add(listOf(PinEdits.add(run.id, lat, lon, null, points, onTrack = PinEdits.snap(lat, lon, points) != null)))
        }
    }
}

/** How far the slider moves a recorded pin either way, seconds. */
private const val REACH = 120.0

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun PinSheet(run: RunSummary, pin: RunPin, track: List<TrackPoint>, close: () -> Unit) {
    val recorded = remember(track) { track.filter { !it.synthetic } }
    var note by remember(pin.id) { mutableStateOf(pin.note ?: "") }
    var details by remember(pin.id) { mutableStateOf(pin.description ?: "") }
    // The icon picked (null: 📍), and the field for any other emoji.
    var icon by remember(pin.id) { mutableStateOf(pin.icon) }
    var otherIcon by remember(pin.id) { mutableStateOf(pin.icon?.takeUnless { it in PinEdits.ICON_CHOICES } ?: "") }
    var shift by remember(pin.id) { mutableStateOf(0f) }
    var placing by remember(pin.id) { mutableStateOf(false) }
    var placed by remember(pin.id) { mutableStateOf<Pair<Double, Double>?>(null) }
    // On the track (always, for a recorded pin).
    var onTrack by remember(pin.id) { mutableStateOf(pin.isOnTrack) }
    val lo = maxOf(-REACH, (recorded.firstOrNull()?.t ?: pin.t) - pin.t)
    val hi = minOf(REACH, (recorded.lastOrNull()?.t ?: pin.t) - pin.t)
    val at = recorded.minByOrNull { abs(it.t - (pin.t + shift)) }
    val here = (if (onTrack) at?.let { it.lat to it.lon } else null) ?: placed ?: (pin.lat to pin.lon)
    ModalBottomSheet(onDismissRequest = close) {
        Column(Modifier.fillMaxWidth().padding(start = 20.dp, end = 20.dp, bottom = 28.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text((icon ?: PinEdits.DEFAULT_ICON) + " " + pinWhen(pin), fontSize = 18.sp, fontWeight = FontWeight.Bold)
            PinMap(recorded, here, Modifier.fillMaxWidth().height(200.dp))
            OutlinedTextField(note, { note = it.take(PinEdits.NOTE_MAX) }, label = { Text("Title") },
                placeholder = { Text("Whale") }, singleLine = true, modifier = Modifier.fillMaxWidth())
            OutlinedTextField(details, { details = it.take(PinEdits.DESCRIPTION_MAX) }, label = { Text("Description") },
                placeholder = { Text("What happened") }, minLines = 2, maxLines = 6, modifier = Modifier.fillMaxWidth())
            Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                PinEdits.ICON_CHOICES.forEach { c ->
                    val on = (icon ?: PinEdits.DEFAULT_ICON) == c
                    Text(c, fontSize = 26.sp, modifier = Modifier
                        .background(if (on) Color(0x553B82F6) else Color.Transparent, RoundedCornerShape(8.dp))
                        .clickable { icon = PinEdits.cleanIcon(c) }.padding(4.dp))
                }
            }
            OutlinedTextField(otherIcon, { v -> otherIcon = v; if (v.isNotBlank() && PinEdits.isIcon(v)) icon = PinEdits.cleanIcon(v) },
                label = { Text("Any emoji") }, singleLine = true, modifier = Modifier.fillMaxWidth())
            if (pin.added) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("On the track", modifier = Modifier.weight(1f))
                    Switch(onTrack, { onTrack = it })
                }
                Text(if (onTrack) "On the track it's where you were at its time, and moves along the track."
                     else "Off the track it can go anywhere, with its time set apart.", color = Secondary, fontSize = 12.sp)
                if (!onTrack) TextButton(onClick = { placing = true }) { Text(if (placed == null) "Move on the map…" else "Moved; saved with Save") }
            }
            if (lo < hi) {
                Text(if (onTrack) "Move along the track (up to 2 minutes either way)" else "Time (up to 2 minutes either way)",
                    color = Secondary, fontSize = 13.sp)
                Box(Modifier.fillMaxWidth()) {
                    Slider(shift, { shift = it.roundToInt().toFloat() }, valueRange = lo.toFloat()..hi.toFloat())
                    // Where it was: a mark under the slider (the track runs a thumb's half width in from each end).
                    BoxWithConstraints(Modifier.matchParentSize()) {
                        val inset = 10.dp
                        val x = inset + (maxWidth - inset * 2) * (-lo / (hi - lo)).toFloat()
                        Box(Modifier.offset(x = x - 1.5.dp).align(Alignment.BottomStart).width(3.dp).height(8.dp)
                            .background(Color(0xFFFFA500), RoundedCornerShape(2.dp)))
                    }
                }
                Row(verticalAlignment = Alignment.CenterVertically) {
                    if (onTrack) at?.let { a ->
                        Text(RunText.clockSeconds(a.t) + String.format(Locale.US, " · %.1f km · ", a.distance / 1000) + RunText.speed(a.speed),
                            color = Secondary, fontSize = 13.sp, modifier = Modifier.weight(1f))
                    } else Text(RunText.clockSeconds(pin.t + shift), color = Secondary, fontSize = 13.sp, modifier = Modifier.weight(1f))
                    if (shift != 0f) TextButton(onClick = { shift = 0f }) { Text("Reset") }
                }
                Text("The orange mark is where it was.", color = Secondary, fontSize = 12.sp)
            }
            Row(verticalAlignment = Alignment.CenterVertically) {
                TextButton(onClick = {
                    EditQueue.add(listOf(PinEdits.delete(run.id, pin, true)))
                    close()
                }) { Text("Delete pin", color = Color(0xFFE5484D)) }
                Spacer(Modifier.weight(1f))
                TextButton(onClick = close) { Text("Cancel") }
                Button(onClick = {
                    val points = pinTrack(track)
                    val edits = buildList {
                        if (PinEdits.clean(note) != PinEdits.clean(pin.note)) add(PinEdits.note(run.id, pin, note))
                        if (PinEdits.cleanDescription(details) != PinEdits.cleanDescription(pin.description)) add(PinEdits.description(run.id, pin, details))
                        if (icon != pin.icon) add(PinEdits.icon(run.id, pin, icon))
                        if (pin.added && onTrack != pin.isOnTrack) add(PinEdits.onTrack(run.id, pin, onTrack))
                        val p = placed
                        when {
                            onTrack -> if (at != null && abs(at.t - pin.t) >= 0.5) add(PinEdits.move(run.id, pin, at.t, points))
                            p != null -> add(PinEdits.place(run.id, pin, p.first, p.second, pin.t + shift))
                            abs(shift) >= 0.5f -> add(PinEdits.time(run.id, pin, pin.t + shift))
                        }
                    }
                    EditQueue.add(edits)
                    close()
                }) { Text("Save") }
            }
        }
    }
    if (placing) {
        PinPlacer("Move the pin", track, placed ?: (pin.lat to pin.lon), close = { placing = false }) { lat, lon -> placed = lat to lon }
    }
}

private fun pointJson(p: Pair<Double, Double>) =
    """{"type":"Feature","properties":{},"geometry":{"type":"Point","coordinates":[${p.second},${p.first}]}}"""

/** The pin sheet's little map: the track and where the pin is now, kept in the middle as it moves. It takes no touches (the sheet's drag does). */
@Composable
private fun PinMap(track: List<TrackPoint>, here: Pair<Double, Double>, modifier: Modifier) {
    var map by remember { mutableStateOf<MapLibreMap?>(null) }
    SatelliteMap(modifier, gestures = false) { m, style ->
        style.addSource(GeoJsonSource("pin-track", speedJson(track)))
        style.addSource(GeoJsonSource("pin-here", pointJson(here)))
        style.addLayer(LineLayer("pin-track-line", "pin-track").withProperties(
            PropertyFactory.lineColor(Expression.get("color")), PropertyFactory.lineWidth(3f),
            PropertyFactory.lineCap(Property.LINE_CAP_ROUND), PropertyFactory.lineJoin(Property.LINE_JOIN_ROUND)))
        style.addLayer(CircleLayer("pin-here-dot", "pin-here").withProperties(
            PropertyFactory.circleColor("#E5484D"), PropertyFactory.circleRadius(7f),
            PropertyFactory.circleStrokeColor("#FFFFFF"), PropertyFactory.circleStrokeWidth(2.5f)))
        m.moveCamera(CameraUpdateFactory.newLatLngZoom(LatLng(here.first, here.second), 15.0))
        map = m
    }
    LaunchedEffect(map, here) {
        val m = map ?: return@LaunchedEffect
        m.style?.getSourceAs<GeoJsonSource>("pin-here")?.setGeoJson(pointJson(here))
        m.animateCamera(CameraUpdateFactory.newLatLng(LatLng(here.first, here.second)), 200)
    }
}

/** The track in the run map's speed colors, so a point can be told by its color. */
private fun speedJson(track: List<TrackPoint>): String = collection(speedLines(Track.simplify(track)))

/** A map with the run's track and a pin in the middle: pan it to where the pin goes. */
@Composable
private fun PinPlacer(title: String, track: List<TrackPoint>, start: Pair<Double, Double>?, close: () -> Unit,
                      place: (Double, Double) -> Unit) {
    var center by remember { mutableStateOf(start) }
    Dialog(onDismissRequest = close, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Box(Modifier.fillMaxSize().background(Color.Black)) {
            SatelliteMap(Modifier.fillMaxSize()) { m, style ->
                val pts = track.filter { !it.synthetic }
                style.addSource(GeoJsonSource("pin-track", speedJson(pts)))
                style.addLayer(LineLayer("pin-track-line", "pin-track").withProperties(
                    PropertyFactory.lineColor(Expression.get("color")), PropertyFactory.lineWidth(3f),
                    PropertyFactory.lineCap(Property.LINE_CAP_ROUND), PropertyFactory.lineJoin(Property.LINE_JOIN_ROUND)))
                if (start != null) {
                    m.moveCamera(CameraUpdateFactory.newLatLngZoom(LatLng(start.first, start.second), 15.5))
                } else if (pts.size > 1) {
                    val b = LatLngBounds.Builder().apply { pts.forEach { include(LatLng(it.lat, it.lon)) } }.build()
                    m.moveCamera(CameraUpdateFactory.newLatLngBounds(b, 80))
                }
                center = m.cameraPosition.target?.let { it.latitude to it.longitude }
                m.addOnCameraMoveListener { center = m.cameraPosition.target?.let { it.latitude to it.longitude } }
            }
            Text("📍", fontSize = 34.sp, modifier = Modifier.align(Alignment.Center).padding(bottom = 40.dp))
            Column(Modifier.align(Alignment.TopCenter).fillMaxWidth().background(Color.Black.copy(alpha = 0.7f)).padding(12.dp)) {
                Text(title, fontSize = 17.sp, fontWeight = FontWeight.Bold)
                Text("Move the map so the pin is where it goes.", color = Secondary, fontSize = 13.sp)
            }
            Row(Modifier.align(Alignment.BottomCenter).fillMaxWidth().background(Color.Black.copy(alpha = 0.7f)).padding(12.dp),
                verticalAlignment = Alignment.CenterVertically) {
                TextButton(onClick = close) { Text("Cancel") }
                Spacer(Modifier.weight(1f))
                Button(onClick = {
                    center?.let { (lat, lon) -> place(lat, lon) }
                    close()
                }, enabled = center != null) { Text("Put it here") }
            }
        }
    }
}
