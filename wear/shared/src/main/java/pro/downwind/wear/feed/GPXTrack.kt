package pro.downwind.wear.feed

/**
 * Every point of a GPX track: time (epoch seconds), position, elevation and
 * heart rate (the Garmin TrackPointExtension hr our recorders write). Points
 * without a time are left out. The phone app writes these to Health Connect.
 */
object GPXTrack {
    data class Pt(val t: Double, val lat: Double, val lon: Double, val ele: Double? = null, val hr: Int? = null)

    fun read(data: ByteArray): List<Pt> = runCatching {
        val f = javax.xml.parsers.SAXParserFactory.newInstance()
        f.isNamespaceAware = false
        val h = Reader()
        f.newSAXParser().parse(java.io.ByteArrayInputStream(data), h)
        h.out
    }.getOrDefault(emptyList())

    private class Reader : org.xml.sax.helpers.DefaultHandler() {
        val out = mutableListOf<Pt>()
        private var lat: Double? = null
        private var lon: Double? = null
        private var t: Double? = null
        private var ele: Double? = null
        private var hr: Int? = null
        private var inPoint = false
        private var field: String? = null
        private val text = StringBuilder()

        private fun local(q: String) = q.substringAfterLast(':')

        override fun startElement(uri: String?, localName: String?, qName: String, a: org.xml.sax.Attributes) {
            when (val n = local(qName)) {
                "trkpt" -> {
                    inPoint = true
                    lat = a.getValue("lat")?.toDoubleOrNull()
                    lon = a.getValue("lon")?.toDoubleOrNull()
                    t = null; ele = null; hr = null
                }
                "time", "ele", "hr" -> if (inPoint) {
                    field = n
                    text.setLength(0)
                }
            }
        }

        override fun characters(ch: CharArray, startAt: Int, length: Int) {
            if (field != null) text.append(ch, startAt, length)
        }

        override fun endElement(uri: String?, localName: String?, qName: String) {
            val n = local(qName)
            if (n == field) {
                val s = text.toString().trim()
                when (n) {
                    "time" -> t = runCatching { java.time.OffsetDateTime.parse(s).toInstant().toEpochMilli() / 1000.0 }.getOrNull()
                    "ele" -> ele = s.toDoubleOrNull()
                    "hr" -> hr = s.toDoubleOrNull()?.toInt()
                }
                field = null
            } else if (n == "trkpt") {
                inPoint = false
                val a = lat; val o = lon; val at = t
                if (a != null && o != null && at != null) out += Pt(at, a, o, ele, hr)
            }
        }
    }
}
