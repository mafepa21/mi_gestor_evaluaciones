package com.migestor.shared.workgroup

import kotlin.Throws

/**
 * Persistencia del historial de agrupamientos y de los comentarios de grupo/alumno
 * (migración 53). Todos los métodos `suspend` llevan `@Throws(Exception::class)` para
 * interoperabilidad segura con Swift.
 */
interface WorkGroupHistoryRepository {
    @Throws(Exception::class)
    suspend fun listSnapshotsByClass(classId: Long): List<WorkGroupHistorySnapshot>

    @Throws(Exception::class)
    suspend fun saveSnapshot(
        classId: Long,
        tabId: String,
        learningSituationId: Long?,
        title: String,
        strategy: String,
        groups: List<WorkGroupHistoryGroupDraft>,
        createdAtEpochMs: Long,
        deviceId: String?,
    ): WorkGroupHistorySnapshot

    @Throws(Exception::class)
    suspend fun updateHistoryGroupComment(historyGroupId: Long, comment: String)

    @Throws(Exception::class)
    suspend fun updateHistoryMemberFeedback(
        historyMemberId: Long,
        behaviorTag: WorkGroupFeedbackTag,
        comment: String,
    )

    @Throws(Exception::class)
    suspend fun deleteSnapshot(snapshotId: Long)

    @Throws(Exception::class)
    suspend fun listActiveFeedbackByClass(classId: Long): List<WorkGroupActiveFeedback>

    @Throws(Exception::class)
    suspend fun saveActiveFeedback(
        classId: Long,
        groupId: Long,
        studentId: Long,
        behaviorTag: WorkGroupFeedbackTag,
        comment: String,
        updatedAtEpochMs: Long,
    ): WorkGroupActiveFeedback

    @Throws(Exception::class)
    suspend fun deleteActiveFeedbackByGroup(groupId: Long)

    @Throws(Exception::class)
    suspend fun deleteActiveFeedbackByClass(classId: Long)
}
