package com.migestor.data.repository

import com.migestor.data.db.AppDatabase
import com.migestor.shared.workgroup.WorkGroupActiveFeedback
import com.migestor.shared.workgroup.WorkGroupFeedbackTag
import com.migestor.shared.workgroup.WorkGroupHistoryGroup
import com.migestor.shared.workgroup.WorkGroupHistoryGroupDraft
import com.migestor.shared.workgroup.WorkGroupHistoryMember
import com.migestor.shared.workgroup.WorkGroupHistoryRepository
import com.migestor.shared.workgroup.WorkGroupHistorySnapshot
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * Implementación SQLDelight del historial de agrupamientos y comentarios (migración 53).
 * Toda inserción que consulta `last_insert_rowid()` se ejecuta dentro de `db.transactionWithResult`.
 */
class WorkGroupHistoryRepositorySqlDelight(
    private val db: AppDatabase,
) : WorkGroupHistoryRepository {
    private val queries get() = db.workGroupHistoryQueries

    override suspend fun listSnapshotsByClass(classId: Long): List<WorkGroupHistorySnapshot> =
        withContext(Dispatchers.Default) {
            val snapshotRows = queries.selectHistorySnapshotsByClass(classId).executeAsList()
            if (snapshotRows.isEmpty()) return@withContext emptyList()

            val groupRows = queries.selectHistoryGroupsByClass(classId).executeAsList()
            val memberRows = queries.selectHistoryMembersByClass(classId).executeAsList()

            val membersByGroup = memberRows.groupBy { it.history_group_id }
            val groupsBySnapshot = groupRows.groupBy { it.snapshot_id }

            snapshotRows.map { sRow ->
                val groups = groupsBySnapshot[sRow.id].orEmpty().map { gRow ->
                    val members = membersByGroup[gRow.id].orEmpty().map { mRow ->
                        WorkGroupHistoryMember(
                            id = mRow.id,
                            historyGroupId = mRow.history_group_id,
                            studentId = mRow.student_id,
                            behaviorTag = WorkGroupFeedbackTag.fromStorage(mRow.behavior_tag),
                            comment = mRow.comment,
                        )
                    }
                    WorkGroupHistoryGroup(
                        id = gRow.id,
                        snapshotId = gRow.snapshot_id,
                        groupName = gRow.group_name,
                        order = gRow.sort_order.toInt(),
                        comment = gRow.comment,
                        members = members,
                    )
                }
                WorkGroupHistorySnapshot(
                    id = sRow.id,
                    classId = sRow.class_id,
                    tabId = sRow.tab_id,
                    learningSituationId = sRow.learning_situation_id,
                    title = sRow.title,
                    strategy = sRow.strategy,
                    createdAtEpochMs = sRow.created_at_epoch_ms,
                    groups = groups,
                )
            }
        }

    override suspend fun saveSnapshot(
        classId: Long,
        tabId: String,
        learningSituationId: Long?,
        title: String,
        strategy: String,
        groups: List<WorkGroupHistoryGroupDraft>,
        createdAtEpochMs: Long,
        deviceId: String?,
    ): WorkGroupHistorySnapshot = withContext(Dispatchers.Default) {
        db.transactionWithResult {
            queries.insertHistorySnapshot(
                class_id = classId,
                tab_id = tabId,
                learning_situation_id = learningSituationId,
                title = title,
                strategy = strategy,
                created_at_epoch_ms = createdAtEpochMs,
                updated_at_epoch_ms = createdAtEpochMs,
                device_id = deviceId,
            )
            val snapshotId = queries.selectLastHistorySnapshotId().executeAsOne()

            val savedGroups = groups.mapIndexed { index, groupDraft ->
                val resolvedOrder = if (groupDraft.order >= 0) groupDraft.order else index
                queries.insertHistoryGroup(
                    snapshot_id = snapshotId,
                    group_name = groupDraft.groupName,
                    sort_order = resolvedOrder.toLong(),
                    comment = groupDraft.comment.trim(),
                )
                val historyGroupId = queries.selectLastHistoryGroupId().executeAsOne()

                val savedMembers = groupDraft.members.map { memberDraft ->
                    queries.insertHistoryMember(
                        history_group_id = historyGroupId,
                        student_id = memberDraft.studentId,
                        behavior_tag = memberDraft.behaviorTag.name,
                        comment = memberDraft.comment.trim(),
                    )
                    val memberId = queries.selectLastHistoryGroupId().executeAsOne()
                    WorkGroupHistoryMember(
                        id = memberId,
                        historyGroupId = historyGroupId,
                        studentId = memberDraft.studentId,
                        behaviorTag = memberDraft.behaviorTag,
                        comment = memberDraft.comment.trim(),
                    )
                }

                WorkGroupHistoryGroup(
                    id = historyGroupId,
                    snapshotId = snapshotId,
                    groupName = groupDraft.groupName,
                    order = resolvedOrder,
                    comment = groupDraft.comment.trim(),
                    members = savedMembers,
                )
            }

            WorkGroupHistorySnapshot(
                id = snapshotId,
                classId = classId,
                tabId = tabId,
                learningSituationId = learningSituationId,
                title = title,
                strategy = strategy,
                createdAtEpochMs = createdAtEpochMs,
                groups = savedGroups,
            )
        }
    }

    override suspend fun updateHistoryGroupComment(historyGroupId: Long, comment: String) =
        withContext(Dispatchers.Default) {
            queries.updateHistoryGroupComment(
                comment = comment.trim(),
                id = historyGroupId,
            )
        }

    override suspend fun updateHistoryMemberFeedback(
        historyMemberId: Long,
        behaviorTag: WorkGroupFeedbackTag,
        comment: String,
    ) = withContext(Dispatchers.Default) {
        queries.updateHistoryMemberFeedback(
            behavior_tag = behaviorTag.name,
            comment = comment.trim(),
            id = historyMemberId,
        )
    }

    override suspend fun deleteSnapshot(snapshotId: Long) = withContext(Dispatchers.Default) {
        db.transaction {
            queries.deleteHistoryMembersBySnapshot(snapshotId)
            queries.deleteHistoryGroupsBySnapshot(snapshotId)
            queries.deleteHistorySnapshot(snapshotId)
        }
    }

    override suspend fun listActiveFeedbackByClass(classId: Long): List<WorkGroupActiveFeedback> =
        withContext(Dispatchers.Default) {
            queries.selectActiveFeedbackByClass(classId).executeAsList().map { row ->
                WorkGroupActiveFeedback(
                    classId = row.class_id,
                    groupId = row.group_id,
                    studentId = row.student_id,
                    behaviorTag = WorkGroupFeedbackTag.fromStorage(row.behavior_tag),
                    comment = row.comment,
                    updatedAtEpochMs = row.updated_at_epoch_ms,
                )
            }
        }

    override suspend fun saveActiveFeedback(
        classId: Long,
        groupId: Long,
        studentId: Long,
        behaviorTag: WorkGroupFeedbackTag,
        comment: String,
        updatedAtEpochMs: Long,
    ): WorkGroupActiveFeedback = withContext(Dispatchers.Default) {
        val trimmed = comment.trim()
        if (behaviorTag == WorkGroupFeedbackTag.NONE && trimmed.isEmpty()) {
            queries.deleteActiveFeedbackEntry(groupId, studentId)
        } else {
            queries.upsertActiveFeedback(
                class_id = classId,
                group_id = groupId,
                student_id = studentId,
                behavior_tag = behaviorTag.name,
                comment = trimmed,
                updated_at_epoch_ms = updatedAtEpochMs,
            )
        }
        WorkGroupActiveFeedback(
            classId = classId,
            groupId = groupId,
            studentId = studentId,
            behaviorTag = behaviorTag,
            comment = trimmed,
            updatedAtEpochMs = updatedAtEpochMs,
        )
    }

    override suspend fun deleteActiveFeedbackByGroup(groupId: Long) = withContext(Dispatchers.Default) {
        queries.deleteActiveFeedbackByGroup(groupId)
    }

    override suspend fun deleteActiveFeedbackByClass(classId: Long) = withContext(Dispatchers.Default) {
        queries.deleteActiveFeedbackByClass(classId)
    }
}
