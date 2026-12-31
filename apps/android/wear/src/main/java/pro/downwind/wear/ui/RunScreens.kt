package pro.downwind.wear.ui

import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.ui.input.rotary.onRotaryScrollEvent
import androidx.compose.foundation.focusable
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.FocusRequester
import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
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
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.rotate
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLifecycleOwner
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.wear.compose.foundation.lazy.ScalingLazyColumn
import androidx.wear.compose.foundation.lazy.items
import androidx.wear.compose.foundation.lazy.rememberScalingLazyListState
import androidx.wear.compose.material.Chip
import androidx.wear.compose.material.ChipDefaults
import androidx.wear.compose.material.CompactChip
import androidx.wear.compose.material.Text
import androidx.wear.compose.material.ToggleChip
import androidx.wear.compose.material.ToggleChipDefaults
import java.util.Locale
import kotlin.math.roundToInt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import pro.downwind.wear.Runs
import pro.downwind.wear.feed.Activity
import pro.downwind.wear.feed.Beach
import pro.downwind.wear.feed.Destination
import pro.downwind.wear.feed.FeedTime
import pro.downwind.wear.feed.Field
import pro.downwind.wear.feed.FieldShown
import pro.downwind.wear.feed.Fix
import pro.downwind.wear.feed.GearName
import pro.downwind.wear.feed.GearPicks
import pro.downwind.wear.feed.Geo
import pro.downwind.wear.feed.Guidance
import pro.downwind.wear.feed.HintNow
import pro.downwind.wear.feed.PlaceGuide
import pro.downwind.wear.feed.GuideScreen
import pro.downwind.wear.feed.PageLayout
import pro.downwind.wear.feed.QuickMessage
import pro.downwind.wear.feed.Radar
import pro.downwind.wear.feed.RouteNow
import pro.downwind.wear.feed.Routes
import pro.downwind.wear.feed.RunNow
import pro.downwind.wear.feed.RunPage
import pro.downwind.wear.feed.RunScreen
import pro.downwind.wear.feed.RunText
import pro.downwind.wear.feed.SiteFiles
import pro.downwind.wear.feed.Slot
import pro.downwind.wear.feed.Spot
import pro.downwind.wear.feed.SpotFeed
import pro.downwind.wear.feed.Upload
import pro.downwind.wear.feed.WindEnds
import pro.downwind.wear.feed.shown
import pro.downwind.wear.feed.stateLine
import pro.downwind.wear.record.LiveSender
import pro.downwind.wear.record.Nearby
import pro.downwind.wear.record.OutNow
import pro.downwind.wear.record.Recorder
import pro.downwind.wear.record.RunPrefs
import pro.downwind.wear.record.RunUploads

// The run screens, as on the Apple Watch (apps/apple/App/RunViews.swift): Start,
// the run pages, hold-to-stop, and the summary.

private fun nowS() = System.currentTimeMillis() / 1000.0

/**
 * What the run is, its gear, Heading to and Live, then Start (#100, as on
 * the Apple Watch): one line for the activity with Downwind folded in, one
 * for the gear guess ("Gear" only when there's none). No spot to pick: the
 * run's spot comes from where the watch is. Asks for location, sensors and
 * notifications on the first Start, so Start never waits on anything else.
 */
@Composable
fun StartScreen(onDone: () -> Unit) {
    val context = LocalContext.current
    val gearList by RunPrefs.gearList.collectAsState()
    val activities by RunPrefs.activities.collectAsState()
    val choice by RunPrefs.choice.collectAsState()
    val activity = Activity.find(choice.slug, activities)
    val rec by Recorder.ui.collectAsState()
    val spot = remember { Recorder.nearSpot() }
    var gearPicked by remember { mutableStateOf(false) }
    var gear by remember { mutableStateOf(RunPrefs.guess(spot)) }
    // Another activity, or a fresh gear list: guess again unless they picked.
    LaunchedEffect(choice.slug, gearList) { if (!gearPicked) gear = RunPrefs.guess(spot) }
    // Every run starts live (Dustin 2026-12-29); off is for this run only.
    var live by remember { mutableStateOf(true) }
    var choosing by remember { mutableStateOf<String?>(null) }
    var denied by remember { mutableStateOf(false) }
    // Where they start and where they're headed (#62): the one last picked from this beach until they pick.
    val here = remember { Recorder.lastKnown() }
    val from = remember { here?.let { Beach.startOf(Fix(t = 0.0, lat = it.first, lon = it.second), OutNow.beaches) } }
    var dest by remember { mutableStateOf(from?.let(RunPrefs::destination)) }
    // The activity: the rider's usual at this beach (RunHabits) until they pick.
    var activityPicked by remember { mutableStateOf(false) }
    val habits = RunPrefs.gear.collectAsState().value.habits
    LaunchedEffect(habits) { if (!activityPicked) from?.let(RunPrefs::activityAt)?.let(RunPrefs::setChoice) }
    var destPicked by remember { mutableStateOf(false) }
    // Routes (#160), kept here so the list redraws once they've loaded: drawn before the launch load finished, it would never show them.
    var routes by remember { mutableStateOf(Routes.last) }
    LaunchedEffect(Unit) { withContext(Dispatchers.IO) { Routes.load(SiteFiles(context.applicationContext.cacheDir)) }?.let { routes = it } }

    val start = {
        val picks = GearPicks.final(gear, activity)
        RunPrefs.used(picks, spot)
        if (activityPicked) from?.let { RunPrefs.rememberActivity(it, choice) }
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
        add(Manifest.permission.BODY_SENSORS)
        if (Build.VERSION.SDK_INT >= 33) add(Manifest.permission.POST_NOTIFICATIONS)
    }.filter { context.checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED }

    val which = choosing
    if (which != null) {
        ScalingLazyColumn(
            modifier = Modifier.fillMaxSize().background(Color.Black),
            state = rememberScalingLazyListState(),
            contentPadding = PaddingValues(start = 10.dp, end = 10.dp, top = 24.dp, bottom = 40.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            when {
                which == "dest" -> {
                    item { Text("Heading to", fontSize = 14.sp, fontWeight = FontWeight.SemiBold) }
                    item {
                        Chip(onClick = { dest = null; destPicked = true; choosing = null }, label = { Text("None") },
                            colors = ChipDefaults.secondaryChipColors(), modifier = Modifier.fillMaxWidth())
                    }
                    items(Beach.destinations(here, OutNow.beaches, routes)) { b ->
                        Chip(
                            onClick = { dest = Destination(b); destPicked = true; choosing = null },
                            label = { Text(b.name, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                            colors = if (b.name == dest?.name && dest?.route == null) ChipDefaults.primaryChipColors() else ChipDefaults.secondaryChipColors(),
                            modifier = Modifier.fillMaxWidth(),
                        )
                    }
                    // Routes starting near here (#160), last under their own heading: the finish, guided along the route.
                    val choices = Beach.routeChoices(here, routes)
                    if (choices.isNotEmpty()) item { CoursesHeader() }
                    items(choices) { r ->
                        Chip(
                            onClick = { dest = Destination(r); destPicked = true; choosing = null },
                            label = { Text(r.finish.name ?: r.name, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                            secondaryLabel = { Text(r.name, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                            colors = if (dest?.route == r.route) ChipDefaults.primaryChipColors() else ChipDefaults.secondaryChipColors(),
                            modifier = Modifier.fillMaxWidth(),
                        )
                    }
                }
                which == "activity" -> {
                    // Downwind on top: it's the one that changes most.
                    item {
                        ToggleChip(
                            checked = choice.downwind,
                            onCheckedChange = { RunPrefs.setChoice(choice.copy(downwind = it)); activityPicked = true },
                            label = { Text("Downwind") },
                            toggleControl = { androidx.wear.compose.material.Switch(checked = choice.downwind) },
                            modifier = Modifier.fillMaxWidth(),
                        )
                    }
                    items(activities) { a ->
                        Chip(
                            onClick = { RunPrefs.setChoice(choice.copy(slug = a.slug)); activityPicked = true; gearPicked = false; choosing = null },
                            label = { Text(a.name, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                            colors = if (a.slug == choice.slug) ChipDefaults.primaryChipColors() else ChipDefaults.secondaryChipColors(),
                            modifier = Modifier.fillMaxWidth(),
                        )
                    }
                }
                which == "gear" -> {
                    item { Text("Gear", fontSize = 14.sp, fontWeight = FontWeight.SemiBold) }
                    items(activity.shownKinds) { kind ->
                        GearChip(kind.replaceFirstChar { it.uppercase() }, GearName.shown(gear[kind])) { choosing = "gear:$kind" }
                    }
                }
                else -> {
                    // One kind's gear. Unspecified: new gear, or not sure. It's set later on the phone.
                    val kind = which.removePrefix("gear:")
                    val cur = gear[kind]
                    val known = gearList.names(kind, activity.slug)
                    val names = (if (cur != null && GearPicks.isName(cur) && cur !in known) listOf(cur) else emptyList()) +
                        known + listOf(GearName.UNSPECIFIED)
                    item { Text(kind.replaceFirstChar { it.uppercase() }, fontSize = 14.sp, fontWeight = FontWeight.SemiBold) }
                    items(names) { n ->
                        Chip(
                            onClick = { gear = gear + (kind to n); gearPicked = true; choosing = "gear" },
                            label = { Text(GearName.shown(n), maxLines = 2, overflow = TextOverflow.Ellipsis) },
                            colors = if (n == cur) ChipDefaults.primaryChipColors() else ChipDefaults.secondaryChipColors(),
                            modifier = Modifier.fillMaxWidth(),
                        )
                    }
                }
            }
        }
        BackHandler { choosing = if (which.startsWith("gear:")) "gear" else null }
        return
    }

    ScalingLazyColumn(
        modifier = Modifier.fillMaxSize().background(Color.Black),
        state = rememberScalingLazyListState(),
        horizontalAlignment = Alignment.CenterHorizontally,
        contentPadding = PaddingValues(start = 10.dp, end = 10.dp, top = 24.dp, bottom = 40.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        item { LineChip(choice.label(activities), bold = true) { choosing = "activity" } }
        item {
            val summary = GearPicks.summary(gear, activity)
            LineChip(summary ?: "Gear", dim = summary == null) { choosing = "gear" }
        }
        item { GearChip("Heading to", dest?.name ?: "Not set") { choosing = "dest" } }
        item {
            ToggleChip(
                checked = live,
                onCheckedChange = { live = it },
                label = { Text("Live") },
                secondaryLabel = { Text("Followers see where you are", fontSize = 10.sp) },
                toggleControl = { androidx.wear.compose.material.Switch(checked = live) },
                modifier = Modifier.fillMaxWidth(),
            )
        }
        item {
            var keepOn by remember { mutableStateOf(RunPrefs.keepOn) }
            ToggleChip(
                checked = keepOn,
                onCheckedChange = { keepOn = it; RunPrefs.keepOn = it },
                label = { Text("Keep screen on") },
                secondaryLabel = { Text("Never the watch face; uses more battery", fontSize = 10.sp) },
                toggleControl = { androidx.wear.compose.material.Switch(checked = keepOn) },
                modifier = Modifier.fillMaxWidth(),
            )
        }
        val problem = if (denied) "Recording needs location: allow it for Downwind Pro in Settings." else rec.problem
        problem?.let { item { Text(it, fontSize = 11.sp, color = OldColor, textAlign = TextAlign.Center) } }
        item {
            Chip(
                onClick = { if (needed.isEmpty()) start() else ask.launch(needed.toTypedArray()) },
                label = { Text("Start", fontSize = 18.sp, fontWeight = FontWeight.Bold, textAlign = TextAlign.Center, modifier = Modifier.fillMaxWidth()) },
                colors = ChipDefaults.primaryChipColors(backgroundColor = Color(0xFF2EA043), contentColor = Color.Black),
                modifier = Modifier.fillMaxWidth(),
            )
        }
    }
}

/** One unlabelled line, "SUP foil downwind ›" or the gear guess. */
@Composable
private fun LineChip(text: String, bold: Boolean = false, dim: Boolean = false, onClick: () -> Unit) {
    Chip(
        onClick = onClick,
        label = {
            Text("$text ›", fontSize = 14.sp, fontWeight = if (bold) FontWeight.SemiBold else FontWeight.Normal,
                color = if (dim) Secondary else Color.White, maxLines = 1, overflow = TextOverflow.Ellipsis)
        },
        colors = ChipDefaults.secondaryChipColors(),
        modifier = Modifier.fillMaxWidth(),
    )
}

@Composable
private fun GearChip(label: String, value: String, onClick: () -> Unit) {
    Chip(
        onClick = onClick,
        label = { Text(label, fontSize = 12.sp, color = Secondary) },
        secondaryLabel = { Text(value, fontSize = 13.sp, color = Color.White, maxLines = 1, overflow = TextOverflow.Ellipsis) },
        colors = ChipDefaults.secondaryChipColors(),
        modifier = Modifier.fillMaxWidth(),
    )
}

/**
 * While recording: Stop on the left, then the stack of pages the crown
 * moves through (#202, MessagePages.kt): Need help, the quick messages,
 * guidance, the run pages, Who's out. The top line is for something wrong
 * (no GPS, live failing), else the last message's state on run pages. The
 * app locks its own screen during the run (hold 2 s to unlock).
 */
@Composable
fun RunView(rec: Recorder.State, feeds: Map<Spot, SpotFeed>, me: String? = null) {
    val live by LiveSender.ui.collectAsState()
    val near by Nearby.ui.collectAsState()
    var now by remember { mutableDoubleStateOf(nowS()) }
    LaunchedEffect(Unit) {
        while (true) {
            now = nowS()
            delay(1_000)
        }
    }
    val screen by RunPrefs.screen.collectAsState() // the phone app sets it; the standard pages until then
    val activities by RunPrefs.activities.collectAsState()
    val h = rec.header
    // The pages for the activity picked at the start (#102).
    val pages = screen.pagesFor(h?.activity, h?.downwind, activities)
    // Near or off the route, or just back (#163), or an escort's place (#160): a page above the run pages, turned to when it comes up.
    val guide = GuideScreen.pick(rec.route, near.place, now)
    val jump = guide?.jump
    val quick by RunPrefs.quickMessages.collectAsState() // the phone's list (You › Messages), else the starting one
    // the everyday ones, then Need help (StackPage.list puts it on top); one with no words is left out
    val messages = remember(quick) { quick.filter { QuickMessage.clean(it.text).isNotEmpty() } }
    val stack = remember(messages, guide != null, pages) { StackPage.list(messages, guide != null, pages) }
    // Stop on the left, the stack on the right (Stop needs the screen unlocked).
    val pager = rememberPagerState(initialPage = 1) { 2 }
    var at by remember { mutableStateOf<StackPage>(StackPage.Run(0)) }
    if (at !in stack) at = StackPage.Run(0).takeIf { it in stack } ?: stack.first()
    var moved by remember { mutableDoubleStateOf(nowS()) }
    var lastTurn by remember { mutableDoubleStateOf(nowS()) } // the crown's last movement
    var spinning by remember { mutableStateOf(false) } // turning up past Need help after holding still
    var turn by remember { mutableFloatStateOf(0f) } // crown pixels toward the next page
    var spin by remember { mutableFloatStateOf(0f) } // crown pixels past the top, on Need help
    var beforeGuide by remember { mutableStateOf<StackPage?>(null) }
    var jumped by remember { mutableStateOf<String?>(null) }
    var locked by remember { mutableStateOf(true) }
    var touched by remember { mutableDoubleStateOf(nowS()) }
    var lockHint by remember { mutableDoubleStateOf(0.0) }
    val stem = remember { StemButton.present() }
    val context = LocalContext.current
    LaunchedEffect(Unit) { RunMessages.init(context) }
    val queued by RunMessages.queued.collectAsState()
    val armed by RunMessages.armedAt.collectAsState()

    fun go(p: StackPage) {
        at = p
        moved = nowS()
        turn = 0f
        spin = 0f
        spinning = false
    }
    LaunchedEffect(jump) {
        if (jump != null && jump != jumped && StackPage.Guide in stack) {
            if (at != StackPage.Guide) beforeGuide = at
            pager.scrollToPage(1)
            go(StackPage.Guide)
        }
        jumped = jump
    }
    LaunchedEffect(guide == null) {
        if (guide == null) {
            if (at == StackPage.Guide) go(beforeGuide?.takeIf { it in stack } ?: StackPage.Run(0))
            beforeGuide = null
        }
    }
    // Tell the stem button what's on screen.
    LaunchedEffect(at, pager.currentPage) {
        RunMessages.showing = if (pager.currentPage != 1) RunMessages.Showing.Other else when (val p = at) {
            is StackPage.Help -> RunMessages.Showing.Help(p.q)
            is StackPage.Msg -> RunMessages.Showing.Message(p.q)
            else -> RunMessages.Showing.Other
        }
    }
    DisposableEffect(Unit) { onDispose { RunMessages.showing = RunMessages.Showing.Other } }
    LaunchedEffect(now) {
        // a message page left alone goes back to the run pages
        if ((at is StackPage.Help || at is StackPage.Msg) && now - moved > (if (at is StackPage.Help) IDLE_S * 2 else IDLE_S) &&
            !spinning && queued == null && armed == null) go(StackPage.Run(0))
        // the screen locks itself again after a while untouched
        if (!locked && now - touched > RELOCK_S) locked = true
    }
    // Stop turning for RESET_MS on Need help and it resets.
    LaunchedEffect(spin, spinning) {
        if (spinning) {
            delay(RESET_MS)
            spinning = false
            spin = 0f
            RunMessages.buzz(longArrayOf(0, 20, 60, 20))
        }
    }
    val focus = remember { FocusRequester() }

    val lead = h?.spot?.let { feeds[it]?.lead }
    val (windTop, windEnd) = WindEnds.winds(h?.spot, h?.spot?.let { feeds[it] }, rec.firstFix?.let { it.lat to it.lon },
        h?.destination?.let { it.lat to it.lon }, now)
    val n = RunNow(
        now = now, started = h?.started ?: now,
        heartRate = rec.heartRate?.bpm, heartRateAt = rec.heartRate?.t,
        speed = rec.speed?.takeIf { rec.speedAt?.let { at -> now - at <= 5 } == true },
        max5 = rec.max5, best = rec.best, meters = rec.meters,
        windTop = windTop, windEnd = windEnd, eta = rec.eta,
        sharing = (h?.live ?: false) && live.refused == null, liveSentAt = live.sentAt,
        lastFixAt = rec.lastFix?.t, accuracy = rec.lastFix?.acc,
        onFoilMeters = rec.onFoilMeters, paddleUps = rec.paddleUps,
        nearby = near.let { Nearby.rows(now, me) }, escorts = near.let { Nearby.escortRows(now) }, heading = Nearby.up(now), nearbyAt = near.at, nearbyFailing = near.failing,
        whereabouts = rec.lastFix?.let { OutNow.whereabouts(it.lat, it.lon) },
        route = rec.route,
        hint = near.let { Nearby.hint(now) },
        pins = rec.dropped,
    )
    // A full-screen message or the land ask is over the pages: the crown is its, not theirs, so a turn answers it
    // rather than turning pages underneath (#252, as on the Apple Watch). The pages take the crown back once it's gone.
    val covered = rec.landAsk != null || n.hint?.full == true
    LaunchedEffect(pager.currentPage, covered) {
        if (pager.currentPage == 1 && !covered) {
            delay(250) // after the message's own focus has let go
            runCatching { focus.requestFocus() }
        }
    }
    // Only while the page on screen has the radar or a Near field, or is Who's out, with the screen on, is anyone asked about riders nearby.
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val life by lifecycle.currentStateFlow.collectAsState()
    val runPage = (at as? StackPage.Run)?.let { pages.getOrNull(it.i) }?.takeIf { pager.currentPage == 1 }
    val wants = life.isAtLeast(Lifecycle.State.RESUMED) && (
        (pager.currentPage == 1 && at == StackPage.WhosOut) ||
            runPage?.let { p -> p.layout == PageLayout.RADAR || p.slots.any { it.field.nearby } } == true)
    LaunchedEffect(wants) { Nearby.show(wants) }
    // A Land or Beach field on screen: the compass turns their arrows when standing still (#119).
    val pointing = life.isAtLeast(Lifecycle.State.RESUMED) && runPage?.slots?.any { it.field.place } == true
    LaunchedEffect(pointing) { Nearby.point(pointing) }
    DisposableEffect(Unit) { onDispose { Nearby.show(false); Nearby.point(false) } }
    val f = rec.lastFix
    val top = rec.problem ?: live.refused?.let { "Live off: $it" } ?: live.failing?.let { "Live: $it" }
        ?: if (f == null) "No GPS yet (${rec.updates} updates)" else if (now - f.t > 5) "GPS lost ${(now - f.t).toInt()}s" else null
    val said = if (top == null && at is StackPage.Run) RunMessages.status(null, live, now) else null
    // a pin from the stem button (#193): said for 3 s, over anything else up there
    val pinned = rec.lastPin?.takeIf { now - it < 3 }?.let { "📍 Pin ${rec.pins} dropped" }

    Box(
        Modifier.fillMaxSize().background(Color.Black)
            // any touch while unlocked keeps it unlocked a while longer
            .pointerInput(Unit) {
                awaitPointerEventScope {
                    while (true) {
                        awaitPointerEvent(PointerEventPass.Initial)
                        touched = nowS()
                    }
                }
            },
    ) {
        HorizontalPager(state = pager, modifier = Modifier.fillMaxSize()) { i ->
            if (i == 0) StopPage(rec, lead?.dir)
            else Box(
                Modifier.fillMaxSize()
                    .onRotaryScrollEvent { e ->
                        val px = e.verticalScrollPixels
                        val idx = stack.indexOf(at)
                        val help = at is StackPage.Help && idx == 0
                        val t = nowS()
                        val stillFor = t - lastTurn
                        lastTurn = t
                        if (spinning) {
                            // Need help's ring: turning back cancels, stopping resets (the effect above)
                            if (px > 0) {
                                spinning = false
                                spin = 0f
                                RunMessages.buzz(longArrayOf(0, 20, 60, 20))
                            } else {
                                val before = (spin / SPIN_PX * 5).toInt()
                                spin += -px
                                if (spin >= SPIN_PX) {
                                    spinning = false
                                    spin = 0f
                                    (at as? StackPage.Help)?.let { RunMessages.sendNow(it.q) }
                                } else if ((spin / SPIN_PX * 5).toInt() > before) {
                                    RunMessages.buzz(longArrayOf(0, 25)) // a tick at each fifth
                                }
                            }
                        } else if (help && px < 0 && turn <= 0f) {
                            // past the top: only after holding the crown still on Need help, never mid-scroll (Dustin 2026-12-25)
                            if (stillFor >= STILL_S) {
                                spinning = true
                                spin = -px
                                RunMessages.buzz(longArrayOf(0, 80, 80, 80))
                            }
                        } else {
                            turn += px
                            val step = when {
                                turn >= PAGE_PX -> 1
                                turn <= -PAGE_PX -> -1
                                else -> 0
                            }
                            if (step != 0) {
                                val j = (idx + step).coerceIn(0, stack.size - 1)
                                if (j != idx) {
                                    go(stack[j])
                                    RunMessages.buzz(longArrayOf(0, 15))
                                } else turn = 0f
                            }
                        }
                        true
                    }
                    .focusRequester(focus).focusable(!covered),
            ) {
                when (val p = at) {
                    is StackPage.Help -> HelpPage(p.q, locked, stem, if (spinning) (spin / SPIN_PX).coerceIn(0.001f, 1f) else 0f, now - lastTurn >= STILL_S, now)
                    is StackPage.Msg -> MessagePage(p.q, p.n, stack.count { it is StackPage.Msg }, locked, stem, now)
                    StackPage.Guide -> when (guide) {
                        is GuideScreen.Route -> RouteGuideView(guide.route, guide.state, Nearby.up(now))
                        is GuideScreen.Place -> PlaceGuideView(guide.place, Nearby.up(now))
                        null -> {}
                    }
                    is StackPage.Run -> pages.getOrNull(p.i)?.let { pg ->
                        if (pg.layout == PageLayout.RADAR) RadarOnly(n) else PageView(pg, n, screen.showUnits)
                    }
                    StackPage.WhosOut -> WhosOutRunPage(n)
                }
                // where the crown is in the stack: a dot per page, Need help in red
                Column(Modifier.align(Alignment.CenterEnd).padding(end = 4.dp), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    stack.forEach { s ->
                        val on = s == at
                        val c = if (s is StackPage.Help) Color(0xFFFF5B5B) else Color.White
                        Box(Modifier.size(width = 4.dp, height = if (on) 9.dp else 4.dp).background(if (on) c else c.copy(alpha = 0.35f), CircleShape))
                    }
                }
            }
        }
        (pinned ?: top ?: said?.first)?.let {
            Text(
                it, fontSize = 10.sp, color = if (pinned != null) Color.White else if (top != null) OldColor else said?.second ?: OldColor, maxLines = 1, overflow = TextOverflow.Ellipsis,
                textAlign = TextAlign.Center,
                modifier = Modifier.align(Alignment.TopCenter).padding(top = 10.dp, start = 36.dp, end = 36.dp),
            )
        }
        val ask = rec.landAsk
        val route = rec.route
        val hint = n.hint
        if (ask != null) {
            LandAskView(ask, rec.meters, now - (h?.started ?: now))
        } else if (hint != null && hint.full) {
            HintView(hint, Nearby.up(now), route?.course) { Nearby.dismissHint(hint.hint.id) }
        }
        // The app's own lock while recording (Wear OS touch locks differ by watch, and may stop the crown too):
        // taps do nothing, the crown still moves the pages; hold 2 s anywhere to unlock.
        if (locked) {
            Box(
                Modifier.fillMaxSize().pointerInput(Unit) {
                    detectTapGestures(onPress = {
                        lockHint = nowS()
                        kotlinx.coroutines.coroutineScope {
                            val job = launch {
                                delay(UNLOCK_MS)
                                locked = false
                                touched = nowS()
                                RunMessages.buzz(longArrayOf(0, 40))
                            }
                            tryAwaitRelease()
                            job.cancel()
                        }
                    })
                },
            ) {
                if (now - lockHint < 3) {
                    Text(
                        "🔒 Hold 2 s to unlock", fontSize = 11.sp, color = Color.White,
                        modifier = Modifier.align(Alignment.BottomCenter).padding(bottom = 14.dp)
                            .background(Color.Black.copy(alpha = 0.7f), RoundedCornerShape(8.dp)).padding(horizontal = 6.dp, vertical = 2.dp),
                    )
                }
            }
        }
    }
}

/** One page of the run's stack (#202), top to bottom. */
sealed interface StackPage {
    data class Help(val q: QuickMessage) : StackPage
    data class Msg(val q: QuickMessage, val n: Int) : StackPage
    data object Guide : StackPage
    data class Run(val i: Int) : StackPage
    data object WhosOut : StackPage

    companion object {
        /** Need help, the messages (the first nearest the run pages), guidance, the run pages, Who's out under the radar. */
        fun list(messages: List<QuickMessage>, guide: Boolean, pages: List<RunPage>): List<StackPage> = buildList {
            messages.filter { it.urgent }.forEach { add(Help(it)) }
            messages.filter { !it.urgent }.mapIndexed { i, q -> Msg(q, i + 1) }.asReversed().forEach { add(it) }
            if (guide) add(Guide)
            pages.forEachIndexed { i, p ->
                add(Run(i))
                if (p.layout == PageLayout.RADAR && WhosOut !in this) add(WhosOut)
            }
            if (isEmpty()) add(Run(0))
        }
    }
}

/** Crown pixels per page, and past the top to send Need help (about 1½ turns): tune on a watch. */
private const val PAGE_PX = 60f
private const val SPIN_PX = 1200f
/** Need help by crown: held still this long first; stopping RESET_MS resets. */
private const val STILL_S = 3.0
private const val RESET_MS = 2_000L
private const val IDLE_S = 10.0
private const val RELOCK_S = 30.0
private const val UNLOCK_MS = 2_000L

/** A spare stem button the app can use (Galaxy Watch Ultra's Quick button and the like). */
object StemButton {
    fun present(): Boolean = android.view.KeyCharacterMap.deviceHasKey(android.view.KeyEvent.KEYCODE_STEM_1)

    fun isStem(code: Int) = code == android.view.KeyEvent.KEYCODE_STEM_1 ||
        code == android.view.KeyEvent.KEYCODE_STEM_2 || code == android.view.KeyEvent.KEYCODE_STEM_3
}

/** The note under a value, or for the Route field, where the run is across the corridor. */
@Composable
private fun NoteOrBand(f: FieldShown) {
    val b = f.band
    if (b != null) RouteBand(b, Modifier.width(64.dp).height(7.dp).padding(top = 1.dp))
    else f.note?.let { Text(it, fontSize = 9.sp, color = Secondary, maxLines = 1) }
}

/**
 * Where the run is across a route's corridor (#163): the corridor green in the middle 64%, the run a white tick;
 * past an edge the tick sits outside it. Mirrors RouteBand in apps/apple/Shared/RunPageView.swift.
 */
@Composable
private fun RouteBand(pos: Double, modifier: Modifier) {
    Canvas(modifier) {
        val w = size.width
        val h = size.height
        drawRoundRect(Color.White.copy(alpha = 0.15f), cornerRadius = androidx.compose.ui.geometry.CornerRadius(h / 2, h / 2))
        drawRect(RouteGreen.copy(alpha = 0.45f), topLeft = Offset(w * 0.18f, 0f), size = Size(w * 0.64f, h))
        val x = w / 2 + pos.coerceIn(-1.5, 1.5).toFloat() * w * 0.32f
        drawRect(Color.White, topLeft = Offset(x - 1.5f, -1f), size = Size(3f, h + 2f))
    }
}

private val RouteGreen = Color(0xFF30D158)

/**
 * Near or past a route's edge, or just back on it (#163): a page of its own, yellow, red or green, with a big
 * arrow and the way to steer in words ("Veer right", "Turn right"). It goes once the run is back on route.
 */
@Composable
private fun RouteGuideView(route: RouteNow, state: Guidance.State, heading: Double?) {
    val g = route.guidance
    val (bg, fg) = when (state) {
        Guidance.State.NEAR -> Color(0xFF3A2A00) to Color(0xFFFFD60A)
        Guidance.State.OFF -> Color(0xFF5C0B08) to Color.White
        Guidance.State.ON -> Color(0xFF0B3A17) to RouteGreen
    }
    Box(Modifier.fillMaxSize().background(bg), contentAlignment = Alignment.Center) {
        Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.padding(horizontal = 18.dp)) {
            if (state == Guidance.State.ON || g == null) {
                Text("✓", fontSize = 52.sp, fontWeight = FontWeight.Black, color = fg)
                Text("Back on course", fontSize = 15.sp, fontWeight = FontWeight.Bold, color = Color.White)
            } else {
                FieldArrow(route.turn(heading) ?: 0.0, fg, 64.dp)
                Text(route.headline, fontSize = 18.sp, fontWeight = FontWeight.Bold, color = fg)
                val (v, u) = Geo.distance(g.edgeMeters)
                Text(
                    if (state == Guidance.State.OFF) route.backIn?.let { "Back on course in ${RouteNow.minutes(it)} · $v $u out" } ?: "Off course, $v $u out · steer ${g.back.roundToInt() % 360}°" else "Approaching edge $v $u · ${route.name}",
                    fontSize = 11.sp, color = Color.White, textAlign = TextAlign.Center, maxLines = 2,
                )
                RouteBand(g.pos, Modifier.padding(top = 6.dp).width(110.dp).height(8.dp))
            }
        }
    }
}

/**
 * An escort's place on the guidance page (Dustin 2026-12-24): blue with an arrow at a place to go; yellow (in the way)
 * or red (inside it) with the way to steer from a place to avoid; green just after. Mirrors PlaceGuideView in
 * apps/apple/Shared/RunPageView.swift.
 */
@Composable
private fun PlaceGuideView(place: PlaceGuide, heading: Double?) {
    val (bg, fg) = when (place.state) {
        PlaceGuide.State.GO -> Color(0xFF05214D) to Color(0xFF59B3FF)
        PlaceGuide.State.AHEAD -> Color(0xFF3A2A00) to Color(0xFFFFD60A)
        PlaceGuide.State.INSIDE -> Color(0xFF5C0B08) to Color.White
        PlaceGuide.State.REACHED, PlaceGuide.State.CLEAR -> Color(0xFF0B3A17) to RouteGreen
    }
    Box(Modifier.fillMaxSize().background(bg), contentAlignment = Alignment.Center) {
        Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.padding(horizontal = 18.dp)) {
            Text("${place.icon} ${place.from}", fontSize = 11.sp, fontWeight = FontWeight.Bold, color = Color.White.copy(alpha = 0.85f), maxLines = 1)
            val a = place.turn(heading)
            when {
                place.state == PlaceGuide.State.REACHED || place.state == PlaceGuide.State.CLEAR ->
                    Text("✓", fontSize = 52.sp, fontWeight = FontWeight.Black, color = fg)
                a != null -> FieldArrow(a, fg, 64.dp)
                else -> Text(place.hint.symbol, fontSize = 44.sp)
            }
            Text(place.headline, fontSize = 18.sp, fontWeight = FontWeight.Bold, color = fg, textAlign = TextAlign.Center, maxLines = 2)
            Text(place.words, fontSize = 11.sp, color = Color.White, textAlign = TextAlign.Center, maxLines = 2)
        }
    }
}

/**
 * An escort's or crew-mate's message filling the screen (#164, #171), in the color its sender picked. One asking for an
 * acknowledgement stays until a tap or a turn of the crown; others go after a minute, or sooner the same way. Mirrors HintView in
 * apps/apple/Shared/RunPageView.swift.
 */
@Composable
private fun HintView(hint: HintNow, heading: Double?, course: Double?, dismiss: () -> Unit) {
    val h = hint.hint
    val fg = if (h.tint.darkText) Color.Black else Color.White
    val focus = remember { FocusRequester() }
    var turned by remember { mutableFloatStateOf(0f) }
    LaunchedEffect(h.id) { runCatching { focus.requestFocus() } }
    Box(
        Modifier.fillMaxSize().background(Color(h.tint.argb)).clickable(onClick = dismiss)
            // A turn of the crown acknowledges: easier than a tap with wet hands.
            .onRotaryScrollEvent {
                turned += it.verticalScrollPixels
                if (kotlin.math.abs(turned) > 60f) {
                    turned = 0f
                    dismiss()
                }
                true
            }
            .focusRequester(focus).focusable(),
        contentAlignment = Alignment.Center,
    ) {
        Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.padding(horizontal = 18.dp)) {
            Text("${hint.icon} ${hint.from}", fontSize = 12.sp, fontWeight = FontWeight.Bold, color = fg.copy(alpha = 0.85f), maxLines = 1)
            val b = hint.bearing
            if (b != null && h.arrow) {
                FieldArrow(Radar.turn(b, course ?: heading), fg, 60.dp)
            } else {
                Text(h.symbol, fontSize = 44.sp)
            }
            Text(h.title, fontSize = 22.sp, fontWeight = FontWeight.ExtraBold, color = fg, textAlign = TextAlign.Center, maxLines = 3)
            hint.distance?.let { Text(it, fontSize = 11.sp, color = fg) }
            // says how either way (Dustin 2026-12-24: one couldn't be put away)
            Text(
                if (h.needsAck) "Tap or turn the crown" else "Tap or turn the crown to close", fontSize = 11.sp, fontWeight = FontWeight.Bold, color = fg,
                modifier = Modifier.padding(top = 4.dp).background(Color.Black.copy(alpha = if (h.needsAck) 0.3f else 0.18f), RoundedCornerShape(10.dp))
                    .padding(horizontal = 8.dp, vertical = 4.dp),
            )
        }
    }
}

/**
 * Ashore at a beach after being out (#141): stop, or keep going. Over the
 * run pages; Keep going asks again only after the run is back on the water.
 */
@Composable
private fun LandAskView(beach: String, meters: Double, seconds: Double) {
    val s = seconds.toInt()
    val dist = if (meters < 1000) "${(meters / 10).roundToInt() * 10} m" else String.format(Locale.US, "%.1f km", meters / 1000)
    ScalingLazyColumn(
        modifier = Modifier.fillMaxSize().background(Color.Black),
        state = rememberScalingLazyListState(),
        contentPadding = PaddingValues(start = 12.dp, end = 12.dp, top = 28.dp, bottom = 40.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        item { Text("Landed at $beach", fontSize = 16.sp, fontWeight = FontWeight.Bold, textAlign = TextAlign.Center) }
        item {
            Text("Stop recording? $dist · ${s / 3600}:${String.format(Locale.US, "%02d:%02d", s / 60 % 60, s % 60)}",
                fontSize = 12.sp, color = Secondary, textAlign = TextAlign.Center)
        }
        item {
            Chip(
                onClick = { Recorder.stop() },
                label = { Text("Stop", fontWeight = FontWeight.Bold, textAlign = TextAlign.Center, modifier = Modifier.fillMaxWidth()) },
                colors = ChipDefaults.primaryChipColors(backgroundColor = Color(0xFFFF453A), contentColor = Color.White),
                modifier = Modifier.fillMaxWidth(),
            )
        }
        item {
            Chip(
                onClick = { Recorder.keepGoing() },
                label = { Text("Keep going", textAlign = TextAlign.Center, modifier = Modifier.fillMaxWidth()) },
                colors = ChipDefaults.secondaryChipColors(),
                modifier = Modifier.fillMaxWidth(),
            )
        }
    }
}

/**
 * One page: its layout's slots, inside the round screen. Three is small,
 * big, small stacked (the first slot is the big one); four is a diamond:
 * top, two across the middle, bottom; hero is one big, a pair split by a
 * rule, two small along the bottom, no boxes. Nothing sits in the curve.
 * [units]: RunScreen.showUnits.
 */
@Composable
private fun PageView(page: RunPage, n: RunNow, units: Boolean) {
    val s = page.fit().slots // never index past a short page from the phone
    if (page.layout == PageLayout.HERO) return HeroPage(s, n, units)
    val round = page.layout == PageLayout.THREE || page.layout == PageLayout.FOUR
    Column(
        Modifier.fillMaxSize().padding(horizontal = 22.dp, vertical = if (round) 16.dp else 26.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        // The top and bottom of the circle are narrow.
        val edge = Modifier.fillMaxWidth().padding(horizontal = 26.dp)
        when (page.layout) {
            PageLayout.ONE -> Cell(s[0], n, 60.sp, Modifier.weight(1f).fillMaxWidth(), units)
            PageLayout.TWO -> {
                Cell(s[0], n, 38.sp, Modifier.weight(1f).fillMaxWidth(), units)
                Cell(s[1], n, 38.sp, Modifier.weight(1f).fillMaxWidth(), units)
            }
            PageLayout.THREE -> {
                SmallCell(s[1], n, 20.sp, edge.weight(1f), labelBelow = false, units)
                Cell(s[0], n, 48.sp, Modifier.weight(1.6f).fillMaxWidth(), units)
                SmallCell(s[2], n, 20.sp, edge.weight(1f), labelBelow = true, units)
            }
            PageLayout.FOUR -> {
                SmallCell(s[0], n, 20.sp, edge.weight(1f), labelBelow = false, units)
                Row(Modifier.weight(1.5f).fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    HalfCell(s[1], n, 28.sp, units)
                    HalfCell(s[2], n, 28.sp, units)
                }
                SmallCell(s[3], n, 20.sp, edge.weight(1f), labelBelow = true, units)
            }
            PageLayout.RADAR, PageLayout.HERO -> {} // drawn by RadarPage, HeroPage
        }
    }
}

private fun fieldColor(slot: Slot, f: FieldShown): Color = when {
    f.warn -> OldColor
    slot.field.isSpeed -> LiveColor
    slot.field == Field.HEART_RATE -> BadColor
    slot.field.nearby -> f.rider?.let(::riderColor) ?: NearColor
    slot.field.place -> PlaceColor
    slot.field == Field.ROUTE -> RouteGreen
    else -> Color.White
}

/** A slot at the top or bottom of the circle: value and unit on one line, the label toward the edge. */
@Composable
private fun SmallCell(slot: Slot, n: RunNow, size: TextUnit, modifier: Modifier, labelBelow: Boolean, units: Boolean) {
    val f = slot.shown(n)
    val color = fieldColor(slot, f)
    Column(
        modifier.background(Color.White.copy(alpha = 0.08f), RoundedCornerShape(10.dp)).padding(3.dp).alpha(if (f.dim) 0.45f else 1f),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
    ) {
        val label = @Composable { Text(f.label ?: slot.field.short, fontSize = 9.sp, fontWeight = FontWeight.SemiBold, color = color.copy(alpha = 0.8f)) }
        if (!labelBelow) label()
        Row(verticalAlignment = Alignment.Bottom) {
            f.arrow?.let { FieldArrow(it, color, 14.dp) }
            Text(f.value, fontSize = if (units) size else size * 1.15f, fontWeight = FontWeight.Bold, color = color, maxLines = 1)
            if (units && f.unit.isNotEmpty()) Text(" " + f.unit, fontSize = 9.sp, color = Secondary, maxLines = 1, modifier = Modifier.padding(bottom = 3.dp))
        }
        NoteOrBand(f)
        if (labelBelow) label()
    }
}

@Composable
private fun RowScope.HalfCell(slot: Slot, n: RunNow, size: TextUnit, units: Boolean) =
    Cell(slot, n, size, Modifier.weight(1f).fillMaxSize(), units)

@Composable
private fun Cell(slot: Slot, n: RunNow, size: TextUnit, modifier: Modifier, units: Boolean) {
    val f = slot.shown(n)
    val color = fieldColor(slot, f)
    Column(
        modifier.background(Color.White.copy(alpha = 0.08f), RoundedCornerShape(10.dp)).padding(5.dp).alpha(if (f.dim) 0.45f else 1f),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.SpaceBetween,
    ) {
        Text(f.label ?: slot.field.short, fontSize = 9.sp, fontWeight = FontWeight.SemiBold, color = color.copy(alpha = 0.8f))
        Row(verticalAlignment = Alignment.CenterVertically) {
            f.arrow?.let { FieldArrow(it, color, 20.dp) }
            Text(f.value, fontSize = if (units) size else size * 1.15f, fontWeight = FontWeight.Bold, color = color, maxLines = 1)
        }
        if (units && f.unit.isNotEmpty()) Text(f.unit, fontSize = 9.sp, color = Secondary, maxLines = 1)
        NoteOrBand(f)
    }
}

/**
 * Hero: one big number (42%), a pair split by a thin rule (32%), a thin
 * rule, two small along the bottom. No boxes, so each number gets more room;
 * the big one and the bottom pair stay in from the curve. Mirrors
 * apps/apple/Shared/RunPageView.swift.
 */
@Composable
private fun HeroPage(s: List<Slot>, n: RunNow, units: Boolean) {
    Column(Modifier.fillMaxSize().padding(horizontal = 16.dp, vertical = 18.dp)) {
        BareCell(s[0], n, 50.sp, Modifier.weight(0.42f).fillMaxWidth().padding(horizontal = 22.dp), units)
        Row(Modifier.weight(0.32f).fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            BareCell(s[1], n, 30.sp, Modifier.weight(1f).fillMaxHeight(), units)
            Box(Modifier.width(1.dp).fillMaxHeight().padding(vertical = 6.dp).background(RuleColor))
            BareCell(s[2], n, 30.sp, Modifier.weight(1f).fillMaxHeight(), units)
        }
        Box(Modifier.fillMaxWidth().padding(horizontal = 12.dp).height(1.dp).background(RuleColor))
        Row(Modifier.weight(0.26f).fillMaxWidth().padding(horizontal = 26.dp)) {
            BareCell(s[3], n, 22.sp, Modifier.weight(1f).fillMaxHeight(), units)
            BareCell(s[4], n, 22.sp, Modifier.weight(1f).fillMaxHeight(), units)
        }
    }
}

private val RuleColor = Color.White.copy(alpha = 0.18f)

/** A hero number with no box: label over it, as big as [max] or the cell allows (15% more without its unit). */
@Composable
private fun BareCell(slot: Slot, n: RunNow, max: TextUnit, modifier: Modifier, units: Boolean) {
    val f = slot.shown(n)
    val color = fieldColor(slot, f)
    val unit = units && f.unit.isNotEmpty()
    BoxWithConstraints(modifier.padding(2.dp).alpha(if (f.dim) 0.45f else 1f), contentAlignment = Alignment.Center) {
        val density = LocalDensity.current
        val byHeight = with(density) { ((maxHeight - 12.dp) * 0.8f).toSp() }
        val chars = maxOf(2, f.value.length)
        val byWidth = with(density) {
            (maxWidth / (chars * 0.6f + (if (unit) f.unit.length * 0.3f + 0.3f else 0f) + (if (f.arrow != null) 0.7f else 0f))).toSp()
        }
        val top = if (units) max.value else max.value * 1.15f
        val size = minOf(top, byHeight.value, byWidth.value).coerceAtLeast(10f).sp
        Column(horizontalAlignment = Alignment.CenterHorizontally) {
            Text(f.label ?: slot.field.short, fontSize = 9.sp, fontWeight = FontWeight.SemiBold, color = color.copy(alpha = 0.8f), maxLines = 1)
            Row(verticalAlignment = Alignment.Bottom) {
                f.arrow?.let { FieldArrow(it, color, with(density) { (size * 0.6f).toDp() }) }
                Text(f.value, fontSize = size, fontWeight = FontWeight.Bold, color = color, maxLines = 1)
                if (unit) Text(" " + f.unit, fontSize = maxOf(9f, size.value * 0.25f).sp, color = Secondary, maxLines = 1,
                    modifier = Modifier.padding(bottom = (size.value * 0.1f).dp))
            }
            f.band?.let { RouteBand(it, Modifier.width(56.dp).height(6.dp)) }
        }
    }
}

/** The Near field's arrow: toward the rider as you look (0: straight up). */
@Composable
private fun FieldArrow(turn: Double, color: Color, size: androidx.compose.ui.unit.Dp) {
    Canvas(Modifier.size(size).padding(end = 2.dp)) {
        rotate(turn.toFloat()) { drawPath(arrowPath(center, this.size.width * 0.8f, this.size.height * 0.9f), color) }
    }
}

private val NearColor = Color(0xFF63E6BE)
private val PlaceColor = Color(0xFF5AC8FA)

/** Hold the ring for 2 s to stop; letting go early keeps recording. */
@Composable
private fun StopPage(rec: Recorder.State, windFrom: Int?) {
    val progress = remember { Animatable(0f) }
    val scope = rememberCoroutineScope()
    val live = rec.header?.live ?: false
    var picking by remember { mutableStateOf(false) }
    val list = rememberScalingLazyListState()
    val here = rec.lastFix?.let { it.lat to it.lon }
    val choices = if (picking) Beach.destinations(here, OutNow.beaches) else emptyList()
    val suggested = if (picking) Beach.downwind(here, Beach.toward(Recorder.course, windFrom), OutNow.beaches)?.name else null
    // Open on the current one, else the nearest downwind (items before the beaches: ring, note, Live, Heading to, None).
    LaunchedEffect(picking) {
        if (!picking) return@LaunchedEffect
        val i = choices.indexOfFirst { it.name == (rec.header?.destination?.name ?: suggested) }
        if (i >= 0) list.animateScrollToItem(5 + i)
    }
    ScalingLazyColumn(
        modifier = Modifier.fillMaxSize(),
        state = list,
        horizontalAlignment = Alignment.CenterHorizontally,
        contentPadding = PaddingValues(start = 14.dp, end = 14.dp, top = 24.dp, bottom = 36.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        item {
            Box(
                Modifier.size(92.dp).pointerInput(Unit) {
                    detectTapGestures(onPress = {
                        val job = scope.launch {
                            progress.animateTo(1f, tween(2_000, easing = LinearEasing))
                            Recorder.stop()
                        }
                        tryAwaitRelease()
                        if (progress.value < 1f) {
                            job.cancel()
                            scope.launch { progress.animateTo(0f, tween(200)) }
                        }
                    })
                },
                contentAlignment = Alignment.Center,
            ) {
                Canvas(Modifier.fillMaxSize()) {
                    val w = 8.dp.toPx()
                    val inset = w / 2
                    val sz = Size(size.width - w, size.height - w)
                    drawArc(BadColor.copy(alpha = 0.25f), 0f, 360f, false, Offset(inset, inset), sz, style = Stroke(w))
                    drawArc(BadColor, -90f, 360f * progress.value, false, Offset(inset, inset), sz, style = Stroke(w, cap = StrokeCap.Round))
                }
                Text(if (rec.phase == Recorder.Phase.SAVING) "Saving" else "Hold", fontSize = 16.sp, fontWeight = FontWeight.SemiBold, color = BadColor)
            }
        }
        item {
            Text("Hold 2 s to stop. Let go early and it keeps recording.", fontSize = 11.sp, color = Secondary, textAlign = TextAlign.Center)
        }
        item {
            ToggleChip(
                checked = live,
                onCheckedChange = { Recorder.setLive(it) },
                label = { Text("Live") },
                toggleControl = { androidx.wear.compose.material.Switch(checked = live) },
                colors = ToggleChipDefaults.toggleChipColors(),
                modifier = Modifier.fillMaxWidth(),
            )
        }
        // Where they mean to finish (#62): viewers see an ETA. Tap to pick
        // from the beaches nearby; pick again to change it.
        val dest = rec.header?.destination
        item {
            Chip(
                onClick = { picking = !picking },
                label = { Text("Heading to", maxLines = 1) },
                secondaryLabel = { Text(dest?.name ?: "Not set", maxLines = 1, overflow = TextOverflow.Ellipsis) },
                colors = ChipDefaults.secondaryChipColors(),
                modifier = Modifier.fillMaxWidth(),
            )
        }
        if (picking) {
            item {
                CompactChip(
                    onClick = { Recorder.setDestination(null); picking = false },
                    label = { Text("None") },
                    colors = ChipDefaults.secondaryChipColors(),
                )
            }
            items(choices) { b ->
                val far = here?.let { Geo.distance(Geo.meters(it.first, it.second, b.lat, b.lon)) }?.let { "${it.first} ${it.second}" }
                val sub = listOfNotNull(far, "downwind".takeIf { b.name == suggested }).joinToString(" · ").takeIf { it.isNotEmpty() }
                Chip(
                    onClick = { Recorder.setDestination(Destination(b)); picking = false },
                    label = { Text(b.name, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                    secondaryLabel = if (sub != null) ({ Text(sub, maxLines = 1) }) else null,
                    colors = if (b.name == dest?.name || (dest == null && b.name == suggested)) ChipDefaults.primaryChipColors()
                        else ChipDefaults.secondaryChipColors(),
                    modifier = Modifier.fillMaxWidth(),
                )
            }
            // Routes starting near here (#160), after the beaches under their own heading, so the scroll above still lands.
            val routes = if (picking) Beach.routeChoices(here) else emptyList()
            if (routes.isNotEmpty()) item { CoursesHeader() }
            items(routes) { r ->
                Chip(
                    onClick = { Recorder.setDestination(Destination(r)); picking = false },
                    label = { Text(r.finish.name ?: r.name, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                    secondaryLabel = { Text("${r.name} (guided)", maxLines = 1, overflow = TextOverflow.Ellipsis) },
                    colors = if (dest?.route == r.route) ChipDefaults.primaryChipColors() else ChipDefaults.secondaryChipColors(),
                    modifier = Modifier.fillMaxWidth(),
                )
            }
        }
    }
}

/** The divider above the routes in a destination list (#160). */
@Composable
private fun CoursesHeader() {
    Text("Courses", fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = Color.Gray,
        modifier = Modifier.fillMaxWidth().padding(top = 10.dp, start = 8.dp))
}

/** After Stop: the run in a few numbers and where it stands. */
@Composable
fun SummaryScreen(rec: Recorder.State) {
    val uploads by RunUploads.log.collectAsState()
    val notLinked by RunUploads.notLinkedUntil.collectAsState()
    val live by LiveSender.ui.collectAsState()
    val u = rec.doneId?.let { uploads[it] }
    val context = LocalContext.current
    var run by remember { mutableStateOf<String?>(null) } // the run this one went to (#71)
    LaunchedEffect(rec.doneId) { run = Runs.get(context).recorded(rec.header, rec.ended) }
    ScalingLazyColumn(
        modifier = Modifier.fillMaxSize().background(Color.Black),
        state = rememberScalingLazyListState(),
        horizontalAlignment = Alignment.CenterHorizontally,
        contentPadding = PaddingValues(start = 14.dp, end = 14.dp, top = 24.dp, bottom = 40.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        item { Text("Run saved", fontSize = 15.sp, fontWeight = FontWeight.SemiBold) }
        item {
            val km = (u?.summary?.meters ?: rec.meters) / 1000
            Text(String.format(Locale.US, "%.1f km", km), fontSize = 32.sp, fontWeight = FontWeight.Bold)
        }
        item { Text(facts(rec, u), fontSize = 11.sp, color = Secondary, textAlign = TextAlign.Center) }
        item {
            Text(
                u?.stateLine(notLinked > System.currentTimeMillis()) ?: "⏳ Saving", fontSize = 12.sp, textAlign = TextAlign.Center,
                modifier = Modifier.fillMaxWidth().background(LiveColor.copy(alpha = 0.15f), RoundedCornerShape(8.dp)).padding(6.dp),
            )
        }
        rec.problem?.let { item { Text(it, fontSize = 11.sp, color = OldColor, textAlign = TextAlign.Center) } }
        live.refused?.let { item { Text("Live was off: $it", fontSize = 11.sp, color = OldColor, textAlign = TextAlign.Center) } }
        if (run != null) item { RateRun(run) }
        item {
            CompactChip(onClick = { Recorder.dismiss() }, label = { Text("Done") }, colors = ChipDefaults.secondaryChipColors())
        }
    }
}

private fun facts(rec: Recorder.State, u: Upload?): String {
    val out = mutableListOf<String>()
    val started = rec.header?.started
    val ended = rec.ended
    if (started != null && ended != null) out += RunText.clock(ended - started)
    rec.best?.let { out += String.format(Locale.US, "top %.1f km/h", it * 3.6) }
    if (rec.beats > 0) out += "avg HR ${(rec.beatSum / rec.beats).toInt()}"
    if (out.isEmpty()) u?.summary?.duration?.let { out += RunText.clock(it) }
    return out.joinToString(" · ")
}

/** The runs recorded on this watch (the last 10), newest first, with where each one stands. On the name page. */
@Composable
fun RecentRuns(uploads: List<Upload>, notLinked: Boolean) {
    Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Text("Runs", fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
        if (uploads.isEmpty()) Text("None recorded on this watch yet.", fontSize = 11.sp, color = Secondary, textAlign = TextAlign.Center)
        uploads.forEach { u ->
            Column(horizontalAlignment = Alignment.CenterHorizontally) {
                Text(u.fileName.removeSuffix(".gpx"), fontSize = 12.sp, fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center)
                val sub = listOfNotNull(
                    u.summary?.let { String.format(Locale.US, "%.1f km", it.meters / 1000) },
                    u.summary?.duration?.let { "${Math.round(it / 60)} min" },
                ).joinToString(" · ")
                if (sub.isNotEmpty()) Text(sub, fontSize = 10.sp, color = Secondary)
                Text(u.stateLine(notLinked), fontSize = 10.sp, textAlign = TextAlign.Center)
            }
        }
    }
}
