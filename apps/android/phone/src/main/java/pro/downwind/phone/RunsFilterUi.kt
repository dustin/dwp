package pro.downwind.phone

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TextField
import androidx.compose.material3.TextFieldDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import pro.downwind.wear.feed.RunFacet
import pro.downwind.wear.feed.RunFacetOption
import pro.downwind.wear.feed.RunFilter
import pro.downwind.wear.feed.RunSummary
import pro.downwind.wear.feed.RunTotals
import java.util.Locale
import pro.downwind.wear.feed.Units

// The Runs tab's search and filter chips (dwp #105). Mirrors the iPhone's
// RunsTab.swift. The filter lives as long as the app does, so it's still
// set after opening a run and coming back.

/** The Runs tab's filter, kept while the app runs. */
internal val runsFilter = mutableStateOf(RunFilter())

@Composable
internal fun RunSearchField(filter: RunFilter, set: (RunFilter) -> Unit) {
    TextField(
        value = filter.query,
        onValueChange = { set(filter.copy(query = it)) },
        modifier = Modifier.fillMaxWidth().padding(top = 4.dp),
        placeholder = { Text("Search runs") },
        leadingIcon = { Icon(Icons.Filled.Search, contentDescription = null) },
        trailingIcon = {
            if (filter.query.isNotEmpty()) {
                IconButton(onClick = { set(filter.copy(query = "")) }) { Icon(Icons.Filled.Close, contentDescription = "Clear search") }
            }
        },
        singleLine = true,
        shape = RoundedCornerShape(28.dp),
        colors = TextFieldDefaults.colors(
            focusedContainerColor = Card, unfocusedContainerColor = Card,
            focusedIndicatorColor = Color.Transparent, unfocusedIndicatorColor = Color.Transparent,
        ),
    )
}

/** Year, Region, Beach, Foil, Board: tap to pick, a picked one shows its value and clears with ✕. */
@Composable
internal fun RunFilterChips(filter: RunFilter, set: (RunFilter) -> Unit, pick: (RunFacet) -> Unit) {
    LazyRow(horizontalArrangement = Arrangement.spacedBy(6.dp), contentPadding = PaddingValues(vertical = 4.dp)) {
        items(RunFacet.entries.toList()) { f ->
            val v = filter.picks[f]
            FilterChip(
                selected = v != null,
                onClick = { if (v != null) set(filter.copy(picks = filter.picks - f)) else pick(f) },
                label = { Text(v ?: f.title) },
                trailingIcon = if (v != null) {
                    { Icon(Icons.Filled.Close, contentDescription = "Clear ${f.title}", modifier = Modifier.size(16.dp)) }
                } else null,
            )
        }
    }
}

/** "12 of 214 runs · 113 km · 9:41" and Clear all. */
@Composable
internal fun RunFilterTotals(shown: List<RunSummary>, all: Int, clear: () -> Unit) {
    val t = RunTotals.of(shown)
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text("${t.runs} of $all runs · ${Units.current.distanceKm(t.km, 0)} · ${RunText.duration(t.seconds)}",
            color = Secondary, fontSize = 13.sp, modifier = Modifier.weight(1f))
        TextButton(onClick = clear) { Text("Clear all", fontSize = 13.sp) }
    }
}

/** A facet's values with run counts, most used first; tap one to filter by it. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun RunFacetSheet(facet: RunFacet, options: List<RunFacetOption>, picked: String?, dismiss: () -> Unit, choose: (String?) -> Unit) {
    ModalBottomSheet(onDismissRequest = dismiss) {
        Text(facet.title, fontSize = 18.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(horizontal = 20.dp))
        LazyColumn(contentPadding = PaddingValues(start = 20.dp, end = 20.dp, top = 8.dp, bottom = 32.dp)) {
            item { FacetRow("Any ${facet.title.lowercase(Locale.US)}", null, picked == null) { choose(null) } }
            items(options, key = { it.value }) { o -> FacetRow(o.value, o.count, picked == o.value) { choose(o.value) } }
            item {
                Text("Counts follow the other filters and the search.", color = Secondary, fontSize = 12.sp,
                    modifier = Modifier.padding(top = 10.dp))
            }
        }
    }
}

@Composable
private fun FacetRow(title: String, count: Int?, checked: Boolean, onClick: () -> Unit) {
    Row(Modifier.fillMaxWidth().clickable(onClick = onClick).padding(vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(if (checked) "✓" else "", color = Color(0xFF6EA8FE), modifier = Modifier.width(22.dp))
        Text(title, fontWeight = if (checked) FontWeight.SemiBold else FontWeight.Normal, modifier = Modifier.weight(1f))
        if (count != null) Text("$count", color = Secondary)
        Spacer(Modifier.width(4.dp))
    }
}
