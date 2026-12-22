package com.nyx.nyxchat.data.local.database.entity

/** Stands in for nyx-android's `AccountEntity`, a Room entity, with the columns the backup code reads. */
data class AccountEntity(
    val displayName: String?,
    val avatar: String?,
    val mediatorDid: String?,
    val nameRev: Long = 0,
    val avatarRev: Long = 0,
)
