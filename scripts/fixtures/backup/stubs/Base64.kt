package android.util

/**
 * Stands in for `android.util.Base64` of the framework, which cannot initialise outside Robolectric's
 * sandbox: the android-all jar's class asks Robolectric's class handler for its static initialiser.
 * RowCodec uses `NO_WRAP` only, the standard alphabet with padding and no line breaks, which is
 * `java.util.Base64`'s basic codec.
 */
object Base64 {
    const val NO_WRAP = 2

    @JvmStatic
    fun encodeToString(input: ByteArray, flags: Int): String {
        require(flags == NO_WRAP) { "only NO_WRAP is stubbed" }
        return java.util.Base64.getEncoder().encodeToString(input)
    }

    @JvmStatic
    fun decode(str: String, flags: Int): ByteArray {
        require(flags == NO_WRAP) { "only NO_WRAP is stubbed" }
        return java.util.Base64.getDecoder().decode(str)
    }
}
