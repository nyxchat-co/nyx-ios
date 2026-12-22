// Writes transfer_fixture.json of Packages/NyxCore/Tests/Fixtures by running nyx-android's own
// transfer code on a fixed set of inputs: PairingCrypto (with Tink 1.23.0's X25519 and Hkdf),
// TransferQrPayload (with gson 2.13.2's strict reader), TransferFraming, AddressPolicy and the
// constants of TransferServer, TransferClient and TransferTiming are compiled from the nyx-android
// checkout, and org.json is Android's own, from the android-all jar Robolectric runs nyx-android's
// unit tests with. generate.sh compiles and runs it; see its header.
//
// Nothing here is copied from nyx-android: every value in the fixture is what the real code
// answers. The random parts of a session (the keys, the session id and the secret) are fixed, so
// the same code writes the same bytes.

import com.nyx.nyxchat.data.transfer.AddressPolicy
import com.nyx.nyxchat.data.transfer.PairingCrypto
import com.nyx.nyxchat.data.transfer.TransferClient
import com.nyx.nyxchat.data.transfer.TransferEndpoint
import com.nyx.nyxchat.data.transfer.TransferFraming
import com.nyx.nyxchat.data.transfer.TransferQrPayload
import com.nyx.nyxchat.data.transfer.TransferServer
import com.nyx.nyxchat.domain.transfer.TransferException
import com.nyx.nyxchat.domain.transfer.TransferFailure
import com.nyx.nyxchat.domain.transfer.TransferTiming
import com.google.crypto.tink.subtle.X25519
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.net.Inet4Address
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.security.MessageDigest
import java.util.Base64
import java.util.Random
import java.util.concurrent.TimeUnit

fun main(args: Array<String>) {
    require(args.size == 2) { "usage: TransferFixtures <nyx-android checkout> <output directory>" }
    val out = File(args[1])
    val fixture = JSONObject().apply {
        put("constants", constants())
        put("pairing", pairing())
        put("qrEncode", qrEncode())
        put("qrParse", qrParse())
        put("frames", frames())
        put("privateLan", privateLan())
        put("wire", wire())
    }
    File(out, "transfer_fixture.json").writeText(fixture.toString(2) + "\n", Charsets.UTF_8)
}

// ------------------------------------------------------------------ helpers

private fun hex(bytes: ByteArray): String = bytes.joinToString("") { "%02x".format(it.toInt() and 0xFF) }

private fun unhex(text: String): ByteArray = ByteArray(text.length / 2) { text.substring(it * 2, it * 2 + 2).toInt(16).toByte() }

private fun b64(bytes: ByteArray): String = Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)

private fun sha256(bytes: ByteArray): ByteArray = MessageDigest.getInstance("SHA-256").digest(bytes)

/** A fixed 32-byte secret named [label], so the keys of the fixture never change. */
private fun seed(label: String, size: Int = 32): ByteArray = sha256("nyx-transfer-fixture $label".toByteArray(Charsets.UTF_8)).copyOf(size)

private fun inet(ip: String): Inet4Address = InetAddress.getByAddress(ip.split('.').map { it.toInt().toByte() }.toByteArray()) as Inet4Address

private fun endpoint(ip: String, port: Int = 40_000) = TransferEndpoint(inet(ip), port)

private val allowLoopback = AddressPolicy { it.isLoopbackAddress || AddressPolicy.PrivateLan.allows(it) }

private fun strings(values: List<String>): JSONArray = JSONArray().apply { values.forEach { put(it) } }

private fun nullable(value: Any?): Any = value ?: JSONObject.NULL

// ------------------------------------------------------------------ constants

/** The limits and timers the code under test declares. */
private fun constants(): JSONObject = JSONObject().apply {
    put("version", TransferQrPayload.VERSION)
    put("maxAddrs", TransferQrPayload.MAX_ADDRS)
    put("ttlMillis", TransferQrPayload.TTL_MILLIS)
    put("maxLifetimeMillis", TransferQrPayload.MAX_LIFETIME_MILLIS)
    put("skewMillis", TransferQrPayload.SKEW_MILLIS)
    put("maxQrChars", TransferQrPayload.MAX_QR_CHARS)
    put("maxHandshakeFrame", TransferFraming.MAX_HANDSHAKE_FRAME)
    put("keySize", PairingCrypto.KEY_SIZE)
    put("confirmMillis", TransferServer.CONFIRM_MILLIS)
    put("handshakeMillis", TransferServer.HANDSHAKE_MILLIS)
    put("maxConcurrent", TransferServer.MAX_CONCURRENT)
    put("maxAttempts", TransferServer.MAX_ATTEMPTS)
    put("maxSasTries", TransferServer.MAX_SAS_TRIES)
    put("connectTimeoutMillis", TransferClient.CONNECT_TIMEOUT_MILLIS)
    put("idleMillis", TransferClient.IDLE_MILLIS)
    put("firstByteMillis", TransferClient.FIRST_BYTE_MILLIS)
    put("qrTtlSeconds", TransferTiming.QR_TTL_SECONDS)
    put("importAckMillis", TransferTiming.IMPORT_ACK_MILLIS)
}

// ------------------------------------------------------------------ pairing

private class Pair(
    val name: String,
    val qr: String,
    val sid: ByteArray,
    val psk: ByteArray,
    val oldPrivate: ByteArray,
    val newPrivate: ByteArray,
)

private fun pairingCase(pair: Pair): JSONObject {
    val oldPublic = X25519.publicFromPrivate(pair.oldPrivate)
    val newPublic = X25519.publicFromPrivate(pair.newPrivate)
    val qrBytes = pair.qr.toByteArray(Charsets.UTF_8)
    val transcript = PairingCrypto.transcript(qrBytes, newPublic)
    val keyOld = PairingCrypto.deriveSessionKey(pair.oldPrivate, newPublic, pair.sid, transcript)
    val keyNew = PairingCrypto.deriveSessionKey(pair.newPrivate, oldPublic, pair.sid, transcript)
    check(keyOld.contentEquals(keyNew)) { "${pair.name}: the two sides derive different keys" }
    val proof = PairingCrypto.proof(pair.psk, transcript)
    check(PairingCrypto.verifyProof(pair.psk, transcript, proof))
    val ackKey = PairingCrypto.ackKey(keyOld)
    return JSONObject().apply {
        put("name", pair.name)
        put("qr", pair.qr)
        put("sid", hex(pair.sid))
        put("psk", hex(pair.psk))
        put("oldPrivate", hex(pair.oldPrivate))
        put("newPrivate", hex(pair.newPrivate))
        put("oldPublic", hex(oldPublic))
        put("newPublic", hex(newPublic))
        put("transcriptSha256", hex(sha256(transcript)))
        put("proof", hex(proof))
        put("key", hex(keyOld))
        put("sas", PairingCrypto.sas(keyOld))
        put("confirmTag", hex(PairingCrypto.confirmTag(keyOld)))
        put("archiveKey", hex(PairingCrypto.archiveKey(keyOld)))
        put("ackKey", hex(ackKey))
        put("ackTag", hex(PairingCrypto.ackTag(ackKey)))
    }
}

/** A QR text for the fixed old-phone key of [name]: what the old phone would show. */
private fun qrFor(name: String, now: Long = WIRE_NOW): Pair {
    val oldPrivate = seed("$name old private")
    val sid = seed("$name sid", 16)
    val psk = seed("$name psk", 16)
    val qr = TransferQrPayload(listOf(endpoint("192.168.1.20", 40_000), endpoint("10.1.2.3", 55_555)), X25519.publicFromPrivate(oldPrivate), sid, psk, now + TransferQrPayload.TTL_MILLIS).encode()
    return Pair(name, qr, sid, psk, oldPrivate, seed("$name new private"))
}

private const val WIRE_NOW = 1_700_000_000_000L

private fun pairing(): JSONObject {
    val cases = JSONArray()
    cases.put(pairingCase(qrFor("session one")))
    cases.put(pairingCase(qrFor("session two")))
    cases.put(pairingCase(Pair("plain text qr", "the-qr-string", ByteArray(16) { it.toByte() }, ByteArray(16) { (it + 100).toByte() }, seed("plain old"), seed("plain new"))))
    // A SAS with a leading zero: the first session whose six digits start with 0
    var tries = 0
    while (true) {
        val candidate = qrFor("leading zero $tries")
        val case = pairingCase(candidate)
        if (case.getString("sas").startsWith("0")) {
            cases.put(case)
            break
        }
        check(++tries < 1000) { "no SAS with a leading zero found" }
    }
    // Two leading zeros, and a SAS below 1000
    var more = 0
    while (true) {
        val candidate = qrFor("two zeros $more")
        val case = pairingCase(candidate)
        if (case.getString("sas").startsWith("00")) {
            cases.put(case)
            break
        }
        check(++more < 10_000) { "no SAS with two leading zeros found" }
    }

    val mitm = qrFor("man in the middle")
    val mitmPrivate = seed("man in the middle attacker")
    val mitmPublic = X25519.publicFromPrivate(mitmPrivate)
    val oldPublic = X25519.publicFromPrivate(mitm.oldPrivate)
    val newPublic = X25519.publicFromPrivate(mitm.newPrivate)
    val qrBytes = mitm.qr.toByteArray(Charsets.UTF_8)
    val newSide = PairingCrypto.deriveSessionKey(mitm.newPrivate, mitmPublic, mitm.sid, PairingCrypto.transcript(qrBytes, newPublic))
    val oldSide = PairingCrypto.deriveSessionKey(mitm.oldPrivate, mitmPublic, mitm.sid, PairingCrypto.transcript(qrBytes, mitmPublic))
    check(oldPublic.isNotEmpty())

    // The keys derived from K = 00 01 .. 1f
    val k = ByteArray(32) { it.toByte() }
    val ack = PairingCrypto.ackKey(k)

    val lowOrder = JSONArray()
    val points = listOf(
        "order 4 (u = 0)" to "0000000000000000000000000000000000000000000000000000000000000000",
        "order 4 (u = 1)" to "0100000000000000000000000000000000000000000000000000000000000000",
        "order 8" to "e0eb7a7c3b41b8ae1656e3faf19fc46ada098deb9c32b1fd866205165f49b800",
        "order 8, second" to "5f9c95bca3508c24b1d0b1559c83ef5b04445cc4581c8e86d8224eddd09f1157",
        "p - 1" to "ecffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f",
        "p (non-canonical 0)" to "edffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f",
        "p + 1 (non-canonical 1)" to "eeffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f",
        "u = 2^255 - 1, a point of high order that the high bit does not make low-order" to "ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff",
        "u = 1 with the high bit set" to "0100000000000000000000000000000000000000000000000000000000000080",
        "u = 0 with the high bit set" to "0000000000000000000000000000000000000000000000000000000000000080",
    )
    val me = seed("low order me")
    for ((name, point) in points) {
        val refused = runCatching { PairingCrypto.deriveSessionKey(me, unhex(point), ByteArray(16), "qr".toByteArray()) }.isFailure
        lowOrder.put(JSONObject().apply {
            put("name", name)
            put("point", point)
            put("refused", refused)
        })
    }
    check((0 until lowOrder.length()).take(7).all { lowOrder.getJSONObject(it).getBoolean("refused") }) { "a low-order point was accepted" }
    check((0 until lowOrder.length()).drop(7).count { !lowOrder.getJSONObject(it).getBoolean("refused") } == 1) { "the list of low-order points changed shape" }

    return JSONObject().apply {
        put("cases", cases)
        put("mitm", JSONObject().apply {
            put("qr", mitm.qr)
            put("sid", hex(mitm.sid))
            put("oldPrivate", hex(mitm.oldPrivate))
            put("newPrivate", hex(mitm.newPrivate))
            put("attackerPrivate", hex(mitmPrivate))
            put("newSideSas", PairingCrypto.sas(newSide))
            put("oldSideSas", PairingCrypto.sas(oldSide))
            put("newSideConfirmTag", hex(PairingCrypto.confirmTag(newSide)))
            put("oldSideConfirmTag", hex(PairingCrypto.confirmTag(oldSide)))
        })
        put("fromFixedKey", JSONObject().apply {
            put("key", hex(k))
            put("sas", PairingCrypto.sas(k))
            put("confirmTag", hex(PairingCrypto.confirmTag(k)))
            put("archiveKey", hex(PairingCrypto.archiveKey(k)))
            put("ackKey", hex(ack))
            put("ackTag", hex(PairingCrypto.ackTag(ack)))
        })
        put("lowOrder", lowOrder)
    }
}

// ------------------------------------------------------------------ the QR text

private fun qrEncode(): JSONArray {
    val pk = X25519.publicFromPrivate(seed("encode old"))
    val sid = seed("encode sid", 16)
    val psk = seed("encode psk", 16)
    val inputs = listOf(
        "one address" to listOf(endpoint("192.168.1.20", 1234)),
        "two addresses" to listOf(endpoint("192.168.1.20", 1234), endpoint("10.1.2.3", 55)),
        "eight addresses" to (1..8).map { endpoint("192.168.1.$it", 40_000 + it) },
        "the widest address" to listOf(endpoint("255.255.255.255", 65_535)),
        "port 1" to listOf(endpoint("172.20.10.1", 1)),
    )
    return JSONArray().apply {
        for ((name, addrs) in inputs) {
            for (exp in listOf(WIRE_NOW + 120_000, 0L, 4_102_444_800_000L)) {
                val payload = TransferQrPayload(addrs, pk, sid, psk, exp)
                put(JSONObject().apply {
                    put("name", "$name, exp $exp")
                    put("addrs", strings(addrs.map { it.text() }))
                    put("pk", hex(pk))
                    put("sid", hex(sid))
                    put("psk", hex(psk))
                    put("exp", exp)
                    put("text", payload.encode())
                })
            }
        }
    }
}

// ------------------------------------------------------------------ the parse table

private const val NOW = 1_000_000L

private val pkText = b64(ByteArray(32) { 1 })
private val sidText = b64(ByteArray(16) { 2 })
private val pskText = b64(ByteArray(16) { 3 })

/** A payload's JSON text with every member written the way the real encoder writes it. */
private fun json(
    v: String = "1",
    addrs: String = "\"10.0.0.2:5000\"",
    pk: String = "\"$pkText\"",
    sid: String = "\"$sidText\"",
    psk: String = "\"$pskText\"",
    exp: String = (NOW + 1000).toString(),
    extra: String = "",
): String = """{"v":$v,"addrs":[$addrs],"pk":$pk,"sid":$sid,"psk":$psk,"exp":$exp$extra}"""

private class ParseCase(val name: String, val text: String, val now: Long = NOW, val loopback: Boolean = false)

private fun parseCases(): List<ParseCase> {
    val cases = mutableListOf<ParseCase>()
    fun raw(name: String, jsonText: String, now: Long = NOW, loopback: Boolean = false) = cases.add(ParseCase(name, b64(jsonText.toByteArray(Charsets.UTF_8)), now, loopback))
    fun text(name: String, text: String, now: Long = NOW) = cases.add(ParseCase(name, text, now))
    fun real(addrs: List<TransferEndpoint>, exp: Long) = TransferQrPayload(addrs, ByteArray(32) { 1 }, ByteArray(16) { 2 }, ByteArray(16) { 3 }, exp).encode()

    val skew = TransferQrPayload.SKEW_MILLIS
    val maxLife = TransferQrPayload.MAX_LIFETIME_MILLIS

    // The code as the old phone writes it
    text("a real code", real(listOf(endpoint("192.168.1.20", 1234), endpoint("10.1.2.3", 55)), NOW + 120_000))
    text("one address", real(listOf(endpoint("172.20.10.1", 40_000)), NOW + 120_000))

    // Skew edges, on both sides of each
    val exp = NOW + 120_000
    text("expired by exactly the skew", real(listOf(endpoint("192.168.1.20")), exp), exp + skew)
    text("one millisecond short of the skew", real(listOf(endpoint("192.168.1.20")), exp), exp + skew - 1)
    text("one millisecond past the skew", real(listOf(endpoint("192.168.1.20")), exp), exp + skew + 1)
    text("the new phone five minutes ahead", real(listOf(endpoint("192.168.1.20")), exp), NOW + 300_000)
    text("the new phone five minutes behind", real(listOf(endpoint("192.168.1.20")), exp), NOW - 300_000)
    text("expiry at the lifetime and skew limit", real(listOf(endpoint("192.168.1.20")), NOW + maxLife + skew), NOW)
    text("one millisecond past the lifetime limit", real(listOf(endpoint("192.168.1.20")), NOW + maxLife + skew + 1), NOW)
    text("an hour ahead", real(listOf(endpoint("192.168.1.20")), NOW + 3_600_000), NOW)
    text("expiry zero", real(listOf(endpoint("192.168.1.20")), 0), NOW)
    text("expiry zero at clock zero", real(listOf(endpoint("192.168.1.20")), 0), 0)
    text("expiry one at clock zero", real(listOf(endpoint("192.168.1.20")), 1), 0)
    raw("expiry 999999999999999 (15 digits)", json(exp = "999999999999999"), now = 999_999_999_999_000)
    raw("expiry of 16 digits", json(exp = "1000000000000000"), now = 1_000_000_000_000_000)
    raw("expiry past the clock window by exactly 1", json(exp = (NOW - skew).toString()))
    raw("expiry just inside the window", json(exp = (NOW - skew + 1).toString()))

    // Addresses
    for (count in listOf(0, 1, 7, 8, 9, 20)) {
        val list = (1..count).joinToString(",") { "\"192.168.1.$it:5000\"" }
        raw("$count addresses", json(addrs = list))
    }
    for (a in listOf(
        "10.0.0.2", "10.0.0.2:0", "10.0.0.2:1", "10.0.0.2:65535", "10.0.0.2:65536", "10.0.0.2:-1", "10.0.0.2:+5", "10.0.0.2:05", "10.0.0.2:00005", "10.0.0.2:100000",
        "10.0.0.256:5", "010.0.0.2:5", "10.00.0.2:5", "10.0.0.02:5", "10.0.0.0:5", "10.0.0:5", "10.0.0.0.0:5", "10.0.0..2:5", ".10.0.0.2:5", "10.0.0.2.:5",
        "localhost:5", "[::1]:5", "::1:5", "10.0.0.2:5:6", "10.0.0.2: 5", " 10.0.0.2:5", "10.0.0.2:5 ", "10.0.0.2:", ":5", "", ":", "10.0.0.2:5\n",
        "10.0.0.2:٥", "١٠.٠.٠.٢:5", "10.0.0.2:0x10", "0x0a.0.0.2:5", "10.0.0.2:5e0", "10.0.0.2,5", "10.0.0.2;5", "10.0.0.2/5",
        "8.8.8.8:80", "127.0.0.1:80", "172.32.0.1:80", "172.15.0.1:80", "100.64.0.1:80", "0.0.0.0:80", "255.255.255.255:80", "169.253.1.1:80", "224.0.0.1:80", "192.169.0.1:80", "192.167.0.1:80",
        "10.255.255.254:65535", "172.16.0.1:1", "172.31.255.1:1", "192.168.0.1:1", "169.254.7.7:1", "169.254.0.0:9",
        "255.255.255.25:5", "99.99.99.99:99999", "1.2.3.4:12345", "999.1.1.1:5", "10.0.0.2:" + "9".repeat(22),
    )) {
        raw("address $a", json(addrs = "\"" + a.replace("\\", "\\\\").replace("\"", "\\\"").replace("\n", "\\n") + "\""))
    }
    raw("an address of 21 characters", json(addrs = "\"192.168.100.200:12345\""))
    raw("an address of 22 characters", json(addrs = "\"192.168.100.200:123456\""))
    raw("a long address after a good one", json(addrs = "\"10.0.0.2:5000\",\"" + "9".repeat(300) + "\""))
    raw("a good address then a public one", json(addrs = "\"192.168.1.2:5000\",\"8.8.8.8:5000\""))
    raw("a public address then a good one", json(addrs = "\"8.8.8.8:5000\",\"192.168.1.2:5000\""))
    raw("the same address twice", json(addrs = "\"192.168.1.2:5000\",\"192.168.1.2:5000\""))
    raw("an address with an escaped colon", json(addrs = "\"10.0.0.2\\u003a5000\""))
    raw("an address with an escaped slash", json(addrs = "\"10.0.0.2\\/5000\""))
    raw("an address that is a number", json(addrs = "5000"))
    raw("an address that is null", json(addrs = "null"))
    raw("an address that is an object", json(addrs = "{}"))
    raw("an address that is an array", json(addrs = "[\"10.0.0.2:5000\"]"))
    raw("an address that is a boolean", json(addrs = "true"))
    raw("addrs is a string", """{"v":1,"addrs":"10.0.0.2:5000","pk":"$pkText","sid":"$sidText","psk":"$pskText","exp":${NOW + 1000}}""")
    raw("addrs is an object", """{"v":1,"addrs":{"a":"10.0.0.2:5000"},"pk":"$pkText","sid":"$sidText","psk":"$pskText","exp":${NOW + 1000}}""")
    raw("addrs is null", """{"v":1,"addrs":null,"pk":"$pkText","sid":"$sidText","psk":"$pskText","exp":${NOW + 1000}}""")
    raw("a loopback address with the loopback policy", json(addrs = "\"127.0.0.1:5000\""), loopback = true)
    raw("a public address with the loopback policy", json(addrs = "\"8.8.8.8:5000\""), loopback = true)
    raw("a private address with the loopback policy", json(addrs = "\"192.168.1.2:5000\""), loopback = true)
    raw("127.255.255.255 with the loopback policy", json(addrs = "\"127.255.255.255:5000\""), loopback = true)

    // Keys: sizes and encodings
    for ((name, bytes) in listOf("31 bytes" to 31, "33 bytes" to 33, "0 bytes" to 0, "48 bytes" to 48)) {
        raw("pk of $name", json(pk = "\"${b64(ByteArray(bytes) { 1 })}\""))
    }
    raw("sid of 15 bytes", json(sid = "\"${b64(ByteArray(15))}\""))
    raw("sid of 17 bytes", json(sid = "\"${b64(ByteArray(17))}\""))
    raw("psk of 15 bytes", json(psk = "\"${b64(ByteArray(15))}\""))
    raw("psk of 17 bytes", json(psk = "\"${b64(ByteArray(17))}\""))
    raw("pk of 64 characters", json(pk = "\"" + "A".repeat(64) + "\""))
    raw("pk of 65 characters", json(pk = "\"" + "A".repeat(65) + "\""))
    raw("pk padded", json(pk = "\"${Base64.getUrlEncoder().encodeToString(ByteArray(32) { 1 })}\""))
    raw("sid padded", json(sid = "\"${Base64.getUrlEncoder().encodeToString(ByteArray(16) { 2 })}\""))
    raw("pk in the standard alphabet", json(pk = "\"${Base64.getEncoder().withoutPadding().encodeToString(ByteArray(32) { (0xFB + it % 2).toByte() })}\""))
    raw("pk in the url alphabet with - and _", json(pk = "\"${b64(ByteArray(32) { (0xFB + it % 2).toByte() })}\""))
    raw("pk with whitespace inside", json(pk = "\"${pkText.substring(0, 10)} ${pkText.substring(10)}\""))
    raw("pk with a newline inside", json(pk = "\"${pkText.substring(0, 10)}\\n${pkText.substring(10)}\""))
    raw("pk with unused bits set", json(pk = "\"${pkText.dropLast(1)}B\""))
    raw("pk is a number", json(pk = "5"))
    raw("pk is null", json(pk = "null"))
    raw("pk is an array", json(pk = "[\"$pkText\"]"))
    raw("psk is empty", json(psk = "\"\""))
    raw("sid is missing characters", json(sid = "\"A\""))
    raw("pk with an escaped letter", json(pk = "\"\\u0041" + pkText.drop(1) + "\""))

    // Version and expiry as JSON numbers
    for (v in listOf("0", "2", "1.0", "1e0", "01", "+1", "-1", "\"1\"", "true", "null", "1.5", "10", "1 ", "0x1")) raw("v is $v", json(v = v))
    for (e in listOf(
        "1.0", "1e3", "1E3", "-5", "+5", "01", "0", "007", "1000000", "1000001.0", "\"1001000\"", "null", "true", "[]", "{}", "1001000.5", "1.001e6", "9223372036854775807", "99999999999999999999", "0.0", "-0", "1_000",
    )) {
        raw("exp is $e", json(exp = e))
    }
    raw("exp is 1001000 spelled with a trailing zero fraction", json(exp = "1001000.0"))
    raw("exp is 1001000 as the real code would write", json(exp = "1001000"))

    // The member set
    raw("an unknown key", json(extra = ",\"x\":1"))
    raw("an unknown key with a string", json(extra = ",\"x\":\"y\""))
    raw("a duplicate exp", json(extra = ",\"exp\":${NOW + 2000}"))
    raw("a duplicate v", json(extra = ",\"v\":2"))
    raw("a duplicate v with the good value last", """{"v":2,"addrs":["10.0.0.2:5000"],"pk":"$pkText","sid":"$sidText","psk":"$pskText","exp":${NOW + 1000},"v":1}""")
    raw("a duplicate addrs", json(extra = ",\"addrs\":[\"8.8.8.8:5000\"]"))
    raw("a duplicate addrs with the good one last", """{"addrs":["8.8.8.8:5000"],"v":1,"pk":"$pkText","sid":"$sidText","psk":"$pskText","exp":${NOW + 1000},"addrs":["10.0.0.2:5000"]}""")
    raw("a missing v", """{"addrs":["10.0.0.2:5000"],"pk":"$pkText","sid":"$sidText","psk":"$pskText","exp":${NOW + 1000}}""")
    raw("a missing addrs", """{"v":1,"pk":"$pkText","sid":"$sidText","psk":"$pskText","exp":${NOW + 1000}}""")
    raw("a missing pk", """{"v":1,"addrs":["10.0.0.2:5000"],"sid":"$sidText","psk":"$pskText","exp":${NOW + 1000}}""")
    raw("a missing sid", """{"v":1,"addrs":["10.0.0.2:5000"],"pk":"$pkText","psk":"$pskText","exp":${NOW + 1000}}""")
    raw("a missing psk", """{"v":1,"addrs":["10.0.0.2:5000"],"pk":"$pkText","sid":"$sidText","exp":${NOW + 1000}}""")
    raw("a missing exp", """{"v":1,"addrs":["10.0.0.2:5000"],"pk":"$pkText","sid":"$sidText","psk":"$pskText"}""")
    raw("members in another order", """{"exp":${NOW + 1000},"psk":"$pskText","sid":"$sidText","pk":"$pkText","addrs":["10.0.0.2:5000"],"v":1}""")
    raw("a key in another case", """{"V":1,"addrs":["10.0.0.2:5000"],"pk":"$pkText","sid":"$sidText","psk":"$pskText","exp":${NOW + 1000}}""")
    raw("a key with an escape", """{"v":1,"addrs":["10.0.0.2:5000"],"pk":"$pkText","sid":"$sidText","psk":"$pskText","exp":${NOW + 1000}}""")
    raw("a key with a trailing space", """{"v ":1,"addrs":["10.0.0.2:5000"],"pk":"$pkText","sid":"$sidText","psk":"$pskText","exp":${NOW + 1000}}""")

    // JSON syntax
    raw("whitespace between the tokens", """ { "v" : 1 , "addrs" : [ "10.0.0.2:5000" ] , "pk" : "$pkText" , "sid" : "$sidText" , "psk" : "$pskText" , "exp" : ${NOW + 1000} } """)
    raw("tabs and newlines between the tokens", "{\n\t\"v\":1,\r\n\"addrs\":[\"10.0.0.2:5000\"],\"pk\":\"$pkText\",\"sid\":\"$sidText\",\"psk\":\"$pskText\",\"exp\":${NOW + 1000}}\n")
    raw("a form feed between the tokens", "{\u000c\"v\":1,\"addrs\":[\"10.0.0.2:5000\"],\"pk\":\"$pkText\",\"sid\":\"$sidText\",\"psk\":\"$pskText\",\"exp\":${NOW + 1000}}")
    raw("a vertical tab between the tokens", "{\u000b\"v\":1,\"addrs\":[\"10.0.0.2:5000\"],\"pk\":\"$pkText\",\"sid\":\"$sidText\",\"psk\":\"$pskText\",\"exp\":${NOW + 1000}}")
    raw("a no-break space between the tokens", "{ \"v\":1,\"addrs\":[\"10.0.0.2:5000\"],\"pk\":\"$pkText\",\"sid\":\"$sidText\",\"psk\":\"$pskText\",\"exp\":${NOW + 1000}}")
    raw("a byte order mark in front", "﻿" + json())
    raw("two byte order marks in front", "﻿﻿" + json())
    raw("trailing text", json() + " trailing")
    raw("trailing garbage", json() + "x")
    raw("trailing whitespace", json() + "  \n")
    raw("a second object", json() + json())
    raw("a trailing comma in the object", json(extra = ","))
    raw("a trailing comma in addrs", json(addrs = "\"10.0.0.2:5000\","))
    raw("a leading comma in addrs", json(addrs = ",\"10.0.0.2:5000\""))
    raw("an empty element in addrs", json(addrs = "\"10.0.0.2:5000\",,\"10.0.0.3:5000\""))
    raw("a line comment", json() + " // c")
    raw("a block comment", "/* c */" + json())
    raw("a hash comment", "# c\n" + json())
    raw("a comment inside", json().replace("\"v\":1,", "\"v\":1,/* c */"))
    raw("single quotes", json().replace("\"", "'"))
    raw("single quoted address", json(addrs = "'10.0.0.2:5000'"))
    raw("unquoted keys", json().replace("\"v\"", "v"))
    raw("unquoted address", json(addrs = "10.0.0.2:5000"))
    raw("equals instead of colon", json().replace("\"v\":", "\"v\"="))
    raw("arrow instead of colon", json().replace("\"v\":", "\"v\"=>"))
    raw("semicolon between members", json().replace("\"v\":1,", "\"v\":1;"))
    raw("NaN as exp", json(exp = "NaN"))
    raw("Infinity as exp", json(exp = "Infinity"))
    raw("a lone surrogate escape in an address", json(addrs = "\"10.0.0.2:5000\\ud800\""))
    raw("a raw control character in an address", json(addrs = "\"10.0.0.2:5000\u0001\""))
    raw("a raw newline in an address", json(addrs = "\"10.0.0.2:5000\n\""))
    raw("an invalid escape", json(addrs = "\"10.0.0.2:5000\\q\""))
    raw("an escaped single quote", json(addrs = "\"10.0.0.2:5000\\'\""))
    raw("a short unicode escape", json(addrs = "\"10.0.0.2:5000\\u12\""))
    raw("an unterminated string", json().dropLast(3))
    raw("an unterminated object", json().dropLast(1))
    raw("an unterminated array", """{"v":1,"addrs":["10.0.0.2:5000""")
    raw("an empty object", "{}")
    raw("an empty array", "[]")
    raw("an array of the object", "[" + json() + "]")
    raw("a bare string", "\"abc\"")
    raw("a bare number", "5")
    raw("null", "null")
    raw("true", "true")
    raw("the object inside a string", "\"" + json().replace("\"", "\\\"") + "\"")
    raw("TRUE as a value", json(extra = ",\"x\":TRUE"))
    raw("a nested object as v", json(v = "{\"a\":1}"))
    raw("a deeply nested unknown value", json(extra = ",\"x\":" + "[".repeat(40) + "]".repeat(40)))
    raw("a very deeply nested value", """{"v":1,"x":""" + "[".repeat(300) + "]".repeat(300) + "}")
    raw("non-ASCII in an unknown key", json(extra = ",\"é\":1"))

    // The grammar of a value, tried as the first of two "v" members: the later "v":1 wins, so the
    // code is accepted exactly when the reader takes the first value as JSON
    fun asOverwritten(name: String, token: String) = raw("a first v of $name", """{"v":$token,"addrs":["10.0.0.2:5000"],"pk":"$pkText","sid":"$sidText","psk":"$pskText","exp":${NOW + 1000},"v":1}""")
    for (token in listOf(
        "0", "-0", "1", "-1", "00", "01", "-01", "1.", ".5", "-.5", "1.0", "1.5e", "1e", "1e+", "1e5", "1E-5", "1e+5", "-", "--1", "+1", "0x1", "1_0", "1,5", "1a", "12345678901234567890123", "-9223372036854775808", "9223372036854775808",
        "true", "false", "null", "TRUE", "True", "FALSE", "NULL", "Null", "tru", "truee", "nul", "nulls", "t", "NaN", "-NaN", "Infinity", "-Infinity", "+Infinity", "inf",
        "\"\"", "\"abc\"", "\"\\n\"", "\"\\u0041\"", "\"\\u004\"", "\"\\uZZZZ\"", "\"\\ud800\"", "\"\\udc00\"", "\"\\ud83d\\ude00\"", "\"\\ud83d\"", "\"\\x41\"", "\"\\'\"", "\"\\\"", "\"\\/\"", "\"\\b\\f\\n\\r\\t\"", "\"\\a\"", "\"\\0\"",
        "\"\u0001\"", "\"\u001f\"", "\"\u007f\"", "\"\u0080\"", "\"\n\"", "\"\r\"", "\"\t\"", "\"\u0000\"", "\"\u2028\"", "\"\u2029\"", "\"\ud83d\ude00\"", "\"é\"",
        "'abc'", "'a\"b'", "abc", "abc def", "a:b", "a,b", "a;b", "a=b", "a#b", "a/b", "[]", "{}", "[1]", "[1,]", "[,1]", "[1,,2]", "[[]]", "[ ]", "[1 2]", "{\"a\":1}", "{\"a\":1,}", "{,}", "{\"a\"}", "{\"a\":}", "{a:1}", "{'a':1}", "{\"a\":1,\"a\":2}", "{\"a\"=1}", "{\"a\"=>1}", "{\"a\":1;\"b\":2}",
        "/* c */ 1", "1 /* c */", "// c\n1", "1 // c\n", "# c\n1", "1 # c\n", "/**/1", "/* c",
        " 1", "1 ", "\t1\t", "\n1\n", "\r1\r", "\u000c1", "1\u000c", "\u000b1", "\u00a01", "\u20281", "\u30001", "\ufeff1", "1\ufeff",
    )) {
        asOverwritten(token, token)
    }
    // The nesting limit of gson's reader, around its value of 255 (the byte cap of the text is what
    // keeps nested objects from getting that deep)
    for (depth in listOf(1, 100, 253, 254, 255, 256, 257, 300)) {
        asOverwritten("$depth nested arrays", "[".repeat(depth) + "]".repeat(depth))
    }
    for (depth in listOf(1, 50, 100)) {
        asOverwritten("$depth nested objects", "{\"a\":".repeat(depth) + "1" + "}".repeat(depth))
    }
    // Text that is not UTF-8, inside a value that a later member overwrites
    for ((name, bytes) in listOf(
        "a lone 0xFF" to byteArrayOf(0xFF.toByte()),
        "an overlong 0xC0 0x80" to byteArrayOf(0xC0.toByte(), 0x80.toByte()),
        "a truncated three-byte sequence" to byteArrayOf(0xE2.toByte(), 0x82.toByte()),
        "an encoded surrogate" to byteArrayOf(0xED.toByte(), 0xA0.toByte(), 0x80.toByte()),
        "a four-byte sequence above U+10FFFF" to byteArrayOf(0xF4.toByte(), 0x90.toByte(), 0x80.toByte(), 0x80.toByte()),
        "an encoded U+FFFE" to byteArrayOf(0xEF.toByte(), 0xBF.toByte(), 0xBE.toByte()),
    )) {
        val head = """{"v":"""".toByteArray()
        val tail = """","addrs":["10.0.0.2:5000"],"pk":"$pkText","sid":"$sidText","psk":"$pskText","exp":${NOW + 1000},"v":1}""".toByteArray()
        cases.add(ParseCase("a first v with $name inside its string", b64(head + bytes + tail), NOW))
    }

    // Whitespace and comments at every other place of the grammar
    for (gap in listOf(" ", "\t", "\n", "\r", "\r\n", "\u000c", "\u000b", "\u00a0", "\u2028", "\u0085", "/* c */", "// c\n", "# c\n", "")) {
        val shown = gap.replace("\n", "\\n").replace("\r", "\\r").replace("\t", "\\t").replace("\u000c", "\\f").replace("\u000b", "\\v").replace("\u00a0", "NBSP").replace("\u2028", "LS").replace("\u0085", "NEL")
        raw("the gap '$shown' before the colon", json().replace("\"v\":", "\"v\"$gap:"))
        raw("the gap '$shown' after the colon", json().replace("\"v\":", "\"v\":$gap"))
        raw("the gap '$shown' after the comma", json().replace("\"v\":1,", "\"v\":1,$gap"))
        raw("the gap '$shown' before the comma", json().replace("\"v\":1,", "\"v\":1$gap,"))
        raw("the gap '$shown' inside the array", json().replace("[\"10.0.0.2:5000\"]", "[$gap\"10.0.0.2:5000\"$gap]"))
        raw("the gap '$shown' before the object", gap + json())
        raw("the gap '$shown' after the object", json() + gap)
        raw("the gap '$shown' before the closing brace", json().dropLast(1) + gap + "}")
    }

    // Sizes and text encodings
    text("empty", "")
    text("a single character", "A")
    text("not base64", "%%%not base64%%%")
    text("a space", " ")
    text("a newline", "\n")
    text("5000 characters", "A".repeat(5000))
    text("1025 characters", "A".repeat(1025))
    text("1024 characters", "A".repeat(1024))
    text("only padding", "====")
    text("4 characters", "AAAA")
    val good = real(listOf(endpoint("192.168.1.20", 1234)), NOW + 120_000)
    text("the real code with padding", good + "=".repeat((4 - good.length % 4) % 4).ifEmpty { "=" })
    text("the real code with one extra =", good + "=")
    text("the real code with two extra =", good + "==")
    text("the real code with a space in front", " $good")
    text("the real code with a space behind", "$good ")
    text("the real code with a newline behind", "$good\n")
    text("the real code with a line break inside", good.substring(0, 20) + "\n" + good.substring(20))
    text("the real code with a carriage return and line feed inside", good.substring(0, 20) + "\r\n" + good.substring(20))
    text("the real code with a trailing x", good + "x")
    text("the real code with a trailing 'A'", good + "A")
    text("the real code with one character dropped", good.dropLast(1))
    text("the real code with two characters dropped", good.dropLast(2))
    text("the real code with a character in the standard alphabet", good.replace('-', '+').replace('_', '/'))
    text("the real code in lower case", good.lowercase())
    text("the real code in upper case", good.uppercase())
    text("the real code as hex", hex(good.toByteArray()))
    text("the real code with a non-ASCII letter", good.replaceRange(5, 6, "é"))
    text("the real code with the last character changed to its sibling", good.dropLast(1) + if (good.last() == 'A') 'B' else 'A')
    // A code whose text holds - and _ (real codes never do: their JSON is plain ASCII without >, ?
    // and ~), in its url alphabet and in the standard one. The first "v" is overwritten by the second.
    var symbolic: String? = null
    for (pad in 0 until 4) {
        val candidate = b64((" ".repeat(pad) + """{"v":"~~>>??~>","addrs":["10.0.0.2:5000"],"pk":"$pkText","sid":"$sidText","psk":"$pskText","exp":${NOW + 1000},"v":1}""").toByteArray())
        if (candidate.contains('-') && candidate.contains('_') && TransferQrPayload.parse(candidate, NOW, AddressPolicy.PrivateLan) != null) {
            symbolic = candidate
            break
        }
    }
    val withSymbols = checkNotNull(symbolic) { "no code with - and _ found" }
    text("a code with - and _", withSymbols)
    text("a code with + and / in place of - and _", withSymbols.replace('-', '+').replace('_', '/'))
    text("a code with only + in place of -", withSymbols.replace('-', '+'))
    text("a code with only / in place of _", withSymbols.replace('_', '/'))
    text("a code padded to a multiple of four", withSymbols + "=".repeat((4 - withSymbols.length % 4) % 4))

    // A JSON text of exactly the byte cap and one over it: padded with whitespace inside the object
    for (size in listOf(767, 768, 769)) {
        val base = json()
        val padded = base.replaceFirst("{", "{" + " ".repeat(size - base.length))
        check(padded.toByteArray().size == size)
        raw("a JSON text of $size bytes", padded)
    }
    raw("a JSON text of 768 bytes with multi-byte characters", json().replaceFirst("{", "{" + "é".repeat((768 - json().length) / 2) + " ".repeat((768 - json().length) % 2)).let { if (it.toByteArray().size == 768) it else json() })
    raw("a JSON of invalid UTF-8", String(json().toByteArray(Charsets.ISO_8859_1).let { it }, Charsets.ISO_8859_1).replace("{", "{\u0080"))
    cases.add(ParseCase("raw bytes that are not UTF-8", b64(byteArrayOf(0x7B, 0xFF.toByte(), 0x7D)), NOW))
    cases.add(ParseCase("an invalid UTF-8 byte inside an address", b64(json(addrs = "\"10.0.0.2:5000\"").toByteArray().let { bytes -> bytes.copyOf().also { it[it.indexOf('5'.code.toByte())] = 0xC0.toByte() } }), NOW))
    cases.add(ParseCase("an overlong NUL inside the text", b64(json().toByteArray().let { bytes -> bytes.copyOf().also { it[2] = 0 } }), NOW))
    cases.add(ParseCase("a UTF-8 BOM in front", b64(byteArrayOf(0xEF.toByte(), 0xBB.toByte(), 0xBF.toByte()) + json().toByteArray()), NOW))
    cases.add(ParseCase("a truncated UTF-8 sequence at the end", b64(json().toByteArray() + byteArrayOf(0xE2.toByte(), 0x82.toByte())), NOW))

    // Mutations of a good code, with a fixed seed: every case is a verdict of the real parser
    val random = Random(20_261_123L)
    val base = json().toByteArray(Charsets.UTF_8)
    val alphabet = "{}[]\",:0123456789.-+eE \\/utrfnaslxyqzé".toCharArray()
    repeat(300) { index ->
        val mutated = base.copyOf().toMutableList()
        repeat(1 + random.nextInt(3)) {
            when (random.nextInt(4)) {
                0 -> if (mutated.isNotEmpty()) mutated[random.nextInt(mutated.size)] = alphabet[random.nextInt(alphabet.size)].code.toByte().takeIf { it > 0 } ?: 0x20
                1 -> if (mutated.isNotEmpty()) mutated.removeAt(random.nextInt(mutated.size))
                2 -> mutated.add(random.nextInt(mutated.size + 1), alphabet[random.nextInt(alphabet.size)].code.toByte().takeIf { it > 0 } ?: 0x20)
                else -> if (mutated.size > 1) mutated.subList(random.nextInt(mutated.size), mutated.size).let { tail -> repeat(minOf(tail.size, 1 + random.nextInt(4))) { tail.removeAt(0) } }
            }
        }
        cases.add(ParseCase("mutation $index", b64(mutated.toByteArray()), NOW))
    }
    // Single-character edits at every position of a good payload: a substitution by a quote, a
    // brace, a digit and a space
    for (position in base.indices step 3) {
        for (replacement in listOf('"', '}', '5', ' ')) {
            val edited = base.copyOf().also { it[position] = replacement.code.toByte() }
            cases.add(ParseCase("edit $position to '$replacement'", b64(edited), NOW))
        }
    }
    return cases
}

private fun qrParse(): JSONArray {
    val result = JSONArray()
    for (case in parseCases()) {
        val policy = if (case.loopback) allowLoopback else AddressPolicy.PrivateLan
        val parsed = TransferQrPayload.parse(case.text, case.now, policy)
        result.put(JSONObject().apply {
            put("name", case.name)
            put("text", case.text)
            put("now", case.now)
            put("policy", if (case.loopback) "loopback" else "privateLan")
            put("expected", if (parsed == null) JSONObject.NULL else JSONObject().apply {
                put("addrs", strings(parsed.addrs.map { it.text() }))
                put("pk", hex(parsed.pk))
                put("sid", hex(parsed.sid))
                put("psk", hex(parsed.psk))
                put("exp", parsed.expMillis)
            })
        })
    }
    return result
}

// ------------------------------------------------------------------ frames

private fun frames(): JSONObject {
    val written = JSONArray()
    for (payload in listOf(ByteArray(0), byteArrayOf(1), ByteArray(32) { it.toByte() }, ByteArray(64) { (it * 3).toByte() })) {
        val out = ByteArrayOutputStream()
        TransferFraming.write(out, payload)
        written.put(JSONObject().apply {
            put("payload", hex(payload))
            put("frame", hex(out.toByteArray()))
        })
    }
    val read = JSONArray()
    fun case(name: String, bytes: ByteArray) {
        val verdict = readFrame(bytes)
        read.put(JSONObject().apply {
            put("name", name)
            put("bytes", hex(bytes))
            put("payload", nullable(verdict.first))
            put("failure", nullable(verdict.second))
        })
    }
    fun frame(length: Int, body: ByteArray) = byteArrayOf((length ushr 24).toByte(), (length ushr 16).toByte(), (length ushr 8).toByte(), length.toByte()) + body
    case("an empty frame", frame(0, ByteArray(0)))
    case("a frame of one byte", frame(1, byteArrayOf(9)))
    case("a frame of 32 bytes", frame(32, ByteArray(32) { it.toByte() }))
    case("a frame of 64 bytes", frame(64, ByteArray(64) { it.toByte() }))
    case("a frame of 65 bytes", frame(65, ByteArray(65)))
    case("a frame of 1000000 bytes announced", frame(1_000_000, ByteArray(0)))
    case("a length of 2^31 - 1", frame(Int.MAX_VALUE, ByteArray(0)))
    case("a length of 2^31", frame(Int.MIN_VALUE, ByteArray(0)))
    case("a length of 2^32 - 1", frame(-1, ByteArray(0)))
    case("a length of 2^32 - 64", frame(-64, ByteArray(0)))
    case("a header cut after 3 bytes", byteArrayOf(0, 0, 0))
    case("no bytes", ByteArray(0))
    case("a payload cut short", frame(32, ByteArray(10)))
    case("a payload cut short by one", frame(64, ByteArray(63)))
    case("two frames, the first is read", frame(2, byteArrayOf(1, 2)) + frame(2, byteArrayOf(3, 4)))
    case("a frame with bytes behind it", frame(1, byteArrayOf(7)) + byteArrayOf(1, 2, 3))
    return JSONObject().apply {
        put("write", written)
        put("read", read)
    }
}

/** What `TransferFraming.read` makes of [bytes] sent over a socket that is then half-closed: the payload, or the failure. */
private fun readFrame(bytes: ByteArray): kotlin.Pair<String?, String?> {
    ServerSocket(0, 1, inet("127.0.0.1")).use { server ->
        val sender = Thread {
            Socket(inet("127.0.0.1"), server.localPort).use { s ->
                s.getOutputStream().write(bytes)
                s.getOutputStream().flush()
                s.shutdownOutput()
                Thread.sleep(300)
            }
        }
        sender.start()
        server.accept().use { s ->
            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5)
            val outcome = try {
                hex(TransferFraming.read(s, TransferFraming.MAX_HANDSHAKE_FRAME, deadline, TransferFailure.TimedOut)) to null
            } catch (e: TransferException) {
                null to e.failure.name
            }
            sender.join()
            return outcome
        }
    }
}

// ------------------------------------------------------------------ the address policy

private fun privateLan(): JSONObject {
    val prefixes = JSONArray()
    for (b0 in 0..255) {
        for (b1 in 0..255) {
            // The policy reads the first two octets only; the last two are varied to prove it
            val allowed = listOf("$b0.$b1.0.0", "$b0.$b1.255.255", "$b0.$b1.7.9").map { AddressPolicy.PrivateLan.allows(inet(it)) }
            check(allowed.distinct().size == 1) { "$b0.$b1 depends on the last octets" }
            if (allowed.first()) prefixes.put("$b0.$b1")
        }
    }
    val samples = JSONArray()
    for (ip in listOf(
        "10.0.0.1", "10.255.255.254", "9.255.255.255", "11.0.0.0", "172.15.255.255", "172.16.0.0", "172.31.255.255", "172.32.0.0", "192.167.255.255", "192.168.0.0", "192.168.255.255", "192.169.0.0",
        "169.253.255.255", "169.254.0.0", "169.254.255.255", "169.255.0.0", "127.0.0.1", "127.255.255.255", "0.0.0.0", "255.255.255.255", "100.64.0.1", "224.0.0.1", "8.8.8.8", "172.20.10.1",
    )) {
        samples.put(JSONObject().apply {
            put("address", ip)
            put("allowed", AddressPolicy.PrivateLan.allows(inet(ip)))
        })
    }
    return JSONObject().apply {
        put("allowedPrefixes", prefixes)
        put("samples", samples)
    }
}

// ------------------------------------------------------------------ the scripted wire

/**
 * One whole session on the wire between fixed keys, for a peer that plays one side of it: what the
 * new phone sends, what the old phone answers, and the acknowledgement. The archive is opaque to
 * the transport; [ARCHIVE_BYTES] bytes of a fixed pattern stand for it.
 */
private fun wire(): JSONObject {
    val pair = qrFor("scripted wire")
    val oldPublic = X25519.publicFromPrivate(pair.oldPrivate)
    val newPublic = X25519.publicFromPrivate(pair.newPrivate)
    val parsed = TransferQrPayload.parse(pair.qr, WIRE_NOW, AddressPolicy.PrivateLan) ?: error("the wire QR does not parse")
    val qrBytes = pair.qr.toByteArray(Charsets.UTF_8)
    val transcript = PairingCrypto.transcript(qrBytes, newPublic)
    val key = PairingCrypto.deriveSessionKey(pair.oldPrivate, newPublic, pair.sid, transcript)
    fun framed(payload: ByteArray): ByteArray = ByteArrayOutputStream().also { TransferFraming.write(it, payload) }.toByteArray()
    val ackKey = PairingCrypto.ackKey(key)
    val archive = ByteArray(ARCHIVE_BYTES) { (it * 31 + 7).toByte() }
    return JSONObject().apply {
        put("now", WIRE_NOW)
        put("qr", pair.qr)
        put("addrs", strings(parsed.addrs.map { it.text() }))
        put("oldPrivate", hex(pair.oldPrivate))
        put("newPrivate", hex(pair.newPrivate))
        put("oldPublic", hex(oldPublic))
        put("newPublic", hex(newPublic))
        put("sid", hex(pair.sid))
        put("psk", hex(pair.psk))
        put("sas", PairingCrypto.sas(key))
        put("archiveKey", hex(PairingCrypto.archiveKey(key)))
        // new -> old: frame(pk_new), then frame(proof)
        put("newToOld", hex(framed(newPublic) + framed(PairingCrypto.proof(pair.psk, transcript))))
        // old -> new: frame(confirmTag), then the archive, then FIN
        put("confirmFrame", hex(framed(PairingCrypto.confirmTag(key))))
        put("archive", hex(archive))
        // new -> old, after the import: frame(ackTag), then close
        put("ackFrame", hex(framed(PairingCrypto.ackTag(ackKey))))
        // a wrong tag of the same length, for the refusals
        put("wrongAckFrame", hex(framed(ByteArray(32) { 5 })))
    }
}

private const val ARCHIVE_BYTES = 100_000
