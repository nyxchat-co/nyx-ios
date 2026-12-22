// Writes the transport fixtures of Packages/NyxCore/Tests/Fixtures by running nyx-android's own
// transport code on a fixed set of inputs: MediatorEnvelope, InboundMessageJson,
// MediatorDirectFrame, NackCode, MediatorFeature, InboundBodySize,
// FrameTooLargeException, WireLimits, MessageText, JsonText, ReplyToCodec and LinkPreviewCodec
// are compiled from the nyx-android checkout,
// and org.json is Android's own, from the android-all jar Robolectric runs nyx-android's unit
// tests with. generate.sh compiles and runs it; see its header.
//
// The plaintext builders below are copies of private functions of WebSocketManager,
// MediatorControlClient and MediatorAuthAdvertiser, and the accept body is a copy of
// WhistleRepositoryImplTest's `acceptJson`; none can be called on its own. requireCopied() fails
// the run when the nyx-android source no longer holds the lines a copy was taken from.

import com.nyx.nyxchat.data.navia.WireLimits
import com.nyx.nyxchat.data.websocket.InboundMessageJson
import com.nyx.nyxchat.data.websocket.MediatorEnvelope
import com.nyx.nyxchat.data.websocket.control.MediatorDirectFrame
import com.nyx.nyxchat.domain.model.InboundBodySize
import com.nyx.nyxchat.domain.model.JsonText
import com.nyx.nyxchat.domain.model.LinkPreview
import com.nyx.nyxchat.domain.model.LinkPreviewCodec
import com.nyx.nyxchat.domain.model.MessageText
import com.nyx.nyxchat.domain.model.ReplyKind
import com.nyx.nyxchat.domain.model.ReplyTo
import com.nyx.nyxchat.domain.model.ReplyToCodec
import com.nyx.nyxchat.domain.websocket.model.AdvertiseAttrs
import com.nyx.nyxchat.domain.websocket.model.DidClass
import com.nyx.nyxchat.domain.websocket.model.FrameTooLargeException
import com.nyx.nyxchat.domain.websocket.model.MediatorFeature
import com.nyx.nyxchat.domain.websocket.model.NackCode
import com.nyx.nyxchat.domain.websocket.model.WakeType
import okio.utf8Size
import org.json.JSONArray
import org.json.JSONObject
import org.json.JSONTokener
import java.io.File
import java.util.Random

private const val MEDIATOR_DID = "did:peer:2.Ez6LSmediatorDid.Vz6MkmediatorDid.SeyJ0IjoiZG0iLCJzIjp7InVyaSI6IndzczovL25hdmlhLmV4YW1wbGUvd3MifX0"

fun main(args: Array<String>) {
    require(args.size == 2) { "usage: TransportFixtures <nyx-android checkout> <output directory>" }
    val android = File(args[0])
    val out = File(args[1])
    requireCopies(android)
    write(out, "org_json_fixture.json", orgJson())
    write(out, "mediator_envelope_fixture.json", mediatorEnvelope())
    write(out, "inbound_message_json_fixture.json", inboundMessageJson())
    write(out, "mediator_direct_frame_fixture.json", mediatorDirectFrame())
    write(out, "mediator_plaintext_fixture.json", plaintexts())
    write(out, "wire_limits_fixture.json", wireLimits())
    write(out, "reply_to_fixture.json", replyTo())
    write(out, "link_preview_fixture.json", linkPreview())
    writeCompact(out, "body_whistle_accept.json", whistleAcceptBody())
}

// ------------------------------------------------------------------ output

private fun write(directory: File, name: String, fixture: JSONObject) {
    val text = fixture.toString(2) + "\n"
    // A lone surrogate cannot be written as UTF-8, and a Swift string cannot hold one
    for (index in text.indices) {
        val char = text[index]
        val paired = when {
            char.isHighSurrogate() -> index + 1 < text.length && text[index + 1].isLowSurrogate()
            char.isLowSurrogate() -> index > 0 && text[index - 1].isHighSurrogate()
            else -> true
        }
        check(paired) { "$name: a lone surrogate at $index" }
    }
    File(directory, name).writeText(text, Charsets.UTF_8)
}

/**
 * Writes [body] as text, compact, with no line ending and `/` unescaped, as
 * `AttachmentDescriptorCodecTest.compact()` writes an org.json body.
 */
private fun writeCompact(directory: File, name: String, body: JSONObject) {
    File(directory, name).writeText(body.toString().replace("\\/", "/"), Charsets.UTF_8)
}

private fun nullable(value: Any?): Any = value ?: JSONObject.NULL

private fun stringsOf(values: List<String>): JSONArray = JSONArray().apply { values.forEach { put(it) } }

/** The Java type of an org.json value, as the fixtures name it. */
private fun kindOf(value: Any?): String = when (value) {
    null -> "absent"
    JSONObject.NULL -> "null"
    is String -> "string"
    is Boolean -> "boolean"
    is Int, is Long -> "integer"
    is Double -> "double"
    is JSONObject -> "object"
    is JSONArray -> "array"
    else -> error("unexpected value type ${value.javaClass}")
}

/** What org.json writes for [value] as an array element, or null when it cannot write it. */
private fun serializedElement(value: Any?): Any = nullable(JSONArray().put(value).toString())

// ------------------------------------------------------------------ org.json

private val objectInputs = listOf(
    """{}""",
    """{"a":1}""",
    """{"a":"x/y","b":"a\/b"}""",
    """{"a":"\u2028\u2029"}""",
    "{\"a\":\"\u2028\"}",
    """{"a":"\u0001\u001f\u007f\u0080"}""",
    """{"a":"\b\f\n\r\t\"\\"}""",
    "{\"a\":\"\u0000\u0001 tab\there\"}",
    """{"k":"\ud83d\ude00","l":"\uD83D\uDE00"}""",
    "{\"k\":\"Zdravo šefe 😀 € 中文 עברית\"}",
    """{"a":1,"b":2,"a":3}""",
    """{"a":1,"a":{"b":2}}""",
    // Names Swift's String equality takes for the same, which org.json keeps apart
    "{\"\u00e9\":1,\"e\u0301\":2}",
    "{\"\u212a\":1,\"K\":2,\"\u212a\":3}",
    "{\"\u037e\":1,\";\":2,\"\u1fef\":3,\"`\":4}",
    """{"\u00e9":1,"e\u0301":2,"\u00e9":3}""",
    """{"a":null,"b":NULL,"c":Null}""",
    """{"a":True,"b":FALSE,"c":tRuE}""",
    "{\"a\":fal\u017fe}",
    """{a:1,b:two}""",
    """{'a':'b','c':"d"}""",
    """{"a"=1}""",
    """{"a"=>1}""",
    """{"a":1;"b":2}""",
    """{"a":1,}""",
    """{"a":1}trailing""",
    """{"a":1} // c""",
    "# comment\n{\"a\":1}",
    "// comment\r\n{\"a\":1}",
    """/* c */{"a":1}""",
    """/* unterminated {"a":1}""",
    "\uFEFF{\"a\":1}",
    """{"a":[1,,2]}""",
    """{"a":[,]}""",
    """{"a":[1,]}""",
    """{"a":[;1;]}""",
    """{"a":[NaN]}""",
    """{"a":NaN}""",
    """{"a":1e999}""",
    """{"a":[1e999]}""",
    """{"a":[-1e+999]}""",
    """{"a":Infinity}""",
    """{"a":[Infinity,-Infinity]}""",
    """{"n":1e5,"m":1.5,"big":1e20,"neg":-0.0,"negInt":-0,"zero":0.0}""",
    """{"o":010,"e":08,"h":0x1F,"H":0X1f,"x":0x,"nx":-0x10,"p":0x1p3,"hd":0x1.8p1}""",
    """{"f":1.5f,"d":1d,"F":2F,"D":2.5D,"plus":+1,"plusd":+1.5,"lead":.5,"trail":5.}""",
    """{"e1":1e,"e2":1e+,"e3":-.5e1,"e4":0.,"e5":0-5,"e6":00x5,"e7":1E7,"e8":9999999.5}""",
    """{"l1":12345678901234567890,"l2":9223372036854775807,"l3":9223372036854775808,"l4":-9223372036854775808,"l5":-9223372036854775809}""",
    """{"i1":2147483647,"i2":2147483648,"i3":-2147483648,"i4":-2147483649}""",
    """{"t1":1.0E-60,"t2":0.000000000000000000000000000000000000000000000000000000000001,"t3":123.456e-7,"t4":0.001,"t5":0.00099,"t6":4.9e-324,"t7":1e-400}""",
    """{"ar":١٢٣,"ar0":٠١٢,"fw":１２,"ff":ff,"dash":-,"dots":1.2.3,"nul":nul}""",
    """{"s1":"\u0041\u00e9","s2":"\u-041","s3":"\u+041","s4":"\x41","s5":"\'","s6":"\/"}""",
    """{"s":"\u004"}""",
    """{"s":"\u00"}""",
    "{\"s\":\"a\\\nb\"}",
    """{"s":"unterminated""",
    """{"a":"b" "c":"d"}""",
    """{"a" 1}""",
    """{1:2}""",
    """{true:1}""",
    """{null:1}""",
    """{"a":{"b":{"c":[1,{"d":null}]}}}""",
    """{"a":abc"def"}""",
    """{"a":12ab}""",
    "{\"a\":\u0000}",
    "{\"a\":1\u000b}",
    "{\"a\":\"x\"}\u0000rest",
    """{"a":"x"}{"b":"y"}""",
    """{"a":{}}""",
    """{"a":[]}""",
    """{"""",
    """{""",
    """""",
    """   """,
    """[1]""",
    """"text"""",
    """1""",
)

private val arrayInputs = listOf(
    """[]""",
    """[1]""",
    """[1,2,]""",
    """[,]""",
    """[,1]""",
    """[1,,2]""",
    """[;]""",
    """[1;2]""",
    """[null,NULL,,]""",
    """[NaN,Infinity]""",
    """[1e999]""",
    """["a"]""",
    """[1 2]""",
    """[""",
    """[1""",
    """["a",{"b":[NaN]}]""",
    """[[[]]]""",
    """[0.1,0.2,0.30000000000000004,1e-3,1e-4,9999999.0,1e7]""",
    """[1e16,1e17,1e18,1e19,1e20,1e21,1e22,1e23]""",
    """[9.2437E20,2.82879384806159E17,1.9400994884341945E25,5.684341886080802E-14]""",
    """[-1.5e300,123456789.123,4.9e-324,2.2250738585072014E-308,1.7976931348623157E308]""",
    """[true,false,"x",{"a":1},[2]]""",
    """[1,"2",{"three":3}] tail""",
    """{"a":1}""",
)

private val valueInputs = listOf(
    """"abc"""",
    """'abc'""",
    """abc""",
    """123""",
    """-1.5e3""",
    """true""",
    """null""",
    """{"a":1}""",
    """[1]""",
    "{\"a\":1}\u0000rest",
    """{"a":1} // c""",
    """{"a":1}#x""",
    """{"a":1} /* c */""",
    "[1]\u0000",
    """{"a":1}  """,
    """{"a":1}{"b":2}""",
    """""",
    """   """,
    """/""",
    """#only""",
    """{""",
    """"unterminated""",
    """{hi}""",
    """[ok]""",
    """[edited]""",
    """{a:1}""",
)

private fun orgJson(): JSONObject {
    val objects = JSONArray()
    for (input in objectInputs) {
        val parsed = runCatching { JSONObject(input) }.getOrNull()
        objects.put(
            JSONObject()
                .put("input", input)
                .put("readable", parsed != null)
                .put("serialized", nullable(parsed?.toString()))
                .put("keys", if (parsed == null) JSONArray() else stringsOf(parsed.keys().asSequence().toList()))
                .put(
                    "members",
                    JSONArray().apply {
                        parsed?.keys()?.forEach { key ->
                            put(JSONObject().put("kind", kindOf(parsed.opt(key))).put("optString", parsed.optString(key)))
                        }
                    },
                ),
        )
    }

    val arrays = JSONArray()
    for (input in arrayInputs) {
        val parsed = runCatching { JSONArray(input) }.getOrNull()
        arrays.put(
            JSONObject()
                .put("input", input)
                .put("readable", parsed != null)
                .put("serialized", nullable(parsed?.toString()))
                .put(
                    "elements",
                    JSONArray().apply {
                        if (parsed != null) {
                            for (index in 0 until parsed.length()) {
                                put(JSONObject().put("kind", kindOf(parsed.opt(index))).put("optString", parsed.optString(index)))
                            }
                        }
                    },
                ),
        )
    }

    val values = JSONArray()
    for (input in valueInputs) {
        val tokener = JSONTokener(input)
        val value = runCatching { tokener.nextValue() }
        values.put(
            JSONObject()
                .put("input", input)
                .put("readable", value.isSuccess)
                .put("kind", value.getOrNull()?.let(::kindOf) ?: JSONObject.NULL)
                .put("serialized", if (value.isSuccess) serializedElement(value.getOrNull()) else JSONObject.NULL)
                .put("more", value.isSuccess && tokener.more()),
        )
    }

    return JSONObject()
        .put("objects", objects)
        .put("arrays", arrays)
        .put("values", values)
        .put("doubles", doubles())
}

/** Double.toString and org.json's numberToString of special doubles and of 600 seeded random ones. */
private fun doubles(): JSONArray {
    val samples = mutableListOf(
        0.0, -0.0, 1.0, -1.0, 0.1, 0.5, 1.0 / 3, 2.0 / 3, 100.0, 1e5, 1e6, 9_999_999.0, 9_999_999.999999998, 1e7,
        1e-3, 0.000999, 1e-4, 1e15, 1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22, 1e23, 1e100, 1e300,
        Double.MIN_VALUE, 2 * Double.MIN_VALUE, 3 * Double.MIN_VALUE, java.lang.Double.MIN_NORMAL, Double.MAX_VALUE,
        9_007_199_254_740_992.0, 9_007_199_254_740_993.0, 9.223372036854775807E18, -9.223372036854775808E18,
        1.8446744073709552E19, 9.2437E20, 2.82879384806159E17, 1.9400994884341945E25, 5.684341886080802E-14,
        4.8726570057E288, 1.387364135037754E18, 1.45800632428665E17, 2.0E-3, 1.0E-5, 123456789.123,
    )
    val random = Random(20261102L)
    repeat(600) { index ->
        samples += when (index % 5) {
            0 -> Double.fromBits(random.nextLong())
            1 -> random.nextDouble() * Math.pow(10.0, (random.nextInt(48) - 24).toDouble())
            2 -> Math.round(random.nextDouble() * 1e6) / 1_000.0
            3 -> "${random.nextInt(100_000)}e${random.nextInt(60) - 20}".toDouble()
            else -> random.nextLong().toDouble() * Math.pow(2.0, random.nextInt(40).toDouble())
        }
    }
    return JSONArray().apply {
        for (sample in samples) {
            val sign = if (random.nextBoolean()) 1.0 else -1.0
            for (value in listOf(sample, sign * sample)) {
                if (value.isNaN() || value.isInfinite()) continue
                put(
                    JSONObject()
                        .put("bits", java.lang.Long.toHexString(value.toRawBits()).padStart(16, '0'))
                        .put("toString", value.toString())
                        .put("numberToString", JSONObject.numberToString(value)),
                )
            }
        }
    }
}

// ------------------------------------------------------------------ MediatorEnvelope

private val jwe = JSONObject().apply {
    put("protected", "eyJ0eXAiOiJhcHBsaWNhdGlvbi9kaWRjb21tLWVuY3J5cHRlZCtqc29uIn0")
    put("iv", "iv-value")
    put("ciphertext", "ciphertext-value")
    put("tag", "tag-value")
}

/** Every frame of MediatorEnvelopeTest, then frames of the shapes org.json reads in its own way. */
private val envelopeFrames: List<String> = listOf(
    JSONObject().apply {
        put("delivery_id", "8f14e45f-ea11-4b1c-a1e1-2b1a3c4d5e6f")
        put("json", jwe)
    }.toString(),
    JSONObject().put("json", jwe).toString(),
    jwe.toString(),
    "Authentication failed: message is not a valid JWE",
    JSONObject().apply {
        put("delivery_id", "delivery-uuid")
        put("json", "eyJhbGciOiJkaXIifQ")
    }.toString(),
    "{\"json\":$jwe,\"delivery_id\":\"8f14e45f-0000-4000-8000-000000000001\"}",
    "{\"json\":$jwe,\"delivery_id\":\"8f14e45f-0000-4000-8000-000000000002\"}",
    "{\"delivery_id\":\"delivery-1\",\"json\":\"eyJhbGciOiJkaXIifQ\"}",
    "{\"delivery_id\":\"delivery-2\",\"json\":\"eyJhbGciOiJkaXIifQ\"}",
    JSONObject(jwe.toString()).put("delivery_id", "delivery-1").toString(),
    JSONObject(jwe.toString()).put("delivery_id", "delivery-2").toString(),
    "eyJhbGciOiJFQ0RILUVTIn0.not-an-object",
    "{\"delivery_id\":\"d-1\",\"x\":[NaN]}",
    "{\"delivery_id\":\"d-1\",\"json\":{\"x\":[NaN]}}",
    "{\"protected\":\"eyJ\",\"x\":[1e999],\"delivery_id\":\"d-1\"}",
    "{\"protected\":\"eyJ\",\"x\":[1e999],\"delivery_id\":\"d-2\"}",
    "{\"delivery_id\":\"d-3\",\"protected\":\"eyJ\",\"x\":[1e999]}",
    """{"protected":"eyJ","ciphertext":"c","x":1e999,"delivery_id":"d-1"}""",
    """{"protected":"eyJ","ciphertext":"c","x":1e999,"delivery_id":"d-2"}""",
    """{"delivery_id":"d-1","x":-1e+999}""",
    "{ \"x\" : 1e999 ,\n  \"delivery_id\"\t:  \"d-2\" }",
    """{"x":1e999,"inner":{"delivery_id":"d-nested"}}""",
    """{"x":1e999,"list":[{"delivery_id":"d-listed"}],"more":[["delivery_id"]]}""",
    """{"x":1e999,"note":"\"delivery_id\":\"d-quoted\""}""",
    """{"k":"delivery_id","x":1e999}""",
    """{"note":"a \"}\" { [ \\\" \"delivery_id\":\"d-fake\"","x":1e999,"delivery_id":"d-real"}""",
    """{"delivery\u005fid":"d-1","x":1e999}""",
    """{"delivery_id":"d-1","x":1e999,"delivery_id":"d-2"}""",
    """{"delivery_id":42,"x":1e999}""",
    """[1e999,{"delivery_id":"d-1"}]""",
    """not json "delivery_id":"d-1" {""",
    "{\"json\":$jwe,\"delivery_id\":\"delivery-1\"}",
    "{\"json\":${JSONObject(jwe.toString()).put("ciphertext", "other-ciphertext")},\"delivery_id\":\"delivery-1\"}",
    "{\"delivery_id\":\"delivery-1\",\"json\":$jwe}",
    "{\"delivery_id\":\"delivery-1\",\"json\":\"packed-text\"}",
    "{\"json\":\"packed-text\"}",
    "{\"delivery_id\":\"delivery-1\",\"lane\":\"call\",\"age_ms\":1840,\"json\":$jwe}",
    """{"protected":"eyJ","ciphertext":"c","x":1e999,"delivery_id":"delivery-1"}""",
    "{ \"json\" : $jwe }",
    "{\n\t\"delivery_id\"\r\n:\"delivery-1\",\"json\":\"p\"}",
    "  \n\t$jwe",
    "{}",
    "{\"protected\":\"eyJ\",\"header\":{\"delivery_id\":\"d-1\",\"json\":{}},\"ciphertext\":\"c\"}",
    "{\"protected\":\"eyJ\",\"recipients\":[{\"json\":\"x\"},{\"delivery_id\":\"d-1\"}]}",
    "{\"protected\":\"eyJ\",\"ciphertext\":\"\\\"delivery_id\\\":\\\"d-1\\\"\"}",
    "{\"protected\":\"json\",\"iv\":\"delivery_id\",\"ciphertext\":\"c\"}",
    """{"protected":"eyJ","ciphertext":"c","x":1e999}""",
    "f-ack",
    "",
    "   ",
    "[$jwe]",
    "\"$jwe\"",
    "{\"protected\":\"eyJ\",\"ciphertext\":\"c\"",
    "{\"protected\":\"eyJ",
    "{\"protected\":{\"nested\":[1,2,3]}",
    "{\"delivery\\u005fid\":\"d-1\",\"protected\":\"eyJ\",\"ciphertext\":\"c\"}",
    "{\"js\\u006fn\":$jwe}",
    "{\"delivery_id\":\"d\\\"1\",\"json\":$jwe,\"x\":[1,{\"y\":\"\\\\\"}]}",
    // Shapes of org.json's own
    """{"delivery_id":null,"json":"x"}""",
    """{"delivery_id":42,"json":"x"}""",
    """{"delivery_id":1.5e3,"json":"x"}""",
    """{"delivery_id":true,"json":"x"}""",
    """{"delivery_id":{"a":1},"json":"x"}""",
    """{"delivery_id":"  ","json":"x"}""",
    "{\"delivery_id\":\"\u00a0\u2007\u3000\",\"json\":\"x\"}",
    "{\"delivery_id\":\"\u0085\",\"json\":\"x\"}",
    "{\"delivery_id\":\"\u200b\",\"json\":\"x\"}",
    """{"delivery_id":"d-1","json":null}""",
    """{"delivery_id":"d-1","json":42}""",
    """{"delivery_id":"d-1","json":1e20}""",
    """{"delivery_id":"d-1","json":[1,"a/b"]}""",
    """{"delivery_id":"d-1","json":[NaN]}""",
    """{"delivery_id":"d-1","json":true}""",
    """{"delivery_id":"d-1","json":{"a":"x/y","n":1e5,"m":1.5,"big":1e20,"neg":-0.0}}""",
    """{"delivery_id":"d-1","json":{"t":"\u0001\u2028š😀"}}""",
    """{"delivery_id":"d-1","json":{"u":"\u0041","v":"a\/b"}}""",
    """{"delivery_id":"d-1","json":{"i":010,"h":0x1F,"f":1.5f,"t":True,"n":nul}}""",
    """{"delivery_id":"d-1","json":{"protected":"eyJ"},"jws":"sig"}""",
    """{"json":"a","json":"b","delivery_id":"d-1"}""",
    """{json:'x',delivery_id:d-1}""",
    "\uFEFF{\"json\":\"x\"}",
    """{"json":"x" /* c */}""",
    """{"json":"x"}garbage""",
    """{"a":1,"delivery_id":"d-1"}""",
    """{"delivery_id":"d-1"}""",
    """{"delivery_id":"d-1","a":1}""",
    """{"a":1,"delivery_id":"d-1","b":2}""",
    """  {"json":"x"}  """,
    """{"a":"x/y","delivery_id":"d-1"}""",
    """{"a":[NaN],"delivery_id":"d-1","b":2}""",
    """{"a":[NaN],"b":2,"delivery_id":"d-1"}""",
    """{"a":[NaN], "delivery_id":"d-1"}""",
    """{"a":[NaN],"delivery_id": "d-1"}""",
    """{"x":1e999,"delivery_id":"d-é"}""",
    """{"x":1e999,"delivery_id":"d-\u00e9"}""",
    """{"x":1e999,"delivery_id":"d-\x"}""",
    """{"x":1e999,"delivery_id":"d-\u12"}""",
    """{"x":1e999,"delivery_id":"   "}""",
    """{"x":1e999,"delivery_id":"""",
    """{"x":1e999,"delivery_id":"d-1"""",
    """{"x":1e999,"delivery_id":"d-1"} tail""",
    """{"x":1e999,"delivery_id":"d-1"}{"delivery_id":"d-2"}""",
    """{"x":1e999,"delivery_id":["d-1"]}""",
    """{"x":1e999,"delivery_id" "d-1"}""",
    "\u00a0{\"json\":\"x\"}",
    """{"x":NaN,"delivery_id":"d-1"}""",
    """{"x":[1e999],"delivery_id":"d-1","json":"p"}""",
    "{\"delivery_id\":\"d-1\",\"json\":{\"caf\u00e9\":1,\"cafe\u0301\":2}}",
    "{\"\u212a\":1,\"K\":2,\"delivery_id\":\"d-1\"}",
)

private val ackBodies = listOf(
    JSONObject().put("ids", JSONArray().put("msg-1").put("msg-2")).toString(),
    JSONObject().put("message", "cao").toString(),
    "",
    "not json at all",
    """{"ids":["a","","b"],"code":"invalid"}""",
    """{"ids":"a","code":"invalid"}""",
    """{"code":"invalid"}""",
    """{"ids":["a",""," ",1,1.5,1e20,null,true,{"x":"y/z"},[2],"\u00a0"]}""",
    """{"ids":[NaN,{"x":[NaN]},[NaN]]}""",
    """{"ids":[,"a",]}""",
    """{"ids":{"0":"a"}}""",
    """   """,
    """[]""",
    """{"ids":[]}""",
    """{ids:[a,b]}""",
    """{"ids":["a"]} trailing""",
    """{"ids":["a"],"ids":["b"]}""",
)

private fun mediatorEnvelope(): JSONObject {
    val frames = JSONArray()
    for (frame in envelopeFrames) {
        val inbound = MediatorEnvelope.parse(frame)
        frames.put(
            JSONObject()
                .put("frame", frame)
                .put("lane", MediatorEnvelope.lane(frame).name)
                .put("deliveryId", nullable(inbound.deliveryId))
                .put("payload", inbound.payload)
                .put("redeliveryKey", inbound.redeliveryKey)
                .put("hasJsonMember", inbound.hasJsonMember)
                .put("isQueuedShape", inbound.isQueuedShape),
        )
    }
    val acks = JSONArray()
    for (body in ackBodies) {
        acks.put(JSONObject().put("body", body).put("ids", stringsOf(MediatorEnvelope.ackIds(body))))
    }
    val targets = JSONArray()
    for ((deliveryId, inner) in listOf("delivery-uuid" to "inner-msg-id", null to "inner-msg-id", "   " to "inner-msg-id", "\u00a0" to "inner", "\u0085" to "inner", "" to "inner")) {
        targets.put(
            JSONObject()
                .put("deliveryId", nullable(deliveryId))
                .put("innerMessageId", inner)
                .put("target", MediatorEnvelope.ackTargetFor(deliveryId, inner))
                .put("deliveryTarget", nullable(MediatorEnvelope.ackTargetFor(deliveryId))),
        )
    }
    return JSONObject().put("frames", frames).put("ackBodies", acks).put("ackTargets", targets)
}

// ------------------------------------------------------------------ InboundMessageJson

private const val TYPE_CHAT = "https://example.org/protocols/basic/1.0/message"
private const val TYPE_DELIVERED = "https://didcomm.org/navia/1.0/delivered"
private const val TYPE_FEATURES = "https://didcomm.org/navia/1.0/features"
private const val TYPE_WHISTLE_ACCEPT = "https://didcomm.org/navia-whistle/1.0/accept"
private const val TYPE_FORWARD = "https://didcomm.org/routing/2.0/forward"
private const val FROM = "did:peer:2.EzSenderDid"
private const val TO = "did:peer:2.EzRecipientDid"

private val bodyValueInputs = listOf(
    "Hello from Nyx Demo Desk",
    "\"quoted\"",
    "\"a\\nb\"",
    "\"line one\\nsaid \\\"hi\\\" \\u0161ta a\\/b\"",
    "\"\"",
    "  \"hi\"  ",
    "\"{\\\"a\\\":1}\"",
    "\"[1]\"",
    "\"123\"",
    "{\"ids\":[\"a\",\"b\"]}",
    "[1,\"x\"]",
    "\n  {\"a\":1}  \t",
    "\t[1]\n",
    "123",
    "-1.5e3",
    "true",
    "false",
    "null",
    "",
    "   ",
    "\"quoted\" and more",
    "\"unterminated",
    "\"a\" #\"",
    "'hi'",
    "{\"a\":1} tail",
    "{hi}",
    "hello",
    "[1, 2] and more",
    "{\"a\":1}\u0000rest",
    "{\"ids\":[\"m-1\"]}\u0000{}",
    "{\"a\":1}\u0000",
    "[1]\u0000",
    "{\"a\":1} // note",
    "{\"a\":1} # note",
    "{\"a\":1} /* note */",
    "[1]#x",
    // Shapes of org.json's own
    "{a:1}",
    "[ok]",
    "{ \"a\" : 1.0 }",
    "{\"url\": \"http://x\"}",
    "{\n  \"a\": [1, 2]\n}",
    "\u00a0{\"a\":1}\u3000",
    "\u0085{\"a\":1}",
    "{\"a\":1}\u2028",
    "{\"a\":1}{\"b\":2}",
    "{\"a\":[NaN]}",
    "{\"a\":NaN}",
    "[1e999]",
    "{\"a\":\"x/y\",\"n\":1e5,\"d\":0.5}",
    "{\"features\":[\"attachments/1\"],\"x\":0.000000000000000000000000000000000000000000000000000000000001}",
    " [ ] ",
    "{}",
    "{\"a\":1,}",
    "\uFEFF{\"a\":1}",
    "{\"caf\u00e9\":1,\"cafe\u0301\":2}",
    // Nesting: the depth bound is 64, outside strings only, and past it a body stays the text that arrived
    "[".repeat(64) + "]".repeat(64),
    "[".repeat(65) + "]".repeat(65),
    "{\"a\":".repeat(64) + "1" + "}".repeat(64),
    "{\"a\":".repeat(65) + "1" + "}".repeat(65),
    "[".repeat(10_000) + "]".repeat(10_000),
    "{\"a\":".repeat(10_000) + "1" + "}".repeat(10_000),
    "[\"" + "[".repeat(100) + "\"]",
    "[".repeat(10_000),
)

private class BuildCase(
    val id: String,
    val type: String,
    val from: String?,
    val to: List<String>,
    val body: String,
)

private val buildCases = listOf(
    BuildCase("m-1", TYPE_CHAT, FROM, listOf(TO), "Hello from Nyx Demo Desk"),
    BuildCase("m-1", TYPE_CHAT, FROM, listOf(TO), "\"quoted\""),
    BuildCase("m-1", TYPE_CHAT, FROM, listOf(TO), "\"a\\nb\""),
    BuildCase("m-1", TYPE_CHAT, FROM, listOf(TO), "[ok]"),
    BuildCase("m-1", TYPE_CHAT, FROM, listOf(TO), "{a:1}"),
    BuildCase("m-1", TYPE_CHAT, FROM, listOf(TO), "{\"url\": \"http://x\"}"),
    BuildCase("m-1", TYPE_CHAT, FROM, listOf(TO), "{\"attachments\":[{\"id\":\"att-1\"}]}"),
    BuildCase("r-1", TYPE_DELIVERED, FROM, listOf(TO), "{\"ids\":[\"m-1\",\"m-2\"]}"),
    BuildCase("r-1", TYPE_DELIVERED, FROM, listOf(TO), "{\"ids\":[\"m-1\"]}\u0000{}"),
    BuildCase("a-1", TYPE_WHISTLE_ACCEPT, FROM, listOf(TO), "{\"org_id\":\"org_demo\",\"nonce\":\"n-123\"}"),
    BuildCase("f-1", TYPE_FORWARD, FROM, listOf(TO), "{\"next\":\"did:peer:2.Next\",\"attachments\":[{\"id\":\"att-1\"}]}"),
    BuildCase("m-1", TYPE_CHAT, FROM, listOf(TO, "did:peer:2.EzSecondRecipient"), "hi"),
    BuildCase("m-1", TYPE_CHAT, null, listOf(TO), "hi"),
    BuildCase("m-1", TYPE_CHAT, FROM, emptyList(), "hi"),
    BuildCase("m-1", "https://didcomm.org/navia/1.0/delivered", "did:peer:2.EzPeer", listOf("did:peer:2.EzOwn"), "{\"ids\":[\"a\",1e999]}"),
    BuildCase("m-1", TYPE_FEATURES, FROM, listOf(TO), "{\"features\":[\"attachments/1\"],\"x\":0.000000000000000000000000000000000000000000000000000000000001}"),
    BuildCase("m-2", TYPE_CHAT, FROM, listOf(TO), "Zdravo šefe 😀 €"),
    BuildCase("m-3", TYPE_FEATURES, FROM, listOf(TO), "{\"a\":\"x/y\",\"n\":1e5,\"d\":0.5,\"big\":12345678901234567890}"),
    BuildCase("m-4", TYPE_FEATURES, FROM, listOf(TO), "[1,\"two\",{\"three\":3}]"),
    BuildCase("m-5", TYPE_FEATURES, FROM, listOf(TO), "plain text body"),
    BuildCase("m-6", TYPE_CHAT, FROM, listOf(TO), "line\nbreak\ttab \u0001 \u2028 / \\ \""),
    BuildCase("m/7", "t/x", "did:peer:2.Ez/slash", listOf("did:a/b"), "{}"),
    BuildCase("m-8", TYPE_FEATURES, FROM, listOf(TO), "{\"caf\u00e9\":1,\"cafe\u0301\":2,\"\u212a\":3,\"K\":4}"),
)

private fun inboundMessageJson(): JSONObject {
    val bodyValues = JSONArray()
    for (raw in bodyValueInputs) {
        val value = InboundMessageJson.bodyValue(raw)
        bodyValues.put(
            JSONObject()
                .put("raw", raw)
                .put("kind", kindOf(value))
                .put("text", if (value is String) value else nullable(value.toString())),
        )
    }
    val documents = JSONArray()
    for (case in buildCases) {
        val document = InboundMessageJson.build(
            id = case.id,
            type = case.type,
            from = case.from,
            to = case.to,
            body = case.body,
        )
        documents.put(
            JSONObject()
                .put("id", case.id)
                .put("type", case.type)
                .put("from", nullable(case.from))
                .put("to", stringsOf(case.to))
                .put("body", case.body)
                .put("bodyKind", kindOf(document.opt("body")))
                .put("bodyBytes", InboundBodySize.of(document))
                .put("rendered", InboundMessageJson.render(document)),
        )
    }
    val bodySizes = JSONArray()
    for (text in listOf("""{"body_bytes":12}""", """{"body_bytes":"12"}""", """{"body_bytes":12.0}""", """{"body_bytes":-1}""", """{}""", """{"body_bytes":2147483647}""", """{"body_bytes":2147483648}""", """{"body_bytes":0}""", """{"body_bytes":1e1}""", """{"body_bytes":010}""", """{"body_bytes":null}""", """{"body_bytes":true}""")) {
        bodySizes.put(JSONObject().put("document", text).put("bodyBytes", nullable(InboundBodySize.of(JSONObject(text)))))
    }
    return JSONObject()
        .put("bodyValues", bodyValues)
        .put("documents", documents)
        .put("bodySizes", bodySizes)
}

// ------------------------------------------------------------------ MediatorDirectFrame

private const val NONCE = "nxOV5L-Q5IU1RQVVwZqaVg"
private const val AUTH_ID = "0a7c9e43-6d54-4e3f-9a0e-8f6b2c1d4e5f"

private fun ackBody(session: String) = """{"ids":["$AUTH_ID"],"session":$session}"""

private val sessionBodies = listOf(
    ackBody("""{"nonce":"$NONCE","features":["blob/1","push/1"]}"""),
    ackBody("""{"nonce":"$NONCE","features":["blob/1","call/2","ice-servers/1","push/1"]}"""),
    """{"ids":["$AUTH_ID"]}""",
    ackBody("""{"nonce":"$NONCE","features":[]}"""),
    ackBody("""{"nonce":"$NONCE"}"""),
    ackBody("""{"nonce":"$NONCE","features":"blob/1"}"""),
    ackBody("""{"nonce":"$NONCE","features":null}"""),
    ackBody("""{"nonce":"$NONCE","features":["teapot/1","BLOB/1",1,null,{"push/1":true},["call/2"],"call/2"]}"""),
    ackBody("\"$NONCE\""),
    ackBody("null"),
    ackBody("[]"),
    ackBody("1"),
    ackBody("true"),
    ackBody("""{"features":["blob/1"]}"""),
    ackBody("""{"nonce":"","features":["blob/1"]}"""),
    ackBody("""{"nonce":"   ","features":["blob/1"]}"""),
    ackBody("""{"nonce":12345,"features":["blob/1"]}"""),
    ackBody("""{"nonce":null,"features":["blob/1"]}"""),
    ackBody("""{"nonce":"${"a".repeat(129)}","features":["blob/1"]}"""),
    ackBody("""{"nonce":"tab\tinside","features":["blob/1"]}"""),
    ackBody("""{"nonce":"café","features":["blob/1"]}"""),
    ackBody("""{"nonce":"${"!" + "~".repeat(126) + "A"}","features":[]}"""),
    "",
    "   ",
    "not json",
    "[]",
    "\"text\"",
    // Shapes of org.json's own
    ackBody("""{"nonce":"$NONCE","features":["push/1","push/1","blob/1"]}"""),
    ackBody("""{"nonce":"$NONCE","features":[],"min_client":0}"""),
    ackBody("""{"nonce":"$NONCE","features":[],"min_client":7}"""),
    ackBody("""{"nonce":"$NONCE","features":["push/1"],"min_client":4294967295}"""),
    ackBody("""{"nonce":"$NONCE","features":[],"min_client":4294967296}"""),
    ackBody("""{"nonce":"$NONCE","features":[],"min_client":-1}"""),
    ackBody("""{"nonce":"$NONCE","features":[],"min_client":"7"}"""),
    ackBody("""{"nonce":"$NONCE","features":[],"min_client":7.0}"""),
    ackBody("""{"nonce":"$NONCE","features":[],"min_client":1.5}"""),
    ackBody("""{"nonce":"$NONCE","features":[],"min_client":null}"""),
    ackBody("""{"nonce":"$NONCE","features":[],"min_client":true}"""),
    ackBody("""{"nonce":"$NONCE","features":[],"min_client":9223372036854775807}"""),
    ackBody("""{"nonce":"$NONCE","features":[],"min_client":9223372036854775808}"""),
    ackBody("""{"nonce":"$NONCE","features":[],"min_client":010}"""),
    ackBody("""{"nonce":"\u0041\u0042","features":[]}"""),
    ackBody("""{"nonce":"a/b","features":[]}"""),
    ackBody("""{"nonce":"${"~".repeat(128)}","features":[]}"""),
    ackBody("""{"nonce":"\u007f","features":[]}"""),
    ackBody("""{"nonce":"a b","features":[]}"""),
    """{session:{nonce:abc,features:[push/1]}}""",
    """{"session":{"nonce":"n","features":[,"push/1",]}}""",
    """{"session":{"nonce":"n"},"session":{"nonce":"m"}}""",
    """{"session":{"nonce":"n","features":["push/1"]}} tail""",
)

private val nackBodies = listOf(
    """{"ids":["req-1"],"code":"rate_limited","retry_after_s":600}""",
) + NackCode.entries.map { """{"ids":["req-1"],"code":"${it.wire}"}""" } + NackCode.entries.map { """{"ids":["req-1"],"code":"${it.wire}","retry_after_s":30}""" } + listOf(
    """{"ids":["req-1"],"code":""}""",
    """{"ids":["req-1"],"code":"teapot"}""",
    """{"ids":["req-1"],"code":"RATE_LIMITED"}""",
    """{"ids":["req-1"],"code":"rate-limited"}""",
    """{"ids":["req-1"]}""",
    """{"ids":["req-1"],"code":7}""",
    """{"ids":["req-1"],"code":null}""",
    """{"ids":["req-1"],"code":"unavailable","retry_after_s":30}""",
    """{"ids":["req-1"],"code":"teapot","retry_after_s":30}""",
) + listOf("0", "-5", "1.5", "600.0", "1e3", "\"600\"", "null", "true", "99999999999999999999").map {
    """{"ids":["req-1"],"code":"rate_limited","retry_after_s":$it}"""
} + listOf(
    """{"ids":["req-1"],"code":"unavailable","retry_after_s":4294967296}""",
    """{"ids":["a","","b"],"code":"invalid"}""",
    """{"ids":"a","code":"invalid"}""",
    """{"code":"invalid"}""",
    "",
    "not json",
    "[]",
    // Shapes of org.json's own
    """{"ids":["req-1"],"code":"rate_limited","retry_after_s":0x10}""",
    """{"ids":["req-1"],"code":"rate_limited","retry_after_s":010}""",
    """{"ids":["req-1"],"code":"rate_limited","retry_after_s":9223372036854775807}""",
    """{"ids":["req-1"],"code":"rate_limited","retry_after_s":9223372036854775808}""",
    """{"ids":["req-1"],"code":"rate_limited","retry_after_s":-0}""",
    """{"ids":["req-1"],"code":"rate_limited","retry_after_s":+7}""",
    """{"ids":["req-1"],"code":"rate_limited","retry_after_s":1}""",
    """{ids:[req-1],code:rate_limited,retry_after_s:5}""",
    """{"ids":["req-1"],"code":"rate_limited","code":"gone","retry_after_s":5}""",
    """{"ids":["req-1"],"code":"unavailable","retry_after_s":[5]}""",
)

private val helloFrames = listOf(
    """{"type":"${MediatorDirectFrame.TYPE_HELLO}","challenge":"$HELLO_CHALLENGE"}""",
    """{"challenge":"$HELLO_CHALLENGE","type":"${MediatorDirectFrame.TYPE_HELLO}","extra":[1,2]}""",
    """{"type":"${MediatorDirectFrame.TYPE_HELLO}","challenge":"a"}""",
    """{"type":"${MediatorDirectFrame.TYPE_HELLO}","challenge":"${"A".repeat(128)}"}""",
    """{"type":"${MediatorDirectFrame.TYPE_HELLO}","challenge":"${"A".repeat(129)}"}""",
    """{"type":"${MediatorDirectFrame.TYPE_HELLO}","challenge":""}""",
    """{"type":"${MediatorDirectFrame.TYPE_HELLO}","challenge":"has space"}""",
    """{"type":"${MediatorDirectFrame.TYPE_HELLO}","challenge":"pad=="}""",
    """{"type":"${MediatorDirectFrame.TYPE_HELLO}","challenge":"a+b/c"}""",
    """{"type":"${MediatorDirectFrame.TYPE_HELLO}","challenge":"caf\u00e9"}""",
    """{"type":"${MediatorDirectFrame.TYPE_HELLO}","challenge":7}""",
    """{"type":"${MediatorDirectFrame.TYPE_HELLO}","challenge":null}""",
    """{"type":"${MediatorDirectFrame.TYPE_HELLO}"}""",
    """{"type":"https://didcomm.org/navia/1.0/ack","challenge":"$HELLO_CHALLENGE"}""",
    """{"type":"${MediatorDirectFrame.TYPE_HELLO.uppercase()}","challenge":"$HELLO_CHALLENGE"}""",
    """{"challenge":"$HELLO_CHALLENGE"}""",
    "AUTH_FAILED: nope",
    "[1, 2]",
    "",
    // Shapes of org.json's own
    """{type:${MediatorDirectFrame.TYPE_HELLO},challenge:abc}""",
    """{"type":"${MediatorDirectFrame.TYPE_HELLO}","challenge":"abc"} tail""",
    """{"type":"${MediatorDirectFrame.TYPE_HELLO}","challenge":"first","challenge":"second"}""",
    """{"type":"${MediatorDirectFrame.TYPE_HELLO}","challenge":"abc","x":[NaN]}""",
    """{"type":"${MediatorDirectFrame.TYPE_HELLO}","challenge":"${"A".repeat(2000)}"}""",
)

private val requestIdBodies = listOf(
    """{"request_id":"req-1","url":"https://example.org/blob"}""",
    """{"url":"x"}""",
    """{"request_id":""}""",
    """{"request_id":"  "}""",
    """{"request_id":7}""",
    """{"request_id":null}""",
    """{"request_id":["req-1"]}""",
    "not json",
    "",
    // Shapes of org.json's own
    """{"request_id":"\u00a0"}""",
    """{"request_id":"a/b"}""",
    """{request_id:req-1}""",
    """{"request_id":true}""",
    """{"request_id":"req-1"} tail""",
)

private fun mediatorDirectFrame(): JSONObject {
    val sessions = JSONArray()
    for (body in sessionBodies) {
        val session = MediatorDirectFrame.sessionOf(body)
        sessions.put(
            JSONObject()
                .put("body", body)
                .put(
                    "session",
                    if (session == null) {
                        JSONObject.NULL
                    } else {
                        JSONObject()
                            .put("nonce", session.nonce)
                            .put("minClient", session.minClient)
                            .put("features", stringsOf(MediatorFeature.entries.filter { it in session.features }.map { it.wire }))
                    },
                ),
        )
    }
    val nacks = JSONArray()
    for (body in nackBodies) {
        val nack = MediatorDirectFrame.nackOf(body)
        nacks.put(
            JSONObject()
                .put("body", body)
                .put("ids", stringsOf(nack.ids))
                .put("code", nack.code.wire)
                .put("retryAfterSeconds", nullable(nack.retryAfterSeconds)),
        )
    }
    val requestIds = JSONArray()
    for (body in requestIdBodies) {
        requestIds.put(JSONObject().put("body", body).put("requestId", nullable(MediatorDirectFrame.requestIdOf(body))))
    }
    val hellos = JSONArray()
    for (frame in helloFrames) {
        hellos.put(JSONObject().put("frame", frame).put("challenge", nullable(MediatorDirectFrame.helloChallengeOf(frame))))
    }
    return JSONObject().put("sessions", sessions).put("nacks", nacks).put("requestIds", requestIds).put("hellos", hellos)
}

// ------------------------------------------------------------------ plaintexts

/**
 * WebSocketManager.createAuthMessage, with `BuildConfig.FIXED_MEDIATOR_DID` as [mediatorDid], the
 * `android` platform of the build replaced by [platform], [buildNumber] as the build and no device
 * epoch unless [deviceEpoch] is given: an install that restored no archive has none, and the epoch is
 * the socket manager's own, which its tests cover.
 */
private fun createAuthMessage(
    messageId: String,
    fromDid: String,
    challenge: String,
    mediatorDid: String,
    platform: String,
    buildNumber: Long,
    deviceEpoch: Long?,
): String {
    val message =
        JSONObject().apply {
            put("id", messageId)
            put("from", fromDid)
            put("to", JSONArray().put(mediatorDid))
            put("type", DID_COMM_AUTH_URL)
            put(
                "body",
                JSONObject().apply {
                    put("challenge", challenge)
                    put(
                        "client",
                        JSONObject().apply {
                            put("platform", platform)
                            put("build", buildNumber)
                        },
                    )
                    deviceEpoch?.let { put("device_epoch", it) }
                },
            )
        }
    return message.toString()
}

/** WebSocketManager.buildAck, with `BuildConfig.FIXED_MEDIATOR_DID` as [mediatorDid]. */
private fun buildAck(id: String, from: String, ids: List<String>, mediatorDid: String): String = JSONObject().apply {
    put("id", id)
    put("type", DIDCOMM_ACK_TYPE)
    put("from", from)
    put("to", JSONArray().put(mediatorDid))
    put("body", JSONObject().put("ids", JSONArray(ids)))
}.toString()

/** The plaintext MediatorControlClient.pack hands to Navia, with `BuildConfig.FIXED_MEDIATOR_DID` as [mediatorDid]. */
private fun controlPlaintext(type: String, nonce: String, members: JSONObject, id: String, from: String, mediatorDid: String): String {
    val body = JSONObject(members.toString()).put(FIELD_SESSION, nonce)
    val plaintext: String = JSONObject()
        .put("id", id)
        .put("type", type)
        .put("from", from)
        .put("to", JSONArray().put(mediatorDid))
        .put("body", body)
        .toString()
    return plaintext
}

/** MediatorAuthAdvertiser.membersOf. */
private fun membersOf(attrs: AdvertiseAttrs, backgroundDeliveryOn: Boolean): JSONObject = JSONObject().apply {
    attrs.didClass?.let { put(FIELD_CLASS, it.wire) }
    val wake = if (backgroundDeliveryOn) attrs.wake else emptySet()
    put(FIELD_WAKE, JSONArray(WakeType.entries.filter { it in wake }.map { it.wire }))
}

private const val DID_COMM_AUTH_URL = "https://didcomm.org/navia/1.0/auth"
private const val DIDCOMM_ACK_TYPE = "https://didcomm.org/navia/1.0/ack"
private const val DIDCOMM_AUTH_TYPE = "https://didcomm.org/navia/1.0/auth"
private const val FIELD_SESSION = "session"
private const val FIELD_CLASS = "class"
private const val FIELD_WAKE = "wake"

/** Fails unless each copy above still matches the nyx-android source it was taken from. */
private fun requireCopies(android: File) {
    val main = File(android, "app/src/main/java/com/nyx/nyxchat")
    requireCopied(File(main, "data/websocket/WebSocketManager.kt"), "private const val DID_COMM_AUTH_URL = \"https://didcomm.org/navia/1.0/auth\"")
    requireCopied(File(main, "data/websocket/WebSocketManager.kt"), "private const val DIDCOMM_ACK_TYPE = \"https://didcomm.org/navia/1.0/ack\"")
    requireCopied(File(main, "data/websocket/WebSocketManager.kt"), "private const val CLIENT_PLATFORM = \"android\"")
    requireCopied(
        File(main, "data/websocket/WebSocketManager.kt"),
        "private fun createAuthMessage(messageId: String, fromDid: String, challenge: String): String {",
        "val message =",
        "JSONObject().apply {",
        "put(\"id\", messageId)",
        "put(\"from\", fromDid)",
        "put(\"to\", JSONArray().put(BuildConfig.FIXED_MEDIATOR_DID))",
        "put(\"type\", DID_COMM_AUTH_URL)",
        "put(",
        "\"body\",",
        "JSONObject().apply {",
        "put(\"challenge\", challenge)",
        "put(",
        "\"client\",",
        "JSONObject().apply {",
        "put(\"platform\", CLIENT_PLATFORM)",
        "put(\"build\", buildNumber)",
        "},",
        ")",
        "// Only an install that restored an archive has an epoch. Never made up here:",
        "// an old phone that minted one would supersede the phone that took over.",
        "deviceEpoch?.get()?.let { put(\"device_epoch\", it) }",
        "},",
        ")",
        "}",
        "return message.toString()",
    )
    requireCopied(
        File(main, "data/websocket/WebSocketManager.kt"),
        "private fun buildAck(id: String, from: String, ids: List<String>): String = JSONObject().apply {",
        "put(\"id\", id)",
        "put(\"type\", DIDCOMM_ACK_TYPE)",
        "put(\"from\", from)",
        "put(\"to\", JSONArray().put(BuildConfig.FIXED_MEDIATOR_DID))",
        "put(\"body\", JSONObject().put(\"ids\", JSONArray(ids)))",
        "}.toString()",
    )
    requireCopied(
        File(main, "data/navia/MediatorAuthAdvertiser.kt"),
        "private fun membersOf(attrs: AdvertiseAttrs, backgroundDeliveryOn: Boolean): JSONObject = JSONObject().apply {",
        "attrs.didClass?.let { put(FIELD_CLASS, it.wire) }",
        "val wake = if (backgroundDeliveryOn) attrs.wake else emptySet()",
        "put(FIELD_WAKE, JSONArray(WakeType.entries.filter { it in wake }.map { it.wire }))",
        "}",
    )
    requireCopied(
        File(main, "data/navia/MediatorAuthAdvertiser.kt"),
        "const val DIDCOMM_AUTH_TYPE = \"https://didcomm.org/navia/1.0/auth\"",
        "const val FIELD_CLASS = \"class\"",
        "const val FIELD_WAKE = \"wake\"",
    )
    requireCopied(
        File(main, "data/websocket/control/MediatorControlClient.kt"),
        "val body = JSONObject(members.toString()).put(FIELD_SESSION, session.nonce)",
        "val plaintext: String = JSONObject()",
        ".put(\"id\", id)",
        ".put(\"type\", type)",
        ".put(\"from\", from)",
        ".put(\"to\", JSONArray().put(BuildConfig.FIXED_MEDIATOR_DID))",
        ".put(\"body\", body)",
        ".toString()",
    )
    requireCopied(
        File(android, "app/src/test/java/com/nyx/nyxchat/data/repository/WhistleRepositoryImplTest.kt"),
        "private fun acceptJson(",
        "nonce: String = NONCE,",
        "orgId: String = ORG_ID,",
        "recipient: String = WHISTLE_DID,",
        "autoReply: String? = null,",
        "from: String = OPENER_DID,",
        "threadDid: String? = THREAD_DID,",
        "id: String = ACCEPT_ID,",
        "attachments: Boolean = false,",
        "type: String = \"https://didcomm.org/navia-whistle/2.0/accept\",",
        "): String = JSONObject().apply {",
        "put(\"id\", id)",
        "put(\"type\", type)",
        "put(\"from\", from)",
        "put(\"to\", org.json.JSONArray().put(recipient))",
        "put(",
        "\"body\",",
        "JSONObject().apply {",
        "put(\"org_id\", orgId)",
        "put(\"nonce\", nonce)",
        "put(\"thread_id\", \"wh_01J\")",
        "threadDid?.let { put(\"thread_did\", it) }",
        "put(\"org_name\", ORG_NAME)",
        "autoReply?.let { put(\"auto_reply\", it) }",
        "if (attachments) {",
        "put(\"features\", org.json.JSONArray().put(\"attachments/1\"))",
        "put(",
        "\"attachments\",",
        "JSONObject()",
        ".put(\"send\", org.json.JSONArray().put(\"image\"))",
        ".put(\"receive\", org.json.JSONArray().put(\"image\").put(\"voice\").put(\"file\"))",
        ".put(\"max_bytes\", 104_857_600L),",
        ")",
        "}",
        "},",
        ")",
        "}.toString()",
    )
    requireCopied(
        File(android, "app/src/test/java/com/nyx/nyxchat/data/repository/WhistleRepositoryImplTest.kt"),
        "const val ORG_ID = \"org_demo_news\"",
        "const val ORG_NAME = \"Demo News\"",
    )
    requireCopied(
        File(android, "app/src/test/java/com/nyx/nyxchat/data/repository/WhistleRepositoryImplTest.kt"),
        "const val THREAD_DID = \"did:peer:2.Ez6LSthread\"",
    )
    requireCopied(
        File(android, "app/src/test/java/com/nyx/nyxchat/data/repository/WhistleRepositoryImplTest.kt"),
        "const val NONCE = \"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA\"",
    )
    requireCopied(
        File(android, "app/src/test/java/com/nyx/nyxchat/data/repository/WhistleRepositoryImplTest.kt"),
        "const val AUTO_REPLY = \"Thanks - a journalist will read this within 2 working days.\"",
    )
}

/** Fails unless [file] holds [lines], each trimmed, as consecutive trimmed lines. */
private fun requireCopied(file: File, vararg lines: String) {
    val source = file.readLines().map { it.trim() }
    val found = source.indices.any { start ->
        lines.indices.all { offset -> source.getOrNull(start + offset) == lines[offset].trim() }
    }
    check(found) { "${file.name} no longer holds the lines starting \"${lines.first()}\"; update the copy in TransportFixtures.kt" }
}

/**
 * The body of `acceptJson(autoReply = AUTO_REPLY, attachments = true)` in WhistleRepositoryImplTest:
 * the organisation's accept of a whistle, with the thread DID it rebinds the participant to.
 */
private fun whistleAcceptBody(): JSONObject = JSONObject().apply {
    put("org_id", "org_demo_news")
    put("nonce", "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA")
    put("thread_id", "wh_01J")
    put("thread_did", "did:peer:2.Ez6LSthread")
    put("org_name", "Demo News")
    put("auto_reply", "Thanks - a journalist will read this within 2 working days.")
    put("features", JSONArray().put("attachments/1"))
    put(
        "attachments",
        JSONObject()
            .put("send", JSONArray().put("image"))
            .put("receive", JSONArray().put("image").put("voice").put("file"))
            .put("max_bytes", 104_857_600L),
    )
}

private const val HELLO_CHALLENGE = "yB3_hQ0xk-2pLm9Wq7TzAg"
private const val SOCKET_DID = "did:peer:2.EzSocketDid"
private const val ADVERTISED_DID = "did:peer:2.Ez6LSadvertisedDid"

private fun plaintexts(): JSONObject {
    val auths = JSONArray()
    for ((id, from) in listOf("0a7c9e43-6d54-4e3f-9a0e-8f6b2c1d4e5f" to SOCKET_DID, "a/b" to "did:x/y", "é" to "did:peer:2.Ez\u0001")) {
        auths.put(JSONObject().put("id", id).put("from", from).put("challenge", HELLO_CHALLENGE).put("platform", "ios").put("build", 42L).put("deviceEpoch", JSONObject.NULL).put("plaintext", createAuthMessage(id, from, HELLO_CHALLENGE, MEDIATOR_DID, "ios", 42L, null)))
    }
    for ((id, epoch) in listOf("auth-epoch" to 1_700_000_000_123L, "auth-epoch-max" to Long.MAX_VALUE)) {
        auths.put(JSONObject().put("id", id).put("from", SOCKET_DID).put("challenge", HELLO_CHALLENGE).put("platform", "ios").put("build", 7L).put("deviceEpoch", epoch).put("plaintext", createAuthMessage(id, SOCKET_DID, HELLO_CHALLENGE, MEDIATOR_DID, "ios", 7L, epoch)))
    }
    auths.put(JSONObject().put("id", "auth-android").put("from", SOCKET_DID).put("challenge", "a-_Z09").put("platform", "android").put("build", 4294967295L).put("deviceEpoch", JSONObject.NULL).put("plaintext", createAuthMessage("auth-android", SOCKET_DID, "a-_Z09", MEDIATOR_DID, "android", 4294967295L, null)))
    val acks = JSONArray()
    for (ids in listOf(emptyList(), listOf("delivery-1"), listOf("a", "b"), listOf("a/b", "š😀", "\u0000"))) {
        acks.put(JSONObject().put("id", "ack-1").put("from", SOCKET_DID).put("ids", stringsOf(ids)).put("plaintext", buildAck("ack-1", SOCKET_DID, ids, MEDIATOR_DID)))
    }
    val members = JSONArray()
    val attrsCases = DidClass.entries.flatMap { listOf(AdvertiseAttrs.of(it), AdvertiseAttrs.of(it, muted = true)) } + AdvertiseAttrs.CLOSING
    for (attrs in attrsCases) {
        for (on in listOf(true, false)) {
            members.put(
                JSONObject()
                    .put("didClass", nullable(attrs.didClass?.wire))
                    .put("wake", stringsOf(WakeType.entries.filter { it in attrs.wake }.map { it.wire }))
                    .put("backgroundDeliveryOn", on)
                    .put("members", membersOf(attrs, on).toString()),
            )
        }
    }
    val controls = JSONArray()
    val controlCases = listOf(
        Triple("https://didcomm.org/navia/1.0/push-register", SOCKET_DID, """{"token":"fcm-token","wakes":["message"]}"""),
        Triple("https://didcomm.org/navia/1.0/push-register", SOCKET_DID, """{"session":"a-stale-nonce"}"""),
        Triple("https://didcomm.org/navia/1.0/push-register", SOCKET_DID, """{}"""),
        Triple(DIDCOMM_AUTH_TYPE, ADVERTISED_DID, membersOf(AdvertiseAttrs.of(DidClass.CONNECTION), true).toString()),
        Triple(DIDCOMM_AUTH_TYPE, ADVERTISED_DID, membersOf(AdvertiseAttrs.CLOSING, true).toString()),
        Triple("https://didcomm.org/navia/1.0/blob-upload-grant-request", SOCKET_DID, """{"n":1.5,"m":1e5,"big":1e20,"s":"a/b","list":[1,,2],"nested":{"k":true}}"""),
        Triple("https://didcomm.org/navia/1.0/x", SOCKET_DID, """{a:b,"session":1,"z":null}"""),
    )
    for ((type, from, membersText) in controlCases) {
        controls.put(
            JSONObject()
                .put("type", type)
                .put("nonce", NONCE)
                .put("members", membersText)
                .put("id", "req-1")
                .put("from", from)
                .put("plaintext", controlPlaintext(type, NONCE, JSONObject(membersText), "req-1", from, MEDIATOR_DID)),
        )
    }
    // Members org.json reads but cannot write back: JSONObject(null) throws, and the request reports a failed pack
    val unwritable = runCatching { controlPlaintext("t", NONCE, JSONObject("""{"x":[NaN]}"""), "req-1", SOCKET_DID, MEDIATOR_DID) }
    check(unwritable.isFailure) { "members that cannot be written back were packed" }
    controls.put(
        JSONObject()
            .put("type", "t")
            .put("nonce", NONCE)
            .put("members", """{"x":[NaN]}""")
            .put("id", "req-1")
            .put("from", SOCKET_DID)
            .put("plaintext", JSONObject.NULL),
    )
    return JSONObject()
        .put("mediatorDid", MEDIATOR_DID)
        .put("connectionAuth", auths)
        .put("ack", acks)
        .put("advertiseMembers", members)
        .put("control", controls)
}

// ------------------------------------------------------------------ wire limits

private fun wireLimits(): JSONObject {
    val tooLarge = JSONArray()
    for ((frame, limit) in listOf(786_433L to 786_432L, 1L to 0L, 999L to 998L, 1_000L to 999L, 1_234_567_890_123L to 786_432L, 0L to -1L, -5L to -1_234_567L)) {
        tooLarge.put(JSONObject().put("frameBytes", frame).put("limitBytes", limit).put("message", FrameTooLargeException(frame, limit).message))
    }
    val sizes = JSONArray()
    for (text in listOf("", "a", "š", "€", "😀", "a\u0000b", "Zdravo šefe 😀 €", "\u007f\u0080\u07ff\u0800\uffff")) {
        sizes.put(JSONObject().put("text", text).put("utf8Size", text.utf8Size()))
    }
    val nul = JSONArray()
    val others = (0x01..0x1F).map { it.toChar() }.joinToString("") + "\u007F\u0085\u00A0\u200B\u200F\u2028\uFEFF" + "🙂" + "e\u0301" + "中文 עברית"
    for (text in listOf("a\u0000b", "\u0000lead", "trail\u0000", "\u0000a\u0000\u0000b\u0000", "\u0000\u0000\u0000", "There is something you should know.", "", others, "\u0000" + others + "\u0000", "\u0000\u0301")) {
        nul.put(JSONObject().put("text", text).put("withoutNul", WireLimits.withoutNul(text)))
    }
    return JSONObject().put("frameTooLarge", tooLarge).put("utf8Size", sizes).put("withoutNul", nul)
}

// ------------------------------------------------------------------ reply_to

private const val REPLY_ID = "5f0c1e2a-7b44-4d5e-9a61-2c3f8d9e0b17"
private const val REPLY_FROM = "did:peer:2.Ez6LSbob.Vz6MkbobKey.SeyJ0IjoiZG0ifQ"

/** Text of [count] code points: [unit] repeated, then cut by nothing, so a case can sit on the cut. */
private fun points(unit: String, count: Int) = unit.repeat(count)

private val replyCases: List<ReplyTo> = listOf(
    // A reply to text
    ReplyTo(REPLY_ID, REPLY_FROM, ReplyKind.TEXT, "lunch?"),
    // To an attachment, with and without its caption
    ReplyTo(REPLY_ID, REPLY_FROM, ReplyKind.IMAGE, "the beach"),
    ReplyTo(REPLY_ID, REPLY_FROM, ReplyKind.IMAGE),
    ReplyTo(REPLY_ID, REPLY_FROM, ReplyKind.VOICE),
    ReplyTo(REPLY_ID, REPLY_FROM, ReplyKind.FILE, "report.pdf"),
    // No text key for an empty snippet, a missing sender is written as it is
    ReplyTo(REPLY_ID, REPLY_FROM, ReplyKind.TEXT, ""),
    ReplyTo(REPLY_ID, "", ReplyKind.TEXT, "no sender"),
    // Unicode, escapes and the slash org.json escapes
    ReplyTo(REPLY_ID, REPLY_FROM, ReplyKind.TEXT, "Zdravo šefe 😀 € 中文 עברית"),
    ReplyTo(REPLY_ID, REPLY_FROM, ReplyKind.TEXT, "é é K K"),
    ReplyTo(REPLY_ID, REPLY_FROM, ReplyKind.TEXT, "a/b \"q\" \\ \n\t\u0001\u007f   "),
    ReplyTo(REPLY_ID, REPLY_FROM, ReplyKind.TEXT, "nul\u0000inside"),
    // A long text cut where Android cuts it: 160 code points, never inside a surrogate pair
    ReplyTo(REPLY_ID, REPLY_FROM, ReplyKind.TEXT, points("x", 159)),
    ReplyTo(REPLY_ID, REPLY_FROM, ReplyKind.TEXT, points("x", 160)),
    ReplyTo(REPLY_ID, REPLY_FROM, ReplyKind.TEXT, points("x", 161)),
    ReplyTo(REPLY_ID, REPLY_FROM, ReplyKind.TEXT, points("x", 500)),
    ReplyTo(REPLY_ID, REPLY_FROM, ReplyKind.IMAGE, points("😀", 200)),
    ReplyTo(REPLY_ID, REPLY_FROM, ReplyKind.TEXT, points("x", 159) + "😀😀"),
    ReplyTo(REPLY_ID, REPLY_FROM, ReplyKind.TEXT, points("x", 160) + "́"),
    ReplyTo(REPLY_ID, REPLY_FROM, ReplyKind.TEXT, points("š", 161)),
    ReplyTo(REPLY_ID, REPLY_FROM, ReplyKind.TEXT, points("👨‍👩‍👧", 40)),
    ReplyTo(REPLY_ID, REPLY_FROM, ReplyKind.TEXT, points("🇷🇸", 90)),
    // Ids the rule admits at its edges
    ReplyTo("a", REPLY_FROM, ReplyKind.TEXT, "one character"),
    ReplyTo("!~" + "z".repeat(126), REPLY_FROM, ReplyKind.TEXT, "128 characters"),
)

private val replyDecodeInputs: List<String?> = listOf(
    null,
    "",
    " \n\t",
    "not json",
    "null",
    "[]",
    "7",
    "\"id\"",
    "{}",
    """{"from":"did:key:zBob","kind":"text"}""",
    """{"id":"","kind":"text"}""",
    """{"id":"has space é","kind":"text"}""",
    """{"id":" a"}""",
    """{"id":"a b"}""",
    """{"id":"a\u0000b"}""",
    """{"id":"é"}""",
    """{"id":7}""",
    """{"id":null}""",
    """{"id":["a"]}""",
    """{"id":"a"}""",
    """{"id":"a","from":"did:key:zBob","kind":"voice","text":"hi"}""",
    "  {\"id\":\"a\"}  ",
    "\n{\"id\":\"a\"}\n",
    " {\"id\":\"a\"}　",
    "\u0085{\"id\":\"a\"}",
    "﻿{\"id\":\"a\"}",
    """{"id":"a","kind":"hologram"}""",
    """{"id":"a","kind":"IMAGE"}""",
    """{"id":"a","kind":"Text"}""",
    """{"id":"a","kind":5}""",
    """{"id":"a","kind":null}""",
    """{"id":"a","kind":"image"}""",
    """{"id":"a","kind":"voice"}""",
    """{"id":"a","kind":"file"}""",
    """{"id":"a","from":5}""",
    """{"id":"a","from":null}""",
    """{"id":"a","text":""}""",
    """{"id":"a","text":5}""",
    """{"id":"a","text":null}""",
    """{"id":"a","text":["x"]}""",
    """{"id":"a","text":"\u0000"}""",
    """{"id":"a","text":"Zdravo šefe 😀 € 中文 עברית"}""",
    """{"id":"a","text":"😀 é é"}""",
    """{"id":"a","id":"b"}""",
    """{"id":"a","from":"x","from":"y"}""",
    """{"id":"a","extra":{"deep":[1,2,{"x":null}]}}""",
    JSONObject().put("id", "a").put("text", points("😀", 200)).toString(),
    JSONObject().put("id", "a").put("text", points("x", 161)).toString(),
    JSONObject().put("id", "a").put("text", points("x", 160) + "́").toString(),
    // The sender's limit is in UTF-8 bytes, 2048 at most
    JSONObject().put("id", "a").put("from", "z".repeat(ReplyToCodec.MAX_DID_BYTES)).toString(),
    JSONObject().put("id", "a").put("from", "z".repeat(ReplyToCodec.MAX_DID_BYTES + 1)).toString(),
    JSONObject().put("id", "a").put("from", "é".repeat(1024)).toString(),
    JSONObject().put("id", "a").put("from", "é".repeat(1025)).toString(),
    JSONObject().put("id", "a").put("from", "€".repeat(682)).toString(),
    JSONObject().put("id", "a").put("from", "€".repeat(683)).toString(),
    JSONObject().put("id", "a").put("from", "😀".repeat(512)).toString(),
    JSONObject().put("id", "a").put("from", "😀".repeat(513)).toString(),
    // An id at the rule's edge
    JSONObject().put("id", "z".repeat(128)).toString(),
    JSONObject().put("id", "z".repeat(129)).toString(),
    // What a strict reader refuses and org.json reads
    "{id:abc}",
    "{'id':'abc'}",
    "{\"id\":\"abc\";\"kind\":\"text\"}",
    "{\"id\"=\"abc\"}",
    "{\"id\"=>\"abc\"}",
    """{"id":abc}""",
    """{"id":"a","x":nul}""",
    """{"id":"a","x":TRUE}""",
    """{"id":"a","x":True}""",
    """{"id":"a","x":NULL}""",
    """{"id":"a","x":NaN}""",
    """{"id":"a","x":Infinity}""",
    """{"id":"a","x":+1}""",
    """{"id":"a","x":.5}""",
    """{"id":"a","x":0x1F}""",
    """{"id":"a","x":010}""",
    """{"id":"a","x":1e5}""",
    """{"id":"a","x":-1.5e3,"b":true,"z":null,"c":false}""",
    """{"id":"a","x":١٢٣}""",
    """{"id":"a","x":１２}""",
    """{"id":"a","x":é}""",
    """{"id":"a","x":😀}""",
    """{"id":"a",}""",
    """{"id":"a",,"kind":"image"}""",
    """{"id":"a","x":[1,,2]}""",
    """{"id":"a","x":[1,]}""",
    """{"id":"a"} trailing""",
    """{"id":"a"} // comment""",
    """{"id":"a"} # comment""",
    """{"id":"a"} /* c */""",
    """/* c */ {"id":"a"}""",
    "# c\n{\"id\":\"a\"}",
    """{"id":"a"}{"id":"b"}""",
    """{"id":"a"}""" + "\u0000",
    """{"id":"a"""",
    """{"id":"a","text":"unterminated}""",
    """{"id":"a","text":"escape at the end\""",
    """{"id":"a","text":"\x41"}""",
    """{"id":"a","text":"\'"}""",
    """{"id":"a","text":"\/"}""",
    // Depth: the bound is 64
    """{"id":"a","x":""" + "[".repeat(63) + "]".repeat(63) + "}",
    """{"id":"a","x":""" + "[".repeat(64) + "]".repeat(64) + "}",
    "{\"id\":\"a\",\"x\":" + "[".repeat(10_000),
    "{\"id\":\"a\",\"x\":" + "[".repeat(10_000) + "]".repeat(10_000) + "}",
    "{\"id\":\"a\",\"x\":\"" + "[".repeat(10_000) + "\"}",
)

private val replyBodyInputs: List<Triple<String, ReplyTo?, Boolean>> = listOf(
    // A plain message keeps its string body
    Triple("hello", null, false),
    Triple("", null, false),
    Triple("{\"text\":\"looks like JSON\"}", null, false),
    Triple("[1,2]", null, false),
    Triple("a\u0000b", null, false),
    Triple("Zdravo šefe 😀 € 中文 עברית", null, false),
    Triple("a/b \"q\" \\ \n\u0001", null, false),
    // A reply is an object of the text and the quote, with U+0000 out of both
    Triple("yes", ReplyTo(REPLY_ID, REPLY_FROM, ReplyKind.TEXT, "lunch?"), true),
    Triple("yes\u0000", ReplyTo(REPLY_ID, REPLY_FROM, ReplyKind.TEXT, "lun\u0000ch?"), true),
    Triple("\u0000\u0000", ReplyTo(REPLY_ID, REPLY_FROM, ReplyKind.TEXT, "\u0000"), true),
    Triple("", ReplyTo(REPLY_ID, REPLY_FROM, ReplyKind.TEXT, "empty reply text"), true),
    Triple("look", ReplyTo(REPLY_ID, REPLY_FROM, ReplyKind.IMAGE), true),
    Triple("listen", ReplyTo(REPLY_ID, REPLY_FROM, ReplyKind.VOICE, "voice caption"), true),
    Triple("thanks", ReplyTo(REPLY_ID, REPLY_FROM, ReplyKind.FILE, "report.pdf"), true),
    Triple("Zdravo šefe 😀 € 中文 עברית", ReplyTo(REPLY_ID, REPLY_FROM, ReplyKind.TEXT, "Zdravo šefe 😀 € 中文 עברית"), true),
    Triple("a/b \"q\" \\ \n\u0001  ", ReplyTo(REPLY_ID, REPLY_FROM, ReplyKind.TEXT, "a/b \"q\" \\ \n\u0001"), true),
    // The quote's snippet is cut after U+0000 is removed
    Triple("cut", ReplyTo(REPLY_ID, REPLY_FROM, ReplyKind.TEXT, "\u0000" + points("x", 160) + "tail"), true),
    Triple("cut", ReplyTo(REPLY_ID, REPLY_FROM, ReplyKind.IMAGE, points("😀", 200)), true),
    Triple("cut", ReplyTo(REPLY_ID, "", ReplyKind.TEXT, null), true),
    // U+0000 stays in the sender, which only the text and the snippet are cleaned of
    Triple("sender", ReplyTo(REPLY_ID, "did:\u0000x", ReplyKind.TEXT, "q"), true),
)

private val replyPreview = LinkPreview(
    url = "https://example.org/a",
    title = "Example",
    description = "A page",
    thumb = byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte(), 0xE0.toByte(), 1, 2, 3),
)
private const val TEXT_WITH_LINK = "see https://example.org/a now"

private val replySplitInputs: List<String> = listOf(
    // What is not a whole reply object comes back verbatim
    "hello",
    "",
    " ",
    "\n\t",
    "{",
    "}",
    "{}",
    """{"text":"no quote"}""",
    """{"reply_to":{"id":"a"}}""",
    """{"text":5,"reply_to":{"id":"a"}}""",
    """{"text":null,"reply_to":{"id":"a"}}""",
    """{"text":["x"],"reply_to":{"id":"a"}}""",
    """{"text":"x","reply_to":"a"}""",
    """{"text":"x","reply_to":5}""",
    """{"text":"x","reply_to":null}""",
    """{"text":"x","reply_to":["a"]}""",
    """{"text":"x","reply_to":{"id":"a"}} trailing""",
    """{"text":"x","reply_to":{"id":"a"}} // comment""",
    """{"text":"x","reply_to":{"id":"a"}} # comment""",
    """{"text":"x","reply_to":{"id":"a"}} /* c */""",
    """{"text":"x","reply_to":{"id":"a"}}""" + "\u0000",
    """{"text":"x","reply_to":{"id":"a"}}{"text":"y"}""",
    """[{"text":"x"}]""",
    "{'text':'x','reply_to':{'id':'a'}} #",
    "{text:hi,reply_to:{id:abc}}",
    "{'text':'hi','reply_to':{'id':'abc'}}",
    "{\"text\":\"hi\";\"reply_to\":{\"id\":\"abc\"}}",
    "{\"text\":\"hi\",\"reply_to\"={\"id\":\"abc\"}}",
    "{\"text\":\"hi\",\"reply_to\":{\"id\":abc}}",
    "{\"text\":\"hi\",\"reply_to\":{\"id\":\"abc\"},\"x\":nul}",
    "{\"text\":\"hi\",\"reply_to\":{\"id\":\"abc\"},\"x\":TRUE}",
    // A reply whose id is unusable keeps the text and drops the quote
    """{"text":"yes","reply_to":{"id":""}}""",
    """{"text":"yes","reply_to":{}}""",
    """{"text":"yes","reply_to":{"id":"has space"}}""",
    """{"text":"yes","reply_to":{"id":5}}""",
    JSONObject().put("text", "yes").put("reply_to", JSONObject().put("id", "a").put("from", "z".repeat(ReplyToCodec.MAX_DID_BYTES + 1))).toString(),
    // A whole reply object
    """{"text":"yes","reply_to":{"id":"orig-1","from":"did:key:zBob","kind":"image","text":"the beach"}}""",
    """{"text":"","reply_to":{"id":"orig-1"}}""",
    """{"text":"yes","reply_to":{"id":"orig-1","kind":"hologram","text":""}}""",
    """{"reply_to":{"id":"a"},"text":"order of members"}""",
    """{"text":"first","text":"second","reply_to":{"id":"a"}}""",
    """{"text":"x","reply_to":{"id":"a"},"reply_to":{"id":"b"}}""",
    """{"text":"x","reply_to":{"id":"a"},"extra":[1,2,{"y":null}]}""",
    """{"text":"hi","n":-1.5e3,"b":true,"z":null,"reply_to":{"id":"abc"}}""",
    """{"text":"hi é 😀 \/","reply_to":{"id":"abc","text":"é"}}""",
    "  {\"text\":\"yes\",\"reply_to\":{\"id\":\"a\"}}  ",
    "\n\t{\"text\":\"yes\",\"reply_to\":{\"id\":\"a\"}}\r\n",
    " {\"text\":\"yes\",\"reply_to\":{\"id\":\"a\"}}　",
    "\u0085{\"text\":\"yes\",\"reply_to\":{\"id\":\"a\"}}",
    "﻿{\"text\":\"yes\",\"reply_to\":{\"id\":\"a\"}}",
    "{\"text\":\"yes\",\"reply_to\":{\"id\":\"a\"}} ",
    // A body that holds only a link preview is its text, with no reply
    """{"text":"hi","link_preview":"x"}""",
    """{"text":"hi","link_preview":["x"]}""",
    """{"link_preview":{"url":"https://example.org/a"}}""",
    """{"text":"hi","link_preview":{"url":"https://example.org/a","title":"T"}}""",
    """{"text":"hi","link_preview":{}}""",
    """{"text":"hi","link_preview":{},"reply_to":{"id":"a"}}""",
    """{"text":"hi","link_preview":"x","reply_to":{"id":"a"}}""",
    // Depth: past 64 levels the body is plain text
    "[".repeat(10_000),
    "{\"text\":\"x\",\"reply_to\":" + "{\"a\":".repeat(10_000),
    "{\"text\":\"x\",\"reply_to\":{\"id\":\"a\",\"x\":" + "[".repeat(63) + "]".repeat(63) + "}}",
    "{\"text\":\"x\",\"reply_to\":{\"id\":\"a\",\"x\":" + "[".repeat(64) + "]".repeat(64) + "}}",
    "{\"text\":\"x\",\"reply_to\":{\"id\":\"a\",\"x\":\"" + "[".repeat(10_000) + "\"}}",
) + replyBodyInputs.mapNotNull { (text, reply, _) -> reply?.let { ReplyToCodec.bodyOf(text, it).toString() } } +
    listOf(
        ReplyToCodec.bodyOf(TEXT_WITH_LINK, null, replyPreview).toString(),
        ReplyToCodec.bodyOf(TEXT_WITH_LINK, replyCases[0], replyPreview).toString(),
    )

private fun replyJson(reply: ReplyTo?): Any = if (reply == null) {
    JSONObject.NULL
} else {
    JSONObject()
        .put("id", reply.id)
        .put("from", reply.senderId)
        .put("kind", reply.kind.wire)
        .put("text", nullable(reply.text))
}

private fun replyTo(): JSONObject {
    val encode = JSONArray()
    for (reply in replyCases) {
        encode.put(JSONObject().put("reply", replyJson(reply)).put("encoded", ReplyToCodec.encode(reply)))
    }
    val decode = JSONArray()
    for (input in replyDecodeInputs) {
        decode.put(JSONObject().put("input", nullable(input)).put("reply", replyJson(ReplyToCodec.decode(input))))
    }
    val bodyOf = JSONArray()
    for ((text, reply, _) in replyBodyInputs) {
        val body = ReplyToCodec.bodyOf(text, reply)
        bodyOf.put(
            JSONObject()
                .put("text", text)
                .put("reply", replyJson(reply))
                .put("kind", kindOf(body))
                .put("body", body.toString()),
        )
    }
    val split = JSONArray()
    for (input in replySplitInputs) {
        val result = ReplyToCodec.splitBody(input)
        split.put(JSONObject().put("body", input).put("text", result.text).put("reply", replyJson(result.replyTo)))
    }
    val snippets = JSONArray()
    for (reply in replyCases) {
        val text = reply.text ?: continue
        snippets.put(JSONObject().put("text", text).put("snippet", ReplyToCodec.snippetOf(text)))
    }
    val kinds = JSONArray()
    for (wire in listOf("text", "image", "voice", "file", "video", "TEXT", "Image", "", "hologram", " text", "text ", "text")) {
        kinds.put(JSONObject().put("wire", wire).put("kind", ReplyKind.fromWire(wire).wire))
    }
    val bounded = JSONArray()
    for (text in (replyDecodeInputs.filterNotNull() + replySplitInputs).filter { it.length <= 1_000 } + listOf("[".repeat(64), "[".repeat(65), "\"" + "[".repeat(100), "\"\\", "{\"a\":\"\\\"}", "[".repeat(10_000))) {
        bounded.put(
            JSONObject()
                .put("text", text)
                .put("exceedsDepth", JsonText.exceedsDepth(text))
                .put("isStrictBounded", JsonText.isStrictBounded(text)),
        )
    }
    return JSONObject()
        .put("maxSnippetCodePoints", ReplyToCodec.MAX_SNIPPET_CODE_POINTS)
        .put("maxDidBytes", ReplyToCodec.MAX_DID_BYTES)
        .put("encode", encode)
        .put("decode", decode)
        .put("bodyOf", bodyOf)
        .put("splitBody", split)
        .put("snippetOf", snippets)
        .put("kinds", kinds)
        .put("jsonText", bounded)
}

// ------------------------------------------------------------------ link_preview

private val jpegHead = byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte(), 0xE0.toByte(), 0, 16, 74, 70)
private const val PREVIEW_URL = "https://example.org/a"
private const val PREVIEW_TEXT = "look: $PREVIEW_URL"

private fun jpegOf(size: Int): ByteArray = byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte()) + ByteArray(size - 3) { (it % 251).toByte() }

private fun base64(bytes: ByteArray?): Any = nullable(bytes?.let { java.util.Base64.getEncoder().encodeToString(it) })

private fun previewJson(preview: LinkPreview?): Any = if (preview == null) {
    JSONObject.NULL
} else {
    JSONObject()
        .put("url", preview.url)
        .put("title", preview.title)
        .put("description", nullable(preview.description))
        .put("thumb", base64(preview.thumb))
        .put("hasThumb", preview.hasThumb)
}

private val previewUrls: List<String> = listOf(
    PREVIEW_URL,
    "HTTPS://EXAMPLE.ORG/A",
    "Https://example.org",
    "https://x",
    "https://",
    "https:/example.org",
    "http://example.org/a",
    "ftp://example.org/a",
    "example.org/a",
    "javascript:alert(1)",
    "",
    "httpſ://example.org/a",
    "https://evil.com\\@bank.com",
    "https://evil.com\\bank.com/x",
    "https://bank.com@evil.example/x",
    "https://user:pw@example.org/a",
    "https://@example.org/a",
    "https://example.org/a\\b",
    "https://example.org/@user",
    "https://example.org/a?e=a@b",
    "https://example.org?x=@a",
    "https://example.org#@a",
    "https://exam ple.org/a",
    "https://bücher.de/",
    "https://日本語.jp/a",
    "https://" + "a".repeat(2_039),
    "https://" + "a".repeat(2_040),
    "https://" + "a".repeat(2_041),
    "https://example.org/" + "😀".repeat(1_014),
    "https://example.org/" + "😀".repeat(1_015),
)

private val toJsonCases: List<LinkPreview> = listOf(
    LinkPreview(PREVIEW_URL, "Example"),
    LinkPreview(PREVIEW_URL, "Example", "A page", jpegHead),
    LinkPreview(PREVIEW_URL, "Example", ""),
    LinkPreview(PREVIEW_URL, "Example", "\u0000\u0000"),
    LinkPreview(PREVIEW_URL, "😀".repeat(250), "d".repeat(400)),
    LinkPreview(PREVIEW_URL, "t".repeat(200), "d".repeat(300)),
    LinkPreview(PREVIEW_URL, "t".repeat(201), "d".repeat(301)),
    LinkPreview(PREVIEW_URL, "😀".repeat(201), "😀".repeat(301)),
    LinkPreview("https://exam\u0000ple.org/a", "Ti\u0000tle", "de\u0000sc"),
    LinkPreview(PREVIEW_URL, "Zdravo šefe 😀 € 中文 עברית", "a/b \"q\" \\ \n\t\u0001"),
    LinkPreview(PREVIEW_URL, "T", thumb = jpegOf(32_768)),
    LinkPreview(PREVIEW_URL, "T", thumb = jpegOf(32_769)),
    LinkPreview(PREVIEW_URL, "T", thumb = jpegOf(4)),
    LinkPreview(PREVIEW_URL, "T", thumb = byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte())),
    LinkPreview(PREVIEW_URL, "T", thumb = byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47, 0, 0, 0, 0)),
    LinkPreview(PREVIEW_URL, "T", thumb = byteArrayOf()),
    LinkPreview(PREVIEW_URL, "T", thumb = jpegOf(1_000)),
    LinkPreview(PREVIEW_URL, "T", thumb = jpegOf(1_001)),
    LinkPreview(PREVIEW_URL, "T", thumb = jpegOf(1_002)),
)

/** A preview object whose members are given as they are, so a case can hold a value of any JSON type. */
private fun previewObject(
    url: Any? = PREVIEW_URL,
    title: Any? = "Example",
    description: Any? = "A page",
    thumb: Any? = base64(jpegHead),
): String = JSONObject().apply {
    url?.let { put("url", it) }
    title?.let { put("title", it) }
    description?.let { put("description", it) }
    thumb?.let { put("thumb", it) }
}.toString()

private val jpegBase64: String = java.util.Base64.getEncoder().encodeToString(jpegHead)

/** Each case is the object's text, the message text it travels with and whether the thread is a whistle. */
private val previewDecodeCases: List<Triple<String, String, Boolean>> = listOf(
    Triple(previewObject(), PREVIEW_TEXT, false),
    Triple(previewObject(), PREVIEW_TEXT, true),
    Triple(previewObject(thumb = null, description = null), PREVIEW_TEXT, false),
    Triple(previewObject(thumb = JSONObject.NULL), PREVIEW_TEXT, false),
    Triple(previewObject(description = JSONObject.NULL), PREVIEW_TEXT, false),
    Triple(previewObject(description = 5), PREVIEW_TEXT, false),
    Triple(previewObject(description = "   "), PREVIEW_TEXT, false),
    Triple(previewObject(description = "d".repeat(900)), PREVIEW_TEXT, false),
    Triple(previewObject(description = "😀".repeat(301)), PREVIEW_TEXT, false),
    Triple(previewObject(title = "t".repeat(500)), PREVIEW_TEXT, false),
    Triple(previewObject(title = "😀".repeat(250)), PREVIEW_TEXT, false),
    Triple(previewObject(title = "   "), PREVIEW_TEXT, false),
    Triple(previewObject(title = ""), PREVIEW_TEXT, false),
    Triple(previewObject(title = "\u00a0"), PREVIEW_TEXT, false),
    Triple(previewObject(title = "\u0000"), PREVIEW_TEXT, false),
    Triple(previewObject(title = "\u200B\u200B"), PREVIEW_TEXT, false),
    Triple(previewObject(title = "\u200Bx"), PREVIEW_TEXT, false),
    Triple(previewObject(title = null), PREVIEW_TEXT, false),
    Triple(previewObject(title = 5), PREVIEW_TEXT, false),
    Triple(previewObject(title = true), PREVIEW_TEXT, false),
    Triple(previewObject(title = JSONObject.NULL), PREVIEW_TEXT, false),
    Triple(previewObject(title = JSONArray().put("x")), PREVIEW_TEXT, false),
    Triple(previewObject(title = "Ti\u0000tle", description = "de\u0000sc"), PREVIEW_TEXT, false),
    Triple(previewObject(title = "Pay\u202Epal\u200B\u2066x\uFEFF", description = "a\nb\u202Ec"), PREVIEW_TEXT, false),
    Triple(previewObject(title = "a\u0000b\u0085c\u007Fd\u00ADe\u061Cf\u2060g\u00A0h\u2028i\u2029j"), PREVIEW_TEXT, false),
    Triple(previewObject(title = "a\tb\nc\rd"), PREVIEW_TEXT, false),
    Triple(previewObject(title = "A\u0301\u200D\uD83D\uDC68\u200D\uD83D\uDC69"), PREVIEW_TEXT, false),
    Triple(previewObject(title = "Zdravo šefe 😀 € 中文 עברית"), PREVIEW_TEXT, false),
    // The url
    Triple(previewObject(url = "http://example.org/a"), "x http://example.org/a y", false),
    Triple(previewObject(url = "ftp://example.org/a"), "x ftp://example.org/a y", false),
    Triple(previewObject(url = "https://"), "x https:// y", false),
    Triple(previewObject(url = "javascript:alert(1)"), "x javascript:alert(1) y", false),
    Triple(previewObject(url = "httpſ://example.org/a"), "x httpſ://example.org/a y", false),
    Triple(previewObject(url = "HTTPS://EXAMPLE.ORG/A"), "x HTTPS://EXAMPLE.ORG/A y", false),
    Triple(previewObject(url = null), PREVIEW_TEXT, false),
    Triple(previewObject(url = 5), PREVIEW_TEXT, false),
    Triple(previewObject(url = JSONObject.NULL), PREVIEW_TEXT, false),
    Triple(previewObject(), "see https://example.org/b", false),
    Triple(previewObject(), "see HTTPS://EXAMPLE.ORG/A", false),
    Triple(previewObject(), "", false),
    Triple(previewObject(), "https://example.org/", false),
    Triple(previewObject(), "https://example.org/a", false),
    Triple(previewObject(url = "https://example.org/\u00e9"), "see https://example.org/\u00e9 now", false),
    Triple(previewObject(url = "https://example.org/\u00e9"), "see https://example.org/e\u0301 now", false),
    Triple(previewObject(url = "https://example.org/e\u0301"), "see https://example.org/\u00e9 now", false),
    Triple(previewObject(url = "https://example.org/\u212A"), "see https://example.org/K now", false),
    Triple(previewObject(url = "https://example.org/😀"), "see https://example.org/😀", false),
    Triple(previewObject(url = "https://exam\u0000ple.org/a"), PREVIEW_TEXT, false),
    Triple(previewObject(url = "https://example.org/" + "a".repeat(2_040)), "https://example.org/" + "a".repeat(2_040), false),
    Triple(previewObject(url = "https://example.org/" + "a".repeat(2_028)), "https://example.org/" + "a".repeat(2_028), false),
    Triple(previewObject(url = "https://evil.com\\@bank.com"), "x https://evil.com\\@bank.com y", false),
    Triple(previewObject(url = "https://bank.com@evil.example/x"), "x https://bank.com@evil.example/x y", false),
    Triple(previewObject(url = "https://user:pw@example.org/a"), "x https://user:pw@example.org/a y", false),
    Triple(previewObject(url = "https://example.org/@user"), "x https://example.org/@user y", false),
    // The thumbnail
    Triple(previewObject(thumb = java.util.Base64.getEncoder().encodeToString(jpegOf(32_768))), PREVIEW_TEXT, false),
    Triple(previewObject(thumb = java.util.Base64.getEncoder().encodeToString(jpegOf(32_769))), PREVIEW_TEXT, false),
    Triple(previewObject(thumb = java.util.Base64.getEncoder().encodeToString(jpegOf(4))), PREVIEW_TEXT, false),
    Triple(previewObject(thumb = java.util.Base64.getEncoder().encodeToString(byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte()))), PREVIEW_TEXT, false),
    Triple(previewObject(thumb = java.util.Base64.getEncoder().encodeToString(byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A))), PREVIEW_TEXT, false),
    Triple(previewObject(thumb = ""), PREVIEW_TEXT, false),
    Triple(previewObject(thumb = "not base64 !!"), PREVIEW_TEXT, false),
    Triple(previewObject(thumb = 12), PREVIEW_TEXT, false),
    Triple(previewObject(thumb = true), PREVIEW_TEXT, false),
    Triple(previewObject(thumb = JSONObject()), PREVIEW_TEXT, false),
    Triple(previewObject(thumb = JSONArray().put(jpegBase64)), PREVIEW_TEXT, false),
    // How the JDK's basic decoder reads a thumbnail's spelling: padding optional, nothing else spared
    Triple(previewObject(thumb = jpegBase64.trimEnd('=')), PREVIEW_TEXT, false),
    Triple(previewObject(thumb = jpegBase64 + "="), PREVIEW_TEXT, false),
    Triple(previewObject(thumb = jpegBase64 + "=="), PREVIEW_TEXT, false),
    Triple(previewObject(thumb = jpegBase64.trimEnd('=') + "=="), PREVIEW_TEXT, false),
    Triple(previewObject(thumb = jpegBase64 + "\n"), PREVIEW_TEXT, false),
    Triple(previewObject(thumb = jpegBase64 + " "), PREVIEW_TEXT, false),
    Triple(previewObject(thumb = " " + jpegBase64), PREVIEW_TEXT, false),
    Triple(previewObject(thumb = jpegBase64.substring(0, 4) + "\r\n" + jpegBase64.substring(4)), PREVIEW_TEXT, false),
    Triple(previewObject(thumb = jpegBase64.replace('/', '_')), PREVIEW_TEXT, false),
    Triple(previewObject(thumb = jpegBase64.replace('+', '-')), PREVIEW_TEXT, false),
    Triple(previewObject(thumb = jpegBase64.substring(0, 8) + "====="), PREVIEW_TEXT, false),
    Triple(previewObject(thumb = jpegBase64.substring(0, 11)), PREVIEW_TEXT, false),
    Triple(previewObject(thumb = jpegBase64.substring(0, 9)), PREVIEW_TEXT, false),
    Triple(previewObject(thumb = jpegBase64.substring(0, 10)), PREVIEW_TEXT, false),
    Triple(previewObject(thumb = jpegBase64.substring(0, 5) + "=" + jpegBase64.substring(6)), PREVIEW_TEXT, false),
    Triple(previewObject(thumb = "/9j/" + "é" + "AAQSkY="), PREVIEW_TEXT, false),
    Triple(previewObject(thumb = "/9j/4AAQSkY=".replace("Y=", "Z=")), PREVIEW_TEXT, false),
    Triple(previewObject(thumb = "/9j/4AAQSkb=".replace("kb=", "kY=")), PREVIEW_TEXT, false),
    Triple("{\"url\":\"$PREVIEW_URL\",\"title\":\"T\",\"thumb\":\"/9j/4AAQSkZ=\"}", PREVIEW_TEXT, false),
    // org.json reads more than strict JSON, so the object is read as Android reads it
    Triple("{'url':'$PREVIEW_URL','title':'Single'}", PREVIEW_TEXT, false),
    Triple("{url:\"$PREVIEW_URL\",title:Bare}", PREVIEW_TEXT, false),
    Triple("{\"url\":\"$PREVIEW_URL\",\"title\":\"First\",\"title\":\"Second\"}", PREVIEW_TEXT, false),
    Triple("{\"url\":\"$PREVIEW_URL\",\"title\":\"T\",\"site\":\"example.org\",\"extra\":[1,{\"y\":null}]}", PREVIEW_TEXT, false),
    Triple("{\"title\":\"T\"}", PREVIEW_TEXT, false),
    Triple("{}", PREVIEW_TEXT, false),
)

private val storedInputs: List<String?> = listOf(
    null,
    "",
    "   ",
    "\n\t",
    "garbage",
    "[]",
    "{}",
    "[{\"url\":\"$PREVIEW_URL\",\"title\":\"T\"}]",
    """{"url":"$PREVIEW_URL","title":"T"}""",
    """{"url":"$PREVIEW_URL","title":"T","description":"D"}""",
    """{"url":"$PREVIEW_URL","title":"T","description":" "}""",
    """{"url":"$PREVIEW_URL","title":"T","description":""}""",
    """{"url":"$PREVIEW_URL","title":"T","description":5}""",
    """{"url":"$PREVIEW_URL","title":"T","has_thumb":true}""",
    """{"url":"$PREVIEW_URL","title":"T","has_thumb":false}""",
    """{"url":"$PREVIEW_URL","title":"T","has_thumb":"true"}""",
    """{"url":"$PREVIEW_URL","title":"T","has_thumb":"TRUE"}""",
    """{"url":"$PREVIEW_URL","title":"T","has_thumb":1}""",
    """{"url":"$PREVIEW_URL","title":"T","has_thumb":null}""",
    """{"url":"$PREVIEW_URL","title":"T","thumb":"/9j/4AAQSkY="}""",
    """{"url":"http://example.org/a","title":"T"}""",
    """{"url":"https://user@example.org/a","title":"T"}""",
    """{"url":"https://evil.com\\@bank.com","title":"T"}""",
    """{"url":5,"title":"T"}""",
    """{"url":"$PREVIEW_URL","title":5}""",
    """{"url":"$PREVIEW_URL"}""",
    """{"title":"T"}""",
    """{"url":"$PREVIEW_URL","title":"   "}""",
    """{"url":"$PREVIEW_URL","title":""}""",
    """{"url":"$PREVIEW_URL","title":"Pay\u202Epal"}""",
    """{"url":"$PREVIEW_URL","title":"a\nb"}""",
    JSONObject().put("url", PREVIEW_URL).put("title", "t".repeat(300)).put("description", "d".repeat(500)).toString(),
    JSONObject().put("url", PREVIEW_URL).put("title", "😀".repeat(300)).put("description", "😀".repeat(400)).toString(),
    JSONObject().put("url", "https://example.org/" + "a".repeat(2_040)).put("title", "T").toString(),
    """{"url":"$PREVIEW_URL","title":"T"} trailing""",
    """{"url":"$PREVIEW_URL","title":"T"} // comment""",
    "{'url':'$PREVIEW_URL','title':'T'}",
    "{url:\"$PREVIEW_URL\",title:T}",
    """{"url":"$PREVIEW_URL","title":"T","description":"D","has_thumb":true,"extra":[1,2]}""",
    LinkPreviewCodec.encodeStored(LinkPreview(PREVIEW_URL, "Example", "A page", jpegHead)),
    LinkPreviewCodec.encodeStored(LinkPreview(PREVIEW_URL, "Example")),
    LinkPreviewCodec.encodeStored(LinkPreview(PREVIEW_URL, "Example", hasThumb = true)),
)

private val previewBodyInputs: List<Triple<String, ReplyTo?, LinkPreview?>> = listOf(
    Triple(PREVIEW_TEXT, null, LinkPreview(PREVIEW_URL, "Example", "A page", jpegHead)),
    Triple(PREVIEW_TEXT, replyCases[0], LinkPreview(PREVIEW_URL, "Example", "A page", jpegHead)),
    Triple(PREVIEW_TEXT, null, LinkPreview(PREVIEW_URL, "Example")),
    Triple(PREVIEW_TEXT, replyCases[1], LinkPreview(PREVIEW_URL, "Example")),
    Triple(PREVIEW_TEXT, replyCases[0], null),
    Triple("plain", null, null),
    Triple("no link here", null, LinkPreview(PREVIEW_URL, "Example")),
    Triple("see https://exam\u0000ple.org/a", null, LinkPreview("https://exam\u0000ple.org/a", "Ti\u0000tle", "de\u0000sc")),
    Triple(PREVIEW_TEXT, null, LinkPreview(PREVIEW_URL, "T", thumb = jpegOf(32_768))),
    Triple(PREVIEW_TEXT, null, LinkPreview(PREVIEW_URL, "T", thumb = jpegOf(32_769))),
    Triple(PREVIEW_TEXT, null, LinkPreview(PREVIEW_URL, "T", hasThumb = true)),
    Triple(PREVIEW_TEXT, null, LinkPreview(PREVIEW_URL, "😀".repeat(250), "😀".repeat(400), jpegOf(1_000))),
    // The budget is the whole serialised object, not the text alone
    Triple("short $PREVIEW_URL", null, LinkPreview(PREVIEW_URL, "T", thumb = jpegOf(32_768))),
    Triple("$PREVIEW_URL " + "x".repeat(MessageText.MAX_CHAT_TEXT_BYTES - 22 - 100), null, LinkPreview(PREVIEW_URL, "T", thumb = jpegOf(32_768))),
    Triple("$PREVIEW_URL " + "x".repeat(MessageText.MAX_CHAT_TEXT_BYTES - 22 - 100), null, null),
    Triple("$PREVIEW_URL " + "x".repeat(MessageText.MAX_CHAT_TEXT_BYTES - 22), null, null),
    Triple("$PREVIEW_URL " + "x".repeat(MessageText.MAX_CHAT_TEXT_BYTES - 22), null, LinkPreview(PREVIEW_URL, "T")),
    Triple("$PREVIEW_URL " + "x".repeat(MessageText.MAX_CHAT_TEXT_BYTES - 22 - 80), null, LinkPreview(PREVIEW_URL, "T")),
    Triple("$PREVIEW_URL " + "x".repeat(MessageText.MAX_CHAT_TEXT_BYTES - 22 - 70), null, LinkPreview(PREVIEW_URL, "T")),
    Triple("$PREVIEW_URL " + "\"".repeat(MessageText.MAX_CHAT_TEXT_BYTES / 2 - 30), replyCases[0], null),
)

private val previewSplitInputs: List<Pair<String, Boolean>> = listOf(
    """{"text":"hi","link_preview":"x"}""" to false,
    """{"text":"hi","link_preview":["x"]}""" to false,
    """{"link_preview":{"url":"$PREVIEW_URL","title":"T"}}""" to false,
    """{"text":"look: $PREVIEW_URL","link_preview":{"url":"$PREVIEW_URL","title":"T"}}""" to false,
    """{"text":"look: $PREVIEW_URL","link_preview":{"url":"$PREVIEW_URL","title":"T"}}""" to true,
    """{"text":"hi","link_preview":{"url":"$PREVIEW_URL","title":"T"}}""" to false,
    """{"text":"hi","link_preview":{}}""" to false,
    """{"text":"hi","link_preview":{},"reply_to":{"id":"a"}}""" to false,
    """{"text":"hi","link_preview":"x","reply_to":{"id":"a"}}""" to false,
    """{"text":"look: $PREVIEW_URL","link_preview":{"url":"$PREVIEW_URL","title":"T"},"reply_to":{"id":"a"}}""" to true,
    """{"text":"look: $PREVIEW_URL","link_preview":{"url":"$PREVIEW_URL","title":"T"},"reply_to":{"id":""}}""" to false,
    """{"text":"look: $PREVIEW_URL","link_preview":{"url":"$PREVIEW_URL","title":"T"}} trailing""" to false,
    """{"text":"look: $PREVIEW_URL","link_preview":null}""" to false,
    """{"text":"look: $PREVIEW_URL","link_preview":{"url":"$PREVIEW_URL","title":"T","thumb":"$jpegBase64"}}""" to false,
    """{"text":"look: $PREVIEW_URL","link_preview":{"url":"$PREVIEW_URL","title":"T","thumb":"nope"}}""" to false,
    """{"text":"look: $PREVIEW_URL","link_preview":{"url":"$PREVIEW_URL","title":"T"},"link_preview":{"url":"$PREVIEW_URL","title":"U"}}""" to false,
    "  {\"text\":\"look: $PREVIEW_URL\",\"link_preview\":{\"url\":\"$PREVIEW_URL\",\"title\":\"T\"}}  " to false,
) + previewBodyInputs.mapNotNull { (text, reply, preview) ->
    if (reply == null && preview == null) null else ReplyToCodec.bodyOf(text, reply, preview).toString() to false
}

private fun linkPreview(): JSONObject {
    val previewable = JSONArray()
    for (url in previewUrls) {
        previewable.put(JSONObject().put("url", url).put("previewable", LinkPreviewCodec.isPreviewableUrl(url)))
    }
    val toJson = JSONArray()
    for (preview in toJsonCases) {
        toJson.put(JSONObject().put("preview", previewJson(preview)).put("json", LinkPreviewCodec.toJson(preview).toString()))
    }
    val decode = JSONArray()
    for ((json, text, isWhistle) in previewDecodeCases) {
        val result = LinkPreviewCodec.decode(JSONObject(json), text, isWhistle)
        decode.put(JSONObject().put("json", json).put("text", text).put("isWhistle", isWhistle).put("preview", previewJson(result)))
    }
    val encodeStored = JSONArray()
    for (preview in toJsonCases) {
        encodeStored.put(JSONObject().put("preview", previewJson(preview)).put("stored", LinkPreviewCodec.encodeStored(preview)))
    }
    val decodeStored = JSONArray()
    for (input in storedInputs) {
        decodeStored.put(JSONObject().put("input", nullable(input)).put("preview", previewJson(LinkPreviewCodec.decodeStored(input))))
    }
    val jpeg = JSONArray()
    for (bytes in listOf(byteArrayOf(), byteArrayOf(0xFF.toByte()), jpegOf(3), jpegOf(4), jpegHead, byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0, 0xE0.toByte()), byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47))) {
        jpeg.put(JSONObject().put("bytes", base64(bytes)).put("looksLikeJpeg", LinkPreviewCodec.looksLikeJpeg(bytes)))
    }
    val bodyOf = JSONArray()
    for ((text, reply, preview) in previewBodyInputs) {
        val body = ReplyToCodec.bodyOf(text, reply, preview)
        bodyOf.put(
            JSONObject()
                .put("text", text)
                .put("reply", replyJson(reply))
                .put("preview", previewJson(preview))
                .put("kind", kindOf(body))
                .put("body", body.toString())
                .put("isOverBudget", ReplyToCodec.isOverBudget(text, reply, preview)),
        )
    }
    val split = JSONArray()
    for ((body, isWhistle) in previewSplitInputs) {
        val result = ReplyToCodec.splitBody(body, isWhistle)
        split.put(
            JSONObject()
                .put("body", body)
                .put("isWhistle", isWhistle)
                .put("text", result.text)
                .put("reply", replyJson(result.replyTo))
                .put("preview", previewJson(result.linkPreview)),
        )
    }
    return JSONObject()
        .put("maxTitleCodePoints", LinkPreviewCodec.MAX_TITLE_CODE_POINTS)
        .put("maxDescriptionCodePoints", LinkPreviewCodec.MAX_DESCRIPTION_CODE_POINTS)
        .put("maxThumbBytes", LinkPreviewCodec.MAX_THUMB_BYTES)
        .put("maxUrlLength", LinkPreviewCodec.MAX_URL_LENGTH)
        .put("maxChatTextBytes", MessageText.MAX_CHAT_TEXT_BYTES)
        .put("previewableUrl", previewable)
        .put("toJson", toJson)
        .put("decode", decode)
        .put("encodeStored", encodeStored)
        .put("decodeStored", decodeStored)
        .put("looksLikeJpeg", jpeg)
        .put("bodyOf", bodyOf)
        .put("splitBody", split)
}
