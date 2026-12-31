package pro.downwind.wear.feed

import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale
import kotlin.math.roundToInt

/**
 * How numbers read for the person (dwp #255): their own choice of wind,
 * speed, distance, temperature, height, clock and date, the same for all
 * their devices (dwp-api keeps it; every /app reply's state.units).
 * testcases/units.json holds these rules and the cases web/lib/components/
 * units.js and DwpFeed's Units run too. Stored data doesn't change: wind
 * stays knots, speeds km/h, distances meters, heights feet, Hawaii time.
 * Best km stays a kilometer whatever the choice.
 */
data class Units(
    val wind: String = "kn",
    val speed: String = "kmh",
    val distance: String = "km",
    val temperature: String = "c",
    val height: String = "ft",
    val clock: String = "24",
    val date: String = "iso",
) {
    val windLabel: String get() = LABELS.getValue("wind").getValue(wind)
    val speedLabel: String get() = LABELS.getValue("speed").getValue(speed)
    val distanceLabel: String get() = LABELS.getValue("distance").getValue(distance)
    val temperatureLabel: String get() = LABELS.getValue("temperature").getValue(temperature)
    val heightLabel: String get() = LABELS.getValue("height").getValue(height)
    val distanceUnitM: Double get() = DISTANCE_UNIT_M.getValue(distance)
    val isDefault: Boolean get() = this == Units()

    fun windOf(kn: Double): Double = kn * WIND_PER_KN.getValue(wind)
    fun speedOf(kmh: Double): Double = kmh * SPEED_PER_KMH.getValue(speed)
    fun distanceOf(m: Double): Double = m / distanceUnitM
    fun heightOf(ft: Double): Double = ft * HEIGHT_PER_FT.getValue(height)
    fun tempOf(c: Double): Double = if (temperature == "f") c * 9 / 5 + 32 else c

    /** Wind as a bare number: whole, or one place in m/s. */
    fun windNum(kn: Double): String = fixed(windOf(kn), if (wind == "ms") 1 else 0)

    /** "18g24 kn 345°". */
    fun wind(avg: Double, gust: Double, dir: Double?): String =
        "${windNum(avg)}g${windNum(gust)} $windLabel" + (dir?.let { " ${Math.round(it).toInt() % 360}°" } ?: "")

    fun windValue(kn: Double): String = "${windNum(kn)} $windLabel"

    fun speedNum(kmh: Double): String = fixed(speedOf(kmh), 1)
    fun speed(kmh: Double): String = "${speedNum(kmh)} $speedLabel"

    /** A speed to the whole unit: "24 km/h", for a glance. */
    fun speedWhole(kmh: Double): String = "${fixed(speedOf(kmh), 0)} $speedLabel"

    /** A distance given in km, to [places] in the person's unit: "12.4 km", "7.7 mi". */
    fun distanceKm(km: Double, places: Int): String = "${fixed(distanceOf(km * 1000), places)} $distanceLabel"

    /** Two places in the unit; under 1 km whole meters, or under 1000 ft whole feet with miles. */
    fun distance(m: Double): String {
        if (distance == "mi") {
            val ft = m / FOOT_M
            if (ft < 999.5) return "${fixed(ft, 0)} ft"
        } else if (m < 999.5) {
            return "${fixed(m, 0)} m"
        }
        return "${fixed(distanceOf(m), 2)} $distanceLabel"
    }

    /** For a glance (live views): "640 m", "1.2 km", "12 km"; feet with miles. */
    fun distanceRough(m: Double): String {
        if (distance == "mi") {
            val ft = m / FOOT_M
            if (ft < 995) return "${(ft / 10).roundToInt() * 10} ft"
        } else if (m < 995) {
            return "${(m / 10).roundToInt() * 10} m"
        }
        val v = distanceOf(m)
        return "${fixed(v, if (v < 9.95) 1 else 0)} $distanceLabel"
    }

    /** Minutes per distance unit, for charts. */
    fun paceMinutes(kmh: Double): Double = 60 * (distanceUnitM / 1000) / kmh
    fun paceNoUnit(kmh: Double): String = mss(3600 * (distanceUnitM / 1000) / kmh)
    fun pace(kmh: Double): String = "${paceNoUnit(kmh)}/$distanceLabel"

    fun temperature(c: Double): String = "${fixed(tempOf(c), 1)} $temperatureLabel"
    fun height(ft: Double): String = "${fixed(heightOf(ft), 1)} $heightLabel"
    /** A height to the whole unit: "9 ft", "3 m". */
    fun heightWhole(ft: Double): String = "${fixed(heightOf(ft), 0)} $heightLabel"

    /** "14:30" or "2:30 PM", Hawaii time. */
    fun clock(epochSeconds: Double): String = hst(epochSeconds).format(if (clock == "12") CLOCK_12 else CLOCK_24)
    fun clockSeconds(epochSeconds: Double): String = hst(epochSeconds).format(if (clock == "12") CLOCK_12_S else CLOCK_24_S)

    /** "2026-12-31", "12/31/2026" or "31/12/2026", Hawaii's day. */
    fun date(epochSeconds: Double): String = hst(epochSeconds).format(
        when (date) { "mdy" -> MDY; "dmy" -> DMY; else -> ISO },
    )

    /** java.time patterns for the clock and date, for times in another zone (the phone's own). */
    val clockPattern: String get() = if (clock == "12") "h:mm a" else "HH:mm"
    val datePattern: String get() = when (date) { "mdy" -> "MM/dd/yyyy"; "dmy" -> "dd/MM/yyyy"; else -> "yyyy-MM-dd" }
    /** "2026-12-31 14:30" in the person's units. */
    val dateTimePattern: String get() = "$datePattern $clockPattern"

    /** The value of one kind by its name, as the API and units.json name them. */
    operator fun get(kind: String): String? = when (kind) {
        "wind" -> wind; "speed" -> speed; "distance" -> distance; "temperature" -> temperature
        "height" -> height; "clock" -> clock; "date" -> date; else -> null
    }

    /** This choice with one kind changed; a value that isn't a choice changes nothing. */
    fun with(kind: String, value: String): Units = from(toMap() + (kind to value), this)

    fun toMap(): Map<String, String> = KINDS.associateWith { this[it]!! }

    companion object {
        val KINDS = listOf("wind", "speed", "distance", "temperature", "height", "clock", "date")
        val CHOICES: Map<String, List<String>> = mapOf(
            "wind" to listOf("kn", "mph", "kmh", "ms"),
            "speed" to listOf("kmh", "mph", "kn"),
            "distance" to listOf("km", "mi", "nm"),
            "temperature" to listOf("c", "f"),
            "height" to listOf("ft", "m"),
            "clock" to listOf("24", "12"),
            "date" to listOf("iso", "mdy", "dmy"),
        )
        val DEFAULTS: Map<String, String> = CHOICES.mapValues { it.value.first() }
        val WIND_PER_KN = mapOf("kn" to 1.0, "mph" to 1.150779, "kmh" to 1.852, "ms" to 0.514444)
        val SPEED_PER_KMH = mapOf("kmh" to 1.0, "mph" to 0.621371, "kn" to 0.539957)
        val DISTANCE_UNIT_M = mapOf("km" to 1000.0, "mi" to 1609.344, "nm" to 1852.0)
        val HEIGHT_PER_FT = mapOf("ft" to 1.0, "m" to 0.3048)
        val LABELS: Map<String, Map<String, String>> = mapOf(
            "wind" to mapOf("kn" to "kn", "mph" to "mph", "kmh" to "km/h", "ms" to "m/s"),
            "speed" to mapOf("kmh" to "km/h", "mph" to "mph", "kn" to "kn"),
            "distance" to mapOf("km" to "km", "mi" to "mi", "nm" to "nm"),
            "temperature" to mapOf("c" to "°C", "f" to "°F"),
            "height" to mapOf("ft" to "ft", "m" to "m"),
        )
        /** What the You → Units screen calls each choice. */
        val NAMES: Map<String, Map<String, String>> = mapOf(
            "wind" to mapOf("kn" to "Knots", "mph" to "mph", "kmh" to "km/h", "ms" to "m/s"),
            "speed" to mapOf("kmh" to "km/h", "mph" to "mph", "kn" to "Knots"),
            "distance" to mapOf("km" to "Kilometers", "mi" to "Miles", "nm" to "Nautical miles"),
            "temperature" to mapOf("c" to "°C", "f" to "°F"),
            "height" to mapOf("ft" to "Feet", "m" to "Meters"),
            "clock" to mapOf("24" to "24-hour", "12" to "12-hour"),
            "date" to mapOf("iso" to "2026-12-31", "mdy" to "12/31/2026", "dmy" to "31/12/2026"),
        )

        /** Each kind's value if it's one of its choices, else the fallback's. */
        fun from(m: Map<String, String?>, fallback: Units = Units()): Units {
            fun pick(k: String): String = m[k]?.takeIf { it in CHOICES.getValue(k) } ?: fallback[k]!!
            return Units(pick("wind"), pick("speed"), pick("distance"), pick("temperature"),
                pick("height"), pick("clock"), pick("date"))
        }

        /**
         * The person's units, for code that formats without one at hand. The
         * app sets it from its cache at start and from each reply's state.units.
         */
        @Volatile
        var current: Units = Units()

        private const val FOOT_M = 0.3048
        private val HST: ZoneId = ZoneId.of("Pacific/Honolulu")
        private val CLOCK_24 = DateTimeFormatter.ofPattern("HH:mm", Locale.US)
        private val CLOCK_24_S = DateTimeFormatter.ofPattern("HH:mm:ss", Locale.US)
        private val CLOCK_12 = DateTimeFormatter.ofPattern("h:mm a", Locale.US)
        private val CLOCK_12_S = DateTimeFormatter.ofPattern("h:mm:ss a", Locale.US)
        private val ISO = DateTimeFormatter.ofPattern("yyyy-MM-dd", Locale.US)
        private val MDY = DateTimeFormatter.ofPattern("MM/dd/yyyy", Locale.US)
        private val DMY = DateTimeFormatter.ofPattern("dd/MM/yyyy", Locale.US)

        private fun hst(t: Double) = Instant.ofEpochMilli((t * 1000).toLong()).atZone(HST)

        /** As JavaScript's toFixed: the double's exact value, rounded half up. */
        fun fixed(v: Double, places: Int): String =
            java.math.BigDecimal(v).setScale(places, java.math.RoundingMode.HALF_UP).toPlainString()

        private fun mss(totalSeconds: Double): String {
            val t = Math.round(totalSeconds)
            return "${t / 60}:${(t % 60).toString().padStart(2, '0')}"
        }
    }
}
