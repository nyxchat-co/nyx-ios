package com.nyx.nyxchat.utils.logging

/**
 * Stands in for nyx-android's `utils/logging/Logger.kt`, which writes to Logcat, when
 * BackupFixtures.kt compiles `BackupStreams.kt`. It writes nothing.
 */
object Logger {
    fun w(tag: String, message: String) = Unit
}
