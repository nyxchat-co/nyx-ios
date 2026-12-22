package com.nyx.nyxchat.data.local.database.dao

import com.nyx.nyxchat.data.local.database.entity.AccountEntity

/**
 * Stands in for nyx-android's `AccountDao`, a Room DAO over the `account` row, when BackupFixtures.kt
 * runs `BackupPrefs.kt` on the JVM. It holds the row in memory and records its writes in the list
 * the preferences stub records into, so the order of the backup code's calls across both is kept.
 * The signatures are those of the methods of the real interface that the backup code calls.
 */
class AccountDao(private val writes: MutableList<String> = ArrayList()) {
    var account: AccountEntity? = null

    suspend fun get(): AccountEntity? = account

    suspend fun setMediatorDid(mediatorDid: String?) {
        writes += "setMediatorDid:$mediatorDid"
        account = held().copy(mediatorDid = mediatorDid)
    }

    suspend fun setNameRev(nameRev: Long) {
        writes += "setNameRev:$nameRev"
        account = held().copy(nameRev = nameRev)
    }

    suspend fun setAvatarRev(avatarRev: Long) {
        writes += "setAvatarRev:$avatarRev"
        account = held().copy(avatarRev = avatarRev)
    }

    private fun held() = account ?: AccountEntity(displayName = null, avatar = null, mediatorDid = null)
}
