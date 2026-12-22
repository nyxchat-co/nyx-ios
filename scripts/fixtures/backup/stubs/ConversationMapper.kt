package com.nyx.nyxchat.data.local.database.mapper

/**
 * Stands in for nyx-android's `ConversationMapper`, which reads the participants column with Gson
 * and the entity classes; `ExportScope.load` calls it and the fixtures never do.
 */
object ConversationMapper {
    fun participantIds(participantsJson: String): List<String> = error("not used by the fixtures")

    fun currentUserIds(participantsJson: String): List<String> = error("not used by the fixtures")
}
