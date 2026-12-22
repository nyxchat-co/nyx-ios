package com.nyx.nyxchat.utils.logging

/**
 * Stands in for nyx-android's `utils/logging/Logger.kt`, which needs `android.util.Log`, when
 * TransportFixtures.kt runs the transport code on the JVM. The transport code only logs; nothing
 * it returns depends on a log call.
 */
object Logger {
    fun w(tag: String, message: String) = Unit
}
