package pro.downwind.wear.feed

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.double
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

/**
 * runs/run-rules.json (dwp #176, dwp_publish.run_rules): what a run's stats
 * are computed with besides its own points. The beaches, their edges and
 * timing lines as run-stats.sql reads them (for ImportStats), and the
 * coastline nearest land is found on (for NearestLand). version says which
 * rules: the apps' ports follow the server's, and a run computed with an
 * older version is computed again.
 */
class RunRules(
    val version: Int,
    /** id to (name, region). */
    val beaches: Map<String, Pair<String, String?>>,
    val edges: ImportStats.Beaches,
    /** Per island, its rings as flat [lat, lon, lat, lon, ...]. */
    val coast: List<List<DoubleArray>>,
) {
    /** The version these ports compute: dwp_publish.RUN_RULES_VERSION. */
    companion object {
        const val VERSION = 1

        /** Before the file has ever arrived: no beaches, no coastline. A run
         *  computed with it is computed again once the file is here. */
        val EMPTY = RunRules(0, emptyMap(), ImportStats.Beaches(emptyList(), emptyList()), emptyList())

        fun parse(text: String): RunRules {
            val o = Json.parseToJsonElement(text).jsonObject
            fun JsonArray.d(i: Int) = this[i].jsonPrimitive.double
            fun JsonArray.s(i: Int) = this[i].jsonPrimitive.content
            val beaches = o["beaches"]!!.jsonArray.map { it.jsonObject }.associate {
                it["id"]!!.jsonPrimitive.content to
                    (it["name"]!!.jsonPrimitive.content to it["region"]?.jsonPrimitive?.let { r -> if (r.isString) r.content else null })
            }
            val edges = o["edges"]!!.jsonArray.map { it.jsonArray }.map {
                ImportStats.BeachEdge(it.s(0), it[1].jsonPrimitive.int, it[2].jsonPrimitive.boolean,
                    it.d(3), it.d(4), it.d(5), it.d(6))
            }
            val lines = o["lines"]!!.jsonArray.map { it.jsonArray }.map {
                ImportStats.CourseEdge(it.s(0), it.s(1), it.d(2), it.d(3), it.d(4), it.d(5))
            }
            val coast = o["coast"]!!.jsonArray.map { island ->
                island.jsonArray.map { ring -> ring.jsonArray.let { r -> DoubleArray(r.size) { r.d(it) } } }
            }
            return RunRules(o["version"]!!.jsonPrimitive.int, beaches, ImportStats.Beaches(edges, lines), coast)
        }
    }

    val land: NearestLand by lazy { NearestLand(coast) }
}
