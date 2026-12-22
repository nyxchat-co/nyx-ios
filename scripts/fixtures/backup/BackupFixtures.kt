// Writes backup_archive_fixture.json of Packages/NyxCore/Tests/Fixtures by running nyx-android's own
// archive code on a fixed set of inputs: ArchiveHeader, ArchiveWriter, ArchiveReader, RowCodec,
// ExportScope, BackupPrefs (with the restore marker), RecoveryPhrase and backupFileName are compiled
// from the nyx-android checkout, the stream is Tink's own AesGcmHkdfStreaming from tink-android
// 1.23.0, and org.json and android.util.Base64 are Android's own, from the android-all jar
// Robolectric runs nyx-android's unit tests with. generate.sh compiles and runs it; see its header.
//
// The private code of BackupCrypto, BackupExporter and NaviaManager (the key check, the stream, the
// manifest, the Navia record, the prefs record and the passphrase's NFKC step) cannot be called on
// its own; the copies below are checked by requireCopied(), which fails the run when the nyx-android
// source no longer holds the lines a copy was taken from.
//
// Tink draws the salt and the nonce prefix of a stream from a thread-local SecureRandom. seal()
// replaces it with a scripted one for the thread, so the salt and the prefix are the fixture's and
// the ciphertext is reproducible, by Tink here and by the Swift writer in the tests. The Argon2id
// step is Navia's, which has no JVM build: the passphrase is the first recovery phrase of
// nyx-android's recovery_phrase_fixture.json, with the key that file holds for it.
//
// With a third argument, the file is also read as an archive an iOS build wrote (generate.sh passes
// ios_archive_fixture.bin), with ArchiveHeader, Tink and ArchiveReader, and its records are held to
// the ones the fixture lists; a mismatch ends the run.

import com.google.crypto.tink.subtle.AesGcmHkdfStreaming
import com.google.crypto.tink.subtle.Hkdf
import com.nyx.nyxchat.data.backup.ArchiveCorruptException
import com.nyx.nyxchat.data.backup.ArchiveHeader
import com.nyx.nyxchat.data.backup.ArchiveReader
import com.nyx.nyxchat.data.backup.ArchiveTooNewException
import com.nyx.nyxchat.data.backup.ArchiveWriter
import com.nyx.nyxchat.data.backup.BackupPrefKeys
import com.nyx.nyxchat.data.backup.BackupPrefs
import com.nyx.nyxchat.data.backup.ExportScope
import com.nyx.nyxchat.data.backup.NaviaCategory
import com.nyx.nyxchat.data.backup.RecordType
import com.nyx.nyxchat.data.backup.RowCodec
import com.nyx.nyxchat.data.backup.UserBackupPrefsStore
import com.nyx.nyxchat.data.backup.UserRestoreMarker
import com.nyx.nyxchat.data.local.database.dao.AccountDao
import com.nyx.nyxchat.data.local.database.entity.AccountEntity
import com.nyx.nyxchat.data.local.preferences.UserPreferences
import com.nyx.nyxchat.data.tor.MediatorRouteStore
import com.nyx.nyxchat.domain.crypto.Argon2Params
import com.nyx.nyxchat.domain.backup.RecoveryWordlist
import com.nyx.nyxchat.domain.backup.backupFileName
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.DataOutputStream
import java.io.File
import java.io.InputStream
import java.nio.CharBuffer
import java.security.MessageDigest
import java.security.SecureRandom
import java.text.Normalizer
import java.time.LocalDate
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec
import kotlin.coroutines.Continuation
import kotlin.coroutines.EmptyCoroutineContext
import kotlin.coroutines.startCoroutine

private const val FIXTURE = "backup_archive_fixture.json"

/** The segment size of BackupCrypto's stream: `SEGMENT_BYTES`. */
private const val SEGMENT_BYTES = 1024 * 1024

/** What the manifest of every fixture archive carries: the schema of the pinned nyx-android build. */
private const val APP_SCHEMA = 30

/**
 * The backup's passphrase: the first vector of nyx-android's recovery_phrase_fixture.json, the phrase
 * of 128 zero bits and the key Navia's Argon2id makes of it. Set by main().
 */
private lateinit var recoveryPhrase: String
private lateinit var recoveryKeyHex: String

/** The cost that fixture derives its keys at, with SALT: what a low-RAM device writes. */
private val PASSPHRASE_COST = Argon2Params(64 * 1024, 3, 1)

private val SESSION_KEY = ByteArray(32) { it.toByte() }

fun main(args: Array<String>) {
    require(args.size in 2..3) { "usage: BackupFixtures <nyx-android checkout> <output directory> [<ios archive>]" }
    val android = File(args[0])
    val out = File(args[1])
    requireCopies(android)
    loadPassphrase(android)
    val fixture = fixture()
    File(out, FIXTURE).writeText(fixture.toString(2) + "\n", Charsets.UTF_8)
    if (args.size == 3) checkIosArchive(File(args[2]), fixture.getJSONObject("ios_archive"))
}

/** Builds the phrase from the entropy of the first vector, and holds it and the cost to what that file lists. */
private fun loadPassphrase(android: File) {
    val vectors = JSONObject(File(android, "app/src/test/resources/recovery_phrase_fixture.json").readText(Charsets.UTF_8))
    val cost = vectors.getJSONObject("argon2")
    check(
        cost.getString("salt") == hex(SALT) && cost.getInt("m_kib") == PASSPHRASE_COST.memoryKib &&
            cost.getInt("t") == PASSPHRASE_COST.iterations && cost.getInt("p") == PASSPHRASE_COST.parallelism,
    ) { "recovery_phrase_fixture.json derives its keys at another salt or cost" }
    val vector = vectors.getJSONArray("vectors").getJSONObject(0)
    val words = File(android, "app/src/main/res/raw/bip39_english.txt").readLines(Charsets.UTF_8)
    val phrase = String(RecoveryWordlist(words).phraseOf(unhex(vector.getString("entropy"))).chars())
    check(phrase == vector.getString("phrase")) { "RecoveryPhrase builds another phrase than recovery_phrase_fixture.json lists" }
    recoveryPhrase = phrase
    recoveryKeyHex = vector.getString("key")
}

// ------------------------------------------------------------------ the fixture

private fun fixture(): JSONObject = JSONObject()
    .put("headers", headers())
    .put("header_rejects", headerRejects())
    .put("key_source_rules", keySourceRules())
    .put("argon2", argon2())
    .put("nfkc", nfkc())
    .put("file_names", fileNames())
    .put("streams", streams())
    .put("reader_cases", readerCases())
    .put("writer_rejects", writerRejects())
    .put("archives", archives())
    .put("ios_archive", iosArchive())
    .put("restore", restore())
    .put("scope", scope())
    .put("prefs", prefs())
    .put("restore_marker", restoreMarker())

// ------------------------------------------------------------------ headers

private val SALT = ByteArray(16) { it.toByte() }
private val ARCHIVE_ID = ByteArray(16) { (0xA0 + it).toByte() }

private fun header(mode: Int, params: Argon2Params, salt: ByteArray = SALT, id: ByteArray = ARCHIVE_ID, format: Int = 1) =
    ArchiveHeader(format, mode, salt, params, id)

private fun signed(header: ArchiveHeader, key: ByteArray): ArchiveHeader = header.withTag(keyCheck(key, header.unsignedBytes()))

private fun passphraseKey(): ByteArray = unhex(recoveryKeyHex)

/** The headers of the two modes, signed under the key their mode takes. */
private fun headers(): JSONArray {
    // The cost BackupCrypto writes, and the one it writes on a low RAM device
    val writer = signed(header(ArchiveHeader.MODE_PASSPHRASE, Argon2Params(128 * 1024, 3, 1)), passphraseKey())
    val lowRam = signed(header(ArchiveHeader.MODE_PASSPHRASE, PASSPHRASE_COST), passphraseKey())
    val session = signed(header(ArchiveHeader.MODE_SESSION, Argon2Params(0, 0, 0)), SESSION_KEY)
    return JSONArray()
        .put(headerCase("passphrase_writer_cost", writer, passphraseKey()))
        .put(headerCase("passphrase_low_ram_cost", lowRam, passphraseKey()))
        .put(headerCase("session", session, SESSION_KEY))
}

private fun headerCase(name: String, header: ArchiveHeader, key: ByteArray): JSONObject = JSONObject()
    .put("name", name)
    .put("mode", header.mode)
    .put("salt", hex(header.salt))
    .put("m_kib", header.argon2.memoryKib)
    .put("t", header.argon2.iterations)
    .put("p", header.argon2.parallelism)
    .put("archive_id", hex(header.archiveId))
    .put("key", hex(key))
    .put("tag", hex(header.tag))
    .put("bytes", hex(header.toBytes()))

/** What ArchiveHeader.read says of `bytes`: its class of failure, or ok. */
private fun readVerdict(bytes: ByteArray): String = try {
    ArchiveHeader.read(ByteArrayInputStream(bytes))
    "ok"
} catch (_: ArchiveTooNewException) {
    "too_new"
} catch (_: ArchiveCorruptException) {
    "corrupt"
}

private fun headerRejects(): JSONArray {
    val base = signed(header(ArchiveHeader.MODE_PASSPHRASE, PASSPHRASE_COST), passphraseKey()).toBytes()
    val session = signed(header(ArchiveHeader.MODE_SESSION, Argon2Params(0, 0, 0)), SESSION_KEY).toBytes()
    fun mutated(source: ByteArray, edit: (ByteArray) -> Unit) = source.copyOf().also(edit)
    fun putInt(bytes: ByteArray, offset: Int, value: Int) {
        for (i in 0 until 4) bytes[offset + i] = (value ushr (24 - 8 * i)).toByte()
    }

    val cases = listOf(
        "ok_passphrase" to base,
        "ok_session" to session,
        "empty" to ByteArray(0),
        "short_by_one" to base.copyOf(ArchiveHeader.SIZE - 1),
        "short_20" to base.copyOf(20),
        "bad_magic_first_byte" to mutated(base) { it[0] = 'X'.code.toByte() },
        "bad_magic_last_byte" to mutated(base) { it[7] = '2'.code.toByte() },
        "format_0" to mutated(base) { it[8] = 0 },
        "format_2" to mutated(base) { it[8] = 2 },
        "format_255" to mutated(base) { it[8] = 0xFF.toByte() },
        "mode_0" to mutated(base) { it[9] = 0 },
        "mode_3" to mutated(base) { it[9] = 3 },
        // The format is read before the mode, so a newer format with an unknown mode is too new
        "format_2_mode_0" to mutated(base) { it[8] = 2; it[9] = 0 },
        "memory_7" to mutated(base) { putInt(it, 26, 7) },
        "memory_8" to mutated(base) { putInt(it, 26, 8) },
        "memory_65535" to mutated(base) { putInt(it, 26, 65535) },
        "memory_131072" to mutated(base) { putInt(it, 26, 131072) },
        "memory_131073" to mutated(base) { putInt(it, 26, 131073) },
        "memory_negative" to mutated(base) { putInt(it, 26, -1) },
        "iterations_0" to mutated(base) { putInt(it, 30, 0) },
        "iterations_1" to mutated(base) { putInt(it, 30, 1) },
        "iterations_2" to mutated(base) { putInt(it, 30, 2) },
        "iterations_10" to mutated(base) { putInt(it, 30, 10) },
        "iterations_11" to mutated(base) { putInt(it, 30, 11) },
        "iterations_negative" to mutated(base) { putInt(it, 30, -3) },
        "parallelism_0" to mutated(base) { putInt(it, 34, 0) },
        "parallelism_4" to mutated(base) { putInt(it, 34, 4) },
        "parallelism_5" to mutated(base) { putInt(it, 34, 5) },
        // The caps apply to passphrase mode only: a session header's zero cost is read
        "session_with_cost_beyond_caps" to mutated(session) { putInt(it, 26, 1 shl 30) },
        "tag_flipped_still_reads" to mutated(base) { it[ArchiveHeader.SIZE - 1] = (it[ArchiveHeader.SIZE - 1].toInt() xor 1).toByte() },
        "trailing_bytes_ignored" to base + byteArrayOf(9, 9),
    )
    val array = JSONArray()
    for ((name, bytes) in cases) {
        array.put(JSONObject().put("name", name).put("bytes", hex(bytes)).put("verdict", readVerdict(bytes)))
    }
    return array
}

/**
 * What BackupCrypto.decryptingStream decides before a segment is read: the header, the mode against
 * the key source, the key-check tag. The verdicts are `ok`, `corrupt`, `too_new` and `auth`.
 */
private fun keySourceVerdict(bytes: ByteArray, passphraseMode: Boolean, key: ByteArray): String {
    val header = try {
        ArchiveHeader.read(ByteArrayInputStream(bytes)).first
    } catch (_: ArchiveTooNewException) {
        return "too_new"
    } catch (_: ArchiveCorruptException) {
        return "corrupt"
    }
    val expectedMode = if (passphraseMode) ArchiveHeader.MODE_PASSPHRASE else ArchiveHeader.MODE_SESSION
    if (header.mode != expectedMode) return "corrupt"
    val expected = keyCheck(key, bytes.copyOf(ArchiveHeader.UNSIGNED_SIZE))
    return if (MessageDigest.isEqual(expected, header.tag)) "ok" else "auth"
}

private fun keySourceRules(): JSONArray {
    val passphrase = signed(header(ArchiveHeader.MODE_PASSPHRASE, PASSPHRASE_COST), passphraseKey()).toBytes()
    val session = signed(header(ArchiveHeader.MODE_SESSION, Argon2Params(0, 0, 0)), SESSION_KEY).toBytes()
    val wrongKey = ByteArray(32) { 9 }
    fun flipped(bytes: ByteArray, at: Int) = bytes.copyOf().also { it[at] = (it[at].toInt() xor 1).toByte() }
    val cases = listOf(
        Triple("passphrase_header_passphrase_key", passphrase, true to passphraseKey()),
        Triple("session_header_session_key", session, false to SESSION_KEY),
        Triple("passphrase_header_wrong_key", passphrase, true to wrongKey),
        Triple("session_header_wrong_key", session, false to wrongKey),
        Triple("passphrase_header_for_session_source", passphrase, false to SESSION_KEY),
        Triple("session_header_for_passphrase_source", session, true to passphraseKey()),
        Triple("passphrase_archive_id_flipped", flipped(passphrase, 40), true to passphraseKey()),
        Triple("passphrase_salt_flipped", flipped(passphrase, 10), true to passphraseKey()),
        Triple("passphrase_memory_flipped", flipped(passphrase, 29), true to passphraseKey()),
        Triple("session_tag_flipped", flipped(session, ArchiveHeader.SIZE - 1), false to SESSION_KEY),
        Triple("passphrase_bad_magic", flipped(passphrase, 0), true to passphraseKey()),
        Triple("passphrase_newer_format", passphrase.copyOf().also { it[8] = 2 }, true to passphraseKey()),
    )
    val array = JSONArray()
    for ((name, bytes, source) in cases) {
        array.put(
            JSONObject().put("name", name).put("bytes", hex(bytes)).put("passphrase_source", source.first).put("key", hex(source.second))
                .put("verdict", keySourceVerdict(bytes, source.first, source.second)),
        )
    }
    return array
}

// ------------------------------------------------------------------ the key

private fun argon2(): JSONObject = JSONObject()
    .put("source", "nyx-android app/src/test/resources/recovery_phrase_fixture.json, the first vector")
    .put("passphrase", recoveryPhrase)
    .put("salt", hex(SALT))
    .put("m_kib", PASSPHRASE_COST.memoryKib)
    .put("t", PASSPHRASE_COST.iterations)
    .put("p", PASSPHRASE_COST.parallelism)
    .put("key", recoveryKeyHex)

/** The bytes NaviaManager.deriveBackupKey hands Argon2id for a passphrase: NFKC, then UTF-8. */
private fun nfkcBytes(passphrase: CharArray): ByteArray = Normalizer.normalize(CharBuffer.wrap(passphrase), Normalizer.Form.NFKC).toByteArray(Charsets.UTF_8)

private fun nfkc(): JSONArray {
    val inputs = listOf(
        "ascii" to "correct horse battery staple",
        "precomposed" to "café été",
        "decomposed" to "café été",
        "fullwidth" to "ｐａｓｓｗｏｒｄ１２３",
        "ligature" to "ﬁnd the ﬃcient one",
        "kelvin_and_ohm" to "K Ω",
        "superscripts_and_fractions" to "x² ½ ①",
        "ideographic_space" to "one　two",
        "nbsp" to "one two",
        "hangul_decomposed" to "한글",
        "hangul_syllables" to "한글",
        "combining_order" to "ạ̇ ạ̇",
        "emoji" to "😀😀👨‍👩‍👧 pass",
        "empty" to "",
        "angstrom" to "Å Å Å",
        "roman_numeral_and_squared" to "Ⅷ ㎡ ㎒",
    )
    val array = JSONArray()
    for ((name, text) in inputs) {
        array.put(JSONObject().put("name", name).put("passphrase", text).put("utf8", hex(nfkcBytes(text.toCharArray()))))
    }
    return array
}

private fun fileNames(): JSONArray {
    val names = JSONArray()
    for (date in listOf(LocalDate.of(2026, 11, 22), LocalDate.of(2026, 1, 5), LocalDate.of(1999, 12, 31), LocalDate.of(12345, 6, 7))) {
        names.put(JSONObject().put("date", date.toString()).put("name", backupFileName(date)))
    }
    return names
}

// ------------------------------------------------------------------ the stream

private val STREAM_KEY = ByteArray(32) { (0x20 + it).toByte() }

/** The `i`th byte of a test plaintext. */
private fun pattern(length: Int): ByteArray = ByteArray(length) { (it * 31 + 7).toByte() }

private class ScriptedRandom(private vararg val outputs: ByteArray) : SecureRandom() {
    private var next = 0

    val exhausted: Boolean get() = next == outputs.size

    override fun nextBytes(bytes: ByteArray) {
        val output = outputs[next++]
        check(output.size == bytes.size) { "Tink asked for ${bytes.size} random bytes, the script holds ${output.size}" }
        output.copyInto(bytes)
    }
}

/** Replaces Tink's thread-local SecureRandom, which draws a stream's salt and nonce prefix, for this thread. */
private fun script(random: ScriptedRandom) {
    val field = Class.forName("com.google.crypto.tink.internal.Random").getDeclaredField("localRandom")
    field.isAccessible = true
    @Suppress("UNCHECKED_CAST")
    (field.get(null) as ThreadLocal<SecureRandom>).set(random)
}

private fun streaming(key: ByteArray) = AesGcmHkdfStreaming(key, "HmacSha256", 32, SEGMENT_BYTES, 0)

/** [write] run on Tink's encrypting stream over [aad], with the stream's [salt] (32 bytes) and nonce [prefix] (7 bytes) fixed; the ciphertext, header excluded. */
private fun seal(key: ByteArray, aad: ByteArray, salt: ByteArray, prefix: ByteArray, out: ByteArrayOutputStream = ByteArrayOutputStream(), write: (java.io.OutputStream) -> Unit): ByteArray {
    val random = ScriptedRandom(salt, prefix)
    script(random)
    val stream = streaming(key).newEncryptingStream(out, aad)
    write(stream)
    stream.close()
    check(random.exhausted) { "Tink drew less randomness than the script holds" }
    return out.toByteArray()
}

private fun open(key: ByteArray, aad: ByteArray, ciphertext: ByteArray): InputStream = streaming(key).newDecryptingStream(ByteArrayInputStream(ciphertext), aad)

private fun streams(): JSONArray {
    val aad = signed(header(ArchiveHeader.MODE_SESSION, Argon2Params(0, 0, 0)), STREAM_KEY).toBytes()
    val array = JSONArray()
    val lengths = listOf(0, 1, 1048519, 1048520, 1048521, 2097080, 2097081)
    for ((index, length) in lengths.withIndex()) {
        val salt = ByteArray(32) { (0x40 + index * 3 + it).toByte() }
        val prefix = ByteArray(7) { (0x70 + index * 5 + it).toByte() }
        val plaintext = pattern(length)
        val ciphertext = seal(STREAM_KEY, aad, salt, prefix) { it.write(plaintext) }
        // The stream reads back under Tink's own decrypting stream
        check(open(STREAM_KEY, aad, ciphertext).readBytes().contentEquals(plaintext)) { "a stream of $length bytes does not read back" }
        val entry = JSONObject()
            .put("plaintext_length", length)
            .put("key", hex(STREAM_KEY))
            .put("aad", hex(aad))
            .put("tink_header", hex(ciphertext.copyOf(40)))
            .put("salt", hex(salt))
            .put("nonce_prefix", hex(prefix))
            .put("ciphertext_length", ciphertext.size)
            .put("ciphertext_sha256", sha256(ciphertext))
            .put("plaintext_sha256", sha256(plaintext))
        if (length <= 1) entry.put("ciphertext", hex(ciphertext))
        array.put(entry)
    }
    return array
}

// ------------------------------------------------------------------ the body

private fun body(write: (ArchiveWriter) -> Unit): ByteArray {
    val out = ByteArrayOutputStream()
    val writer = ArchiveWriter(out)
    write(writer)
    return out.toByteArray()
}

private fun raw(write: (DataOutputStream) -> Unit): ByteArray = ByteArrayOutputStream().also { write(DataOutputStream(it)) }.toByteArray()

private fun frame(data: DataOutputStream, type: Int, length: Long) {
    data.writeByte(type)
    data.writeInt(length.toInt())
}

private fun mediaFrame(data: DataOutputStream, name: String, size: Long, content: ByteArray, declaredLength: Long? = null) {
    val nameBytes = name.toByteArray(Charsets.UTF_8)
    frame(data, RecordType.MEDIA, declaredLength ?: (10L + nameBytes.size + size))
    data.writeShort(nameBytes.size)
    data.write(nameBytes)
    data.writeLong(size)
    data.write(content)
}

private fun endFrame(data: DataOutputStream, count: Long, length: Long = 8) {
    frame(data, RecordType.END, length)
    data.writeLong(count)
}

private fun dataFrame(data: DataOutputStream, type: Int, payload: ByteArray) {
    frame(data, type, payload.size.toLong())
    data.write(payload)
}

/** What ArchiveReader makes of [bytes]: the records it yields, then the end or the error that stops it. */
private fun readBody(bytes: ByteArray, readMedia: Boolean = true): JSONObject {
    val reader = ArchiveReader(ByteArrayInputStream(bytes))
    val records = JSONArray()
    var outcome: String
    try {
        while (true) {
            when (val record = reader.next()) {
                is ArchiveReader.Record.Data -> {
                    val entry = JSONObject().put("kind", "data").put("type", record.type).put("payload_length", record.payload.size)
                    // A payload of megabytes is told by its digest
                    if (record.payload.size <= 4096) entry.put("payload", hex(record.payload)) else entry.put("payload_sha256", sha256(record.payload))
                    records.put(entry)
                }
                is ArchiveReader.Record.Media -> {
                    val entry = JSONObject().put("kind", "media").put("name", record.name).put("size", record.size)
                    if (readMedia) entry.put("content_sha256", sha256(record.content.readBytes()))
                    records.put(entry)
                }
                is ArchiveReader.Record.End -> {
                    records.put(JSONObject().put("kind", "end").put("declared_count", record.declaredCount))
                    outcome = "end"
                    break
                }
            }
        }
    } catch (_: ArchiveCorruptException) {
        outcome = "corrupt"
    }
    return JSONObject().put("records", records).put("outcome", outcome).put("record_count", reader.recordCount)
}

private fun readerCases(): JSONArray {
    val manifest = "{\"m\":1}".toByteArray()
    val media = pattern(2000)
    val cases = ArrayList<Pair<String, ByteArray>>()
    val large = ArrayList<Triple<String, Pair<ByteArray, Int>, ByteArray>>()
    fun case(name: String, write: (DataOutputStream) -> Unit) = cases.add(name to raw(write))

    case("only_end") { endFrame(it, 0) }
    case("manifest_then_end") { dataFrame(it, RecordType.MANIFEST, manifest); endFrame(it, 1) }
    case("every_known_type") {
        dataFrame(it, RecordType.MANIFEST, manifest)
        dataFrame(it, RecordType.ROWS, "{}".toByteArray())
        dataFrame(it, RecordType.NAVIA, ByteArray(3))
        dataFrame(it, RecordType.PREFS, "{}".toByteArray())
        mediaFrame(it, "a.nyxb", media.size.toLong(), media)
        endFrame(it, 5)
    }
    case("unknown_type_skipped_and_counted") {
        dataFrame(it, RecordType.MANIFEST, manifest)
        dataFrame(it, 0x7E, ByteArray(10) { 1 })
        dataFrame(it, 0x00, ByteArray(0))
        dataFrame(it, RecordType.PREFS, "{}".toByteArray())
        endFrame(it, 4)
    }
    case("unknown_type_not_counted_in_end") {
        dataFrame(it, RecordType.MANIFEST, manifest)
        dataFrame(it, 0x7E, ByteArray(10))
        endFrame(it, 1)
    }
    // The two cases with a payload of megabytes of zeros are written as parts of the body (see `bodyParts`)
    large.add(
        Triple(
            "unknown_type_larger_than_the_cap_is_skipped",
            raw { frame(it, 0x7E, 5L * 1024 * 1024) } to 5 * 1024 * 1024,
            raw { endFrame(it, 1) },
        ),
    )
    case("unknown_type_cut_short") { frame(it, 0x7E, 100); it.write(ByteArray(10)) }
    case("unknown_type_length_beyond_the_stream") { frame(it, 0x7E, 0xFFFF_FFFFL) }
    case("no_end_record") { dataFrame(it, RecordType.MANIFEST, manifest) }
    case("empty_stream") { }
    case("type_byte_only") { it.writeByte(RecordType.MANIFEST) }
    case("length_cut_short") { it.writeByte(RecordType.MANIFEST); it.write(byteArrayOf(0, 0)) }
    case("record_cut_short") { frame(it, RecordType.MANIFEST, 50); it.write(ByteArray(20)) }
    large.add(
        Triple(
            "data_record_at_the_cap",
            raw { frame(it, RecordType.ROWS, 4L * 1024 * 1024) } to 4 * 1024 * 1024,
            raw { endFrame(it, 1) },
        ),
    )
    case("data_record_over_the_cap") { frame(it, RecordType.ROWS, 4L * 1024 * 1024 + 1) }
    case("data_record_length_with_the_top_bit") { frame(it, RecordType.MANIFEST, 0x8000_0000L) }
    case("end_count_too_high") { dataFrame(it, RecordType.MANIFEST, manifest); endFrame(it, 2) }
    case("end_count_too_low") { dataFrame(it, RecordType.MANIFEST, manifest); endFrame(it, 0) }
    case("end_count_negative") { endFrame(it, -1) }
    case("end_length_7") { frame(it, RecordType.END, 7); it.write(ByteArray(7)) }
    case("end_length_9") { frame(it, RecordType.END, 9); it.write(ByteArray(9)) }
    case("end_cut_short") { frame(it, RecordType.END, 8); it.write(ByteArray(4)) }
    case("byte_after_end") { endFrame(it, 0); it.writeByte(0) }
    case("record_after_end") { endFrame(it, 0); dataFrame(it, RecordType.MANIFEST, manifest) }
    case("media_whole") { mediaFrame(it, "a.nyxb", media.size.toLong(), media); endFrame(it, 1) }
    case("media_empty_file") { mediaFrame(it, "a.nyxb", 0, ByteArray(0)); endFrame(it, 1) }
    case("media_name_utf8") { mediaFrame(it, "é😀.nyxb", 3, ByteArray(3)); endFrame(it, 1) }
    case("media_name_invalid_utf8") {
        frame(it, RecordType.MEDIA, 10L + 2 + 3)
        it.writeShort(2)
        it.write(byteArrayOf(0xC3.toByte(), 0x28))
        it.writeLong(3)
        it.write(ByteArray(3))
        endFrame(it, 1)
    }
    case("media_name_empty") {
        frame(it, RecordType.MEDIA, 10L + 3)
        it.writeShort(0)
        it.writeLong(3)
        it.write(ByteArray(3))
    }
    case("media_name_longer_than_the_record") {
        frame(it, RecordType.MEDIA, 20)
        it.writeShort(60000)
        it.write(ByteArray(18))
    }
    case("media_record_shorter_than_its_fixed_part") { frame(it, RecordType.MEDIA, 10); it.write(ByteArray(10)) }
    case("media_record_length_zero") { frame(it, RecordType.MEDIA, 0) }
    case("media_size_differs_from_the_record") { mediaFrame(it, "a.nyxb", 5, ByteArray(5), declaredLength = 10L + 6 + 6) }
    case("media_size_negative") {
        frame(it, RecordType.MEDIA, 10L + 6)
        it.writeShort(6)
        it.write("a.nyxb".toByteArray())
        it.writeLong(-1)
    }
    case("media_cut_short") { mediaFrame(it, "a.nyxb", 100, ByteArray(10)) }
    case("media_header_cut_short") { frame(it, RecordType.MEDIA, 20); it.writeShort(6); it.write("a.n".toByteArray()) }
    case("media_two_in_a_row") {
        mediaFrame(it, "a.nyxb", 3, byteArrayOf(1, 2, 3))
        mediaFrame(it, "b.nyxb", 2, byteArrayOf(4, 5))
        endFrame(it, 2)
    }
    case("media_between_data_records") {
        dataFrame(it, RecordType.MANIFEST, manifest)
        mediaFrame(it, "a.nyxb", 3, byteArrayOf(1, 2, 3))
        dataFrame(it, RecordType.PREFS, "{}".toByteArray())
        endFrame(it, 3)
    }

    val array = JSONArray()
    for ((name, bytes) in cases) {
        array.put(JSONObject().put("name", name).put("body", JSONArray().put(hex(bytes))).put("read", readBody(bytes)))
    }
    for ((name, head, tail) in large) {
        val bytes = head.first + ByteArray(head.second) + tail
        val parts = JSONArray().put(hex(head.first)).put(JSONObject().put("zeros", head.second)).put(hex(tail))
        array.put(JSONObject().put("name", name).put("body", parts).put("read", readBody(bytes)))
    }
    // A media file whose bytes the caller leaves unread: the next record skips the rest
    val skipping = raw {
        mediaFrame(it, "a.nyxb", 1000, ByteArray(1000))
        dataFrame(it, RecordType.PREFS, "{}".toByteArray())
        endFrame(it, 2)
    }
    array.put(JSONObject().put("name", "media_rest_skipped_unread").put("body", JSONArray().put(hex(skipping))).put("read", readBody(skipping, readMedia = false)))
    return array
}

private fun writerRejects(): JSONArray {
    fun verdict(call: (ArchiveWriter) -> Unit): String = try {
        call(ArchiveWriter(ByteArrayOutputStream()))
        "ok"
    } catch (_: IllegalArgumentException) {
        "illegal_argument"
    } catch (_: java.io.IOException) {
        "io"
    }
    fun record(name: String, type: Int, length: Int) = JSONObject().put("name", name).put("op", "record").put("type", type).put("payload_length", length)
        .put("verdict", verdict { it.writeRecord(type, ByteArray(length)) })
    // A name of thousands of letters is told by its length: it is that many "a"
    fun media(name: String, mediaName: String, size: Long, available: Int) = JSONObject().put("name", name).put("op", "media")
        .put("media_name_length", mediaName.length).put("size", size).put("available", available)
        .put("verdict", verdict { it.writeMedia(mediaName, size, ByteArrayInputStream(ByteArray(available))) })
        .also { if (mediaName.length <= 100) it.put("media_name", mediaName) }
    return JSONArray()
        .put(record("record_at_the_cap", RecordType.ROWS, 4 * 1024 * 1024))
        .put(record("record_over_the_cap", RecordType.ROWS, 4 * 1024 * 1024 + 1))
        .put(record("end_type", RecordType.END, 0))
        .put(record("type_256", 256, 0))
        .put(record("type_negative", -1, 0))
        .put(record("type_0", 0, 0))
        .put(media("media_empty_name", "", 3, 3))
        .put(media("media_name_65535_bytes", "a".repeat(65535), 1, 1))
        .put(media("media_name_65536_bytes", "a".repeat(65536), 1, 1))
        .put(media("media_negative_size", "a.nyxb", -1, 0))
        .put(media("media_shorter_than_its_size", "a.nyxb", 100, 10))
        .put(media("media_exactly_its_size", "a.nyxb", 10, 10))
        .put(media("media_larger_than_one_record", "a.nyxb", 0xFFFF_FFFFL, 0))
}

// ------------------------------------------------------------------ whole archives

/** A row of the `rows` record: column, value; a value is null, a number, a string or a ByteArray. */
private fun rowsRecord(table: String, rows: List<Map<String, Any?>>): ByteArray {
    val array = JSONArray()
    rows.forEach { array.put(RowCodec.encodeRow(it)) }
    return RowCodec.encodeRecord(table, array)
}

/** The manifest as BackupExporter.manifest writes it, for [counts]. */
private fun manifestRecord(counts: Map<String, Long>, createdAt: Long, deviceEpoch: Long, includeMedia: Boolean): ByteArray {
    val countsJson = JSONObject()
    for ((table, count) in counts) countsJson.put(table, count)
    return JSONObject()
        .put("format", ArchiveHeader.FORMAT)
        .put("min_reader", MIN_READER)
        .put("app_schema", APP_SCHEMA)
        .put("app_version_code", 123)
        .put("created_at", createdAt)
        .put("device_epoch", deviceEpoch)
        .put("counts", countsJson)
        .put("has_media", includeMedia)
        .toString().toByteArray(Charsets.UTF_8)
}

private const val MIN_READER = 1

/** `u16 category length | category | u16 key length | key | u32 value length | value`, as BackupExporter.naviaRecord writes it. */
private fun naviaRecord(category: String, key: String, value: ByteArray): ByteArray {
    val out = java.io.ByteArrayOutputStream(value.size + 64)
    val data = java.io.DataOutputStream(out)
    for (text in listOf(category, key)) {
        val bytes = text.toByteArray(Charsets.UTF_8)
        data.writeShort(bytes.size)
        data.write(bytes)
    }
    data.writeInt(value.size)
    data.write(value)
    data.flush()
    return out.toByteArray().also { out.reset() }
}

/** The prefs record as BackupExporter.prefsRecord writes it, over [prefs] already cut down to the carried keys. */
private fun prefsRecord(prefs: BackupPrefs): ByteArray {
    val snapshot = BackupPrefKeys.filter(prefs)
    return JSONObject()
        .put("strings", JSONObject(snapshot.strings))
        .put("longs", JSONObject(snapshot.longs))
        .put("bools", JSONObject(snapshot.bools))
        .toString().toByteArray(Charsets.UTF_8)
}

/** One thing the archive body holds: a data record, or a media file under [name]. */
private class Item(val type: Int, val payload: ByteArray, val name: String? = null, val size: Long = 0)

private fun archiveItems(): List<Item> {
    val message = mapOf<String, Any?>(
        "id" to "m1",
        "conversation_id" to "c-direct",
        "sender_id" to "did:peer:bob",
        "content" to "hello é中😀 \"quoted\" \\ /   \u0001",
        "timestamp" to 1001L,
        "status" to "DELIVERED",
        "type" to "TEXT",
        "attachment_references" to null,
        "reply_to_message_id" to null,
        "reply_quote" to null,
        "link_preview" to "{\"url\":\"https://example.com\",\"has_thumb\":true}",
    )
    val second = message + mapOf("id" to "m2", "timestamp" to 9007199254740993L, "content" to "second", "link_preview" to null)
    val conversation = mapOf<String, Any?>(
        "id" to "c-direct",
        "display_name" to "Bob",
        "participants" to "[]",
        "unread_count" to 2L,
        "is_pinned" to 1L,
        "muted_until" to Long.MAX_VALUE,
        "is_archived" to 1L,
        "timestamp" to -5L,
        "type" to "DIRECT",
        "status" to "ACTIVE",
        "org_id" to null,
        "logo_url" to null,
    )
    val thumb = mapOf<String, Any?>("message_id" to "m1", "thumb" to byteArrayOf(1, 2, 3, -1, 0, 127, -128))
    val attachment = mapOf<String, Any?>(
        "id" to "att-1",
        "message_id" to "m1",
        "size" to 3000L,
        "ratio" to 0.1,
        "big" to 1.5e20,
        "blob_key" to ByteArray(32) { it.toByte() },
        "empty_blob" to ByteArray(0),
        "local_file" to "00000000-0000-0000-0000-000000000001.nyxb",
        "name" to "\u0000\u001f",
    )
    val counts = linkedMapOf("conversations" to 1L, "messages" to 2L, "link_preview_thumbs" to 1L, "attachments" to 1L)
    val prefs = BackupPrefs(
        strings = linkedMapOf(
            "display_name" to "Alice é",
            "avatar" to "avatar-data",
            "language_code" to "sr",
            "my_did_for_mediator" to "did:peer:me",
            "voice_playback_speed" to "1.5",
            "link_previews_enabled" to "false",
            "auto_download_rule_direct_image" to "UNMETERED_ONLY",
            "pin" to "not carried",
        ),
        longs = linkedMapOf("app_lock_timeout_ms" to 60000L, "other" to 1L),
        bools = linkedMapOf("biometrics_enabled" to true, "setup_completed" to true),
    )
    val mediaBytes = pattern(3000)
    return listOf(
        Item(RecordType.MANIFEST, manifestRecord(counts, createdAt = 1_800_000_000_000L, deviceEpoch = 1_799_999_000_000L, includeMedia = true)),
        Item(RecordType.ROWS, rowsRecord("conversations", listOf(conversation))),
        Item(RecordType.ROWS, rowsRecord("messages", listOf(message, second))),
        Item(RecordType.ROWS, rowsRecord("link_preview_thumbs", listOf(thumb))),
        Item(RecordType.ROWS, rowsRecord("attachments", listOf(attachment))),
        Item(RecordType.NAVIA, naviaRecord(NaviaCategory.SECRET, "did:peer:me#key-1", "me-signing \u0000ÿ".toByteArray(Charsets.ISO_8859_1))),
        Item(RecordType.NAVIA, naviaRecord(NaviaCategory.SECRET, "did:peer:me#key-2", ByteArray(0))),
        Item(RecordType.NAVIA, naviaRecord(NaviaCategory.PENDING_CONNECTIONS, "nonce-1", "{\"did\":\"did:peer:invite\"}".toByteArray())),
        Item(RecordType.PREFS, prefsRecord(prefs)),
        Item(0x7E, ByteArray(10) { (it + 1).toByte() }),
        Item(RecordType.MEDIA, mediaBytes, name = "00000000-0000-0000-0000-000000000001.nyxb", size = mediaBytes.size.toLong()),
    )
}

private fun writeItems(writer: ArchiveWriter, items: List<Item>) {
    for (item in items) {
        if (item.type == RecordType.MEDIA) {
            writer.writeMedia(item.name!!, item.size, ByteArrayInputStream(item.payload))
        } else {
            writer.writeRecord(item.type, item.payload)
        }
    }
    writer.finish()
}

private fun itemJson(item: Item): JSONObject = if (item.type == RecordType.MEDIA) {
    JSONObject().put("kind", "media").put("name", item.name).put("size", item.size).put("content", hex(item.payload))
} else {
    JSONObject().put("kind", "data").put("type", item.type).put("payload", hex(item.payload))
}

/** A whole archive: the signed header, then the stream of the body, with the stream's salt and nonce prefix fixed. */
private fun archive(header: ArchiveHeader, key: ByteArray, items: List<Item>, salt: ByteArray, prefix: ByteArray): ByteArray {
    val headerBytes = header.toBytes()
    val out = ByteArrayOutputStream()
    out.write(headerBytes)
    return seal(key, headerBytes, salt, prefix, out) { writeItems(ArchiveWriter(it), items) }
}

/** Reads an archive the way BackupCrypto.decryptingStream and the importer do, and describes the records. */
private fun describe(bytes: ByteArray, key: ByteArray): JSONArray {
    val input = ByteArrayInputStream(bytes)
    val (header, headerBytes) = ArchiveHeader.read(input)
    check(MessageDigest.isEqual(keyCheck(key, headerBytes.copyOf(ArchiveHeader.UNSIGNED_SIZE)), header.tag)) { "the header's key check differs" }
    val reader = ArchiveReader(streaming(key).newDecryptingStream(input, headerBytes))
    val records = JSONArray()
    while (true) {
        when (val record = reader.next()) {
            is ArchiveReader.Record.Data -> records.put(JSONObject().put("kind", "data").put("type", record.type).put("payload", hex(record.payload)))
            is ArchiveReader.Record.Media -> records.put(JSONObject().put("kind", "media").put("name", record.name).put("size", record.size).put("content", hex(record.content.readBytes())))
            is ArchiveReader.Record.End -> {
                records.put(JSONObject().put("kind", "end").put("declared_count", record.declaredCount))
                return records
            }
        }
    }
}

private fun archives(): JSONArray {
    val items = archiveItems()
    val passphrase = signed(header(ArchiveHeader.MODE_PASSPHRASE, PASSPHRASE_COST), passphraseKey())
    val session = signed(header(ArchiveHeader.MODE_SESSION, Argon2Params(0, 0, 0), salt = ByteArray(16) { (0x30 + it).toByte() }, id = ByteArray(16) { (0xB0 + it).toByte() }), SESSION_KEY)
    val array = JSONArray()
    for ((name, header, key) in listOf(Triple("passphrase", passphrase, passphraseKey()), Triple("session", session, SESSION_KEY))) {
        val salt = ByteArray(32) { (0x50 + it + header.mode).toByte() }
        val prefix = ByteArray(7) { (0x90 + it + header.mode).toByte() }
        val bytes = archive(header, key, items, salt, prefix)
        val described = describe(bytes, key)
        array.put(
            JSONObject()
                .put("name", name)
                .put("mode", header.mode)
                .put("key", hex(key))
                .put("header", hex(header.toBytes()))
                .put("stream_salt", hex(salt))
                .put("nonce_prefix", hex(prefix))
                .put("archive", hex(bytes))
                .put("archive_sha256", sha256(bytes))
                .put("items", JSONArray().also { list -> items.forEach { list.put(itemJson(it)) } })
                .put("read_back", described),
        )
    }
    return array
}

// ------------------------------------------------------------------ rows a restore can take

/**
 * The records of an archive whose rows a database can take, written by RowCodec as BackupExporter
 * writes them: a plain direct chat and a plain group, the mailboxes in each state, a moved group
 * member, leaves with and without a delay and the activation codes. A `pay_tokens` row an older build
 * wrote is [ignored]: no table of ExportScope names it.
 */
private fun restore(): JSONObject {
    val wake = { seed: Int -> java.util.Base64.getUrlEncoder().withoutPadding().encodeToString(ByteArray(32) { (it * 7 + seed).toByte() }) }
    fun conversation(id: String, type: String) = mapOf<String, Any?>(
        "id" to id, "display_name" to id, "participants" to "[]", "unread_count" to 0L, "is_pinned" to 0L,
        "muted_until" to null, "timestamp" to 1_799_999_000_000L, "type" to type, "status" to "ACTIVE",
    )
    fun mailbox(did: String, conversation: String?, seed: Int, state: String, extra: Map<String, Any?> = emptyMap()) = mapOf<String, Any?>(
        "did" to did, "conversation" to conversation, "wake_key" to wake(seed), "state" to state, "established" to 1L,
        "last_auth_at" to 1_799_999_100_000L, "last_traffic_at" to 1_799_999_200_000L, "gen" to 2L, "replaces" to null,
        "rebind_sent_at" to 0L, "confirmed_at" to 0L, "old_close_at" to 0L, "renew_epoch" to "2026-12", "renew_not_before" to 1_800_000_000_001L,
        "moves_to" to null,
    ) + extra
    fun member(did: String, self: Long, extra: Map<String, Any?> = emptyMap()) = mapOf<String, Any?>(
        "group_id" to "c-group", "group_did" to did, "display_name" to did.substringAfterLast('.'), "is_self" to self,
        "added_at" to 1_799_999_000_000L, "added_by_did" to null, "left_at" to null, "left_reason" to null, "admin_did" to null,
        "name_rev" to 0L, "moved_to" to null,
    ) + extra
    fun leave(recipient: String, ours: String, notBefore: Long) = mapOf<String, Any?>(
        "group_id" to "c-group", "recipient_did" to recipient, "our_group_did" to ours, "queued_at" to 1_799_999_500_000L,
        "erase" to 0L, "not_before" to notBefore,
    )
    val tables = listOf(
        "conversations" to listOf(conversation("c-direct", "DIRECT"), conversation("c-group", "GROUP")),
        "mailboxes" to listOf(
            mailbox("did:peer:2.mbx-active", "c-direct", 1, "ACTIVE"),
            mailbox("did:peer:2.mbx-invite", null, 2, "PREPARING", mapOf("established" to 0L, "renew_epoch" to null, "renew_not_before" to 0L, "last_traffic_at" to 0L)),
            mailbox(
                "did:peer:2.mbx-moved", "c-group", 3, "ACTIVE",
                mapOf("replaces" to "did:peer:2.mbx-old", "rebind_sent_at" to 1_799_999_300_000L, "confirmed_at" to 1_799_999_400_000L, "old_close_at" to 1_800_000_400_000L),
            ),
            mailbox("did:peer:2.mbx-moving", "c-direct", 4, "PREPARING", mapOf("replaces" to "did:peer:2.mbx-older", "rebind_sent_at" to 1_799_999_300_000L)),
            mailbox("did:peer:2.mbx-closing", "c-direct", 5, "CLOSING", mapOf("old_close_at" to 1_800_000_500_000L)),
        ),
        "pay_codes" to listOf(mapOf("kind" to "code", "code" to "VCH-1"), mapOf("kind" to "promo", "code" to "VCH-1")),
        "group_members" to listOf(
            member("did:peer:2.g-self", 1L),
            member("did:peer:2.g-old", 0L, mapOf("left_at" to 1_799_999_450_000L, "left_reason" to "MOVED", "moved_to" to "did:peer:2.g-new")),
            member("did:peer:2.g-new", 0L),
        ),
        "group_leave_outbox" to listOf(
            leave("did:peer:2.g-new", "did:peer:2.g-self", 1_800_000_000_500L),
            leave("did:peer:2.g-other", "did:peer:2.g-self", 1_800_000_000_500L),
            leave("did:peer:2.g-new", "did:peer:2.g-self-2", 0L),
        ),
    )
    val counts = LinkedHashMap<String, Long>()
    val records = JSONArray()
    for ((table, rows) in tables) {
        counts[table] = rows.size.toLong()
        records.put(JSONObject().put("table", table).put("payload", hex(rowsRecord(table, rows))))
    }
    val ignored = mapOf<String, Any?>("id" to 1L, "epoch" to "2026-12", "token" to byteArrayOf(1, 2, 3), "state" to 0L, "did" to null, "kind" to null)
    return JSONObject()
        .put("manifest", hex(manifestRecord(counts, createdAt = 1_800_000_000_000L, deviceEpoch = 1_799_999_000_000L, includeMedia = false)))
        .put("records", records)
        .put("ignored", JSONObject().put("table", "pay_tokens").put("payload", hex(rowsRecord("pay_tokens", listOf(ignored)))))
}

// ------------------------------------------------------------------ the archive an iOS build writes

private val IOS_KEY = ByteArray(32) { (0xC0 + it).toByte() }
private val IOS_SALT = ByteArray(16) { (0x71 + it).toByte() }
private val IOS_ARCHIVE_ID = ByteArray(16) { (0x11 * (it % 15)).toByte() }
private val IOS_STREAM_SALT = ByteArray(32) { (0x05 * (it + 1)).toByte() }
private val IOS_NONCE_PREFIX = ByteArray(7) { (0xE1 + it).toByte() }

/** What an iOS build writes with these fixed salts: the Swift test builds the archive from this section, and generate.sh --check reads the file it wrote. */
private fun iosArchive(): JSONObject {
    val header = signed(header(ArchiveHeader.MODE_SESSION, Argon2Params(0, 0, 0), salt = IOS_SALT, id = IOS_ARCHIVE_ID), IOS_KEY)
    val counts = linkedMapOf("conversations" to 1L, "messages" to 1L)
    val conversation = mapOf<String, Any?>("id" to "c-direct", "display_name" to "Bob 😀", "unread_count" to 0L, "is_pinned" to 1L, "org_id" to null)
    val message = mapOf<String, Any?>("id" to "m1", "content" to "déjà vu 中", "timestamp" to 1001L, "link_preview_thumb" to byteArrayOf(0, 1, -1, 127, -128))
    val prefs = BackupPrefs(
        strings = linkedMapOf("display_name" to "Alice", "language_code" to "sr"),
        longs = linkedMapOf("app_lock_timeout_ms" to 30000L),
        bools = linkedMapOf("biometrics_enabled" to false),
    )
    val media = pattern(1500)
    val items = listOf(
        Item(RecordType.MANIFEST, manifestRecord(counts, createdAt = 1_800_000_100_000L, deviceEpoch = 0L, includeMedia = true)),
        Item(RecordType.ROWS, rowsRecord("conversations", listOf(conversation))),
        Item(RecordType.ROWS, rowsRecord("messages", listOf(message))),
        Item(RecordType.NAVIA, naviaRecord(NaviaCategory.SECRET, "did:peer:me#key-1", byteArrayOf(0, 1, 2, -1, -2))),
        Item(RecordType.NAVIA, naviaRecord(NaviaCategory.PENDING_CONNECTIONS, "nonce-1", "{\"did\":\"did:peer:invite\"}".toByteArray())),
        Item(RecordType.PREFS, prefsRecord(prefs)),
        Item(0x7E, ByteArray(4) { 9 }),
        Item(RecordType.MEDIA, media, name = "00000000-0000-0000-0000-000000000002.nyxb", size = media.size.toLong()),
    )
    // Tink reads back what it writes for these inputs, so the expectation is itself checked
    val kotlinBytes = archive(header, IOS_KEY, items, IOS_STREAM_SALT, IOS_NONCE_PREFIX)
    return JSONObject()
        .put("key", hex(IOS_KEY))
        .put("header", hex(header.toBytes()))
        .put("header_salt", hex(IOS_SALT))
        .put("archive_id", hex(IOS_ARCHIVE_ID))
        .put("stream_salt", hex(IOS_STREAM_SALT))
        .put("nonce_prefix", hex(IOS_NONCE_PREFIX))
        .put("items", JSONArray().also { list -> items.forEach { list.put(itemJson(it)) } })
        .put("tink_archive_sha256", sha256(kotlinBytes))
        .put("records", describe(kotlinBytes, IOS_KEY))
}

/** Opens [file] as an archive of mode 2 under the fixture's key and holds its records to the fixture's. */
private fun checkIosArchive(file: File, expected: JSONObject) {
    check(file.isFile) { "${file.name} is missing: run the Swift test that writes it" }
    val actual = try {
        describe(file.readBytes(), unhex(expected.getString("key")))
    } catch (e: Exception) {
        throw IllegalStateException("nyx-android's code cannot read ${file.name}: ${e.javaClass.simpleName}: ${e.message}", e)
    }
    check(actual.toString() == expected.getJSONArray("records").toString()) { "${file.name} holds other records than the fixture lists" }
    println("${file.name} read by nyx-android's ArchiveHeader, Tink and ArchiveReader: ${actual.length()} records")
}

// ------------------------------------------------------------------ the scope

private fun scope(): JSONObject {
    val tables = JSONArray()
    for (table in ExportScope.TABLES) {
        tables.put(JSONObject().put("name", table.name).put("where", table.where ?: JSONObject.NULL).put("did_column", table.didColumn ?: JSONObject.NULL))
    }
    // DIDs Swift's String equality and search take for another one: text compares by code units here
    val whistle = setOf("did:peer:whistle-me", "did:peer:org", "did:peer:opener", "did:peer:w", "did:peer:caf\u00e9")
    val own = setOf("did:peer:me", "did:peer:me-g", "did:peer:invite", "did:peer:whistle-me", "did:peer:K", "did:peer:caf\u00e9")
    val scope = ExportScope.ofDids(whistle, own)
    val secrets = JSONArray()
    for (id in listOf(
        "did:peer:me#key-1", "did:peer:me-g#key-2", "did:peer:invite#key-1", "did:peer:orphan#key-1", "did:peer:whistle-me#key-1",
        "did:peer:org#key-1", "did:peer:opener#key-1", "not-a-did-key", "", "#key-1", "did:#key-1", "did:peer:me", "did:peer:me#", "did:peer:me#a#b",
        "DID:peer:me#key-1", "did:peer:ME#key-1", "did:peer:me\u0301#key-1",
        "did:peer:K#key-1", "did:peer:\u212a#key-1", "did:peer:cafe\u0301#key-1", "did:peer:caf\u00e9#key-1",
    )) {
        secrets.put(JSONObject().put("id", id).put("keep", scope.keepSecret(id)))
    }
    val navia = JSONArray()
    val naviaCases = listOf(
        Triple("pending_connections", "k", "{\"did\":\"did:peer:whistle-me\"}"),
        Triple("pending_connections", "k", "{\"did\":\"did:peer:bob\"}"),
        Triple("pending_connections", "did:peer:org", "{}"),
        Triple("pending_connections", "k", "did:peer:opener#key-1"),
        Triple("secret", "did:peer:me#key-1", "did:peer:org"),
        Triple("secret", "did:peer:orphan#key-1", "x"),
        Triple("pending_connections", "", ""),
        Triple("pending_connections", "k", "{\"did\":\"did:peer:w\u0301x\"}"),
        Triple("pending_connections", "did:peer:w\u0301", "{}"),
        Triple("pending_connections", "k", "did:peer:caf\u00e9"),
        Triple("pending_connections", "k", "did:peer:cafe\u0301"),
        Triple("secret", "did:peer:K#key-1", "did:peer:w"),
    )
    for ((category, key, value) in naviaCases) {
        navia.put(
            JSONObject().put("category", category).put("key", key).put("value", hex(value.toByteArray()))
                .put("keep", scope.keepNaviaEntry(category, key, value.toByteArray())).put("keep_without_whistle_dids", ExportScope.ofDids(emptySet(), own).keepNaviaEntry(category, key, value.toByteArray())),
        )
    }
    val rows = JSONArray()
    for (table in ExportScope.TABLES) {
        val column = table.didColumn ?: continue
        for (value in listOf("did:peer:bob", "did:peer:whistle-me", "did:peer:org", null, 7L, "did:peer:caf\u00e9", "did:peer:cafe\u0301", "did:peer:w", "")) {
            rows.put(
                JSONObject().put("table", table.name).put("value", value ?: JSONObject.NULL)
                    .put("keep", scope.keepRow(table, mapOf(column to value))),
            )
        }
        rows.put(JSONObject().put("table", table.name).put("value", "absent column").put("keep", scope.keepRow(table, emptyMap())))
    }
    return JSONObject()
        .put("tables", tables)
        .put("excluded_tables", JSONArray(ExportScope.EXCLUDED_TABLES.toList()))
        .put("attachment_files_sql", ExportScope.ATTACHMENT_FILES_SQL)
        .put("carried_categories", JSONArray(NaviaCategory.CARRIED))
        .put("pending_whistles_category", NaviaCategory.PENDING_WHISTLES)
        .put("whistle_dids", JSONArray(whistle.toList()))
        .put("own_dids", JSONArray(own.toList()))
        .put("secrets", secrets)
        .put("navia_entries", navia)
        .put("rows", rows)
}

// ------------------------------------------------------------------ the prefs

private fun prefs(): JSONObject {
    val filters = JSONArray()
    val inputs = listOf(
        "all_carried" to BackupPrefs(
            strings = linkedMapOf(
                "display_name" to "A", "avatar" to "b", "language_code" to "sr", "my_did_for_mediator" to "did:peer:x",
                "voice_playback_speed" to "1.5", "link_previews_enabled" to "true", "auto_download_rule_direct_image" to "ALWAYS",
            ),
            longs = linkedMapOf("app_lock_timeout_ms" to 1L),
            bools = linkedMapOf("biometrics_enabled" to true),
        ),
        "hostile" to BackupPrefs(
            strings = linkedMapOf(
                "pin" to "evil", "setup_completed" to "true", "websocket_did" to "did:x", "pin_failed_attempts" to "9",
                "auto_download_rule_" to "NEVER", "auto_download_rule" to "NEVER", "Auto_download_rule_x" to "NEVER", "display_name " to "pad",
            ),
            longs = linkedMapOf("pin_lockout_end" to 5L, "restore_pending" to 0L, "directory_min_version" to 3L),
            bools = linkedMapOf("setup_completed" to true, "biometrics_configured" to true),
        ),
        "empty" to BackupPrefs(),
    )
    for ((name, prefs) in inputs) {
        filters.put(
            JSONObject().put("name", name).put("input", prefsJson(prefs)).put("filtered", prefsJson(BackupPrefKeys.filter(prefs))),
        )
    }

    // UserBackupPrefsStore.read over a store holding carried and uncarried values, and write of a record
    val sourceAccount = AccountEntity(displayName = "Alice", avatar = "avatar-data", mediatorDid = "did:peer:me")
    val source = UserPreferences().apply {
        strings["language_code"] = "sr"
        strings["voice_playback_speed"] = "1.25"
        strings["auto_download_rule_direct_image"] = "WIFI"
        strings["auto_download_rule_group_video"] = "NEVER"
        strings["pin"] = "not carried"
        strings["websocket_did"] = "not carried"
        lockTimeoutMs = 45000L
        biometrics = true
    }
    val read = runStubbed { UserBackupPrefsStore(source, AccountDao().also { it.account = sourceAccount }, MediatorRouteStore()).read() }
    val noTimeout = runStubbed { UserBackupPrefsStore(UserPreferences(), AccountDao(), MediatorRouteStore()).read() }
    val target = UserPreferences()
    val written = BackupPrefs(
        strings = linkedMapOf(
            "display_name" to "Alice", "avatar" to "avatar-data", "language_code" to "sr", "my_did_for_mediator" to "did:peer:me",
            "voice_playback_speed" to "1.5", "link_previews_enabled" to "false", "auto_download_rule_direct_image" to "WIFI",
        ),
        longs = linkedMapOf("app_lock_timeout_ms" to 60000L),
        bools = linkedMapOf("biometrics_enabled" to false),
    )
    runStubbed { UserBackupPrefsStore(target, AccountDao(target.writes), MediatorRouteStore()).write(written) }
    // What a store holds, under the keys an archive carries it by: the profile is a row of the account
    val stored = JSONObject()
        .put(BackupPrefKeys.DISPLAY_NAME, sourceAccount.displayName)
        .put(BackupPrefKeys.AVATAR, sourceAccount.avatar)
        .put(BackupPrefKeys.MEDIATOR_DID, sourceAccount.mediatorDid)
    source.strings.forEach { (key, value) -> stored.put(key, value) }
    return JSONObject()
        .put("filters", filters)
        .put("read", JSONObject().put("stored", stored.put("app_lock_timeout_ms", 45000L).put("biometrics_enabled", true)).put("prefs", prefsJson(read)))
        .put("read_defaults", prefsJson(noTimeout))
        .put("write", JSONObject().put("prefs", prefsJson(written)).put("calls", JSONArray(target.writes)))
}

/** Runs [block], whose stubs never suspend, to its result. */
private fun <T> runStubbed(block: suspend () -> T): T {
    var outcome: Result<T>? = null
    block.startCoroutine(Continuation(EmptyCoroutineContext) { outcome = it })
    return checkNotNull(outcome) { "a stub suspended" }.getOrThrow()
}

private fun prefsJson(prefs: BackupPrefs): JSONObject = JSONObject()
    .put("strings", JSONObject(prefs.strings as Map<*, *>))
    .put("longs", JSONObject(prefs.longs as Map<*, *>))
    .put("bools", JSONObject(prefs.bools as Map<*, *>))

private fun restoreMarker(): JSONObject {
    val preferences = UserPreferences()
    val marker = UserRestoreMarker(preferences)
    val initial = marker.isPending()
    marker.set()
    val afterSet = marker.isPending()
    val setWrites = preferences.writes.toList()
    marker.clear()
    val afterClear = marker.isPending()
    return JSONObject()
        .put("initial", initial)
        .put("after_set", afterSet)
        .put("after_clear", afterClear)
        .put("writes", JSONArray(preferences.writes))
        .put("writes_after_set", JSONArray(setWrites))
}

// ------------------------------------------------------------------ copies

private const val KEY_BYTES = 32
private val KEY_CHECK_INFO = "nyxa1 key-check".toByteArray(Charsets.US_ASCII)

/** A copy of BackupCrypto.keyCheck, which is private. */
private fun keyCheck(key: ByteArray, unsignedHeader: ByteArray): ByteArray {
    val checkKey = Hkdf.computeHkdf("HmacSha256", key, ByteArray(0), KEY_CHECK_INFO, KEY_BYTES)
    val mac = Mac.getInstance("HmacSHA256")
    mac.init(SecretKeySpec(checkKey, "HmacSHA256"))
    return mac.doFinal(unsignedHeader)
}

/** Fails the run when the nyx-android source no longer holds the lines a copy above was taken from. */
private fun requireCopies(android: File) {
    val data = File(android, "app/src/main/java/com/nyx/nyxchat/data")
    val crypto = File(data, "backup/BackupCrypto.kt")
    requireCopied(
        crypto,
        "private fun keyCheck(key: ByteArray, unsignedHeader: ByteArray): ByteArray {",
        "var checkKey: ByteArray? = null",
        "try {",
        "checkKey = Hkdf.computeHkdf(HKDF_ALGORITHM, key, ByteArray(0), KEY_CHECK_INFO, KEY_BYTES)",
        "val mac = Mac.getInstance(\"HmacSHA256\")",
        "mac.init(SecretKeySpec(checkKey, \"HmacSHA256\"))",
        "return mac.doFinal(unsignedHeader)",
    )
    requireCopied(crypto, "const val KEY_BYTES = 32", "private val KEY_CHECK_INFO = \"nyxa1 key-check\".toByteArray(Charsets.US_ASCII)", "const val SEGMENT_BYTES = 1024 * 1024", "const val HKDF_ALGORITHM = \"HmacSha256\"")
    requireCopied(crypto, "private fun streaming(key: ByteArray) = AesGcmHkdfStreaming(key, HKDF_ALGORITHM, KEY_BYTES, SEGMENT_BYTES, 0)")
    requireCopied(
        crypto,
        "val (header, headerBytes) = ArchiveHeader.read(input)",
        "val expectedMode = if (source is BackupKeySource.Passphrase) ArchiveHeader.MODE_PASSPHRASE else ArchiveHeader.MODE_SESSION",
        "if (header.mode != expectedMode) throw ArchiveCorruptException(\"Archive was written for another key source\")",
        "val stream = withKey(source, header) { key ->",
        "val expected = keyCheck(key, headerBytes.copyOf(ArchiveHeader.UNSIGNED_SIZE))",
        "if (!java.security.MessageDigest.isEqual(expected, header.tag)) throw ArchiveAuthException(null)",
    )
    requireCopied(
        crypto,
        "val signed = header.withTag(keyCheck(key, header.unsignedBytes()))",
        "val headerBytes = signed.toBytes()",
        "// Our header goes first; Tink's own stream header follows it as the stream is opened.",
        "out.write(headerBytes)",
        "streaming(key).newEncryptingStream(out, headerBytes)",
    )
    val exporter = File(data, "backup/BackupExporter.kt")
    requireCopied(
        exporter,
        "return JSONObject()",
        ".put(\"format\", ArchiveHeader.FORMAT)",
        ".put(\"min_reader\", MIN_READER)",
        ".put(\"app_schema\", database.openHelper.readableDatabase.version)",
        ".put(\"app_version_code\", appVersionCode)",
        ".put(\"created_at\", now())",
        ".put(\"device_epoch\", deviceEpoch.get() ?: 0L)",
        ".put(\"counts\", counts)",
        ".put(\"has_media\", includeMedia)",
        ".toString().toByteArray(Charsets.UTF_8)",
    )
    requireCopied(exporter, "const val MIN_READER = 1")
    requireCopied(
        exporter,
        "val out = java.io.ByteArrayOutputStream(value.size + 64)",
        "val data = java.io.DataOutputStream(out)",
        "for (text in listOf(category, key)) {",
        "val bytes = text.toByteArray(Charsets.UTF_8)",
        "data.writeShort(bytes.size)",
        "data.write(bytes)",
        "}",
        "data.writeInt(value.size)",
        "data.write(value)",
        "data.flush()",
        "return out.toByteArray().also { out.reset() }",
    )
    requireCopied(
        exporter,
        "val snapshot = BackupPrefKeys.filter(prefs.read())",
        "return JSONObject()",
        ".put(\"strings\", JSONObject(snapshot.strings))",
        ".put(\"longs\", JSONObject(snapshot.longs))",
        ".put(\"bools\", JSONObject(snapshot.bools))",
        ".toString().toByteArray(Charsets.UTF_8)",
    )
    requireCopied(
        File(data, "navia/NaviaManager.kt"),
        "passphraseBytes = Normalizer.normalize(CharBuffer.wrap(passphrase), Normalizer.Form.NFKC).toByteArray(Charsets.UTF_8)",
    )
    requireCopied(File(data, "local/database/AppDatabase.kt"), "version = $APP_SCHEMA,")
    requireCopied(File(data, "local/preferences/ThemeModeStore.kt"), "const val KEY = \"theme_mode\"")
}

/** Fails unless [file] holds [lines], each trimmed, as consecutive trimmed lines. */
private fun requireCopied(file: File, vararg lines: String) {
    val source = file.readLines().map { it.trim() }
    val found = source.indices.any { start ->
        lines.indices.all { offset -> source.getOrNull(start + offset) == lines[offset].trim() }
    }
    check(found) { "${file.name} no longer holds the lines starting \"${lines.first()}\"; update the copy in BackupFixtures.kt" }
}

// ------------------------------------------------------------------ bytes

private fun hex(bytes: ByteArray): String = bytes.joinToString("") { "%02x".format(it) }

private fun unhex(text: String): ByteArray = ByteArray(text.length / 2) { text.substring(2 * it, 2 * it + 2).toInt(16).toByte() }

private fun sha256(bytes: ByteArray): String = hex(MessageDigest.getInstance("SHA-256").digest(bytes))
