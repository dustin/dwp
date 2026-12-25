package pro.downwind.phone

import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import pro.downwind.wear.Runs
import pro.downwind.wear.feed.Beach
import pro.downwind.wear.feed.Destination
import pro.downwind.wear.feed.DistanceUnit
import pro.downwind.wear.feed.FeedTime
import pro.downwind.wear.feed.Fix
import pro.downwind.wear.feed.Field
import pro.downwind.wear.feed.Activity
import pro.downwind.wear.feed.GearName
import pro.downwind.wear.feed.GearPicks
import pro.downwind.wear.feed.Geo
import pro.downwind.wear.feed.Guidance
import pro.downwind.wear.feed.HintNow
import pro.downwind.wear.feed.PlaceGuide
import pro.downwind.wear.feed.FakeEscort
import pro.downwind.wear.feed.GuideScreen
import pro.downwind.wear.feed.Radar
import pro.downwind.wear.feed.RouteNow
import pro.downwind.wear.feed.OutText
import androidx.compose.ui.graphics.drawscope.rotate
import pro.downwind.wear.feed.PageLayout
import pro.downwind.wear.feed.WindAt
import pro.downwind.wear.feed.WindEnds
import pro.downwind.wear.feed.RunNow
import pro.downwind.wear.feed.RunPage
import pro.downwind.wear.feed.RunScreen
import pro.downwind.wear.feed.RunText
import pro.downwind.wear.feed.Slot
import pro.downwind.wear.feed.SpeedUnit
import pro.downwind.wear.feed.Spot
import pro.downwind.wear.feed.SpotFeed
import pro.downwind.wear.feed.shown
import pro.downwind.wear.record.LiveSender
import pro.downwind.wear.record.Nearby
import pro.downwind.wear.record.OutNow
import pro.downwind.wear.record.Recorder
import pro.downwind.wear.record.RunPrefs
import java.util.Locale

// Recording on the phone, like the iPhone app (apps/apple/Phone/RunScreens.swift):
// Start, the run pages (the same setup as the watch's, RunPrefs.screen), Hold
// to stop, the summary; the run screen editor (sent to the watch); and the
// big arrow to one rider.

private fun nowS() = System.currentTimeMillis() / 1000.0

/**
 * What the run is, its gear, Heading to and Share live, then Start (#100,
 * as on the iPhone): one line for the activity with Downwind folded in,
 * one for the gear guess ("Gear" only when there's none). The spot comes
 * from where the phone is.
 */
@Composable
fun StartRunScreen(onDone: () -> Unit) {
    val context = LocalContext.current
    val gearList by RunPrefs.gearList.collectAsState()
    val activities by RunPrefs.activities.collectAsState()
    val choice by RunPrefs.choice.collectAsState()
    val activity = Activity.find(choice.slug, activities)
    val rec by Recorder.ui.collectAsState()
    val watch by Pairing.watch.collectAsState()
    val spot = remember { Recorder.nearSpot() }
    var gearPicked by remember { mutableStateOf(false) }
    var gear by remember { mutableStateOf(RunPrefs.guess(spot)) }
    // Another activity, or a fresh gear list: guess again unless they picked.
    LaunchedEffect(choice.slug, gearList) { if (!gearPicked) gear = RunPrefs.guess(spot) }
    var live by remember { mutableStateOf(RunPrefs.live) }
    var denied by remember { mutableStateOf(false) }
    // Where they start and where they're headed (#62): the one last picked from this beach until they pick.
    val here = remember { Recorder.lastKnown() }
    val from = remember { here?.let { Beach.startOf(Fix(t = 0.0, lat = it.first, lon = it.second), OutNow.beaches) } }
    var dest by remember { mutableStateOf(from?.let(RunPrefs::destination)) }
    var destPicked by remember { mutableStateOf(false) }
    var picking by remember { mutableStateOf<String?>(null) }
    val rider = linkedRider(Runs.get(context).log.collectAsState().value.account)
    LaunchedEffect(rider) { rider?.let { RunPrefs.refresh(it) } }

    val start = {
        // New or Unspecified: the run goes in as typed, or without one, and can be changed on the You page.
        val picks = GearPicks.final(gear, activity)
        RunPrefs.used(picks, spot)
        RunPrefs.live = live
        if (destPicked) from?.let { RunPrefs.rememberDestination(it, dest) }
        Recorder.start(choice, picks, live, dest)
        onDone()
    }
    val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { got ->
        val fine = got[Manifest.permission.ACCESS_FINE_LOCATION] == true ||
            context.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED
        if (fine) start() else denied = true
    }
    val needed = buildList {
        add(Manifest.permission.ACCESS_FINE_LOCATION)
        add(Manifest.permission.ACCESS_COARSE_LOCATION)
        if (Build.VERSION.SDK_INT >= 33) add(Manifest.permission.POST_NOTIFICATIONS)
    }.filter { context.checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED }

    when (picking) {
        "activity" -> AlertDialog(
            onDismissRequest = { picking = null },
            title = { Text("Activity") },
            text = {
                LazyColumn {
                    item {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Text("Downwind", fontSize = 17.sp, modifier = Modifier.weight(1f))
                            Switch(checked = choice.downwind, onCheckedChange = { RunPrefs.setChoice(choice.copy(downwind = it)) })
                        }
                    }
                    items(activities.size) { i ->
                        val a = activities[i]
                        TextButton(onClick = { RunPrefs.setChoice(choice.copy(slug = a.slug)); gearPicked = false; picking = null }) {
                            Text(a.name + if (a.slug == choice.slug) " ✓" else "")
                        }
                    }
                }
            },
            confirmButton = { TextButton(onClick = { picking = null }) { Text("Done") } },
        )
        "gear" -> AlertDialog(
            onDismissRequest = { picking = null },
            title = { Text("Gear") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    for (kind in activity.shownKinds) {
                        val cur = gear[kind] ?: GearName.UNSPECIFIED
                        val known = gearList.names(kind, activity.slug)
                        val names = (if (GearPicks.isName(cur) && !cur.startsWith("new ") && cur !in known) listOf(cur) else emptyList()) + known
                        GearPicker(
                            kind.replaceFirstChar { it.uppercase() }, names, if (cur.startsWith("new ")) NEW else cur,
                            { v -> gear = gear + (kind to if (v == NEW) "new " else v); gearPicked = true },
                            "New $kind…", unspecified = true,
                        )
                        if (cur.startsWith("new ")) {
                            OutlinedTextField(cur.removePrefix("new "), { gear = gear + (kind to "new $it"); gearPicked = true },
                                singleLine = true, label = { Text("Full name") }, modifier = Modifier.fillMaxWidth())
                        }
                    }
                }
            },
            confirmButton = { TextButton(onClick = { picking = null }) { Text("Done") } },
        )
        "dest" -> {
            val options = remember { Beach.destinations(here, OutNow.beaches) }
            val routes = remember { Beach.routeChoices(here) }
            AlertDialog(
                onDismissRequest = { picking = null },
                title = { Text("Heading to") },
                text = {
                    LazyColumn {
                        item { TextButton(onClick = { dest = null; destPicked = true; picking = null }) { Text("None") } }
                        items(options.size) { i ->
                            val b = options[i]
                            TextButton(onClick = { dest = Destination(b); destPicked = true; picking = null }) {
                                Text(b.name + if (b.name == dest?.name && dest?.route == null) " ✓" else "")
                            }
                        }
                        // Routes starting near here (#160), last under their own heading.
                        if (routes.isNotEmpty()) item { CoursesHeader() }
                        items(routes) { r ->
                            TextButton(onClick = { dest = Destination(r); destPicked = true; picking = null }) {
                                Text("${r.finish.name ?: r.name} · ${r.name} (guided)" + if (dest?.route == r.route) " ✓" else "")
                            }
                        }
                    }
                },
                confirmButton = { TextButton(onClick = { picking = null }) { Text("Cancel") } },
            )
        }
    }

    LazyColumn(
        Modifier.fillMaxSize(),
        contentPadding = androidx.compose.foundation.layout.PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        item { Text("New run", fontSize = 24.sp, fontWeight = FontWeight.Bold) }
        item {
            TextButton(onClick = { picking = "activity" }) {
                Text(choice.label(activities) + " ›", fontSize = 18.sp, fontWeight = FontWeight.SemiBold)
            }
        }
        item {
            val summary = GearPicks.summary(gear, activity)
            TextButton(onClick = { picking = "gear" }) {
                Text((summary ?: "Gear") + " ›", fontSize = 17.sp, maxLines = 1, overflow = TextOverflow.Ellipsis,
                    color = if (summary == null) Secondary else Color.Unspecified)
            }
        }
        item {
            TextButton(onClick = { picking = "dest" }) {
                Text("Heading to: " + (dest?.name ?: "not set"), fontSize = 17.sp)
            }
        }
        item {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text("Share live", fontSize = 17.sp)
                    Text("Followers see where you are", fontSize = 13.sp, color = Secondary)
                }
                Switch(checked = live, onCheckedChange = { live = it })
            }
        }
        item { Text("Only downwinds count toward your stats.", fontSize = 13.sp, color = Secondary) }
        if (watch.recording != null && Pairing.watchRecordingNow) {
            item {
                Text(
                    "Your watch is recording this run too. Both copies upload, and they become one run with your watch's heart rate.",
                    fontSize = 13.sp, color = Secondary,
                )
            }
        }
        val problem = if (denied) "Recording needs location: allow it for Downwind Pro in Settings." else rec.problem
        problem?.let { item { Text(it, fontSize = 14.sp, color = OldColor) } }
        item {
            Button(
                onClick = { if (needed.isEmpty()) start() else ask.launch(needed.toTypedArray()) },
                colors = ButtonDefaults.buttonColors(containerColor = StartGreen, contentColor = Color.Black),
                modifier = Modifier.fillMaxWidth().height(56.dp),
            ) { Text("Start", fontSize = 22.sp, fontWeight = FontWeight.Bold) }
        }
        item { Text("Recording carries on with the screen off or the phone in a bag.", fontSize = 13.sp, color = Secondary) }
    }
}

/** What a run's fields show right now. */
private fun runNow(rec: Recorder.State, live: LiveSender.State, feeds: Map<Spot, SpotFeed>, now: Double): RunNow {
    val h = rec.header
    val (windTop, windEnd) = WindEnds.winds(h?.spot, h?.spot?.let { feeds[it] }, rec.firstFix?.let { it.lat to it.lon },
        h?.destination?.let { it.lat to it.lon }, now)
    return RunNow(
        now = now, started = h?.started ?: now,
        speed = rec.speed?.takeIf { rec.speedAt?.let { at -> now - at <= 5 } == true },
        max5 = rec.max5, best = rec.best, meters = rec.meters,
        windTop = windTop, windEnd = windEnd, eta = rec.eta,
        sharing = (h?.live ?: false) && live.refused == null, liveSentAt = live.sentAt,
        lastFixAt = rec.lastFix?.t, accuracy = rec.lastFix?.acc,
        onFoilMeters = rec.onFoilMeters, paddleUps = rec.paddleUps,
        // The run's GPS course while moving, for the Land and Beach arrows; north up when still.
        heading = Nearby.up(now),
        whereabouts = rec.lastFix?.let { OutNow.whereabouts(it.lat, it.lon) },
        route = rec.route,
        hint = Nearby.hint(now),
    )
}

/** A trusted escort's message filling the screen (#164, #171), in the color the escort picked. A tap puts it away, or acknowledges one that asks. */
@Composable
private fun HintView(hint: HintNow, heading: Double?, course: Double?, dismiss: () -> Unit) {
    val h = hint.hint
    val fg = if (h.tint.darkText) Color.Black else Color.White
    Box(
        Modifier.fillMaxSize().background(Color(h.tint.argb), RoundedCornerShape(18.dp)).clickable(onClick = dismiss),
        contentAlignment = Alignment.Center,
    ) {
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("${hint.icon} ${hint.from}", fontSize = 17.sp, fontWeight = FontWeight.Bold, color = fg.copy(alpha = 0.85f), maxLines = 1)
            val b = hint.bearing
            if (b != null && h.arrow) {
                CellArrow(Radar.turn(b, course ?: heading), fg, 140.dp)
            } else {
                Text(h.symbol, fontSize = 88.sp)
            }
            Text(h.title, fontSize = 34.sp, fontWeight = FontWeight.ExtraBold, color = fg, textAlign = TextAlign.Center)
            hint.distance?.let { Text(it, fontSize = 17.sp, color = fg) }
            // says how either way (Dustin 2026-12-24: one couldn't be put away)
            Text(
                if (h.needsAck) "Tap to acknowledge" else "Tap to close", fontSize = 16.sp, fontWeight = FontWeight.Bold, color = fg,
                modifier = Modifier.background(Color.Black.copy(alpha = if (h.needsAck) 0.3f else 0.18f), RoundedCornerShape(14.dp)).padding(horizontal = 14.dp, vertical = 7.dp),
            )
        }
    }
}

/** Land and Beach fields (#119). */
private val PlaceColor = Color(0xFF5AC8FA)
private val RouteGreen = Color(0xFF30D158)

/**
 * Where the run is across a route's corridor (#163): the corridor green in the middle 64%, the run a white tick.
 * Mirrors RouteBand in apps/apple/Shared/RunPageView.swift.
 */
@Composable
private fun RouteBand(pos: Double, modifier: Modifier) {
    androidx.compose.foundation.Canvas(modifier) {
        val w = size.width
        val h = size.height
        drawRoundRect(Color.White.copy(alpha = 0.15f), cornerRadius = androidx.compose.ui.geometry.CornerRadius(h / 2, h / 2))
        drawRect(RouteGreen.copy(alpha = 0.45f), topLeft = androidx.compose.ui.geometry.Offset(w * 0.18f, 0f),
            size = androidx.compose.ui.geometry.Size(w * 0.64f, h))
        val x = w / 2 + pos.coerceIn(-1.5, 1.5).toFloat() * w * 0.32f
        drawRect(Color.White, topLeft = androidx.compose.ui.geometry.Offset(x - 2f, -1f), size = androidx.compose.ui.geometry.Size(4f, h + 2f))
    }
}

/** Near or past a route's edge, or just back on it (#163): a page of its own, yellow, red or green, a big arrow and the way to steer in words. */
@Composable
private fun RouteGuideView(route: RouteNow, state: Guidance.State, heading: Double?) {
    val g = route.guidance
    val (bg, fg) = when (state) {
        Guidance.State.NEAR -> Color(0xFF3A2A00) to Color(0xFFFFD60A)
        Guidance.State.OFF -> Color(0xFF5C0B08) to Color.White
        Guidance.State.ON -> Color(0xFF0B3A17) to RouteGreen
    }
    Box(Modifier.fillMaxSize().background(bg, RoundedCornerShape(18.dp)), contentAlignment = Alignment.Center) {
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
            if (state == Guidance.State.ON || g == null) {
                Text("✓", fontSize = 96.sp, fontWeight = FontWeight.Black, color = fg)
                Text("Back on course", fontSize = 26.sp, fontWeight = FontWeight.Bold, color = Color.White)
            } else {
                CellArrow(route.turn(heading) ?: 0.0, fg, 140.dp)
                Text(route.headline, fontSize = 34.sp, fontWeight = FontWeight.Bold, color = fg)
                val (v, u) = Geo.distance(g.edgeMeters)
                Text(
                    if (state == Guidance.State.OFF) route.backIn?.let { "Back on course in ${RouteNow.minutes(it)} · $v $u out" } ?: "Off course, $v $u out · steer ${kotlin.math.round(g.back).toInt() % 360}°" else "Approaching edge $v $u · ${route.name}",
                    fontSize = 17.sp, color = Color.White,
                )
                RouteBand(g.pos, Modifier.fillMaxWidth(0.7f).height(12.dp))
            }
        }
    }
}

/**
 * An escort's place on the guidance page (Dustin 2026-12-24): blue with an arrow at a place to go; yellow (in the way)
 * or red (inside it) with the way to steer from a place to avoid; green just after.
 */
@Composable
private fun PlaceGuideView(place: PlaceGuide, heading: Double?) {
    val (bg, fg) = when (place.state) {
        PlaceGuide.State.GO -> Color(0xFF05214D) to Color(0xFF59B3FF)
        PlaceGuide.State.AHEAD -> Color(0xFF3A2A00) to Color(0xFFFFD60A)
        PlaceGuide.State.INSIDE -> Color(0xFF5C0B08) to Color.White
        PlaceGuide.State.REACHED, PlaceGuide.State.CLEAR -> Color(0xFF0B3A17) to RouteGreen
    }
    Box(Modifier.fillMaxSize().background(bg, RoundedCornerShape(18.dp)), contentAlignment = Alignment.Center) {
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("${place.icon} ${place.from}", fontSize = 15.sp, fontWeight = FontWeight.Bold, color = Color.White.copy(alpha = 0.85f), maxLines = 1)
            val a = place.turn(heading)
            when {
                place.state == PlaceGuide.State.REACHED || place.state == PlaceGuide.State.CLEAR ->
                    Text("✓", fontSize = 96.sp, fontWeight = FontWeight.Black, color = fg)
                a != null -> CellArrow(a, fg, 140.dp)
                else -> Text(place.hint.symbol, fontSize = 80.sp)
            }
            Text(place.headline, fontSize = 34.sp, fontWeight = FontWeight.Bold, color = fg, textAlign = TextAlign.Center)
            Text(place.words, fontSize = 17.sp, color = Color.White, textAlign = TextAlign.Center)
        }
    }
}

/** While recording, full screen: status, the pages, Out now and Stop. */
@Composable
fun PhoneRunView(rec: Recorder.State, feeds: Map<Spot, SpotFeed>, outNow: () -> Unit) {
    val live by LiveSender.ui.collectAsState()
    val screen by RunPrefs.screen.collectAsState()
    var now by remember { mutableDoubleStateOf(nowS()) }
    LaunchedEffect(Unit) {
        while (true) {
            now = nowS()
            delay(1_000)
        }
    }
    val n = runNow(rec, live, feeds, now)
    val h = rec.header
    val activities by RunPrefs.activities.collectAsState()
    // The pages for the activity picked at the start (#102).
    val pages = screen.pagesFor(h?.activity, h?.downwind, activities)
    // Near or off the route, or just back (#163), or an escort's place (#160): a page before the first, turned to when it comes up.
    val near by Nearby.ui.collectAsState()
    val guide = GuideScreen.pick(rec.route, near.place, now)
    val jump = guide?.jump
    val gs = if (guide != null) 1 else 0
    val pager = rememberPagerState { pages.size + gs }
    var guideShown by remember { mutableStateOf(false) }
    var jumped by remember { mutableStateOf<String?>(null) }
    // The page on screen (counted without the guidance page) when it took over, to go back to once it's gone.
    var beforeGuide by remember { mutableStateOf<Int?>(null) }
    LaunchedEffect(jump, gs) {
        val was = guideShown
        guideShown = guide != null
        if (jump != null && jump != jumped) {
            if (!was) beforeGuide = pager.currentPage
            pager.scrollToPage(0)
        } else if (guide == null && was) {
            if (pager.currentPage == 0) pager.scrollToPage(beforeGuide ?: 0)
            else pager.scrollToPage(pager.currentPage - 1)
            beforeGuide = null
        }
        jumped = jump
    }
    Column(Modifier.fillMaxSize().background(Color.Black).padding(horizontal = 20.dp, vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("● Recording" + (h?.spot?.let { " · ${it.label}" } ?: ""), color = BadColor, fontSize = 15.sp, modifier = Modifier.weight(1f))
            val (text, color) = liveLine(h?.live ?: false, live, now)
            Text(text, color = color, fontSize = 15.sp)
        }
        val f = rec.lastFix
        val warning = rec.problem ?: when {
            f == null -> "No GPS yet"
            // The phone's GPS rests when it sits still, so only say so once it's long.
            now - f.t > 30 && (rec.speedAt?.let { now - it < 60 } ?: false) -> "GPS lost ${(now - f.t).toInt()}s"
            else -> null
        }
        warning?.let { Text(it, color = OldColor, fontSize = 13.sp) }
        Box(Modifier.weight(1f).fillMaxWidth()) {
            HorizontalPager(state = pager, modifier = Modifier.fillMaxSize(), pageSpacing = 12.dp) { i ->
                if (gs == 1 && i == 0 && guide != null) when (guide) {
                    is GuideScreen.Route -> RouteGuideView(guide.route, guide.state, n.heading)
                    is GuideScreen.Place -> PlaceGuideView(guide.place, n.heading)
                }
                else pages.getOrNull(i - gs)?.let { PhonePage(it, n, screen.showUnits) }
            }
            // A trusted escort's hint (#164): over the pages only, so Stop stays in reach.
            val hint = n.hint
            if (hint != null && hint.full) {
                HintView(hint, n.heading, rec.route?.course) { Nearby.dismissHint(hint.hint.id) }
            }
        }
        if (pager.pageCount > 1) {
            Row(Modifier.align(Alignment.CenterHorizontally), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                repeat(pager.pageCount) { i ->
                    Box(Modifier.size(7.dp).background(if (i == pager.currentPage) Color.White else Color.White.copy(alpha = 0.35f), CircleShape))
                }
            }
        }
        // Debug builds only: a made-up escort's messages and places, to try them on a simulated run (FakeEscort).
        val ctx = LocalContext.current
        if (ctx.applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE != 0) {
            var faking by remember { mutableStateOf(false) }
            Box(Modifier.fillMaxWidth()) {
                TextButton(onClick = { faking = true }, modifier = Modifier.fillMaxWidth()) { Text("🛠 Fake escort", fontSize = 15.sp) }
                androidx.compose.material3.DropdownMenu(expanded = faking, onDismissRequest = { faking = false }) {
                    FakeEscort.Pick.entries.forEach { p ->
                        androidx.compose.material3.DropdownMenuItem(text = { Text(p.words) }, onClick = { Nearby.fakeAdd(p); faking = false })
                    }
                }
            }
        }
        // Where they mean to finish (#62): viewers see an ETA.
        var picking by remember { mutableStateOf(false) }
        TextButton(onClick = { picking = true }, modifier = Modifier.fillMaxWidth()) {
            Text("Heading to: " + (h?.destination?.name ?: "not set"), fontSize = 15.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        if (picking) {
            // Nearest first, opened on the current one, else the nearest downwind (#62).
            val here = rec.lastFix?.let { it.lat to it.lon }
            val options = remember(picking) { Beach.destinations(here, OutNow.beaches) }
            val routes = remember(picking) { Beach.routeChoices(here) }
            val windFrom = h?.spot?.let { feeds[it]?.lead?.dir }
            val suggested = remember(picking) { Beach.downwind(here, Beach.toward(Recorder.course, windFrom), OutNow.beaches)?.name }
            val list = rememberLazyListState()
            LaunchedEffect(Unit) {
                val i = options.indexOfFirst { it.name == (h?.destination?.name ?: suggested) }
                if (i > 2) list.scrollToItem(i) // a row above it in view (None is row 0)
            }
            AlertDialog(
                onDismissRequest = { picking = false },
                title = { Text("Heading to") },
                text = {
                    LazyColumn(state = list) {
                        item {
                            TextButton(onClick = { Recorder.setDestination(null); picking = false }) { Text("None") }
                        }
                        items(options.size) { i ->
                            val b = options[i]
                            val far = here?.let { Geo.distance(Geo.meters(it.first, it.second, b.lat, b.lon)) }
                            val marked = b.name == suggested
                            TextButton(
                                onClick = { Recorder.setDestination(Destination(b)); picking = false },
                                modifier = Modifier.fillMaxWidth()
                                    .background(if (marked) Color(0xFF1E3A5F) else Color.Transparent, RoundedCornerShape(8.dp)),
                            ) {
                                Text(b.name + if (b.name == h?.destination?.name) " ✓" else "", modifier = Modifier.weight(1f))
                                Text(listOfNotNull(far?.let { "${it.first} ${it.second}" }, "downwind".takeIf { marked }).joinToString(" · "),
                                    fontSize = 12.sp, color = Color.Gray)
                            }
                        }
                        // Routes starting near here (#160), last under their own heading.
                        if (routes.isNotEmpty()) item { CoursesHeader() }
                        items(routes) { r ->
                            TextButton(onClick = { Recorder.setDestination(Destination(r)); picking = false }, modifier = Modifier.fillMaxWidth()) {
                                Text("${r.finish.name ?: r.name} · ${r.name} (guided)" + if (h?.destination?.route == r.route) " ✓" else "")
                            }
                        }
                    }
                },
                confirmButton = { TextButton(onClick = { picking = false }) { Text("Cancel") } },
            )
        }
        rec.landAsk?.let { beach ->
            // Ashore after being out (#141).
            Column(
                Modifier.fillMaxWidth().background(Color(0xFF2C2C2E), RoundedCornerShape(14.dp)).padding(12.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Text("Landed at $beach. Stop recording?", fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    Button(
                        onClick = { Recorder.stop() },
                        colors = ButtonDefaults.buttonColors(containerColor = Color(0xFFFF453A)),
                        modifier = Modifier.weight(1f).height(44.dp),
                    ) { Text("Stop") }
                    FilledTonalButton(onClick = { Recorder.keepGoing() }, modifier = Modifier.weight(1f).height(44.dp)) { Text("Keep going") }
                }
            }
        }
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            FilledTonalButton(onClick = outNow, modifier = Modifier.weight(1f).height(56.dp)) { Text("Out now", fontSize = 17.sp) }
            HoldToStop(Modifier.weight(1f)) { Recorder.stop() }
        }
    }
}

private fun liveLine(on: Boolean, live: LiveSender.State, now: Double): Pair<String, Color> {
    if (!on) return "Live off" to Secondary
    if (Pairing.watchLive) return "Live from your watch" to LiveColor
    live.refused?.let { return "Live off: $it" to Secondary }
    val s = live.sentAt ?: return (live.failing?.let { "Live: $it" } ?: "Live: starting") to OldColor
    return "● Live, ${OutText.age(now - s)} ago" to if (now - s < 60) LiveColor else OldColor
}

/** One page of the run screen, sized for the phone. */
@Composable
private fun PhonePage(page: RunPage, n: RunNow, units: Boolean) {
    val s = page.fit().slots
    Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.spacedBy(if (page.layout == PageLayout.HERO) 0.dp else 10.dp)) {
        when (page.layout) {
            PageLayout.ONE -> PhoneCell(s[0], n, 200.sp, Modifier.weight(1f), units)
            PageLayout.TWO -> {
                PhoneCell(s[0], n, 140.sp, Modifier.weight(1f), units)
                PhoneCell(s[1], n, 140.sp, Modifier.weight(1f), units)
            }
            PageLayout.THREE -> {
                PhoneCell(s[0], n, 170.sp, Modifier.weight(1.5f), units)
                Row(Modifier.weight(1f), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    PhoneCell(s[1], n, 72.sp, Modifier.weight(1f), units)
                    PhoneCell(s[2], n, 72.sp, Modifier.weight(1f), units)
                }
            }
            PageLayout.FOUR -> {
                Row(Modifier.weight(1f), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    PhoneCell(s[0], n, 90.sp, Modifier.weight(1f), units)
                    PhoneCell(s[1], n, 90.sp, Modifier.weight(1f), units)
                }
                Row(Modifier.weight(1f), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    PhoneCell(s[2], n, 90.sp, Modifier.weight(1f), units)
                    PhoneCell(s[3], n, 90.sp, Modifier.weight(1f), units)
                }
            }
            // One big, a pair split by a rule, a rule, two small along the bottom: no boxes.
            PageLayout.HERO -> {
                PhoneCell(s[0], n, 200.sp, Modifier.weight(0.42f), units, boxed = false)
                Row(Modifier.weight(0.32f)) {
                    PhoneCell(s[1], n, 110.sp, Modifier.weight(1f), units, boxed = false)
                    Box(Modifier.width(1.dp).fillMaxHeight().padding(vertical = 10.dp).background(Rule))
                    PhoneCell(s[2], n, 110.sp, Modifier.weight(1f), units, boxed = false)
                }
                Box(Modifier.fillMaxWidth().height(1.dp).background(Rule))
                Row(Modifier.weight(0.26f)) {
                    PhoneCell(s[3], n, 80.sp, Modifier.weight(1f), units, boxed = false)
                    PhoneCell(s[4], n, 80.sp, Modifier.weight(1f), units, boxed = false)
                }
            }
            // The radar of riders nearby is a watch page; here, Out now has everyone.
            PageLayout.RADAR -> Text("The radar of riders nearby shows on your watch. Out now shows everyone.",
                fontSize = 17.sp, color = Secondary, modifier = Modifier.padding(16.dp))
        }
    }
}

private val Rule = Color.White.copy(alpha = 0.18f)

/**
 * The label small in the corner, the value as big as the cell allows, centered. [units]: RunScreen.showUnits
 * (without its unit a number may grow 15%); [boxed]: on a card (the grid layouts) or bare (hero).
 */
@Composable
private fun PhoneCell(slot: Slot, n: RunNow, max: TextUnit, modifier: Modifier, units: Boolean = true, boxed: Boolean = true) {
    val f = slot.shown(n)
    val unit = units && f.unit.isNotEmpty()
    val color = when {
        f.warn -> OldColor
        slot.field.isSpeed -> LiveColor
        f.rider != null -> RiderColor.of(f.rider!!)
        slot.field.place -> PlaceColor
        slot.field == Field.ROUTE -> RouteGreen
        else -> Color.White
    }
    BoxWithConstraints(
        modifier.fillMaxWidth().fillMaxHeight().background(if (boxed) Card else Color.Transparent, RoundedCornerShape(14.dp))
            .padding(if (boxed) 14.dp else 8.dp).alpha(if (f.dim) 0.45f else 1f),
    ) {
        val density = LocalDensity.current
        // As tall as the cell allows (less the label), and narrow enough for the digits.
        val byHeight = with(density) { ((maxHeight - 28.dp) * 0.8f).toSp() }
        val chars = maxOf(2, f.value.length)
        val byWidth = with(density) { (maxWidth / (chars * 0.62f + if (unit) 1.2f else 0f)).toSp() }
        val size = minOf(if (units) max.value else max.value * 1.15f, byHeight.value, byWidth.value).coerceAtLeast(18f).sp
        Text(
            if (slot.field == Field.HEART_RATE) "HR (watch)" else f.label ?: slot.field.short,
            fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = Secondary, modifier = Modifier.align(Alignment.TopStart),
        )
        f.band?.let { RouteBand(it, Modifier.align(Alignment.BottomCenter).fillMaxWidth(0.7f).height(10.dp)) }
        Row(Modifier.align(Alignment.Center), verticalAlignment = Alignment.Bottom) {
            f.arrow?.let { CellArrow(it, color, with(density) { (size * 0.7f).toDp() }, Modifier.padding(bottom = (size.value * 0.15f).dp)) }
            Text(f.value, fontSize = size, fontWeight = FontWeight.Bold, color = color, maxLines = 1)
            if (unit) {
                Text(" " + f.unit, fontSize = maxOf(15f, size.value * 0.2f).sp, color = Secondary, maxLines = 1,
                    modifier = Modifier.padding(bottom = (size.value * 0.12f).dp))
            }
        }
    }
}

/** Hold 2 s to stop; letting go early keeps recording. */
@Composable
private fun HoldToStop(modifier: Modifier, action: () -> Unit) {
    val progress = remember { Animatable(0f) }
    val scope = rememberCoroutineScope()
    BoxWithConstraints(
        modifier.height(56.dp).clip(RoundedCornerShape(28.dp)).background(BadColor.copy(alpha = 0.35f)).pointerInput(Unit) {
            detectTapGestures(onPress = {
                val job = scope.launch {
                    progress.animateTo(1f, tween(2_000, easing = LinearEasing))
                    action()
                }
                tryAwaitRelease()
                if (progress.value < 1f) {
                    job.cancel()
                    scope.launch { progress.animateTo(0f, tween(200)) }
                }
            })
        },
    ) {
        Box(Modifier.fillMaxHeight().width(maxWidth * progress.value).background(BadColor))
        Text("Hold to stop", fontSize = 17.sp, fontWeight = FontWeight.Bold, modifier = Modifier.align(Alignment.Center))
    }
}

/** After Stop: the run in a few numbers and where its upload stands. */
@Composable
fun PhoneRunSummary(rec: Recorder.State) {
    val uploads by Uploads.log.collectAsState()
    val live by LiveSender.ui.collectAsState()
    val u = rec.doneId?.let { uploads[it] }
    val context = LocalContext.current
    var run by remember { mutableStateOf<String?>(null) } // the run this one went to (#71)
    LaunchedEffect(rec.doneId) { run = Runs.get(context).recorded(rec.header, rec.ended) }
    Column(Modifier.fillMaxSize().background(Color.Black).padding(20.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Text("Run saved", fontSize = 22.sp, fontWeight = FontWeight.SemiBold)
        Text(String.format(Locale.US, "%.1f km", (u?.summary?.meters ?: rec.meters) / 1000), fontSize = 48.sp, fontWeight = FontWeight.Bold)
        val facts = buildList {
            val s = rec.header?.started
            val e = rec.ended
            if (s != null && e != null) add(RunText.clock(e - s))
            rec.best?.let { add(String.format(Locale.US, "top %.1f km/h", it * 3.6)) }
        }
        Text(facts.joinToString(" · "), color = Secondary, fontSize = 16.sp)
        Text(u?.let { Uploads.line(it) } ?: "⏳ Saving", fontSize = 16.sp)
        rec.problem?.let { Text(it, color = OldColor, fontSize = 14.sp) }
        live.refused?.let { Text("Live was off: $it", color = OldColor, fontSize = 14.sp) }
        RateRun(run)
        Spacer(Modifier.weight(1f))
        Button(onClick = { Recorder.dismiss() }, modifier = Modifier.fillMaxWidth().height(52.dp)) { Text("Done", fontSize = 17.sp) }
    }
}

/** One rider, big: which way and how far, where, how fast. */
@Composable
fun RiderScreen(rider: String, session: String? = null) {
    val out by OutNow.ui.collectAsState()
    var now by remember { mutableDoubleStateOf(nowS()) }
    LaunchedEffect(Unit) {
        while (true) {
            now = nowS()
            delay(1_000)
        }
    }
    val r = remember(out, now) { OutNow.rows(now, null).let { rows ->
        rows.firstOrNull { it.rider == rider && it.session == session } ?: rows.firstOrNull { it.rider == rider }
    } }
    Column(Modifier.fillMaxSize().padding(20.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(16.dp)) {
        Text(rider.replaceFirstChar { it.uppercase() }, fontSize = 26.sp, fontWeight = FontWeight.Bold)
        if (r == null) {
            Text("${rider.replaceFirstChar { it.uppercase() }} isn't out any more.", color = Secondary)
            return@Column
        }
        Pointer(r.bearing, out.heading, RiderColor.of(rider), Modifier.size(200.dp))
        val m = r.meters
        if (m != null) {
            val (v, unit) = Geo.distance(m)
            Row(verticalAlignment = Alignment.Bottom) {
                Text(v, fontSize = 56.sp, fontWeight = FontWeight.Bold)
                Text(" $unit", fontSize = 20.sp, color = Secondary, modifier = Modifier.padding(bottom = 8.dp))
            }
        } else {
            Text("Finding where you are…", color = Secondary)
        }
        Text(r.placeLine, fontSize = 20.sp, textAlign = TextAlign.Center)
        val facts = buildList {
            r.speed?.takeIf { !r.ended }?.let { add(String.format(Locale.US, "%.0f km/h", it * 3.6)) }
            r.hr?.let { add("HR $it") }
            r.minutesOut?.let { add("$it min out") }
        }
        Text(facts.joinToString(" · "), color = Secondary, fontSize = 16.sp)
        Text(OutText.age(r.age) + " ago", color = if (r.age > 60) OldColor else Secondary, fontSize = 14.sp)
    }
}


// The run screen editor

/** Made-up values for the editor's preview. */
private fun sample(): RunNow {
    val now = nowS()
    return RunNow(
        now = now, started = now - 47 * 60 - 12, heartRate = 142.0, heartRateAt = now, speed = 6.4, max5 = 8.1, best = 9.3,
        meters = 12_400.0, windTop = WindAt("Kīhei", 21.0, 345, 120.0), windEnd = WindAt("Wailea", 16.0, 5, 300.0),
        eta = pro.downwind.wear.feed.Eta("Wailea", 3_200.0, 19.2, 10), sharing = true, liveSentAt = now - 4, lastFixAt = now,
        accuracy = 4.0, onFoilMeters = 10_660.0, paddleUps = 3,
        // Off Kanaha, for the Land and Beach fields.
        whereabouts = OutNow.whereabouts(20.912, -156.43),
    )
}

/** Where slot j sits on the round watch page. */
private fun slotName(layout: PageLayout, j: Int): String = when (layout) {
    PageLayout.ONE -> "Big slot"
    PageLayout.TWO -> listOf("Top", "Bottom")[j]
    PageLayout.THREE -> listOf("Middle (big)", "Top", "Bottom")[j]
    PageLayout.FOUR -> listOf("Top", "Left", "Right", "Bottom")[j]
    PageLayout.HERO -> listOf("Big", "Middle left", "Middle right", "Bottom left", "Bottom right")[j]
    PageLayout.RADAR -> ""
}

private fun PageLayout.label(): String = when (this) {
    PageLayout.ONE -> "One big"
    PageLayout.TWO -> "Two"
    PageLayout.THREE -> "One big + two"
    PageLayout.FOUR -> "Four, diamond"
    PageLayout.RADAR -> "Radar"
    PageLayout.HERO -> "One big, four small"
}

/**
 * Pages, each a layout with a field (and units) per slot, like a watch
 * face's complications. One Default set every activity uses, and an
 * activity's own once it's customized (#102). The phone's run pages use it,
 * and it goes to the Wear OS watch whenever it changes (Pairing).
 */
@Composable
fun RunScreenEditor() {
    val screen by RunPrefs.screen.collectAsState()
    val activities by RunPrefs.activities.collectAsState()
    /** The activity whose pages are shown; null: Default. */
    var editing by remember { mutableStateOf<String?>(null) }
    val activity = editing?.let { Activity.find(it, activities) }
    val own = activity?.let { screen.byActivity[it.slug] }
    fun set(s: RunScreen) = RunPrefs.setScreen(s)
    /** The pages being edited: Default's, or the activity's own. */
    val pages = if (activity == null) screen.pages else own ?: screen.pages
    fun setPages(ps: List<RunPage>) =
        if (activity == null) set(screen.copy(pages = ps)) else set(screen.copy(byActivity = screen.byActivity + (activity.slug to ps)))
    fun setPage(i: Int, p: RunPage) = setPages(pages.toMutableList().also { it[i] = p })
    val fields = RunScreen.fields(activity)
    LazyColumn(
        Modifier.fillMaxSize(),
        contentPadding = androidx.compose.foundation.layout.PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        item {
            Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Pill("Default", editing == null, mark = false) { editing = null }
                activities.forEach { a -> Pill(a.name, editing == a.slug, mark = a.slug in screen.byActivity) { editing = a.slug } }
            }
        }
        item {
            Text(
                if (activity == null) "Every activity uses Default until you customize it. A field that doesn't fit an activity shows a stand-in there (On foil: Avg speed; Paddle ups: Distance)."
                else "Fields offered are the ones that fit ${activity.name}. Paddle ups show only on a downwind.",
                fontSize = 13.sp, color = Secondary,
            )
        }
        if (activity != null && own == null) {
            // Not customized: what Default looks like for it, and the way in.
            item {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("${activity.name} uses Default", fontSize = 18.sp, fontWeight = FontWeight.SemiBold)
                    FilledTonalButton(onClick = {
                        setPages(screen.pages.map { it.fitted("foil" in activity.kinds, true) })
                    }) { Text("Customize for ${activity.name}") }
                }
            }
            screen.pagesFor(activity, true).forEachIndexed { i, page ->
                item(key = "preview-$i") {
                    Column(
                        Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp)).padding(14.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Text("Page ${i + 1}", fontSize = 18.sp, fontWeight = FontWeight.SemiBold)
                        WatchPreview(page.fit(), screen.showUnits)
                    }
                }
            }
        } else {
            pages.forEachIndexed { i, page0 ->
                val page = page0.fit()
                item(key = "page-${editing.orEmpty()}-$i") {
                    Column(
                        Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp)).padding(14.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Text("Page ${i + 1}", fontSize = 18.sp, fontWeight = FontWeight.SemiBold)
                        WatchPreview(page, screen.showUnits)
                        // Layout and slots change in one go, so nothing ever draws a layout with too few slots.
                        Choice("Layout", PageLayout.entries, page.layout, { it.label() }) { setPage(i, page.copy(layout = it).fit()) }
                        page.slots.forEachIndexed { j, slot ->
                            SlotRow(slot, slotName(page.layout, j), fields) { s ->
                                setPage(i, page.copy(slots = page.slots.toMutableList().also { it[j] = s }))
                            }
                        }
                        if (pages.size > 1) {
                            TextButton(onClick = { setPages(pages.filterIndexed { k, _ -> k != i }) }) {
                                Text("Remove this page", color = BadColor)
                            }
                        }
                    }
                }
            }
            item {
                FilledTonalButton(
                    onClick = { setPages(pages + RunPage.of(PageLayout.ONE, Field.SPEED)) },
                    enabled = pages.size < 5,
                ) { Text("Add a page") }
            }
            if (activity != null) {
                item {
                    TextButton(onClick = { set(screen.copy(byActivity = screen.byActivity - activity.slug)) }) {
                        Text("Back to Default", color = BadColor)
                    }
                }
            }
        }
        item { Text("Every activity", fontSize = 18.sp, fontWeight = FontWeight.SemiBold) }
        item {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Tap on each new 5-minute max", fontSize = 15.sp, modifier = Modifier.weight(1f))
                Switch(checked = screen.maxHaptic, onCheckedChange = { set(screen.copy(maxHaptic = it)) })
            }
        }
        item {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Show units (km/h, bpm…)", fontSize = 15.sp, modifier = Modifier.weight(1f))
                Switch(checked = screen.showUnits, onCheckedChange = { set(screen.copy(showUnits = it)) })
            }
        }
        item {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Ask to stop once ashore", fontSize = 15.sp, modifier = Modifier.weight(1f))
                Switch(checked = screen.askOnLand, onCheckedChange = { set(screen.copy(askOnLand = it)) })
            }
        }
        item {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Guide me on courses", fontSize = 15.sp, modifier = Modifier.weight(1f))
                Switch(checked = screen.guideRoute, onCheckedChange = { set(screen.copy(guideRoute = it)) })
            }
        }
        if (screen.guideRoute || screen.trustedEscorts.isNotEmpty()) {
            item {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("Say route cues and escort hints aloud (the watch says them when it records)", fontSize = 15.sp, modifier = Modifier.weight(1f))
                    Switch(checked = screen.routeSpoken, onCheckedChange = { set(screen.copy(routeSpoken = it)) })
                }
            }
        }
        item { Text("Trusted escorts", fontSize = 15.sp, fontWeight = FontWeight.Bold, modifier = Modifier.padding(top = 8.dp)) }
        item {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Trust my crews", fontSize = 15.sp, modifier = Modifier.weight(1f))
                Switch(checked = screen.trustCrews, onCheckedChange = { on ->
                    set(screen.copy(trustCrews = on))
                    if (on) LiveAlerts.loadCrews()
                })
            }
        }
        if (screen.trustedEscorts.isEmpty()) item { Text("None yet", fontSize = 15.sp, color = Secondary) }
        items(screen.trustedEscorts) { name ->
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(name.replaceFirstChar { it.uppercase() }, fontSize = 15.sp, modifier = Modifier.weight(1f))
                TextButton(onClick = { set(screen.copy(trustedEscorts = screen.trustedEscorts - name)) }) { Text("Remove") }
            }
        }
        item {
            Text(
                "Hints from these escorts (Go wider, Hazard, Head here…) show on the watch and phone during a Live run. " +
                    "Trust an escort from its card on the live map, or under the watch's radar during a run; anyone else's hints " +
                    "are ignored. Trust my crews also takes them from anyone in your crews.",
                fontSize = 13.sp, color = Secondary,
            )
        }
        if (activity == null) {
            item { TextButton(onClick = { set(screen.copy(pages = RunScreen.standard.pages)) }) { Text("Back to the standard pages") } }
        }
        item {
            Text(
                "Swipe between pages on the watch and here while recording. Changes go to the watch the next time it's in range.",
                fontSize = 13.sp, color = Secondary,
            )
        }
    }
}

/** An activity (or Default) to edit pages for; a dot marks one with its own. */
@Composable
private fun Pill(name: String, on: Boolean, mark: Boolean, pick: () -> Unit) {
    Row(
        Modifier.clip(CircleShape).background(if (on) LiveColor else Card).clickable(onClick = pick)
            .padding(horizontal = 14.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(5.dp),
    ) {
        Text(name, fontSize = 15.sp, color = if (on) Color.Black else Color.White, fontWeight = if (on) FontWeight.SemiBold else FontWeight.Normal)
        if (mark) Box(Modifier.size(6.dp).background(if (on) Color.Black else Color.White, CircleShape))
    }
}

@Composable
private fun SlotRow(slot: Slot, label: String, fields: List<Field>, set: (Slot) -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        // What the slot may show (RunScreen.fields), plus whatever it shows now.
        Choice(label, if (slot.field in fields) fields else fields + slot.field, slot.field, { it.label }) { set(slot.copy(field = it)) }
        if (slot.field.isSpeed) {
            Segmented(SpeedUnit.entries, slot.speed ?: SpeedUnit.KMH, { it.label }) { set(slot.copy(speed = it)) }
        } else if (slot.field.isDistance) {
            Segmented(DistanceUnit.entries, slot.distance ?: DistanceUnit.KM, { it.label }) { set(slot.copy(distance = it)) }
        } else if (slot.field == Field.RIDER) {
            val known by LiveAlerts.riders.collectAsState()
            val picks by RunPrefs.riderColors.collectAsState()
            LaunchedEffect(Unit) { LiveAlerts.loadRiders() }
            val names = (known.map { it.lowercase() } + picks.keys + listOfNotNull(slot.rider)).toSortedSet().toList()
            Choice("Who", listOf("") + names, slot.rider.orEmpty(), { if (it.isEmpty()) "Pick a rider" else it.replaceFirstChar { c -> c.uppercase() } }) {
                set(slot.copy(rider = it.ifEmpty { null }))
            }
        }
    }
}

/** A dropdown of named choices. */
@Composable
private fun <T> Choice(label: String, options: List<T>, value: T, name: (T) -> String, set: (T) -> Unit) {
    GearPicker(label, options.map(name), name(value), { n -> options.firstOrNull { name(it) == n }?.let(set) }, newLabel = null)
}

@Composable
private fun <T> Segmented(options: List<T>, value: T, name: (T) -> String, set: (T) -> Unit) {
    SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
        options.forEachIndexed { i, o ->
            SegmentedButton(
                selected = o == value,
                onClick = { set(o) },
                shape = SegmentedButtonDefaults.itemShape(i, options.size),
            ) { Text(name(o), maxLines = 1, overflow = TextOverflow.Clip) }
        }
    }
}

/** The page as a watch draws it, with made-up values, in a watch-sized round screen. */
@Composable
private fun WatchPreview(page: RunPage, units: Boolean) {
    val n = remember { sample() }
    val s = page.slots
    Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
        Column(
            Modifier.size(210.dp).clip(CircleShape).background(Color.Black)
                .padding(horizontal = if (page.layout == PageLayout.HERO) 18.dp else 30.dp,
                    vertical = if (page.layout == PageLayout.THREE || page.layout == PageLayout.FOUR || page.layout == PageLayout.HERO) 18.dp else 34.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            when (page.layout) {
                PageLayout.ONE -> MiniCell(s[0], n, 52.sp, Modifier.weight(1f).fillMaxWidth(), units)
                PageLayout.TWO -> {
                    MiniCell(s[0], n, 32.sp, Modifier.weight(1f).fillMaxWidth(), units)
                    MiniCell(s[1], n, 32.sp, Modifier.weight(1f).fillMaxWidth(), units)
                }
                PageLayout.THREE -> {
                    MiniSmall(s[1], n, Modifier.weight(1f).fillMaxWidth().padding(horizontal = 22.dp), labelBelow = false, units)
                    MiniCell(s[0], n, 38.sp, Modifier.weight(1.6f).fillMaxWidth(), units)
                    MiniSmall(s[2], n, Modifier.weight(1f).fillMaxWidth().padding(horizontal = 22.dp), labelBelow = true, units)
                }
                PageLayout.FOUR -> {
                    MiniSmall(s[0], n, Modifier.weight(1f).fillMaxWidth().padding(horizontal = 22.dp), labelBelow = false, units)
                    Row(Modifier.weight(1.5f).fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        MiniHalf(s[1], n, 22.sp, units)
                        MiniHalf(s[2], n, 22.sp, units)
                    }
                    MiniSmall(s[3], n, Modifier.weight(1f).fillMaxWidth().padding(horizontal = 22.dp), labelBelow = true, units)
                }
                // As the watch draws it: one big, a pair split by a rule, a rule, two small; no boxes.
                PageLayout.HERO -> {
                    MiniCell(s[0], n, 34.sp, Modifier.weight(0.42f).fillMaxWidth().padding(horizontal = 18.dp), units, boxed = false)
                    Row(Modifier.weight(0.32f).fillMaxWidth()) {
                        MiniCell(s[1], n, 20.sp, Modifier.weight(1f).fillMaxHeight(), units, boxed = false)
                        Box(Modifier.width(1.dp).fillMaxHeight().padding(vertical = 4.dp).background(Rule))
                        MiniCell(s[2], n, 20.sp, Modifier.weight(1f).fillMaxHeight(), units, boxed = false)
                    }
                    Box(Modifier.fillMaxWidth().padding(horizontal = 10.dp).height(1.dp).background(Rule))
                    Row(Modifier.weight(0.26f).fillMaxWidth().padding(horizontal = 22.dp)) {
                        MiniCell(s[3], n, 14.sp, Modifier.weight(1f).fillMaxHeight(), units, boxed = false)
                        MiniCell(s[4], n, 14.sp, Modifier.weight(1f).fillMaxHeight(), units, boxed = false)
                    }
                }
                PageLayout.RADAR -> Text("Radar of riders nearby, turned by the watch's compass. Scroll for who's out.",
                    fontSize = 12.sp, color = Secondary, modifier = Modifier.weight(1f))
            }
        }
    }
}

/** The watch's top or bottom slot: value and unit on one line, the label toward the edge. */
@Composable
private fun MiniSmall(slot: Slot, n: RunNow, modifier: Modifier, labelBelow: Boolean, units: Boolean) {
    val f = slot.shown(n)
    val color = when {
        f.warn -> OldColor
        slot.field.isSpeed -> LiveColor
        f.rider != null -> RiderColor.of(f.rider!!)
        slot.field.place -> PlaceColor
        slot.field == Field.HEART_RATE -> BadColor
        else -> Color.White
    }
    Column(
        modifier.background(Color.White.copy(alpha = 0.08f), RoundedCornerShape(8.dp)).padding(2.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
    ) {
        val label = @Composable { Text(f.label ?: slot.field.short, fontSize = 8.sp, fontWeight = FontWeight.SemiBold, color = color.copy(alpha = 0.8f)) }
        if (!labelBelow) label()
        Row(verticalAlignment = Alignment.Bottom) {
            f.arrow?.let { CellArrow(it, color, 12.dp, Modifier.padding(bottom = 3.dp)) }
            Text(f.value, fontSize = if (units) 16.sp else 18.sp, fontWeight = FontWeight.Bold, color = color, maxLines = 1)
            if (units && f.unit.isNotEmpty()) Text(" " + f.unit, fontSize = 8.sp, color = Secondary, maxLines = 1, modifier = Modifier.padding(bottom = 2.dp))
        }
        if (labelBelow) label()
    }
}

@Composable
private fun RowScope.MiniHalf(slot: Slot, n: RunNow, size: TextUnit, units: Boolean) =
    MiniCell(slot, n, size, Modifier.weight(1f).fillMaxHeight(), units)

@Composable
private fun MiniCell(slot: Slot, n: RunNow, size: TextUnit, modifier: Modifier, units: Boolean, boxed: Boolean = true) {
    val f = slot.shown(n)
    val color = when {
        f.warn -> OldColor
        slot.field.isSpeed -> LiveColor
        f.rider != null -> RiderColor.of(f.rider!!)
        slot.field.place -> PlaceColor
        slot.field == Field.HEART_RATE -> BadColor
        else -> Color.White
    }
    Column(
        modifier.background(Color.White.copy(alpha = if (boxed) 0.08f else 0f), RoundedCornerShape(8.dp)).padding(if (boxed) 3.dp else 1.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = if (boxed) Arrangement.SpaceBetween else Arrangement.Center,
    ) {
        Text(f.label ?: slot.field.short, fontSize = 8.sp, fontWeight = FontWeight.SemiBold, color = color.copy(alpha = 0.8f))
        Row(verticalAlignment = Alignment.CenterVertically) {
            f.arrow?.let { CellArrow(it, color, 12.dp) }
            Text(f.value, fontSize = if (units) size else size * 1.15f, fontWeight = FontWeight.Bold, color = color, maxLines = 1)
        }
        if (units && f.unit.isNotEmpty()) Text(f.unit, fontSize = 8.sp, color = Secondary, maxLines = 1)
    }
}

/** A field's arrow (Wind top / end: the way the wind blows, north up; Near: toward the rider), turned [turn] degrees from up. */
@Composable
private fun CellArrow(turn: Double, color: Color, size: androidx.compose.ui.unit.Dp, modifier: Modifier = Modifier) {
    androidx.compose.foundation.Canvas(modifier.size(size).padding(end = 2.dp)) {
        rotate(degrees = turn.toFloat()) {
            drawPath(arrowPath(center, this.size.width * 0.8f, this.size.height * 0.9f), color)
        }
    }
}

/** The divider above the routes in a destination list (#160). */
@Composable
private fun CoursesHeader() {
    Column(Modifier.fillMaxWidth().padding(top = 8.dp)) {
        HorizontalDivider(color = Color.Gray.copy(alpha = 0.4f))
        Text("Courses", fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = Color.Gray, modifier = Modifier.padding(start = 12.dp, top = 8.dp, bottom = 2.dp))
    }
}
