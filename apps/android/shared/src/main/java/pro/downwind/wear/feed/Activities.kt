package pro.downwind.wear.feed

import kotlinx.serialization.Serializable

// What a run is (dwp #92/#100): the activity, whether it was a downwinder,
// and the gear the start screen guesses for it. The activities come from
// runs/activities.csv and the rider's gear from runs/rider=<r>/gear.csv,
// both published by db/publish; the built-in list covers the time before
// they've been fetched. Mirrors apps/apple/DwpFeed/Sources/DwpFeed/Activities.swift.

/** One activity, as db/schema.sql's activities table has it. */
@Serializable
data class Activity(
    /** What dwlist.activity holds and the GPX's <type> says, e.g. "sup_foil". */
    val slug: String,
    /** As people see it, e.g. "SUP foil". */
    val name: String,
    /** The Health workout word: paddle, sail, surf or water. */
    val health: String? = null,
    /** The gear kinds it takes, e.g. ["board", "foil", "wing"]. */
    val kinds: List<String> = emptyList(),
) {
    /** Its gear kinds in the order the start screen shows them: what's special to it first, then foil, then board. */
    val shownKinds: List<String>
        get() = kinds.sortedWith(compareBy<String>({ RANK[it] ?: 0 }, { it }))

    companion object {
        const val DEFAULT = "sup_foil"
        private val RANK = mapOf("foil" to 1, "board" to 2)

        /** db/schema.sql's seed rows, until activities.csv has been fetched. */
        val builtIn = listOf(
            Activity("sup_foil", "SUP foil", "paddle", listOf("board", "foil")),
            Activity("prone", "Prone paddle", "paddle", listOf("board", "foil")),
            Activity("wing", "Wing", "sail", listOf("board", "foil", "wing")),
            Activity("parawing", "Parawing", "sail", listOf("board", "foil", "parawing")),
            Activity("kite", "Kite", "water", listOf("board", "foil", "kite")),
            Activity("foildrive", "Foil drive", "paddle", listOf("board", "foil")),
            Activity("sup", "SUP", "paddle", listOf("board")),
        )

        /** From activities.csv (slug, name, health, kinds), SUP foil first. Empty or unreadable: the built-in list. */
        fun fromCsv(csv: String): List<Activity> {
            val rows = Csv.parse(csv)
            val head = rows.firstOrNull() ?: return builtIn
            val s = head.indexOf("slug")
            if (s < 0) return builtIn
            val n = head.indexOf("name")
            val h = head.indexOf("health")
            val k = head.indexOf("kinds")
            fun cell(row: List<String>, i: Int): String? = if (i in row.indices) row[i].trim().ifEmpty { null } else null
            val out = rows.drop(1).mapNotNull { row ->
                val slug = cell(row, s) ?: return@mapNotNull null
                Activity(slug, cell(row, n) ?: slug, cell(row, h),
                    (cell(row, k) ?: "").split(",").map { it.trim() }.filter { it.isNotEmpty() })
            }
            if (out.isEmpty()) return builtIn
            return out.filter { it.slug == DEFAULT } + out.filter { it.slug != DEFAULT }
        }

        /** The activity slug names in list, else one made up from the slug. */
        fun find(slug: String?, list: List<Activity>): Activity {
            val s = slug ?: DEFAULT
            return list.firstOrNull { it.slug == s } ?: builtIn.firstOrNull { it.slug == s }
                ?: Activity(s, s.replace("_", " ").split(" ").joinToString(" ") { w -> w.replaceFirstChar { it.uppercase() } })
        }
    }
}

/** What the run is: an activity and whether it's a downwinder. The start screen shows them as one line. */
@Serializable
data class ActivityChoice(val slug: String = Activity.DEFAULT, val downwind: Boolean = true) {
    /** "SUP foil downwind", or just "Wing" for one that isn't. */
    fun label(list: List<Activity>): String {
        val name = Activity.find(slug, list).name
        return if (downwind) "$name downwind" else name
    }
}

/** One piece of a rider's gear, from their gear.csv. */
@Serializable
data class GearItem(
    val kind: String,
    val name: String,
    val retired: Boolean = false,
    /** The activities it's been ridden for. */
    val activities: List<String> = emptyList(),
)

/** A rider's gear, every kind: what the start screen's gear pickers offer. */
@Serializable
data class GearList(val items: List<GearItem> = emptyList()) {
    fun isEmpty() = items.isEmpty()

    /**
     * The names of kind to offer for activity: the gear that goes with it
     * (gear.csv's activities; dwp #117), most recent first. Gear for one
     * activity stays out of another's list, unless none of that kind goes
     * with it yet: then all of the kind. Retired gear is left out.
     */
    fun names(kind: String, activity: String): List<String> {
        val mine = items.filter { it.kind == kind && !it.retired }
        val used = mine.filter { activity in it.activities }
        return (used.ifEmpty { mine }).map { it.name }
    }

    companion object {
        /** From gear.csv (kind, name, retired, runs, last_ts, activities), in its order: most recently ridden first. */
        fun fromCsv(csv: String): GearList {
            val rows = Csv.parse(csv)
            val head = rows.firstOrNull() ?: return GearList()
            val k = head.indexOf("kind")
            val n = head.indexOf("name")
            if (k < 0 || n < 0) return GearList()
            val r = head.indexOf("retired")
            val a = head.indexOf("activities")
            fun cell(row: List<String>, i: Int): String = if (i in row.indices) row[i].trim() else ""
            return GearList(rows.drop(1).mapNotNull { row ->
                val kind = cell(row, k).lowercase()
                val name = cell(row, n)
                if (kind.isEmpty() || name.isEmpty() || GearName.isUnspecified(name) || name.lowercase() == "unknown") {
                    return@mapNotNull null
                }
                GearItem(kind, name, cell(row, r).lowercase() == "true",
                    cell(row, a).split(",").map { it.trim() }.filter { it.isNotEmpty() })
            })
        }

        /** Before gear.csv is out: the foils and boards from runs.csv, as SUP foil gear. */
        fun fromGear(g: Gear): GearList = GearList(
            g.foils.map { GearItem("foil", it, activities = listOf(Activity.DEFAULT)) } +
                g.boards.map { GearItem("board", it, activities = listOf(Activity.DEFAULT)) },
        )
    }
}

/** The gear picked for each kind (kind → name), and the start screen's one-line summary. */
object GearPicks {
    /** A pick that names gear: not Unspecified, and not a new one still without a name. */
    fun isName(s: String): Boolean {
        val t = s.trim()
        return t.isNotEmpty() && !GearName.isUnspecified(t) && t != "new"
    }

    /** "Duotone 5m · ART 999 · Gator 95" in the activity's order; null when nothing is picked (the screen says "Gear"). */
    fun summary(picks: Map<String, String>, activity: Activity): String? {
        val names = activity.shownKinds.mapNotNull { picks[it] }.filter { isName(it) }.map { GearName.shown(it) }
        return if (names.isEmpty()) null else names.joinToString(" · ")
    }

    /** The picks to record: each of activity's kinds, Unspecified where nothing (or a nameless new one) was picked. */
    fun final(picks: Map<String, String>, activity: Activity): Map<String, String> =
        activity.kinds.associateWith { k -> picks[k]?.takeIf { isName(it) }?.trim() ?: GearName.UNSPECIFIED }

    /**
     * The guess for each of activity's kinds: the last used for it at spot,
     * else for it anywhere, else the latest of that kind ridden for it.
     */
    fun guess(activity: Activity, spot: String?, gear: GearList, remembered: (String) -> String?): Map<String, String> {
        val out = HashMap<String, String>()
        for (kind in activity.kinds) {
            val r = remembered(GearMemory.key(activity.slug, kind, spot)) ?: remembered(GearMemory.key(activity.slug, kind, null))
            if (r != null) {
                out[kind] = r
                continue
            }
            val first = gear.names(kind, activity.slug).firstOrNull() ?: continue
            if (gear.items.any { it.name == first && it.kind == kind && activity.slug in it.activities }) out[kind] = first
        }
        return out
    }
}

/** Where the start screen keeps what was last used: per activity, gear kind and spot (and anywhere). */
object GearMemory {
    fun key(activity: String, kind: String, spot: String?) = "gear-$activity-$kind-${spot ?: "any"}"

    /** The saves for picks made at spot. Unspecified and new names aren't remembered: they're for this run. */
    fun saves(picks: Map<String, String>, activity: String, spot: String?): List<Pair<String, String>> =
        picks.filter { GearPicks.isName(it.value) && !it.value.startsWith("new ") }.toSortedMap().flatMap { (kind, name) ->
            listOf(key(activity, kind, spot) to name, key(activity, kind, null) to name)
        }
}
