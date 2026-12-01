package com.migestor.data

import app.cash.sqldelight.driver.jdbc.sqlite.JdbcSqliteDriver
import com.migestor.data.db.AppDatabase
import com.migestor.data.repository.WorkGroupHistoryRepositorySqlDelight
import com.migestor.shared.workgroup.WorkGroupActiveFeedback
import com.migestor.shared.workgroup.WorkGroupFeedbackTag
import com.migestor.shared.workgroup.WorkGroupHistoryGroupDraft
import com.migestor.shared.workgroup.WorkGroupHistoryMemberDraft
import kotlinx.coroutines.runBlocking
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/** Migración 53: historial de agrupamientos y comentarios de grupo/alumno. */
class WorkGroupHistoryRepositorySqlDelightTest {
    private fun createDb(): Pair<JdbcSqliteDriver, AppDatabase> {
        val driver = JdbcSqliteDriver(JdbcSqliteDriver.IN_MEMORY)
        AppDatabase.Schema.create(driver)
        return driver to AppDatabase(driver)
    }

    @Test
    fun `migracion 53 a 54 crea las tablas y es idempotente`() {
        val driver = JdbcSqliteDriver(JdbcSqliteDriver.IN_MEMORY)
        try {
            AppDatabase.Schema.create(driver)
            driver.execute(null, "DROP TABLE work_group_active_feedback", 0)
            driver.execute(null, "DROP TABLE work_group_history_members", 0)
            driver.execute(null, "DROP TABLE work_group_history_groups", 0)
            driver.execute(null, "DROP TABLE work_group_history_snapshots", 0)
            AppDatabase.Schema.migrate(driver, 53, 54)
            AppDatabase.Schema.migrate(driver, 53, 54)
            assertEquals(54L, AppDatabase.Schema.version)
        } finally {
            driver.close()
        }
    }

    @Test
    fun `guarda snapshot con grupos, miembros y comentarios y permite editar y borrar`() = runBlocking {
        val (driver, db) = createDb()
        try {
            val repo = WorkGroupHistoryRepositorySqlDelight(db)
            val saved = repo.saveSnapshot(
                classId = 100L,
                tabId = "eval_1",
                learningSituationId = 7L,
                title = "SA Voleibol",
                strategy = "skill_level",
                groups = listOf(
                    WorkGroupHistoryGroupDraft(
                        groupName = "Grupo 1",
                        order = 0,
                        comment = "Buena dinámica general",
                        members = listOf(
                            WorkGroupHistoryMemberDraft(1L, WorkGroupFeedbackTag.WORKS_WELL, "Ayuda al equipo"),
                            WorkGroupHistoryMemberDraft(2L, WorkGroupFeedbackTag.DISRUPTS, "Habla demasiado"),
                        ),
                    ),
                    WorkGroupHistoryGroupDraft(
                        groupName = "Grupo 2",
                        order = 1,
                        comment = "",
                        members = listOf(
                            WorkGroupHistoryMemberDraft(3L, WorkGroupFeedbackTag.DOES_NOT_HELP, "Poca implicación"),
                        ),
                    ),
                ),
                createdAtEpochMs = 1_700_000_000_000L,
                deviceId = "ipad-test",
            )

            assertTrue(saved.id > 0L)
            assertEquals(2, saved.groups.size)
            assertEquals(2, saved.groups[0].members.size)

            val listed = repo.listSnapshotsByClass(100L)
            assertEquals(1, listed.size)
            assertEquals("SA Voleibol", listed[0].title)
            assertEquals(7L, listed[0].learningSituationId)
            assertEquals("Buena dinámica general", listed[0].groups[0].comment)
            assertEquals(WorkGroupFeedbackTag.WORKS_WELL, listed[0].groups[0].members[0].behaviorTag)
            assertEquals(WorkGroupFeedbackTag.DISRUPTS, listed[0].groups[0].members[1].behaviorTag)

            // Editar comentario de grupo y feedback de miembro en el historial
            val groupId = listed[0].groups[1].id
            val memberId = listed[0].groups[1].members[0].id
            repo.updateHistoryGroupComment(groupId, "Mejoraron en la segunda semana")
            repo.updateHistoryMemberFeedback(memberId, WorkGroupFeedbackTag.WORKS_WELL, "Se implicó al final")

            val updated = repo.listSnapshotsByClass(100L)
            assertEquals("Mejoraron en la segunda semana", updated[0].groups[1].comment)
            assertEquals(WorkGroupFeedbackTag.WORKS_WELL, updated[0].groups[1].members[0].behaviorTag)
            assertEquals("Se implicó al final", updated[0].groups[1].members[0].comment)

            // Borrar snapshot limpia en cascada
            repo.deleteSnapshot(saved.id)
            assertTrue(repo.listSnapshotsByClass(100L).isEmpty())
        } finally {
            driver.close()
        }
    }

    @Test
    fun `guarda y limpia comentarios activos de grupo y alumno`() = runBlocking {
        val (driver, db) = createDb()
        try {
            val repo = WorkGroupHistoryRepositorySqlDelight(db)
            repo.saveActiveFeedback(
                classId = 100L,
                groupId = 50L,
                studentId = WorkGroupActiveFeedback.GROUP_LEVEL_STUDENT_ID,
                behaviorTag = WorkGroupFeedbackTag.NONE,
                comment = "Se distraen juntos",
                updatedAtEpochMs = 1_000L,
            )
            repo.saveActiveFeedback(
                classId = 100L,
                groupId = 50L,
                studentId = 12L,
                behaviorTag = WorkGroupFeedbackTag.DISRUPTS,
                comment = "Molesta en las explicaciones",
                updatedAtEpochMs = 1_000L,
            )

            val loaded = repo.listActiveFeedbackByClass(100L)
            assertEquals(2, loaded.size)

            // Guardar vacío elimina la fila
            repo.saveActiveFeedback(
                classId = 100L,
                groupId = 50L,
                studentId = 12L,
                behaviorTag = WorkGroupFeedbackTag.NONE,
                comment = "   ",
                updatedAtEpochMs = 2_000L,
            )
            val afterClear = repo.listActiveFeedbackByClass(100L)
            assertEquals(1, afterClear.size)
            assertTrue(afterClear[0].isGroupLevel)

            repo.deleteActiveFeedbackByClass(100L)
            assertTrue(repo.listActiveFeedbackByClass(100L).isEmpty())
        } finally {
            driver.close()
        }
    }
}
