package pro.downwind.wear.feed

import java.util.Locale
import kotlin.math.abs

/**
 * A run's ocean current (dwp #241): publish's current.csv beside its track,
 * one row per moving minute with the modeled current along the way the
 * rider went (+ with, - against) and across it, in knots, and whether it came
 * from the settled hindcast. Only runs off Kīhei and the north shore have
 * one. Mirrors web/lib/components/current.js and RunCurrent.swift.
 */
data class RunCurrent(val alongKn: Double, val crossKn: Double, val minutes: Int, val final: Boolean) {
    /** "with", "against" or "slack" (under SLACK_KN either way), as the web labels it. */
    val label: String get() = when {
        alongKn >= SLACK_KN -> "with"
        alongKn <= -SLACK_KN -> "against"
        else -> "slack"
    }

    /** The Conditions line: "Against 0.4 kn · 0.3 kn across", "Slack (+0.1 kn) · 0.4 kn across". */
    val text: String get() {
        val head = when (label) {
            "with" -> "With ${kn(alongKn)}"
            "against" -> "Against ${kn(alongKn)}"
            else -> "Slack (${signed(alongKn)} kn)"
        }
        return "$head · ${kn(crossKn)} across" + if (final) "" else " · forecast"
    }

    /**
     * One moving minute: the current along and across the way the rider went,
     * and the current itself, knots toward east (u) and north (v).
     */
    data class Minute(val t: Double, val alongKn: Double, val crossKn: Double, val uKn: Double, val vKn: Double, val hind: Boolean) {
        val speedKn: Double get() = kotlin.math.hypot(uKn, vKn)
        /** Degrees clockwise from north that the water moves toward. */
        val towardDeg: Double get() = (Math.toDegrees(kotlin.math.atan2(uKn, vKn)) + 360) % 360
        val label: String get() = when {
            alongKn >= SLACK_KN -> "with"
            alongKn <= -SLACK_KN -> "against"
            else -> "slack"
        }
        /** The full-screen map's readout: "Current against 0.6 kn", "Current across 0.5 kn", "Current slack". */
        val text: String get() = when (label) {
            "with" -> "Current with ${kn(alongKn)}"
            "against" -> "Current against ${kn(alongKn)}"
            else -> if (crossKn >= SLACK_KN) "Current across ${kn(crossKn)}" else "Current slack"
        }
    }

    companion object {
        const val SLACK_KN = 0.2

        fun kn(v: Double) = String.format(Locale.US, "%.1f kn", abs(v))
        fun signed(v: Double) = if (abs(v) < 0.05) "0.0" else String.format(Locale.US, "%s%.1f", if (v > 0) "+" else "−", abs(v))

        /**
         * current.csv's minutes with the current's own direction (u/v, dwp
         * #257), for the full-screen map's Current arrows; files from before
         * u/v have none.
         */
        fun minutesFromCsv(csv: String): List<Minute> {
            val lines = csv.lineSequence().filter { it.isNotBlank() }.toList()
            if (lines.size < 2) return emptyList()
            val head = lines.first().split(",").map { it.trim() }
            val ti = head.indexOf("ts")
            val a = head.indexOf("along_kn")
            val c = head.indexOf("cross_kn")
            val u = head.indexOf("u_kn")
            val v = head.indexOf("v_kn")
            val h = head.indexOf("hind")
            if (ti < 0 || a < 0 || u < 0 || v < 0) return emptyList()
            return lines.drop(1).mapNotNull { l ->
                val f = l.split(",")
                Minute(
                    t = f.getOrNull(ti)?.let(::epoch) ?: return@mapNotNull null,
                    alongKn = f.getOrNull(a)?.toDoubleOrNull() ?: return@mapNotNull null,
                    crossKn = f.getOrNull(c)?.toDoubleOrNull() ?: 0.0,
                    uKn = f.getOrNull(u)?.toDoubleOrNull() ?: return@mapNotNull null,
                    vKn = f.getOrNull(v)?.toDoubleOrNull() ?: return@mapNotNull null,
                    hind = h < 0 || f.getOrNull(h) == "true",
                )
            }.sortedBy { it.t }
        }

        /** DuckDB's "2026-12-24 23:37:11.999+00" as epoch seconds. */
        fun epoch(s: String): Double? {
            val m = Regex("""^(\d{4}-\d{2}-\d{2})[ T](\d{2}:\d{2}:\d{2})(\.\d+)?([+-]\d{2})(?::?(\d{2}))?$""").find(s.trim()) ?: return null
            val (day, time, frac, oh, om) = m.destructured
            val off = oh.toInt() * 3600 + (if (om.isEmpty()) 0 else om.toInt() * 60) * (if (oh.startsWith("-")) -1 else 1)
            val base = runCatching { java.time.LocalDateTime.parse("${day}T$time").toEpochSecond(java.time.ZoneOffset.UTC) }.getOrNull() ?: return null
            return base - off + (frac.toDoubleOrNull() ?: 0.0)
        }

        /** The minute holding epoch second t, if there's one. */
        fun at(t: Double, minutes: List<Minute>): Minute? {
            val key = kotlin.math.floor(t / 60)
            return minutes.firstOrNull { kotlin.math.floor(it.t / 60) == key }
        }

        /** current.csv's rows averaged, or null when it has none. */
        fun fromCsv(csv: String): RunCurrent? {
            val lines = csv.lineSequence().filter { it.isNotBlank() }.toList()
            if (lines.size < 2) return null
            val head = lines.first().split(",").map { it.trim() }
            val a = head.indexOf("along_kn")
            val c = head.indexOf("cross_kn")
            val h = head.indexOf("hind")
            if (a < 0 || c < 0) return null
            val rows = lines.drop(1).mapNotNull { l ->
                val f = l.split(",")
                val along = f.getOrNull(a)?.toDoubleOrNull() ?: return@mapNotNull null
                Triple(along, f.getOrNull(c)?.toDoubleOrNull() ?: 0.0, h < 0 || f.getOrNull(h) == "true")
            }
            if (rows.isEmpty()) return null
            return RunCurrent(rows.map { it.first }.average(), rows.map { it.second }.average(), rows.size, rows.all { it.third })
        }
    }
}
