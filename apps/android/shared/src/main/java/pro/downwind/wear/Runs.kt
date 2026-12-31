package pro.downwind.wear

import android.content.Context
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import com.google.crypto.tink.subtle.Ed25519Sign
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.MapSerializer
import kotlinx.serialization.builtins.serializer
import pro.downwind.wear.feed.Ack
import pro.downwind.wear.feed.FeedClient
import pro.downwind.wear.feed.MyRun
import pro.downwind.wear.feed.RunBatch
import pro.downwind.wear.feed.RunClock
import pro.downwind.wear.feed.RunCmd
import pro.downwind.wear.feed.RunHeader
import pro.downwind.wear.feed.RunLog
import pro.downwind.wear.feed.Spot
import pro.downwind.wear.feed.Units
import pro.downwind.wear.feed.runJson
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.security.KeyStore
import java.security.MessageDigest
import java.time.Instant
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Going / went / ratings (feed/Runs.kt): taps change local state at once and
 * go out later; each ack brings back what all my devices said (#75). The outbox is a file, sent after each change, when the app
 * comes to the screen and on daytime complication updates; an event leaves
 * it only once dwp-api says it's stored. Mirrors apps/apple/Shared/Runs.swift.
 *
 * No sign-in: the watch makes an Ed25519 key on first use and keeps it, with
 * its seq counter, encrypted under an Android Keystore key; dwp-api knows it
 * by a hash of the public key.
 */
class Runs private constructor(private val context: Context) {
    companion object {
        val API = AppApi.app("events")

        /** As the server's WENT_AFTER (live/run_events.py). */
        const val WENT_AFTER_S = 10 * 60L

        @Volatile private var instance: Runs? = null

        fun get(context: Context): Runs =
            instance ?: synchronized(this) { instance ?: Runs(context.applicationContext).also { instance = it } }
    }

    private val file = File(context.filesDir, "runs.json")
    private val identity = IdentityStore(File(context.noBackupFilesDir, "runs-identity.bin"))
    private val state = MutableStateFlow(load())
    private val lock = Mutex()
    private val sendLock = Mutex()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    val log: StateFlow<RunLog> = state.asStateFlow()

    private val adminState by lazy { MutableStateFlow(prefs.getBoolean("admin", false)) }

    /**
     * This device is linked to an admin rider (the state's `admin`): the
     * phone's You page shows the admin controls. Kept, so they show at once.
     */
    val isAdmin: StateFlow<Boolean> by lazy { adminState.asStateFlow() }

    /** Whether dwp-api says this device is an admin, from any reply's state. */
    fun heardAdmin(admin: Boolean) {
        if (adminState.value == admin) return
        adminState.value = admin
        prefs.edit().putBoolean("admin", admin).apply()
    }

    private val unitsState by lazy {
        MutableStateFlow(unitsIn(prefs.getString("units", null)).also { Units.current = it })
    }

    /**
     * How numbers read for this person (dwp #255): kept, so the first draw
     * has them; dwp-api's (any reply's state.units) once heard, so all their
     * devices agree. A change made here waits in "units-unsent" until
     * dwp-api has it, and wins over what a reply says until then.
     */
    val units: StateFlow<Units> by lazy { unitsState.asStateFlow() }

    private val UNITS_MAP = MapSerializer(String.serializer(), String.serializer())

    private fun unitsIn(text: String?): Units = text?.let {
        runCatching { Units.from(runJson.decodeFromString(UNITS_MAP, it)) }.getOrNull()
    } ?: Units()

    private fun keepUnits(u: Units) {
        Units.current = u
        if (unitsState.value == u) return
        unitsState.value = u
        prefs.edit().putString("units", runJson.encodeToString(UNITS_MAP, u.toMap())).apply()
    }

    /** What a reply's state says, unless a change of mine hasn't reached dwp-api yet. */
    fun heardUnits(units: Map<String, String>) {
        if (prefs.getString("units-unsent", null) != null) return
        keepUnits(Units.from(units))
    }

    /** The person picked new units: kept at once, sent in the background. */
    fun setUnits(u: Units) {
        keepUnits(u)
        prefs.edit().putString("units-unsent", runJson.encodeToString(UNITS_MAP, u.toMap())).apply()
        scope.launch { sendUnits() }
    }

    @Serializable
    private data class UnitsBody(val key: String, val units: Map<String, String>)

    /** The unsent change, if any: kept until dwp-api answers (or refuses it). */
    private suspend fun sendUnits() {
        val unsent = prefs.getString("units-unsent", null) ?: return
        val id = lock.withLock { identity.load() } ?: return
        val body = runJson.encodeToString(UnitsBody.serializer(),
            UnitsBody(id.publicKey, unitsIn(unsent).toMap())).toByteArray()
        val sig = Base64.encodeToString(Ed25519Sign(id.privateKey).sign(body), Base64.NO_WRAP)
        val (status, _) = post(body, sig, AppApi.app("units")) ?: return
        if (status == 200 || status == 400) {
            // only if no newer change came while this one was on its way
            if (prefs.getString("units-unsent", null) == unsent) prefs.edit().remove("units-unsent").apply()
        }
    }

    fun mine(spot: Spot, now: Instant): List<MyRun> = state.value.mine(spot, RunClock.day(now))

    /**
     * Ask to be known as `name`, saying how I heard about downwind.pro (a
     * room admin links it to that rider). Saved here; sent in the background.
     */
    fun claim(name: String, via: String? = null) {
        scope.launch {
            lock.withLock {
                state.value = state.value.claimName(name, via)
                save()
            }
            flush()
        }
    }

    /**
     * The paired watch's id (the phone app's Pairing): vouch for it with the
     * next send, so the watch follows this phone's link.
     */
    fun vouch(device: String) {
        scope.launch {
            val mine = deviceId()
            lock.withLock {
                if (device == mine || device == state.value.vouch || device in vouched()) return@withLock
                state.value = state.value.copy(vouch = device)
                save()
            }
            flush()
        }
    }

    private val prefs = context.getSharedPreferences("runs", Context.MODE_PRIVATE)

    /** Watches already vouched for, so a repeat doesn't resend. */
    private fun vouched(): Set<String> = prefs.getStringSet("vouched", emptySet()) ?: emptySet()

    /** The app's version, as the store shows it, with its build number. */
    private fun appVersion(): String {
        val p = runCatching { context.packageManager.getPackageInfo(context.packageName, 0) }.getOrNull() ?: return "?"
        return "${p.versionName ?: "?"}.${p.longVersionCode}"
    }

    /** This watch's id as the bot's !people shows it: sha256 of the public key, hex, first 32. */
    suspend fun deviceId(): String? = withContext(Dispatchers.IO) {
        lock.withLock { identity.load() }?.let { id ->
            MessageDigest.getInstance("SHA-256").digest(id.publicKeyRaw)
                .joinToString("") { "%02x".format(it) }.take(32)
        }
    }

    /**
     * This watch's key for other signed requests (live points, uploads):
     * the public key to put in the body, and a signer for the body.
     */
    suspend fun signer(): Signer? = withContext(Dispatchers.IO) {
        lock.withLock { identity.load() }?.let { Signer(it.publicKey, it.privateKey) }
    }

    /** Going at `at` today. Moving to another hour moves the run, so the old one gets a not-going. */
    fun going(spot: Spot, at: String, from: MyRun?, now: Instant = Instant.now()) {
        val run = RunClock.run(RunClock.day(now), spot, at)
        scope.launch {
            if (from != null && from.run != run && from.at != null) record(RunCmd.NOT_GOING, from.run, now = now, send = false)
            record(RunCmd.GOING, run, at = at, now = now)
        }
    }

    /**
     * A recording ended (#71): a run long enough at a spot is a went, for the
     * run I said I'd go to (as the server works it out from the live session,
     * which also covers a run with live off). Returns the run, for the end
     * screen's rating, or null when there's nothing to rate.
     */
    fun recorded(spot: Spot?, start: Instant, end: Instant): String? {
        if (spot == null || java.time.Duration.between(start, end).seconds < WENT_AFTER_S) return null
        return state.value.run(spot, start)  // the went is the server's, from the live session: it comes back in mine
    }

    /** The same, for a recording's header and when it ended (epoch seconds). */
    fun recorded(header: RunHeader?, ended: Double?): String? {
        if (header == null || ended == null) return null
        val ms = { t: Double -> Instant.ofEpochMilli((t * 1000).toLong()) }
        return recorded(header.spot, ms(header.started), ms(ended))
    }

    fun say(cmd: RunCmd, run: String, score: Int? = null) {
        scope.launch { record(cmd, run, score = score, now = Instant.now()) }
    }

    private suspend fun record(cmd: RunCmd, run: String, at: String? = null, score: Int? = null, now: Instant, send: Boolean = true) {
        lock.withLock {
            val id = identity.load() ?: return
            val next = id.copy(seq = id.seq + 1)
            if (!identity.save(next)) return
            state.value = state.value.record(cmd, run, at, score, next.seq, now)
            save()
        }
        if (send) flush()
    }

    /**
     * Send what's waiting in the background; the caller never waits on the
     * network. A failure tries again in a minute while there's anything left.
     */
    fun kick() {
        scope.launch { flush() }
    }

    private var retry: Job? = null

    private fun retryLater() {
        if (retry?.isActive == true) return
        retry = scope.launch {
            delay(60_000)
            flush()
        }
    }

    /** Only something to deliver is worth a retry; a check for what my other devices said waits for the next flush. */
    private fun retryIfWaiting() {
        if (state.value.pending.isNotEmpty() || state.value.wantsWord) retryLater()
    }

    /** Send what's waiting, a batch at a time. Failures keep it for later. */
    suspend fun flush() {
        if (!sendLock.tryLock()) return
        try {
            sendUnits() // a units change that didn't get there before
            lock.withLock {
                state.value = state.value.prune(Instant.now())
                save()
            }
            var asked = false // one send per flush even with nothing to say: the name, and mine (#75)
            while (true) {
                val id = identity.load() ?: return
                val batch = state.value.batch
                if (batch.isEmpty() && asked) return
                asked = true
                val vouching = state.value.vouch
                // what this app is travels with a claim, and not without one
                val asking = state.value.claim != null
                val batchBody = RunBatch(id.publicKey, batch, state.value.claim, state.value.devices,
                    via = state.value.via,
                    model = if (asking) Build.MODEL else null,
                    os = if (asking) "Android ${Build.VERSION.RELEASE} (SDK ${Build.VERSION.SDK_INT})" else null,
                    ver = if (asking) appVersion() else null)
                val body = runJson.encodeToString(RunBatch.serializer(), batchBody).toByteArray()
                val sig = Base64.encodeToString(Ed25519Sign(id.privateKey).sign(body), Base64.NO_WRAP)
                val (status, text) = post(body, sig) ?: return retryIfWaiting()
                lock.withLock {
                    when (status) {
                        200 -> {
                            val ack = runCatching { runJson.decodeFromString(Ack.serializer(), text) }.getOrNull()
                                ?: return
                            val cur = identity.load() ?: return
                            val (log, issued) = state.value.heard(ack.state.account).acked(ack.acked, cur.seq)
                            ack.state.admin?.let { heardAdmin(it) }
                            ack.state.units?.let { heardUnits(it) }
                            state.value = log.vouched(vouching).synced(ack.state.mine)
                            if (vouching != null) prefs.edit().putStringSet("vouched", vouched() + vouching).apply()
                            if (issued != cur.seq) identity.save(cur.copy(seq = issued))
                        }
                        400, 413 -> state.value = state.value.refused(batch) // wrong in itself: resending won't help
                        else -> return retryIfWaiting() // 429, 5xx, nginx down: later
                    }
                    save()
                }
            }
        } finally {
            sendLock.unlock()
        }
    }

    private suspend fun post(body: ByteArray, sig: String, url: String = API): Pair<Int, String>? = withContext(Dispatchers.IO) {
        runCatching {
            val conn = URL(url).openConnection() as HttpURLConnection
            try {
                conn.requestMethod = "POST"
                conn.doOutput = true
                conn.connectTimeout = FeedClient.TIMEOUT_MS
                conn.readTimeout = FeedClient.TIMEOUT_MS
                conn.setRequestProperty("Content-Type", "application/json")
                conn.setRequestProperty("X-Signature", sig)
                conn.setRequestProperty("User-Agent", ApiAgent.value)
                conn.outputStream.use { it.write(body) }
                val code = conn.responseCode
                val stream = if (code in 200..299) conn.inputStream else conn.errorStream
                code to (stream?.bufferedReader()?.use { it.readText() } ?: "")
            } finally {
                conn.disconnect()
            }
        }.getOrNull()
    }

    private fun load(): RunLog =
        runCatching { runJson.decodeFromString(RunLog.serializer(), file.readText()) }.getOrNull() ?: RunLog()

    private fun save() {
        runCatching {
            val tmp = File(file.parentFile, file.name + ".tmp")
            tmp.writeText(runJson.encodeToString(RunLog.serializer(), state.value))
            tmp.renameTo(file)
        }
    }
}

/** Signs request bodies with this watch's key, as the X-Signature header takes it. */
class Signer(val publicKey: String, private val privateKey: ByteArray) {
    fun sign(body: ByteArray): String = Base64.encodeToString(Ed25519Sign(privateKey).sign(body), Base64.NO_WRAP)
}

/** The watch's signing key and seq counter. */
data class Identity(val privateKey: ByteArray, val publicKeyRaw: ByteArray, val seq: Int) {
    val publicKey: String get() = Base64.encodeToString(publicKeyRaw, Base64.NO_WRAP)
}

/**
 * One file, encrypted with an AES key that lives in the Android Keystore
 * (never leaves this watch, so a restored backup can't use it; the file is
 * in the no-backup directory anyway). A missing or unreadable file means a
 * new identity.
 */
private class IdentityStore(private val file: File) {
    @Serializable
    private data class Stored(val key: String, val pub: String, val seq: Int)

    private val alias = "dwp-runs-identity"

    fun load(): Identity? {
        if (file.exists()) {
            val id = runCatching {
                val s = runJson.decodeFromString(Stored.serializer(), String(decrypt(file.readBytes())))
                Identity(Base64.decode(s.key, Base64.NO_WRAP), Base64.decode(s.pub, Base64.NO_WRAP), s.seq)
            }.getOrNull()
            if (id != null) return id
        }
        val pair = Ed25519Sign.KeyPair.newKeyPair()
        val id = Identity(pair.privateKey, pair.publicKey, 0)
        return if (save(id)) id else null
    }

    fun save(id: Identity): Boolean = runCatching {
        val s = Stored(
            Base64.encodeToString(id.privateKey, Base64.NO_WRAP),
            Base64.encodeToString(id.publicKeyRaw, Base64.NO_WRAP),
            id.seq,
        )
        val tmp = File(file.parentFile, file.name + ".tmp")
        tmp.writeBytes(encrypt(runJson.encodeToString(Stored.serializer(), s).toByteArray()))
        tmp.renameTo(file)
    }.getOrDefault(false)

    private fun secret(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(alias, null) as? SecretKey)?.let { return it }
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        gen.init(
            KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build(),
        )
        return gen.generateKey()
    }

    /** IV length, IV, then the ciphertext. */
    private fun encrypt(plain: ByteArray): ByteArray {
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.ENCRYPT_MODE, secret())
        val iv = c.iv
        return byteArrayOf(iv.size.toByte()) + iv + c.doFinal(plain)
    }

    private fun decrypt(blob: ByteArray): ByteArray {
        val n = blob[0].toInt()
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.DECRYPT_MODE, secret(), GCMParameterSpec(128, blob, 1, n))
        return c.doFinal(blob, 1 + n, blob.size - 1 - n)
    }
}
