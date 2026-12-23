package pro.downwind.phone

import android.content.Context
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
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
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import pro.downwind.wear.AppApi
import pro.downwind.wear.Runs
import pro.downwind.wear.feed.Activity
import pro.downwind.wear.feed.FeedTime
import pro.downwind.wear.feed.GearCard
import pro.downwind.wear.feed.GearColors
import pro.downwind.wear.feed.GearEdit
import pro.downwind.wear.feed.GearItem
import pro.downwind.wear.feed.GearKind
import pro.downwind.wear.feed.GearList
import pro.downwind.wear.feed.GearName
import pro.downwind.wear.feed.GearOf
import pro.downwind.wear.feed.GearScope
import pro.downwind.wear.feed.GearStats
import pro.downwind.wear.feed.GearUnit
import pro.downwind.wear.feed.gearMonthsOf
import pro.downwind.wear.feed.gearStatsOf
import pro.downwind.wear.record.Net
import pro.downwind.wear.record.RunPrefs
import java.time.YearMonth

// Equipment on the You page (dwp #107): the site's foils and boards pages
// as cards (summary.json's gear, publish's numbers), a page per foil or
// board, and adding, renaming and retiring gear (POST /app/gear; shown at
// once and kept on top of gear.csv until it has the change).
// Mirrors apps/apple/Phone/EquipmentViews.swift.

/** Gear changes asked for from this phone, until gear.csv shows them. */
object GearEdits {
    private const val TIMEOUT = 10_000
    private val LIST = ListSerializer(GearEdit.serializer())
    private val json = Json { ignoreUnknownKeys = true }
    private lateinit var ctx: Context
    private val prefs by lazy { ctx.getSharedPreferences("gear-edits", Context.MODE_PRIVATE) }
    private val state = MutableStateFlow<List<GearEdit>>(emptyList())
    val pending: StateFlow<List<GearEdit>> = state.asStateFlow()

    fun init(context: Context) {
        ctx = context.applicationContext
        state.value = prefs.getString("edits", null)?.let { runCatching { json.decodeFromString(LIST, it) }.getOrNull() } ?: emptyList()
        RunPrefs.shownGear = { shown(it) }
    }

    /** list with this phone's changes on top. */
    fun shown(list: GearList): GearList = GearEdit.apply(state.value, list)

    /** false: not sent (no link, no network, or refused); nothing changes then. */
    suspend fun send(context: Context, e: GearEdit): Boolean {
        val signer = Runs.get(context).signer() ?: return false
        val body = buildJsonObject {
            put("key", signer.publicKey)
            put("kind", e.kind)
            put("name", e.name)
            e.to?.let { put("to", it) }
            e.retired?.let { put("retired", it) }
            e.activities?.let { a -> put("activities", JsonArray(a.map { JsonPrimitive(it) })) }
        }.toString().toByteArray()
        if (Net.post(AppApi.app("gear"), body, signer.sign(body), TIMEOUT)?.status != 200) return false
        val now = System.currentTimeMillis()
        state.value = state.value.filter { now - it.asked < GearEdit.KEEP } + e
        prefs.edit().putString("edits", json.encodeToString(LIST, state.value)).apply()
        // takeGearList tells the watch.
        RunPrefs.takeGearList(GearEdit.apply(listOf(e), RunPrefs.gearList.value))
        return true
    }
}

private fun hex(h: String): Color = Color((h.removePrefix("#").toLongOrNull(16) ?: 0x9498a0L) or 0xFF000000L)

/** The site's colors for every foil and board in the rider's summary. */
private fun gearColors(gear: List<GearScope>): Map<String, Color> =
    GearColors.of(gear.flatMap { s -> s.foils.map { it.name } + s.boards.map { it.name } }).mapValues { hex(it.value) }

private fun rides(activity: String, list: List<Activity>) = "foil" in Activity.find(activity, list).kinds

@Composable
private fun Segments(options: List<Pair<String, String>>, picked: String, pick: (String) -> Unit) {
    Row(Modifier.fillMaxWidth().background(Card, RoundedCornerShape(10.dp)).padding(2.dp)) {
        options.forEach { (v, label) ->
            val on = v == picked
            Text(
                label, textAlign = TextAlign.Center, fontSize = 13.sp,
                fontWeight = if (on) FontWeight.SemiBold else FontWeight.Normal,
                color = if (on) Color.White else Secondary,
                modifier = Modifier.weight(1f).background(if (on) CardHigh else Color.Transparent, RoundedCornerShape(8.dp))
                    .clickable { pick(v) }.padding(vertical = 6.dp),
            )
        }
    }
}

/** Foils | Boards, the activity's chips, then the cards. */
@Composable
fun EquipmentScreen(openItem: (String, GearKind, String) -> Unit, edit: (GearKind) -> Unit) {
    val st by RiderRuns.ui.collectAsState()
    val activities by RunPrefs.activities.collectAsState()
    val scopes = st.summary.gear
    var kindPick by rememberSaveable { mutableStateOf(GearKind.FOIL.slug) }
    var activity by rememberSaveable { mutableStateOf<String?>(null) }
    val scope = scopes.firstOrNull { it.activity == activity } ?: scopes.firstOrNull()
    val colors = remember(scopes) { gearColors(scopes) }
    val kinds = scope?.let { s -> GearKind.entries.filter { s.items(it).isNotEmpty() } } ?: emptyList()
    val kind = kinds.firstOrNull { it.slug == kindPick } ?: kinds.firstOrNull() ?: GearKind.BOARD
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        item {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Spacer(Modifier.weight(1f))
                Text("Edit gear", color = MaterialTheme.colorScheme.primary, fontSize = 15.sp,
                    modifier = Modifier.clickable { edit(kind) }.padding(4.dp))
            }
        }
        if (scope == null) {
            item { Text("Your foils and boards show here once downwind.pro has published them.", color = Secondary, fontSize = 13.sp) }
            return@LazyColumn
        }
        if (kinds.size > 1) item { Segments(kinds.map { it.slug to it.plural }, kind.slug) { kindPick = it } }
        if (scopes.size > 1) {
            item {
                Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    scopes.forEach { s ->
                        val on = s.activity == scope.activity
                        Text(Activity.find(s.activity, activities).name, fontSize = 13.sp,
                            color = if (on) Color.White else Secondary,
                            modifier = Modifier.background(if (on) MaterialTheme.colorScheme.primary else Card, RoundedCornerShape(14.dp))
                                .clickable { activity = s.activity }.padding(horizontal = 12.dp, vertical = 6.dp))
                    }
                }
            }
        }
        scope.items(kind).maxByOrNull { it.stats.last ?: 0.0 }?.let { latest ->
            latest.stats.last?.let { last ->
                item {
                    Row {
                        Text("Riding ", color = Secondary, fontSize = 14.sp)
                        Text(latest.name, color = colors[latest.name] ?: Color.White, fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
                        Text(", out ${RunText.day(last)}", color = Secondary, fontSize = 14.sp)
                    }
                }
            }
        }
        if (kind == GearKind.BOARD) {
            item { SectionHeading("Mileage") }
            item { Mileage(scope, colors) }
            items(scope.boards, key = { "b-" + it.name }) { b ->
                Column(Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp))
                    .clickable { openItem(b.name, GearKind.BOARD, scope.activity) }.padding(12.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Box(Modifier.size(8.dp).background(colors[b.name] ?: Color.Gray, CircleShape))
                        Text(b.name, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f).padding(start = 6.dp),
                            maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Text(GearCard.text(b.stats.dist, GearUnit.KM), color = Secondary, fontSize = 12.sp)
                    }
                    KmByFoil(scope.foilsOnBoard(b.name), colors)
                }
            }
        }
        val foil = rides(scope.activity, activities)
        items(GearCard.cards(kind, foil, scope.downwindOnly), key = { "${kind.slug}-${it.title}" }) { card ->
            CardView(card, scope, kind, colors) { openItem(it, kind, scope.activity) }
        }
    }
}

/** One card: the total, then a row per foil or board, best first (five, then "and N more"). */
@Composable
private fun CardView(card: GearCard, scope: GearScope, kind: GearKind, colors: Map<String, Color>, open: (String) -> Unit) {
    var all by remember { mutableStateOf(false) }
    val rows = card.rows(scope.items(kind))
    val top = rows.firstOrNull()?.second ?: 1.0
    Column(Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp)).padding(12.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Text(card.title, color = Secondary, fontSize = 12.sp)
        card.value(scope.totals)?.let { Text(GearCard.text(it, card.unit), fontWeight = FontWeight.Bold, fontSize = 20.sp) }
        (if (all) rows else rows.take(5)).forEach { (item, v) ->
            val frac = if (card.lower) (if (v > 0) top / v else 0.0) else (if (top > 0) v / top else 0.0)
            Row(Modifier.fillMaxWidth().clickable { open(item.name) }.padding(vertical = 3.dp), verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.size(8.dp).background(colors[item.name] ?: Color.Gray, CircleShape))
                Text(item.name, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f).padding(start = 6.dp))
                Text(GearCard.text(v, card.unit), fontSize = 13.sp)
                Box(Modifier.padding(start = 8.dp).width(54.dp).height(4.dp).background(CardHigh, RoundedCornerShape(2.dp))) {
                    Box(Modifier.fillMaxHeight().fillMaxWidth(frac.coerceIn(0.0, 1.0).toFloat())
                        .background(colors[item.name] ?: Color.Gray, RoundedCornerShape(2.dp)))
                }
            }
        }
        if (rows.size > 5) {
            Text(if (all) "Fewer" else "and ${rows.size - 5} more", color = MaterialTheme.colorScheme.primary, fontSize = 13.sp,
                modifier = Modifier.clickable { all = !all }.padding(vertical = 2.dp))
        }
    }
}

/** Every board's km so far over time, as steps. */
@Composable
private fun Mileage(scope: GearScope, colors: Map<String, Color>) {
    val series = scope.boards.mapNotNull { b -> scope.boardMiles[b.name]?.takeIf { it.isNotEmpty() }?.let { b.name to it } }
    if (series.isEmpty()) return
    val t0 = series.minOf { it.second.first().first }
    val t1 = series.maxOf { it.second.last().first }.let { if (it > t0) it else t0 + 1 }
    val top = series.maxOf { s -> s.second.maxOf { it.second } }.coerceAtLeast(1.0)
    Column(Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp)).padding(10.dp)) {
        Canvas(Modifier.fillMaxWidth().height(140.dp)) {
            series.forEach { (name, pts) ->
                val path = Path()
                var lastY = size.height
                pts.forEachIndexed { i, (t, km) ->
                    val x = ((t - t0) / (t1 - t0)).toFloat() * size.width
                    val y = size.height - (km / top).toFloat() * size.height
                    if (i == 0) path.moveTo(x, size.height) else path.lineTo(x, lastY)
                    path.lineTo(x, y)
                    lastY = y
                }
                path.lineTo(size.width, lastY)
                drawPath(path, colors[name] ?: Color.Gray, style = Stroke(width = 2.dp.toPx()))
            }
        }
        Row {
            Text(RunText.day(t0), color = Secondary, fontSize = 10.sp, modifier = Modifier.weight(1f))
            Text("${GearCard.text(top, GearUnit.KM)} top", color = Secondary, fontSize = 10.sp)
        }
    }
}

/** A board's km split by foil, one bar. */
@Composable
private fun KmByFoil(parts: List<Pair<String, Double>>, colors: Map<String, Color>) {
    val total = parts.sumOf { it.second }.coerceAtLeast(0.001)
    Row(Modifier.fillMaxWidth().height(8.dp).background(CardHigh, RoundedCornerShape(3.dp))) {
        parts.forEach { (f, km) ->
            Box(Modifier.weight((km / total).toFloat().coerceAtLeast(0.001f)).fillMaxHeight().background(colors[f] ?: Color(0xFF636366)))
        }
    }
    Text(parts.take(3).joinToString(" · ") { "${it.first} ${GearCard.text(it.second, GearUnit.KM)}" },
        color = Secondary, fontSize = 11.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
}

/**
 * One foil or board: its numbers (a best opens its run), sessions by month,
 * what it went with, and its runs. What it went with doubles as a filter:
 * untick a foil on a board's page (a board on a foil's) and the numbers,
 * months and runs leave its runs out, worked out on the phone
 * (gearStatsOf). Remembered per page. Mirrors EquipmentViews.swift.
 */
@Composable
fun GearItemScreen(name: String, kind: GearKind, activity: String, openRun: (String) -> Unit) {
    val st by RiderRuns.ui.collectAsState()
    val activities by RunPrefs.activities.collectAsState()
    val context = LocalContext.current
    val prefs = remember { context.getSharedPreferences("gear-filter", Context.MODE_PRIVATE) }
    val key = "${kind.slug}|$activity|$name"
    // The unticked names, one a line, remembered per page.
    var unticked by remember(key) { mutableStateOf(prefs.getString(key, "") ?: "") }
    val scope = st.summary.gear.firstOrNull { it.activity == activity }
    val item = scope?.items(kind)?.firstOrNull { it.name == name }
    if (scope == null || item == null) {
        Text("No runs on $name yet.", color = Secondary, modifier = Modifier.padding(24.dp))
        return
    }
    val other = if (kind == GearKind.FOIL) GearKind.BOARD else GearKind.FOIL
    val pairs = if (kind == GearKind.FOIL) scope.boardsUnderFoil(name) else scope.foilsOnBoard(name)
    val names = pairs.map { it.first }
    // Names no longer on the page don't filter.
    val off = unticked.split("\n").filter { it in names }.toSet()
    fun setOff(o: Set<String>) {
        unticked = names.filter { it in o }.joinToString("\n")
        prefs.edit().putString(key, unticked).apply()
    }
    // The scope's runs, as its numbers (web scope.js scopeRuns).
    val all = st.runs.filter {
        GearOf.uses(it, kind, name) && it.activity == activity && (!scope.downwindOnly || it.downwind)
    }.sortedByDescending { it.start }
    val runs = if (off.isEmpty()) all else all.filter { r -> off.none { GearOf.uses(r, other, it) } }
    val s = if (off.isEmpty()) item.stats else gearStatsOf(runs)
    val months = if (off.isEmpty()) item.months else gearMonthsOf(runs)
    val cards = GearCard.cards(kind, rides(activity, activities), scope.downwindOnly)
        .filter { it.title != "Sessions" && it.value(s) != null }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        if (s.first != null && s.last != null) {
            item {
                val count = if (off.isEmpty()) "${s.sessions} sessions" else "${s.sessions} of ${item.stats.sessions} sessions"
                Text("First ${RunText.day(s.first!!)} · last ${RunText.day(s.last!!)} · $count",
                    color = Secondary, fontSize = 13.sp)
            }
        }
        item { StatGrid(cards, s, openRun) }
        item { SectionHeading("Sessions by month") }
        item { MonthBars(months) }
        if (pairs.isNotEmpty()) {
            item {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Box(Modifier.weight(1f)) { SectionHeading(if (kind == GearKind.FOIL) "On these boards" else "Foils on it") }
                    if (off.isNotEmpty()) {
                        Text("Show all", color = MaterialTheme.colorScheme.primary, fontSize = 13.sp,
                            modifier = Modifier.clickable { setOff(emptySet()) }.padding(4.dp))
                    }
                }
            }
            items(pairs, key = { "p-" + it.first }) { (n, km) ->
                val on = n !in off
                val pick = pairs.size > 1
                Row(Modifier.fillMaxWidth().background(Card, RoundedCornerShape(10.dp))
                    .then(if (pick) Modifier.clickable {
                        // At least one stays ticked.
                        if (!on) setOff(off - n) else if (off.size + 1 < pairs.size) setOff(off + n)
                    } else Modifier)
                    .padding(horizontal = 12.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                    if (pick) {
                        Box(Modifier.size(18.dp).background(if (on) MaterialTheme.colorScheme.primary else Color.Transparent, CircleShape)
                            .then(if (on) Modifier else Modifier.background(CardHigh, CircleShape)),
                            contentAlignment = Alignment.Center) {
                            if (on) Text("✓", color = Color.White, fontSize = 11.sp)
                        }
                        Spacer(Modifier.width(10.dp))
                    }
                    Text(n, modifier = Modifier.weight(1f), color = if (on) Color.Unspecified else Secondary)
                    Text(GearCard.text(km, GearUnit.KM), color = Secondary)
                }
            }
            if (pairs.size > 1) {
                item {
                    Text(if (off.isEmpty()) "Untick one to leave its runs out." else "${pairs.size - off.size} of ${pairs.size}",
                        color = Secondary, fontSize = 12.sp)
                }
            }
        }
        item { SectionHeading(if (off.isEmpty()) "Runs" else "Runs · ${runs.size}") }
        items(runs.take(50), key = { it.id }) { r -> RunRow(r, r.id in st.bests) { openRun(r.id) } }
    }
}

/** A foil's or board's numbers, three a row; a best opens its run. */
@Composable
private fun StatGrid(cards: List<GearCard>, s: GearStats, openRun: (String) -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        cards.chunked(3).forEach { row ->
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                row.forEach { c ->
                    val run = c.run(s)
                    Column(Modifier.weight(1f).background(Card, RoundedCornerShape(12.dp))
                        .then(if (run != null) Modifier.clickable { openRun(run) } else Modifier).padding(8.dp)) {
                        Text(if (run != null) "${c.title} ›" else c.title, color = Secondary, fontSize = 11.sp, maxLines = 1,
                            overflow = TextOverflow.Ellipsis)
                        Text(c.value(s)?.let { GearCard.text(it, c.unit) } ?: "—", fontWeight = FontWeight.SemiBold, fontSize = 15.sp, maxLines = 1)
                    }
                }
                repeat(3 - row.size) { Spacer(Modifier.weight(1f)) }
            }
        }
    }
}

private val LETTERS = listOf("J", "F", "M", "A", "M", "J", "J", "A", "S", "O", "N", "D")

/** Runs a month for the last twelve months. */
@Composable
private fun MonthBars(months: Map<String, Int>) {
    val now = YearMonth.now(FeedTime.hawaii)
    val keys = (11 downTo 0).map { now.minusMonths(it.toLong()) }
    val top = keys.maxOf { months[it.toString()] ?: 0 }.coerceAtLeast(1)
    val bar = MaterialTheme.colorScheme.primary
    Column(Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp)).padding(10.dp)) {
        Canvas(Modifier.fillMaxWidth().height(90.dp)) {
            val w = size.width / keys.size
            keys.forEachIndexed { i, ym ->
                val n = months[ym.toString()] ?: 0
                val h = n.toFloat() / top * size.height
                drawRect(bar, Offset(i * w + w * 0.15f, size.height - h), androidx.compose.ui.geometry.Size(w * 0.7f, h))
            }
        }
        Row {
            keys.forEach { Text(LETTERS[it.monthValue - 1], color = Secondary, fontSize = 10.sp, textAlign = TextAlign.Center, modifier = Modifier.weight(1f)) }
        }
    }
}

/** Your gear: riding first, retired below, + Add. Tap one to change it. */
@Composable
fun GearListScreen(start: GearKind) {
    val gearList by RunPrefs.gearList.collectAsState()
    var kindPick by rememberSaveable { mutableStateOf(start.slug) }
    val kind = GearKind.entries.first { it.slug == kindPick }
    // The form: null for none, "" for a new one, else that gear's name.
    var form by rememberSaveable { mutableStateOf<String?>(null) }
    val mine = gearList.items.filter { it.kind == kind.slug }
    form?.let { f ->
        GearForm(kind, mine.firstOrNull { it.name == f }.takeIf { f.isNotEmpty() }) { form = null }
        return
    }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        item { Segments(GearKind.entries.map { it.slug to it.plural }, kind.slug) { kindPick = it } }
        item { SectionHeading("Riding") }
        items(mine.filter { !it.retired }, key = { "r-" + it.name }) { g -> GearRow(g) { form = g.name } }
        item {
            Text("+ Add a ${kind.slug}", color = MaterialTheme.colorScheme.primary, fontSize = 15.sp,
                modifier = Modifier.fillMaxWidth().clickable { form = "" }.padding(vertical = 8.dp))
        }
        val retired = mine.filter { it.retired }
        if (retired.isNotEmpty()) {
            item { SectionHeading("Retired · ${retired.size}") }
            items(retired, key = { "x-" + it.name }) { g -> GearRow(g, dim = true) { form = g.name } }
        }
    }
}

@Composable
private fun GearRow(g: GearItem, dim: Boolean = false, open: () -> Unit) {
    Column(Modifier.fillMaxWidth().background(Card, RoundedCornerShape(12.dp)).clickable(onClick = open)
        .padding(horizontal = 12.dp, vertical = 9.dp)) {
        Text(g.name, color = if (dim) Secondary else Color.White, fontWeight = FontWeight.SemiBold)
        Text(listOfNotNull(if (g.runs == 1) "1 run" else "${g.runs} runs", g.last?.let { "last ${RunText.day(it)}" }).joinToString(" · "),
            color = Secondary, fontSize = 12.sp)
    }
}

/** Add one (item null), or change one: its name, what it's for, retired. */
@Composable
private fun GearForm(kind: GearKind, item: GearItem?, done: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val activities by RunPrefs.activities.collectAsState()
    val acts = activities.filter { kind.slug in it.kinds }
    var name by rememberSaveable(item?.name) { mutableStateOf(item?.name ?: "") }
    // Empty: every activity.
    var only by remember(item?.name) { mutableStateOf(item?.only?.toSet() ?: emptySet()) }
    var retired by rememberSaveable(item?.name) { mutableStateOf(item?.retired ?: false) }
    var sending by remember { mutableStateOf(false) }
    var problem by remember { mutableStateOf<String?>(null) }
    val trimmed = name.trim()
    val ok = trimmed.isNotEmpty() && trimmed.length <= 80 && !GearName.isUnspecified(trimmed)
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        item {
            Text(if (item == null) "New ${kind.slug}" else item.name, fontSize = 18.sp, fontWeight = FontWeight.SemiBold)
        }
        item {
            OutlinedTextField(name, { name = it }, Modifier.fillMaxWidth(), singleLine = true, label = { Text("Name") },
                placeholder = { Text(if (kind == GearKind.FOIL) "e.g. Axis Spitfire 1180" else "e.g. Kalama Gator 95") })
        }
        item { SectionHeading("Used for") }
        items(acts, key = { it.slug }) { a ->
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text(a.name, modifier = Modifier.weight(1f))
                Switch(checked = only.isEmpty() || a.slug in only, onCheckedChange = { on ->
                    val s = (if (only.isEmpty()) acts.map { it.slug }.toSet() else only).let { if (on) it + a.slug else it - a.slug }
                    only = if (s.size == acts.size) emptySet() else s
                })
            }
        }
        item { Text("The pickers offer it only for these.", color = Secondary, fontSize = 12.sp) }
        if (item != null) {
            item {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Text("Retired", modifier = Modifier.weight(1f))
                    Switch(checked = retired, onCheckedChange = { retired = it })
                }
            }
            item { Text("Retired gear leaves the pickers; its runs and stats stay.", color = Secondary, fontSize = 12.sp) }
        }
        item {
            Text(problem ?: if (item == null) "Takes a minute or two to show on downwind.pro."
                else "A new name changes every run that used it. Takes a minute or two to show.",
                color = if (problem == null) Secondary else BadColor, fontSize = 12.sp)
        }
        item {
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                OutlinedButton(onClick = done) { Text("Cancel") }
                if (sending) CircularProgressIndicator(Modifier.size(24.dp))
                else Button(enabled = ok, onClick = {
                    val e = if (item != null) GearEdit(
                        kind.slug, item.name,
                        to = trimmed.takeIf { it != item.name },
                        retired = retired.takeIf { it != item.retired },
                        activities = only.sorted().takeIf { only != item.only.toSet() },
                    ) else GearEdit(kind.slug, trimmed, activities = only.sorted().ifEmpty { null })
                    if (e.to == null && e.retired == null && e.activities == null && item != null) {
                        done()
                    } else {
                        sending = true
                        scope.launch {
                            val sent = GearEdits.send(context, e)
                            sending = false
                            if (sent) done() else problem = "Couldn't reach downwind.pro. Try again in a bit."
                        }
                    }
                }) { Text("Save") }
            }
        }
    }
}
