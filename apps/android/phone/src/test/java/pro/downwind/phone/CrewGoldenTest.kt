package pro.downwind.phone

import java.io.File
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The other half of the golden: api/test/golden/crews.json is the exact reply
 * /app/crews gave a real phone, a Haskell test (api/test/Spec/JsonSpec.hs,
 * "sends the bytes both apps are written against") says the generator makes,
 * and apps/apple/PhoneTests/CrewTests.swift says the iPhone reads back. This
 * says the Android phone reads it back too.
 *
 * A crew that reads "notify" here and "off" on the wire is the bug this
 * exists to catch, and it went unheard for a whole afternoon: the request went
 * out right, the server wrote it, and the decoded JSON was correct the whole
 * way down. Only the last step was wrong.
 */
class CrewGoldenTest {
    private val json = Json { ignoreUnknownKeys = true }

    /**
     * The golden, found by walking up from wherever this test runs, so the
     * three consumers can't drift: one file, no copy to fall out of step.
     *
     * It is the list dwp-api puts under "crews" in its reply, not the reply
     * whole — the reply also carries a "state" the app ignores.
     */
    private fun golden(): File {
        val here = File("").absoluteFile
        var d: File? = here
        while (d != null) {
            val f = File(d, "api/test/golden/crews.json")
            if (f.isFile) return f
            d = d.parentFile
        }
        error("no api/test/golden/crews.json above $here")
    }

    private fun crews() = json.decodeFromString(ListSerializer(LiveAlerts.Crew.serializer()), golden().readText())

    @Test
    fun parsesTheCrewsTheServerSends() {
        val all = crews()
        assertEquals(3, all.size)

        // A real crew, with the flags its rider set.
        val crew = all.first { it.id == "6f1c1d2e-3a4b-4c5d-8e9f-0a1b2c3d4e5f" }
        assertEquals("Sufferin USA", crew.name)
        assertEquals(listOf("apphia", "dustin", "jeff", "mariegrace", "walter"), crew.riders)
        assertNull(crew.virtual)
        assertTrue(crew.real)
        // The assertion the afternoon went by: a crew the server says is on
        // must read as on.
        // and the runs it picked (dwp #116): these activities, downwind or not
        assertEquals(LiveAlerts.Flags(going = true, downwindOnly = false, activities = listOf("sup_foil", "wing")), crew.flags)
        assertEquals(true, crew.flags?.going)
        assertEquals(false, crew.flags?.started)
        assertEquals(false, crew.flags?.ended)
        assertEquals(false, crew.flags?.messages)
    }

    @Test
    fun parsesTheTwoCrewsThatCoverEveryone() {
        val all = crews()
        val registered = all.first { it.virtual == "registered" }
        assertEquals("Any Registered User", registered.name)
        assertEquals(emptyList<String>(), registered.riders)
        assertFalse(registered.real)
        // Off here, because the golden's device has nothing of its own on.
        assertEquals(LiveAlerts.Flags(help = false), registered.flags)

        val unregistered = all.first { it.virtual == "unregistered" }
        assertEquals("Unregistered users", unregistered.name)
        assertEquals(LiveAlerts.Flags(help = false), unregistered.flags)

        // The reserved ids, so a real crew can never be handed one.
        assertEquals("00000000-0000-0000-0000-000000000001", registered.id)
        assertEquals("00000000-0000-0000-0000-000000000002", unregistered.id)
    }

    @Test
    fun AMissingFlagIsNotAnOffFlag() {
        val text = """{"id":"x","name":"x","riders":[],"virtual":null,"going":true}"""
        val crew = json.decodeFromString(LiveAlerts.Crew.serializer(), text)
        assertEquals(true, crew.going)
        // Three of the four are unknown, so the four together are unknown, and
        // the screen can say "not known yet" instead of lying.
        assertNull(crew.flags)
    }
}