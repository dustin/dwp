package pro.downwind.wear.feed

import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

// Queued from/to edits (dwp #175).
// Mirrors apps/apple/DwpFeed/Tests/DwpFeedTests/EditsTests.swift.
class EditsTest {
    @Test fun deletingARunAndBringingItBack() {
        val gone = Edit.deleted("r", true)
        assertEquals("deleted", gone.field)
        assertEquals(JsonPrimitive(false), gone.from)
        assertEquals(JsonPrimitive(true), gone.to)
        assertEquals(JsonPrimitive("run"), gone.json()["subject"])
        assertEquals(JsonPrimitive(false), Edit.deleted("r", false).to)
        fun run(id: String, at: Double) = DeletedRun(id, 0.0, "Kanaha", 3.0, 600.0, at, "e$id")
        val kept = DeletedRun.live(listOf(run("a", 100.0), run("b", 200.0), run("old", 0.0)), DeletedRun.KEEP + 50) { it == "eb" }
        assertEquals(listOf("a"), kept.map { it.run })
        assertEquals(listOf("b", "a"), DeletedRun.live(listOf(run("a", 100.0), run("b", 200.0)), 300.0).map { it.run })
    }

    @Test fun fromIsLeftOutOnlyWhenTheDeviceCantKnow() {
        val wing = Edit.gear("r", "wing", null, "Duotone Unit 5")
        assertFalse("from" in wing.json())
        val none = Edit.gear("r", "foil", editName(null), "Orca 685")
        assertEquals(JsonNull, none.json()["from"])
        // and back again, from a saved outbox
        val log = EditLog().add(listOf(wing, none))
        val back = EditLog.of(runJson.parseToJsonElement(log.json().toString()).jsonObject)
        assertEquals(log, back)
        assertNull(back.outbox[0].from)
        assertEquals(JsonNull, back.outbox[1].from)
    }

    @Test fun eachEditSaysWhatItsOf() {
        assertEquals(JsonPrimitive("run"), Edit.activity("r", "sup", "wing").json()["subject"])
        val item = Edit.gearItem("foil", null, "Orca 685", null, null)
        assertEquals(JsonPrimitive("gear"), item.json()["subject"])
        assertNull(item.json()["run"])
        assertEquals(JsonPrimitive("rider"), Edit.riderName(null, "D").json()["subject"])
        // an outbox an older build saved, without one: as dwp-api implies it
        val old = kotlinx.serialization.json.Json.parseToJsonElement(
            """[{"id":"a","field":"gear-item:board","to":null,"made":1},{"id":"b","run":"r","field":"trim","to":null,"made":1},{"id":"c","field":"name","to":null,"made":1}]""")
        assertEquals(listOf(EditSubject.GEAR, EditSubject.RUN, EditSubject.RIDER),
            (old as JsonArray).map { Edit.of(it.jsonObject)!!.subject })
    }

    @Test fun fields() {
        assertEquals("glitch:1766401234", Edit.glitch("r", 1766401234.4, true).field)
        assertEquals(JsonPrimitive("auto"), Edit.autoTrim("r", 10.0 to null).to)
        assertEquals(JsonObject(mapOf("start" to JsonPrimitive(10.0), "end" to JsonNull)), Edit.trim("r", 10.0 to null, null).from)
        val gator = GearItem("board", "Gator", only = listOf("sup_foil"))
        val retire = Edit.gearItem("board", gator, null, true, null)
        assertEquals("gear-item:board", retire.field)
        assertEquals(JsonObject(mapOf("name" to JsonPrimitive("Gator"), "retired" to JsonPrimitive(false))), retire.from)
        assertEquals(JsonObject(mapOf("retired" to JsonPrimitive(true))), retire.to)
        val new = Edit.gearItem("foil", null, "Orca 685", null, null)
        assertEquals(JsonNull, new.from)
        assertEquals(JsonObject(mapOf("name" to JsonPrimitive("Orca 685"), "retired" to JsonPrimitive(false), "for" to JsonArray(emptyList()))), new.to)
    }

    @Test fun riderName() {
        // As written, trimmed; blank is none (dwp #213).
        val set = Edit.riderName(null, "  dustin SALLINGS ")
        assertNull(set.run)
        assertEquals("name", set.field)
        assertEquals(JsonNull, set.from)
        assertEquals(JsonPrimitive("dustin SALLINGS"), set.to)
        assertEquals(JsonNull, Edit.riderName("Dusty", " ").to)
        var log = EditLog()
        assertNull(log.askedName)
        log = log.add(listOf(set))
        assertEquals(EditLog.Asked("dustin SALLINGS"), log.askedName)
        assertEquals("Name: none → dustin SALLINGS", log.rows.first().what)
        val clear = Edit.riderName("dustin SALLINGS", null)
        log = log.add(listOf(clear))
        assertEquals("the newest asked: none", EditLog.Asked(null), log.askedName)
        // Settled: the site's name is what's shown again.
        val state = runJson.parseToJsonElement("""
            [{"id": "${clear.id}", "field": "name", "from": "dustin SALLINGS", "to": null, "made": 1, "received": 2,
              "state": "applied", "mine": true}]
        """)
        log = log.took(listOf(set.id, clear.id), emptyList(), SentEdit.list(state))
        assertNull(log.askedName)
    }

    @Test fun outboxAndState() {
        val a = Edit.activity("r", "sup_foil", "wing")
        val b = Edit.downwind("r", true, false)
        var log = EditLog().add(listOf(a, b))
        assertEquals(listOf("waiting", "waiting"), log.rows.map { it.state })
        val state = runJson.parseToJsonElement("""
            [{"id": "${a.id}", "run": "r", "field": "activity", "from": "sup_foil", "to": "wing", "made": 1, "received": 2,
              "state": "conflict", "current": "prone", "why": null, "done": 3, "mine": true}]
        """)
        log = log.took(listOf(a.id), listOf(b.id to "that id is taken"), SentEdit.list(state))
        assertTrue(log.outbox.isEmpty())
        assertTrue(log.undone(a.id))
        assertTrue(log.undone(b.id))
        assertFalse(log.undone(null))
        val row = log.rows[0]
        assertEquals("Activity: sup_foil → wing", row.what)
        assertEquals("Not changed: it's prone now", row.outcome)
        assertEquals(JsonPrimitive("prone"), row.again?.from)
        assertEquals(JsonPrimitive("wing"), row.again?.to)
        assertNotEquals(a.id, row.again?.id)
    }

    @Test fun trimEndsFromRunJson() {
        val t = runJson.decodeFromString(RunDetail.Trim.serializer(), """{"auto": true, "start_tsi": 1766401234, "end_tsi": null}""")
        assertEquals(1766401234.0, t.startTsi)
        assertNull(t.endTsi)
    }
}
