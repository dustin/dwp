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

    companion object {
        const val SLACK_KN = 0.2

        fun kn(v: Double) = String.format(Locale.US, "%.1f kn", abs(v))
        fun signed(v: Double) = if (abs(v) < 0.05) "0.0" else String.format(Locale.US, "%s%.1f", if (v > 0) "+" else "−", abs(v))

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
