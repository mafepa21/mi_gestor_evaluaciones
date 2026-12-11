package com.migestor.desktop.sync

import app.cash.sqldelight.driver.jdbc.sqlite.JdbcSqliteDriver
import com.migestor.data.db.AppDatabase
import com.migestor.data.di.KmpContainer
import com.migestor.data.sync.ModuleRecordsSync
import com.migestor.data.sync.SqlDelightSyncAdapter
import com.migestor.shared.domain.AuditTrace
import com.migestor.shared.domain.PhysicalCapacity
import com.migestor.shared.domain.PhysicalMeasurementKind
import com.migestor.shared.domain.PhysicalTestAssignment
import com.migestor.shared.domain.PhysicalTestAttempt
import com.migestor.shared.domain.PhysicalTestBattery
import com.migestor.shared.domain.PhysicalTestDefinition
import com.migestor.shared.domain.PhysicalTestResult
import com.migestor.shared.inclusion.InclusionPhase
import kotlinx.coroutines.test.runTest
import kotlinx.datetime.Instant
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class ModuleRecordsSyncTest {
    private fun newContainer(): KmpContainer {
        val driver = JdbcSqliteDriver(JdbcSqliteDriver.IN_MEMORY)
        AppDatabase.Schema.create(driver)
        return KmpContainer(driver)
    }

    /** Mismo grupo y alumno en los dos dispositivos (como tras «Igualar dispositivos»). */
    private suspend fun seed(container: KmpContainer): Pair<Long, Long> {
        val classId = container.classesRepository.saveClass(name = "2 ESO B", course = 2, description = null)
        val studentId = container.studentsRepository.saveStudent(firstName = "Ana", lastName = "López")
        return classId to studentId
    }

    private fun trace(updatedAt: Long) = AuditTrace(
        createdAt = Instant.fromEpochMilliseconds(updatedAt),
        updatedAt = Instant.fromEpochMilliseconds(updatedAt),
        deviceId = "mac",
    )

    @Test
    fun elPlanSemanalViajaPorGrupoYSemanaAunqueLosIdsNoCoincidan() = runTest {
        val mac = newContainer()
        val (classId, _) = seed(mac)
        // En el iPad ya hay otro plan con el id 1: el del Mac no debe pisarlo.
        val ipad = newContainer()
        seed(ipad)
        ipad.plannerWeekPlanRepository.save(classId = classId, year = 2026, week = 40, notes = "otra semana", updatedAtEpochMs = 1_000)
        mac.plannerWeekPlanRepository.save(classId = classId, year = 2026, week = 43, strategies = listOf("gamificacion"), notes = "Cooperativo", updatedAtEpochMs = 5_000)

        val changes = ModuleRecordsSync(mac, "mac").collect(0L).changes.filter { it.entity == ModuleRecordsSync.WEEK_PLAN }
        assertEquals(listOf("$classId|2026|43"), changes.map { it.id })
        ModuleRecordsSync(ipad, "ipad").applyAll(changes)

        val received = assertNotNull(ipad.plannerWeekPlanRepository.getPlan(classId, 2026, 43))
        assertEquals("Cooperativo", received.notes)
        assertEquals(listOf("gamificacion"), received.strategies)
        assertEquals("otra semana", ipad.plannerWeekPlanRepository.getPlan(classId, 2026, 40)?.notes)
    }

    @Test
    fun marcarHechaUnaTareaDelManualLlegaAunqueCadaDispositivoLaGenereConSuId() = runTest {
        val mac = newContainer()
        val (_, studentId) = seed(mac)
        val ipad = newContainer()
        seed(ipad)
        // El iPad generó antes otras tareas: los ids autoincrementales ya no coinciden.
        ipad.inclusionTaskRepository.insertFreeTask(studentId, "Llamar a la familia", InclusionPhase.SEPTIEMBRE, "2026-09-20", "", "2026-2027", 100)
        listOf(mac, ipad).forEach {
            it.inclusionTaskRepository.insertTemplateIfAbsent(studentId, null, "papacis", "Revisar PAPACIS", InclusionPhase.NOVIEMBRE, "2026-11-15", "2026-2027", 200)
        }
        val macTask = mac.inclusionTaskRepository.listByStudents(listOf(studentId), "2026-2027").single()
        mac.inclusionTaskRepository.setDone(macTask.id, "2026-10-22", 9_000)

        val changes = ModuleRecordsSync(mac, "mac").collect(0L).changes.filter { it.entity == ModuleRecordsSync.INCLUSION_TASK }
        val ack = ModuleRecordsSync(ipad, "ipad").applyAll(changes)
        assertEquals(1, ack.applied)

        val tasks = ipad.inclusionTaskRepository.listByStudents(listOf(studentId), "2026-2027")
        assertEquals(2, tasks.size)
        assertEquals("2026-10-22", tasks.single { it.templateKey == "papacis" }.doneAt.toString())
        assertNull(tasks.single { it.templateKey == null }.doneAt)
    }

    @Test
    fun unaTareaLibreSeCreaUnaSolaVez() = runTest {
        val ipad = newContainer()
        val (_, studentId) = seed(ipad)
        ipad.inclusionTaskRepository.insertFreeTask(studentId, "Reunión con orientación", InclusionPhase.OBSERVAR, "2026-10-01", "Llevar informe", "2026-2027", 4_000)
        val changes = ModuleRecordsSync(ipad, "ipad").collect(0L).changes.filter { it.entity == ModuleRecordsSync.INCLUSION_TASK }

        val mac = newContainer()
        seed(mac)
        val sync = ModuleRecordsSync(mac, "mac")
        sync.applyAll(changes)
        sync.applyAll(changes)
        val task = mac.inclusionTaskRepository.listByStudents(listOf(studentId), "2026-2027").single()
        assertEquals("Reunión con orientación", task.title)
        assertEquals("Llevar informe", task.notes)
    }

    @Test
    fun laFechaDeEvaluacionInicialSinFechaDeCambioSoloRellenaHuecos() = runTest {
        val mac = newContainer()
        val (classId, _) = seed(mac)
        mac.inclusionTaskRepository.setInitialEvaluationDate(classId, "2026-2027", "2026-10-10")
        val first = ModuleRecordsSync(mac, "mac")
        val baseline = first.collect(0L).changes.filter { it.entity == ModuleRecordsSync.INCLUSION_GROUP_SETTING }
        assertEquals(0L, baseline.single().updatedAtEpochMs)

        val ipad = newContainer()
        seed(ipad)
        ModuleRecordsSync(ipad, "ipad").applyAll(baseline)
        assertEquals("2026-10-10", ipad.inclusionTaskRepository.getInitialEvaluationDate(classId, "2026-2027"))

        // El iPad la cambia; la recogida antigua del Mac (fecha 0) no la devuelve atrás.
        ipad.inclusionTaskRepository.setInitialEvaluationDate(classId, "2026-2027", "2026-10-17")
        ModuleRecordsSync(ipad, "ipad").applyAll(baseline)
        assertEquals("2026-10-17", ipad.inclusionTaskRepository.getInitialEvaluationDate(classId, "2026-2027"))

        // Un cambio detectado en el Mac sí se aplica.
        mac.inclusionTaskRepository.setInitialEvaluationDate(classId, "2026-2027", "2026-10-24")
        val changed = first.collect(0L).changes.filter { it.entity == ModuleRecordsSync.INCLUSION_GROUP_SETTING }
        assertTrue(changed.single().updatedAtEpochMs > 0)
        ModuleRecordsSync(ipad, "ipad").applyAll(changed)
        assertEquals("2026-10-24", ipad.inclusionTaskRepository.getInitialEvaluationDate(classId, "2026-2027"))
    }

    @Test
    fun losResultadosDeLasPruebasFisicasLleganConSusIntentos() = runTest {
        val ipad = newContainer()
        val (classId, studentId) = seed(ipad)
        val physical = ipad.physicalTestsRepository
        physical.saveDefinition(
            PhysicalTestDefinition(
                id = "test-course-navette", name = "Course Navette", capacity = PhysicalCapacity.entries.first(),
                measurementKind = PhysicalMeasurementKind.entries.first(), unit = "paliers", higherIsBetter = true,
                attempts = 2, trace = trace(1_000),
            ),
        )
        physical.saveBattery(PhysicalTestBattery(id = "bat-1", name = "Inicial", testIds = listOf("test-course-navette"), trace = trace(1_000)))
        physical.assignBatteryToClass(
            PhysicalTestAssignment(
                id = "asg-1", batteryId = "bat-1", classId = classId, course = 2, ageFrom = null, ageTo = null,
                termLabel = "1T", dateEpochMs = 2_000, trace = trace(2_000),
            ),
        )
        physical.saveResult(
            PhysicalTestResult(
                id = "res-1", assignmentId = "asg-1", testId = "test-course-navette", classId = classId, studentId = studentId,
                rawValue = 7.5, rawText = "7.5", score = 6.0, scaleId = null, observedAtEpochMs = 3_000,
                rawColumnId = null, scoreColumnId = null, trace = trace(3_000),
            ),
            listOf(
                PhysicalTestAttempt(id = "att-1", resultId = "res-1", attemptNumber = 1, rawValue = 6.0, rawText = "6"),
                PhysicalTestAttempt(id = "att-2", resultId = "res-1", attemptNumber = 2, rawValue = 7.5, rawText = "7.5"),
            ),
        )

        val changes = ModuleRecordsSync(ipad, "ipad").collect(0L).changes
        val mac = newContainer()
        seed(mac)
        val ack = SqlDelightSyncAdapter(mac, localDeviceId = "mac").applyIncomingChangesLww(changes)
        assertEquals(0, ack.failed)

        val result = mac.physicalTestsRepository.listResultsForAssignment("asg-1").single()
        assertEquals(7.5, result.rawValue)
        assertEquals(3_000, result.trace.updatedAt.toEpochMilliseconds())
        val attempts = mac.database.appDatabaseQueries.selectPhysicalAttemptsForResult("res-1").executeAsList()
        assertEquals(listOf(6.0, 7.5), attempts.sortedBy { it.attempt_number }.map { it.raw_value })
        assertEquals(listOf("test-course-navette"), mac.physicalTestsRepository.listBatteries().single().testIds)

        // Un resultado más viejo no pisa el que ya hay.
        val stale = changes.first { it.entity == ModuleRecordsSync.PE_RESULT }.copy(
            updatedAtEpochMs = 1_000,
            payload = changes.first { it.entity == ModuleRecordsSync.PE_RESULT }.payload.replace("\"rawValue\":7.5", "\"rawValue\":1.0"),
        )
        assertEquals(1, ModuleRecordsSync(mac, "mac").applyAll(listOf(stale)).conflictsResolvedByLww)
        assertEquals(7.5, mac.physicalTestsRepository.listResultsForAssignment("asg-1").single().rawValue)
    }

    @Test
    fun borrarUnPlanSemanalEnElMacLoBorraEnElIpad() = runTest {
        val mac = newContainer()
        val (classId, _) = seed(mac)
        val planId = mac.plannerWeekPlanRepository.save(classId = classId, year = 2026, week = 43, notes = "x", updatedAtEpochMs = 5_000)
        val adapter = SqlDelightSyncAdapter(mac, localDeviceId = "mac")
        adapter.collectLocalChanges(0L)
        mac.plannerWeekPlanRepository.delete(planId)
        val delete = adapter.collectLocalChanges(0L).single { it.entity == ModuleRecordsSync.WEEK_PLAN && it.op == "delete" }

        val ipad = newContainer()
        seed(ipad)
        ipad.plannerWeekPlanRepository.save(classId = classId, year = 2026, week = 43, notes = "x", updatedAtEpochMs = 5_000)
        ModuleRecordsSync(ipad, "ipad").applyAll(listOf(delete))
        assertNull(ipad.plannerWeekPlanRepository.getPlan(classId, 2026, 43))
    }

    @Test
    fun formulariosWebYEntregasSincronizanEntreMacEIpadSinPerderAliasNiLedger() = runTest {
        val mac = newContainer()
        val (classId, studentId) = seed(mac)
        mac.notebookConfigRepository.saveColumn(
            classId,
            com.migestor.shared.domain.NotebookColumnDefinition(
                id = "col-auto",
                title = "Autoevaluación",
                type = com.migestor.shared.domain.NotebookColumnType.NUMERIC,
            ),
        )
        val now = 10_000L
        mac.webSubmissionsRepository.saveFormInstance(
            com.migestor.shared.repository.WebFormInstance(
                formInstanceId = "form-1",
                classId = classId,
                columnId = "col-auto",
                templateId = null,
                title = "Auto SA 1",
                recipientPublicKey = "x25519:pub",
                privateKeyRef = "llavero://entregas-web/form-1",
                publisherPublicKey = "ed25519:pub",
                expiresAtEpochMs = 90_000L,
                revoked = false,
                archived = false,
                manifestJson = "{\"formInstanceId\":\"form-1\"}",
                mode = "self",
                createdAtEpochMs = now,
                updatedAtEpochMs = now,
            ),
        )
        mac.webSubmissionsRepository.saveAliases(
            "form-1",
            listOf(com.migestor.shared.repository.WebAliasEntry("alias-1", studentId, now)),
        )
        mac.webSubmissionsRepository.recordLedgerEntry(
            com.migestor.shared.repository.WebLedgerEntry(
                submissionId = "sub-1",
                formInstanceId = "form-1",
                alias = "alias-1",
                studentId = studentId,
                status = "IMPORTED",
                rejectReason = null,
                answerCount = 3,
                clientSubmittedAtEpochMs = 11_000L,
                importedAtEpochMs = 12_000L,
            ),
        )

        val changes = ModuleRecordsSync(mac, "mac").collect(0L).changes
            .filter { it.entity == ModuleRecordsSync.WEB_FORM_BUNDLE }
        assertEquals(1, changes.size)

        val ipad = newContainer()
        val (ipadClassId, ipadStudentId) = seed(ipad)
        ipad.notebookConfigRepository.saveColumn(
            ipadClassId,
            com.migestor.shared.domain.NotebookColumnDefinition(
                id = "col-auto",
                title = "Autoevaluación",
                type = com.migestor.shared.domain.NotebookColumnType.NUMERIC,
            ),
        )

        val ack = ModuleRecordsSync(ipad, "ipad").applyAll(changes)
        assertEquals(0, ack.failed)
        val synced = ipad.webSubmissionsRepository.getFormInstance("form-1")
        assertNotNull(synced)
        assertEquals("Auto SA 1", synced.title)
        assertEquals(listOf("alias-1"), ipad.webSubmissionsRepository.listAliases("form-1").map { it.alias })
        assertEquals(ipadStudentId, ipad.webSubmissionsRepository.listAliases("form-1").single().studentId)
        assertEquals(11_000L, ipad.webSubmissionsRepository.listLedgerForForm("form-1").single().clientSubmittedAtEpochMs)
    }

    @Test
    fun sqlDelightSyncAdapterAplicaWebFormBundleAunqueLlegueAntesQueSusPadres() = runTest {
        val mac = newContainer()
        val (classId, studentId) = seed(mac)
        mac.classesRepository.addStudentToClass(classId, studentId)
        val columnId = "col-form-batch"
        mac.notebookConfigRepository.saveColumn(
            classId,
            com.migestor.shared.domain.NotebookColumnDefinition(
                id = columnId,
                title = "Autoevaluación batch",
                type = com.migestor.shared.domain.NotebookColumnType.NUMERIC,
                inputKind = com.migestor.shared.domain.NotebookCellInputKind.STRUCTURED_FORM,
            ),
        )
        val templateId = "tpl-batch"
        val itemId = "item-batch-1"
        mac.notebookInstrumentsRepository.saveTemplate(
            com.migestor.shared.domain.NotebookInstrumentTemplate(
                id = templateId,
                classId = classId,
                columnId = columnId,
                title = "Formulario batch",
                kind = com.migestor.shared.domain.NotebookInstrumentTemplateKind.FORM,
                inputKind = com.migestor.shared.domain.NotebookCellInputKind.STRUCTURED_FORM,
            ),
            listOf(
                com.migestor.shared.domain.NotebookInstrumentItem(
                    id = itemId,
                    templateId = templateId,
                    key = "k1",
                    title = "Pregunta 1",
                    type = com.migestor.shared.domain.NotebookInstrumentItemType.CHECK,
                    order = 0,
                ),
            ),
        )
        val now = 20_000L
        mac.webSubmissionsRepository.saveFormInstance(
            com.migestor.shared.repository.WebFormInstance(
                formInstanceId = "form-batch",
                classId = classId,
                columnId = columnId,
                templateId = templateId,
                title = "Batch SA",
                recipientPublicKey = "x25519:pub",
                privateKeyRef = "llavero://entregas-web/form-batch",
                publisherPublicKey = "ed25519:pub",
                expiresAtEpochMs = 90_000L,
                revoked = false,
                archived = false,
                manifestJson = "{\"formInstanceId\":\"form-batch\"}",
                mode = "self",
                createdAtEpochMs = now,
                updatedAtEpochMs = now,
            ),
        )
        mac.webSubmissionsRepository.saveAliases(
            "form-batch",
            listOf(com.migestor.shared.repository.WebAliasEntry("alias-b1", studentId, now)),
        )
        mac.webSubmissionsRepository.saveItemMap(
            "form-batch",
            listOf(com.migestor.shared.repository.WebItemMapEntry("w-item-1", itemId, "CHECK")),
        )

        val collected = SqlDelightSyncAdapter(mac, "mac").collectLocalChanges(0L)
        val reordered = collected.sortedBy { if (it.entity == ModuleRecordsSync.WEB_FORM_BUNDLE) 0 else 1 }
        assertEquals(ModuleRecordsSync.WEB_FORM_BUNDLE, reordered.first().entity)

        val ipad = newContainer()
        val ack = SqlDelightSyncAdapter(ipad, "ipad").applyIncomingChangesLww(reordered)
        assertEquals(0, ack.failed)
        assertNotNull(ipad.webSubmissionsRepository.getFormInstance("form-batch"))
        assertEquals(listOf("alias-b1"), ipad.webSubmissionsRepository.listAliases("form-batch").map { it.alias })
        assertEquals(listOf(itemId), ipad.webSubmissionsRepository.listItemMap("form-batch").map { it.itemId })
    }

    @Test
    fun fusionDeAliasWebPorMismoAlumnoNoFallaRestriccionUnica() = runTest {
        val mac = newContainer()
        val (classId, studentId) = seed(mac)
        val ipad = newContainer()
        val (ipadClassId, ipadStudentId) = seed(ipad)
        val col = com.migestor.shared.domain.NotebookColumnDefinition(
            id = "col-alias",
            title = "Auto alias",
            type = com.migestor.shared.domain.NotebookColumnType.NUMERIC,
        )
        mac.notebookConfigRepository.saveColumn(classId, col)
        ipad.notebookConfigRepository.saveColumn(ipadClassId, col)

        ipad.webSubmissionsRepository.saveFormInstance(
            com.migestor.shared.repository.WebFormInstance(
                formInstanceId = "form-alias",
                classId = ipadClassId,
                columnId = "col-alias",
                templateId = null,
                title = "Auto",
                recipientPublicKey = "x25519:pub",
                privateKeyRef = "llavero://entregas-web/form-alias",
                publisherPublicKey = "ed25519:pub",
                expiresAtEpochMs = 90_000L,
                revoked = false,
                archived = false,
                manifestJson = "{}",
                mode = "self",
                createdAtEpochMs = 1_000L,
                updatedAtEpochMs = 1_000L,
            ),
        )
        ipad.webSubmissionsRepository.saveAliases(
            "form-alias",
            listOf(com.migestor.shared.repository.WebAliasEntry("alias-old", ipadStudentId, 1_000L)),
        )

        mac.webSubmissionsRepository.saveFormInstance(
            com.migestor.shared.repository.WebFormInstance(
                formInstanceId = "form-alias",
                classId = classId,
                columnId = "col-alias",
                templateId = null,
                title = "Auto",
                recipientPublicKey = "x25519:pub",
                privateKeyRef = "llavero://entregas-web/form-alias",
                publisherPublicKey = "ed25519:pub",
                expiresAtEpochMs = 90_000L,
                revoked = false,
                archived = false,
                manifestJson = "{}",
                mode = "self",
                createdAtEpochMs = 1_000L,
                updatedAtEpochMs = 2_000L,
            ),
        )
        mac.webSubmissionsRepository.saveAliases(
            "form-alias",
            listOf(com.migestor.shared.repository.WebAliasEntry("alias-new", studentId, 2_000L)),
        )

        val changes = ModuleRecordsSync(mac, "mac").collect(0L).changes
            .filter { it.entity == ModuleRecordsSync.WEB_FORM_BUNDLE }
        val ack = ModuleRecordsSync(ipad, "ipad").applyAll(changes)
        assertEquals(0, ack.failed)
        val mergedAliases = ipad.webSubmissionsRepository.listAliases("form-alias")
        assertEquals(1, mergedAliases.size)
        assertEquals(ipadStudentId, mergedAliases.single().studentId)
    }

    @Test
    fun tareaWebHistoricaSinColumnaSincronizaConForeignKeysDesactivadasSinFallar() = runTest {
        val mac = newContainer()
        val (classId, _) = seed(mac)
        mac.webSubmissionsRepository.saveFormInstance(
            com.migestor.shared.repository.WebFormInstance(
                formInstanceId = "form-orphan-col",
                classId = classId,
                columnId = "col-borrada",
                templateId = null,
                title = "Tarea histórica",
                recipientPublicKey = "x25519:pub",
                privateKeyRef = "llavero://entregas-web/form-orphan-col",
                publisherPublicKey = "ed25519:pub",
                expiresAtEpochMs = 90_000L,
                revoked = false,
                archived = false,
                manifestJson = "{}",
                mode = "self",
                createdAtEpochMs = 5_000L,
                updatedAtEpochMs = 5_000L,
            ),
        )

        val changes = ModuleRecordsSync(mac, "mac").collect(0L).changes
            .filter { it.entity == ModuleRecordsSync.WEB_FORM_BUNDLE }
        assertEquals(1, changes.size)

        val ipad = newContainer()
        seed(ipad)
        val ack = ModuleRecordsSync(ipad, "ipad").applyAll(changes)
        assertEquals(0, ack.failed)
        assertNotNull(ipad.webSubmissionsRepository.getFormInstance("form-orphan-col"))
    }

    @Test
    fun collectIncrementalOmiteWebFormBundleSinCambiosYEmiteAlLlegarNuevaEntrega() = runTest {
        val mac = newContainer()
        val (classId, studentId) = seed(mac)
        mac.webSubmissionsRepository.saveFormInstance(
            com.migestor.shared.repository.WebFormInstance(
                formInstanceId = "form-inc",
                classId = classId,
                columnId = "col-inc",
                templateId = null,
                title = "Incremental",
                recipientPublicKey = "x25519:pub",
                privateKeyRef = "llavero://entregas-web/form-inc",
                publisherPublicKey = "ed25519:pub",
                expiresAtEpochMs = 90_000L,
                revoked = false,
                archived = false,
                manifestJson = "{}",
                mode = "self",
                createdAtEpochMs = 5_000L,
                updatedAtEpochMs = 5_000L,
            ),
        )
        mac.webSubmissionsRepository.saveAliases(
            "form-inc",
            listOf(com.migestor.shared.repository.WebAliasEntry("alias-inc", studentId, 5_000L)),
        )

        val emptyIncremental = ModuleRecordsSync(mac, "mac").collect(5_000L).changes
            .filter { it.entity == ModuleRecordsSync.WEB_FORM_BUNDLE }
        assertTrue(emptyIncremental.isEmpty())

        mac.webSubmissionsRepository.recordLedgerEntry(
            com.migestor.shared.repository.WebLedgerEntry(
                submissionId = "sub-inc-1",
                formInstanceId = "form-inc",
                alias = "alias-inc",
                studentId = studentId,
                status = "IMPORTED",
                rejectReason = null,
                answerCount = 2,
                clientSubmittedAtEpochMs = 6_000L,
                importedAtEpochMs = 7_000L,
            ),
        )

        val updatedIncremental = ModuleRecordsSync(mac, "mac").collect(5_000L).changes
            .filter { it.entity == ModuleRecordsSync.WEB_FORM_BUNDLE }
        assertEquals(1, updatedIncremental.size)
        assertTrue(updatedIncremental.single().payload.contains("alias-inc"))
        assertTrue(updatedIncremental.single().payload.contains("sub-inc-1"))
    }
}
