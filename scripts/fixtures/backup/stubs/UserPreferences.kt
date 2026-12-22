package com.nyx.nyxchat.data.local.preferences

import com.nyx.nyxchat.domain.model.ThemeMode

/**
 * Stands in for nyx-android's `data/local/preferences/UserPreferences.kt`, an
 * EncryptedSharedPreferences file that needs a keystore, when BackupFixtures.kt runs
 * `BackupPrefs.kt` and `RestoreMarker.kt` on the JVM. It keeps the values in maps and records every
 * write in order, which is what the backup code's own behaviour is read from. The signatures are
 * those of the methods of the real class that the backup code calls.
 */
class UserPreferences {
    val strings = LinkedHashMap<String, String>()
    val longs = LinkedHashMap<String, Long>()
    var biometrics = false
    var lockTimeoutMs: Long? = null

    /** Every write, as `method:key=value`, in the order the backup code made it. */
    val writes = ArrayList<String>()

    fun getString(key: String, defaultValue: String? = null): String? = strings[key] ?: defaultValue

    fun saveString(key: String, value: String) {
        writes += "saveString:$key=$value"
        strings[key] = value
    }

    fun getStringsWithPrefix(prefix: String): Map<String, String> = strings.filterKeys { it.startsWith(prefix) }

    fun getAppLockTimeoutMs(defaultValue: Long): Long = lockTimeoutMs ?: defaultValue

    fun saveAppLockTimeoutMs(timeoutMs: Long) {
        writes += "saveAppLockTimeoutMs:$timeoutMs"
        lockTimeoutMs = timeoutMs
    }

    fun isBiometricsEnabled(): Boolean = biometrics

    fun saveBiometricsEnabled(enabled: Boolean) {
        writes += "saveBiometricsEnabled:$enabled"
        biometrics = enabled
    }

    fun saveLanguageCode(languageCode: String) {
        writes += "saveLanguageCode:$languageCode"
        strings["language_code"] = languageCode
    }

    fun saveThemeMode(mode: ThemeMode) {
        writes += "saveThemeMode:${mode.name}"
        strings[ThemeModeStore.KEY] = mode.name
    }

    // BackupPrefsStore.remove's target; the generator never undoes a restore, so it only records.
    fun removeValue(key: String) {
        writes += "removeValue:$key"
        strings.remove(key)
        longs.remove(key)
    }

    fun getLong(key: String, defaultValue: Long): Long = longs[key] ?: defaultValue

    fun saveLong(key: String, value: Long) {
        writes += "saveLong:$key=$value"
        longs[key] = value
    }
}
