package com.nyx.nyxchat.domain.control

/** Stands in for nyx-android's `ProfileCodec`, of which the backup code reads the highest revision only: `ChatTimerCodec.MAX_REV`, 2^53 - 1. */
object ProfileCodec {
    const val MAX_REV = 9_007_199_254_740_991L
}
