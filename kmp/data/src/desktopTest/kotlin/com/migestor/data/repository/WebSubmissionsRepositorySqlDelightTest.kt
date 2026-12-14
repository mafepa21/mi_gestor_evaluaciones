package com.migestor.data.repository

import app.cash.sqldelight.driver.jdbc.sqlite.JdbcSqliteDriver
import com.migestor.data.db.AppDatabase
import com.migestor.shared.repository.WebAliasEntry
import com.migestor.shared.repository.WebFormInstance
import com.migestor.shared.repository.WebLedgerEntry
import kotlinx.coroutines.test.runTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class WebSubmissionsRepositorySqlDelightTest {
    @Test
    fun `batch actions preserve form history and update archive independently`() = runTest {
        val driver = JdbcSqliteDriver(JdbcSqliteDriver.IN_MEMORY)
        AppDatabase.Schema.create(driver)
        val database = AppDatabase(driver)
        val repository = WebSubmissionsRepositorySqlDelight(database)

        repository.saveFormInstance(form("form_1"))
        repository.saveFormInstance(form("form_2"))

        repository.archiveFormInstances(listOf("form_1", "form_2"), updatedAtEpochMs = 20)
        assertTrue(repository.getFormInstance("form_1")!!.archived)
        assertTrue(repository.getFormInstance("form_2")!!.archived)

        repository.restoreArchivedFormInstances(listOf("form_1"), updatedAtEpochMs = 30)
        assertFalse(repository.getFormInstance("form_1")!!.archived)
        assertTrue(repository.getFormInstance("form_2")!!.archived)

        repository.revokeFormInstances(listOf("form_1", "form_2"), updatedAtEpochMs = 40)
        val instances = repository.listAllFormInstances().associateBy { it.formInstanceId }
        assertEquals(setOf("form_1", "form_2"), instances.keys)
        assertTrue(instances.getValue("form_1").revoked)
        assertTrue(instances.getValue("form_2").revoked)
        assertFalse(instances.getValue("form_1").archived)
        assertTrue(instances.getValue("form_2").archived)
    }

    @Test
    fun `extendFormInstanceDeadline reopens expired or revoked form without cascading aliases or ledger`() = runTest {
        val driver = JdbcSqliteDriver(JdbcSqliteDriver.IN_MEMORY)
        AppDatabase.Schema.create(driver)
        val database = AppDatabase(driver)
        val repository = WebSubmissionsRepositorySqlDelight(database)

        repository.saveFormInstance(form("form_reopen").copy(expiresAtEpochMs = 1_000, revoked = true, archived = true))
        repository.saveAliases(
            formInstanceId = "form_reopen",
            entries = listOf(WebAliasEntry(alias = "alias_1", studentId = 10, createdAtEpochMs = 1)),
        )
        repository.recordLedgerEntry(
            WebLedgerEntry(
                submissionId = "sub_1",
                formInstanceId = "form_reopen",
                alias = "alias_1",
                studentId = 10,
                status = "IMPORTED",
                rejectReason = null,
                answerCount = 5,
                clientSubmittedAtEpochMs = 500,
                importedAtEpochMs = 600,
            ),
        )

        repository.extendFormInstanceDeadline(
            formInstanceId = "form_reopen",
            newExpiresAtEpochMs = 9_999_000,
            updatedAtEpochMs = 2_000,
        )

        val updated = repository.getFormInstance("form_reopen")!!
        assertEquals(9_999_000, updated.expiresAtEpochMs)
        assertFalse(updated.revoked)
        assertFalse(updated.archived)
        assertEquals(2_000, updated.updatedAtEpochMs)
        assertEquals(1, repository.listAliases("form_reopen").size)
        assertEquals(1, repository.listLedgerForForm("form_reopen").size)
    }

    private fun form(id: String) = WebFormInstance(
        formInstanceId = id,
        classId = 1,
        columnId = "column_1",
        templateId = null,
        title = id,
        recipientPublicKey = "x25519:test",
        privateKeyRef = "keychain:$id",
        publisherPublicKey = "ed25519:test",
        expiresAtEpochMs = 1_000,
        revoked = false,
        archived = false,
        manifestJson = "{}",
        createdAtEpochMs = 1,
        updatedAtEpochMs = 1,
    )
}
