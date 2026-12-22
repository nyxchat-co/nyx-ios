package com.nyx.nyxchat.data.tor

import com.nyx.nyxchat.domain.tor.model.PrivacyLevel

/**
 * Stands in for nyx-android's `data/tor/MediatorRouteStore.kt`, which keeps the privacy level in
 * SharedPreferences and a StateFlow, when BackupFixtures.kt runs `BackupPrefs.kt` on the JVM. It
 * holds the level and whether one was chosen, and records every call `UserBackupPrefsStore` makes,
 * in order. The members are those of the real class that the backup code calls; `level` answers
 * `.value` like the real StateFlow.
 */
class MediatorRouteStore {
    class Level(var value: PrivacyLevel)

    val level = Level(PrivacyLevel.MAXIMUM)
    var isLevelChosen = false
    val calls = ArrayList<String>()

    fun chooseInitialLevel(chosen: PrivacyLevel) {
        calls += "chooseInitialLevel:$chosen"
        level.value = chosen
        isLevelChosen = true
    }

    fun setLevel(chosen: PrivacyLevel) {
        calls += "setLevel:$chosen"
        level.value = chosen
    }
}
