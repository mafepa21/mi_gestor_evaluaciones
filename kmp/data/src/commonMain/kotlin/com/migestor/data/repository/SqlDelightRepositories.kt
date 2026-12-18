package com.migestor.data.repository

import app.cash.sqldelight.coroutines.asFlow
import app.cash.sqldelight.coroutines.mapToList
import app.cash.sqldelight.coroutines.mapToOne
import com.migestor.data.db.AppDatabase
import com.migestor.shared.domain.Attendance
import com.migestor.shared.domain.AcademicYear
import com.migestor.shared.domain.AcademicYearStatus
import com.migestor.shared.domain.AuditTrace
import com.migestor.shared.domain.BackupEntry
import com.migestor.shared.domain.CalendarEvent
import com.migestor.shared.domain.CompetencyCriterion
import com.migestor.shared.domain.ConfigTemplate
import com.migestor.shared.domain.ConfigTemplateKind
import com.migestor.shared.domain.ConfigTemplateVersion
import com.migestor.shared.domain.DashboardStats
import com.migestor.shared.domain.Evaluation
import com.migestor.shared.domain.EvaluationCompetencyLink
import com.migestor.shared.domain.Grade
import com.migestor.shared.domain.Incident
import com.migestor.shared.domain.Period
import com.migestor.shared.domain.NotebookAverageExplanation
import com.migestor.shared.domain.NotebookCellAuditAction
import com.migestor.shared.domain.NotebookCellAuditEvent
import com.migestor.shared.domain.PersistedNotebookCell
import com.migestor.shared.domain.PlanningSession
import com.migestor.shared.domain.Rubric
import com.migestor.shared.domain.RubricAssessment
import com.migestor.shared.domain.RubricCriterion
import com.migestor.shared.domain.RubricCriterionWithLevels
import com.migestor.shared.domain.RubricDetail
import com.migestor.shared.domain.RubricLevel
import com.migestor.shared.domain.SchoolClass
import com.migestor.shared.domain.SessionStatus
import com.migestor.shared.domain.Student
import com.migestor.shared.domain.StudentSex
import com.migestor.shared.domain.StudentSexSource
import com.migestor.shared.domain.StudentSupportMeasure
import com.migestor.shared.domain.StudentTermTeacherNote
import com.migestor.shared.domain.StudentTutoringSession
import com.migestor.shared.domain.TeacherTermNoteKeys
import com.migestor.shared.domain.Meeting
import com.migestor.shared.domain.MeetingAgreement
import com.migestor.shared.domain.MeetingType
import com.migestor.shared.domain.PlannerWeekPlan
import com.migestor.shared.domain.SupportMeasureIntensity
import com.migestor.shared.domain.SupportMeasureLevel
import com.migestor.shared.domain.SupportMeasureType
import com.migestor.shared.domain.TutoringChannel
import com.migestor.shared.domain.Subject
import com.migestor.shared.domain.TeachingUnit
import com.migestor.shared.util.IsoWeekHelper
import com.migestor.shared.repository.AttendanceRepository
import com.migestor.shared.repository.AcademicYearsRepository
import com.migestor.shared.repository.BackupMetadataRepository
import com.migestor.shared.repository.CalendarRepository
import com.migestor.shared.repository.ClassesRepository
import com.migestor.shared.repository.CompetenciesRepository
import com.migestor.shared.repository.ConfigurationTemplateRepository
import com.migestor.shared.repository.CourseOverview
import com.migestor.shared.repository.DashboardRepository
import com.migestor.shared.repository.DashboardTodaySnapshot
import com.migestor.shared.repository.EvaluationsRepository
import com.migestor.shared.repository.GradesRepository
import com.migestor.shared.repository.IncidentsRepository
import com.migestor.shared.repository.NotebookCellsRepository
import com.migestor.shared.repository.PendingEvaluationsSummary
import com.migestor.shared.repository.PlannerRepository
import com.migestor.shared.repository.RubricsRepository
import com.migestor.shared.repository.StudentsRepository
import com.migestor.shared.repository.StudentSupportMeasureRepository
import com.migestor.shared.repository.StudentTermTeacherNoteRepository
import com.migestor.shared.repository.StudentTutoringSessionRepository
import com.migestor.shared.repository.MeetingRepository
import com.migestor.shared.repository.PlannerWeekPlanRepository
import com.migestor.shared.repository.StudentProfileSnapshot
import com.migestor.shared.repository.AITrendsRepository
import com.migestor.shared.repository.StudentGradeHistoryPoint
import com.migestor.shared.repository.StudentAttendanceStats
import com.migestor.shared.repository.StudentIncidentPoint
import com.migestor.shared.repository.CompetencyCoveragePoint
import com.migestor.shared.repository.SubjectsRepository
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.map
import kotlinx.datetime.Clock
import kotlinx.datetime.Instant
import kotlinx.datetime.LocalDate

private fun studentSexOrDefault(value: String): StudentSex {
    return runCatching { StudentSex.valueOf(value) }.getOrDefault(StudentSex.UNSPECIFIED)
}

private fun studentSexSourceOrDefault(value: String): StudentSexSource {
    return runCatching { StudentSexSource.valueOf(value) }.getOrDefault(StudentSexSource.UNKNOWN)
}

private fun localDateOrNull(value: String?): LocalDate? {
    return value?.let { runCatching { LocalDate.parse(it) }.getOrNull() }
}

private inline fun <reified T : Enum<T>> enumValueOfOrNull(value: String): T? {
    return runCatching { enumValueOf<T>(value) }.getOrNull()
}

private fun academicYearStatusOrDefault(value: String): AcademicYearStatus {
    return runCatching { AcademicYearStatus.valueOf(value) }.getOrDefault(AcademicYearStatus.ACTIVE)
}

private fun mapAcademicYearRow(
    id: Long,
    centerId: Long,
    name: String,
    startEpochMs: Long,
    endEpochMs: Long,
    status: String,
    isActive: Long,
    archivedAtEpochMs: Long?,
    authorUserId: Long?,
    createdAtEpochMs: Long,
    updatedAtEpochMs: Long,
    associatedGroupId: Long?,
    deviceId: String?,
    syncVersion: Long,
): AcademicYear {
    return AcademicYear(
        id = id,
        centerId = centerId,
        name = name,
        startAt = Instant.fromEpochMilliseconds(startEpochMs),
        endAt = Instant.fromEpochMilliseconds(endEpochMs),
        status = academicYearStatusOrDefault(status),
        isActive = isActive != 0L,
        archivedAt = archivedAtEpochMs?.let { Instant.fromEpochMilliseconds(it) },
        trace = AuditTrace(
            authorUserId = authorUserId,
            createdAt = Instant.fromEpochMilliseconds(createdAtEpochMs),
            updatedAt = Instant.fromEpochMilliseconds(updatedAtEpochMs),
            associatedGroupId = associatedGroupId,
            deviceId = deviceId,
            syncVersion = syncVersion,
        )
    )
}

class AcademicYearsRepositorySqlDelight(
    private val db: AppDatabase,
) : AcademicYearsRepository {
    override fun observeAcademicYears(): Flow<List<AcademicYear>> {
        return db.appDatabaseQueries
            .selectAllAcademicYears()
            .asFlow()
            .mapToList(Dispatchers.Default)
            .map { rows ->
                rows.map {
                    mapAcademicYearRow(
                        id = it.id,
                        centerId = it.center_id,
                        name = it.name,
                        startEpochMs = it.start_epoch_ms,
                        endEpochMs = it.end_epoch_ms,
                        status = it.status,
                        isActive = it.is_active,
                        archivedAtEpochMs = it.archived_at_epoch_ms,
                        authorUserId = it.author_user_id,
                        createdAtEpochMs = it.created_at_epoch_ms,
                        updatedAtEpochMs = it.updated_at_epoch_ms,
                        associatedGroupId = it.associated_group_id,
                        deviceId = it.device_id,
                        syncVersion = it.sync_version,
                    )
                }
            }
    }

    override suspend fun listAcademicYears(): List<AcademicYear> = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectAllAcademicYears().executeAsList().map {
            mapAcademicYearRow(
                id = it.id,
                centerId = it.center_id,
                name = it.name,
                startEpochMs = it.start_epoch_ms,
                endEpochMs = it.end_epoch_ms,
                status = it.status,
                isActive = it.is_active,
                archivedAtEpochMs = it.archived_at_epoch_ms,
                authorUserId = it.author_user_id,
                createdAtEpochMs = it.created_at_epoch_ms,
                updatedAtEpochMs = it.updated_at_epoch_ms,
                associatedGroupId = it.associated_group_id,
                deviceId = it.device_id,
                syncVersion = it.sync_version,
            )
        }
    }

    override suspend fun getActiveAcademicYear(): AcademicYear? = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectActiveAcademicYear().executeAsOneOrNull()?.let {
            mapAcademicYearRow(
                id = it.id,
                centerId = it.center_id,
                name = it.name,
                startEpochMs = it.start_epoch_ms,
                endEpochMs = it.end_epoch_ms,
                status = it.status,
                isActive = it.is_active,
                archivedAtEpochMs = it.archived_at_epoch_ms,
                authorUserId = it.author_user_id,
                createdAtEpochMs = it.created_at_epoch_ms,
                updatedAtEpochMs = it.updated_at_epoch_ms,
                associatedGroupId = it.associated_group_id,
                deviceId = it.device_id,
                syncVersion = it.sync_version,
            )
        }
    }

    override suspend fun createAcademicYear(
        name: String,
        startEpochMs: Long,
        endEpochMs: Long,
        centerId: Long?,
        makeActive: Boolean,
    ): Long = withContext(Dispatchers.Default) {
        val now = Clock.System.now().toEpochMilliseconds()
        val resolvedCenterId = centerId ?: db.appDatabaseQueries.selectAllCenters().executeAsList().firstOrNull()?.id
            ?: db.transactionWithResult {
                db.appDatabaseQueries.upsertCenter(
                    id = null,
                    code = "default-center",
                    name = "Centro principal",
                    author_user_id = null,
                    created_at_epoch_ms = now,
                    updated_at_epoch_ms = now,
                    associated_group_id = null,
                    device_id = null,
                    sync_version = 0L,
                )
                db.appDatabaseQueries.lastInsertedId().executeAsOne()
            }
        db.transactionWithResult {
            if (makeActive) {
                db.appDatabaseQueries.deactivateAcademicYears(now, now)
            }
            db.appDatabaseQueries.upsertAcademicYear(
                id = null,
                center_id = resolvedCenterId,
                name = name,
                start_epoch_ms = startEpochMs,
                end_epoch_ms = endEpochMs,
                status = if (makeActive) AcademicYearStatus.ACTIVE.name else AcademicYearStatus.ARCHIVED.name,
                is_active = if (makeActive) 1L else 0L,
                archived_at_epoch_ms = null,
                author_user_id = null,
                created_at_epoch_ms = now,
                updated_at_epoch_ms = now,
                associated_group_id = null,
                device_id = null,
                sync_version = 0L,
            )
            db.appDatabaseQueries.lastInsertedId().executeAsOne()
        }
    }

    override suspend fun upsertAcademicYear(
        id: Long,
        centerId: Long,
        name: String,
        startEpochMs: Long,
        endEpochMs: Long,
        status: String,
        isActive: Boolean,
        archivedAtEpochMs: Long?,
        updatedAtEpochMs: Long,
        deviceId: String?,
        syncVersion: Long,
    ): Long = withContext(Dispatchers.Default) {
        val now = if (updatedAtEpochMs > 0) updatedAtEpochMs else Clock.System.now().toEpochMilliseconds()
        db.transactionWithResult {
            if (isActive) {
                db.appDatabaseQueries.deactivateAcademicYears(now, now)
            }
            db.appDatabaseQueries.upsertAcademicYear(
                id = id,
                center_id = centerId,
                name = name,
                start_epoch_ms = startEpochMs,
                end_epoch_ms = endEpochMs,
                status = status,
                is_active = if (isActive) 1L else 0L,
                archived_at_epoch_ms = archivedAtEpochMs,
                author_user_id = null,
                created_at_epoch_ms = now,
                updated_at_epoch_ms = now,
                associated_group_id = null,
                device_id = deviceId,
                sync_version = syncVersion,
            )
            id
        }
    }

    override suspend fun setActiveAcademicYear(academicYearId: Long) = withContext(Dispatchers.Default) {
        val now = Clock.System.now().toEpochMilliseconds()
        val target = db.appDatabaseQueries.selectAcademicYearById(academicYearId).executeAsOneOrNull()
            ?: error("Curso escolar no encontrado.")
        check(target.status != AcademicYearStatus.TRASHED.name) {
            "No se puede activar un curso escolar en papelera."
        }
        db.transaction {
            db.appDatabaseQueries.deactivateAcademicYears(now, now)
            db.appDatabaseQueries.activateAcademicYear(now, academicYearId)
        }
    }

    override suspend fun archiveAcademicYear(academicYearId: Long) = withContext(Dispatchers.Default) {
        val now = Clock.System.now().toEpochMilliseconds()
        val year = db.appDatabaseQueries.selectAcademicYearById(academicYearId).executeAsOneOrNull()
            ?: error("Curso escolar no encontrado.")
        check(year.is_active == 0L) {
            "No se puede archivar el curso activo. Activa primero otro curso escolar."
        }
        check(year.status != AcademicYearStatus.TRASHED.name) {
            "No se puede archivar un curso escolar en papelera."
        }
        db.appDatabaseQueries.archiveAcademicYear(now, now, academicYearId)
    }

    override suspend fun trashAcademicYear(academicYearId: Long) = withContext(Dispatchers.Default) {
        val now = Clock.System.now().toEpochMilliseconds()
        val year = db.appDatabaseQueries.selectAcademicYearById(academicYearId).executeAsOneOrNull()
            ?: error("Curso escolar no encontrado.")
        check(year.is_active == 0L) {
            "No se puede mover a papelera el curso activo."
        }
        db.appDatabaseQueries.trashAcademicYear(now, academicYearId)
    }

    override suspend fun deleteArchivedAcademicYear(academicYearId: Long) = withContext(Dispatchers.Default) {
        val year = db.appDatabaseQueries.selectAcademicYearById(academicYearId).executeAsOneOrNull()
            ?: error("Curso escolar no encontrado.")
        check(year.is_active == 0L && year.status != AcademicYearStatus.ACTIVE.name) {
            "Solo se pueden eliminar cursos no activos."
        }
        db.transaction {
            db.appDatabaseQueries.deleteClassesByAcademicYear(academicYearId)
            db.appDatabaseQueries.deleteArchivedAcademicYear(academicYearId)
        }
    }

    override suspend fun enrollmentCount(academicYearId: Long): Long = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.countEnrollmentsByAcademicYear(academicYearId).executeAsOne()
    }
}

class StudentsRepositorySqlDelight(
    private val db: AppDatabase,
) : StudentsRepository {
    override fun observeStudents(): Flow<List<Student>> {
        return db.appDatabaseQueries
            .selectAllStudents()
            .asFlow()
            .mapToList(Dispatchers.Default)
            .map { rows ->
                rows.map {
                    Student(
                        id = it.id,
                        firstName = it.first_name,
                        lastName = it.last_name,
                        email = it.email,
                        photoPath = it.photo_path,
                        isInjured = it.is_injured != 0L,
                        sex = studentSexOrDefault(it.sex),
                        sexSource = studentSexSourceOrDefault(it.sex_source),
                        birthDate = localDateOrNull(it.birth_date_iso),
                        trace = AuditTrace(
                            updatedAt = Instant.fromEpochMilliseconds(it.updated_at_epoch_ms),
                            deviceId = it.device_id,
                            syncVersion = it.sync_version,
                        )
                    )
                }
            }
    }

    override suspend fun listStudents(): List<Student> = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectAllStudents().executeAsList().map {
            Student(
                id = it.id,
                firstName = it.first_name,
                lastName = it.last_name,
                email = it.email,
                photoPath = it.photo_path,
                isInjured = it.is_injured != 0L,
                sex = studentSexOrDefault(it.sex),
                sexSource = studentSexSourceOrDefault(it.sex_source),
                birthDate = localDateOrNull(it.birth_date_iso),
                trace = AuditTrace(
                    updatedAt = Instant.fromEpochMilliseconds(it.updated_at_epoch_ms),
                    deviceId = it.device_id,
                    syncVersion = it.sync_version,
                )
            )
        }
    }

    override suspend fun getStudent(studentId: Long): Student? = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectStudentById(studentId).executeAsOneOrNull()?.let {
            Student(
                id = it.id,
                firstName = it.first_name,
                lastName = it.last_name,
                email = it.email,
                photoPath = it.photo_path,
                isInjured = it.is_injured != 0L,
                sex = studentSexOrDefault(it.sex),
                sexSource = studentSexSourceOrDefault(it.sex_source),
                birthDate = localDateOrNull(it.birth_date_iso),
                trace = AuditTrace(
                    updatedAt = Instant.fromEpochMilliseconds(it.updated_at_epoch_ms),
                    deviceId = it.device_id,
                    syncVersion = it.sync_version,
                )
            )
        }
    }

    override suspend fun getStudentProfileSnapshot(studentId: Long): StudentProfileSnapshot? = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectStudentProfileSnapshot(studentId).executeAsOneOrNull()?.let {
            StudentProfileSnapshot(
                studentId = it.student_id,
                fullName = it.full_name,
                email = it.email,
                photoPath = it.photo_path,
                isInjured = it.is_injured != 0L,
                classCount = it.class_count.toInt(),
                activeEvaluationCount = it.active_evaluation_count.toInt(),
                latestActivityEpochMs = it.latest_activity_epoch_ms,
                averageScore = it.average_score,
            )
        }
    }

    override suspend fun saveStudent(
        id: Long?,
        firstName: String,
        lastName: String,
        email: String?,
        photoPath: String?,
        isInjured: Boolean,
        sex: StudentSex,
        sexSource: StudentSexSource,
        birthDate: LocalDate?,
        updatedAtEpochMs: Long,
        deviceId: String?,
        syncVersion: Long,
    ): Long = withContext(Dispatchers.Default) {
        val now = if (updatedAtEpochMs > 0) updatedAtEpochMs else Clock.System.now().toEpochMilliseconds()
        val injured = if (isInjured) 1L else 0L
        db.transactionWithResult {
            db.appDatabaseQueries.upsertStudent(id, firstName, lastName, email, photoPath, injured, sex.name, sexSource.name, birthDate?.toString(), now, deviceId, syncVersion)
            id ?: db.appDatabaseQueries.lastInsertedId().executeAsOne()
        }
    }

    private fun shouldApplyIncomingChange(
        existingUpdatedAtEpochMs: Long?,
        existingDeviceId: String?,
        incomingUpdatedAtEpochMs: Long,
        incomingDeviceId: String?,
    ): Boolean {
        val existingUpdatedAt = existingUpdatedAtEpochMs ?: return true
        if (incomingUpdatedAtEpochMs > existingUpdatedAt) return true
        if (incomingUpdatedAtEpochMs < existingUpdatedAt) return false
        val incoming = incomingDeviceId ?: ""
        val existing = existingDeviceId ?: ""
        return incoming >= existing
    }

    override suspend fun upsertStudent(
        id: Long?,
        firstName: String,
        lastName: String,
        email: String?,
        photoPath: String?,
        isInjured: Boolean,
        sex: StudentSex,
        sexSource: StudentSexSource,
        birthDate: LocalDate?,
        updatedAtEpochMs: Long,
        deviceId: String?,
        syncVersion: Long,
    ) = withContext(Dispatchers.Default) {
        val now = if (updatedAtEpochMs > 0) updatedAtEpochMs else Clock.System.now().toEpochMilliseconds()
        val existing = id?.let { db.appDatabaseQueries.selectStudentById(it).executeAsOneOrNull() }
        val canApply = shouldApplyIncomingChange(
            existingUpdatedAtEpochMs = existing?.updated_at_epoch_ms,
            existingDeviceId = existing?.device_id,
            incomingUpdatedAtEpochMs = now,
            incomingDeviceId = deviceId,
        )
        if (!canApply) return@withContext

        val injured = if (isInjured) 1L else 0L
        db.appDatabaseQueries.upsertStudent(id, firstName, lastName, email, photoPath, injured, sex.name, sexSource.name, birthDate?.toString(), now, deviceId, syncVersion)
    }

    override suspend fun deleteStudent(studentId: Long) = withContext(Dispatchers.Default) {
        db.transaction {
            // Con FK apagadas no hay cascada: se limpia a mano su fila en las juntas.
            db.evaluationSessionQueries.deleteSessionStudentsByStudent(studentId)
            // Igual con sus valoraciones del docente por trimestre.
            db.appDatabaseQueries.deleteTermTeacherNotesByStudent(studentId)
            // Y sus marcas Fuerte / Necesita apoyo para grupos.
            db.studentGroupMarkQueries.deleteGroupMarksByStudent(studentId)
            // Y con sus lesiones (migración 51).
            db.studentInjuryQueries.deleteInjuriesByStudent(studentId)
            db.appDatabaseQueries.deleteStudent(studentId)
        }
    }
}

class ClassesRepositorySqlDelight(
    private val db: AppDatabase,
) : ClassesRepository {
    private fun mapClassRow(
        id: Long,
        name: String,
        course: Long,
        description: String?,
        centerId: Long?,
        academicYearId: Long?,
        stageCycleId: Long?,
        subjectId: Long?,
        updatedAtEpochMs: Long,
        deviceId: String?,
        syncVersion: Long,
    ): SchoolClass {
        return SchoolClass(
            id = id,
            name = name,
            course = course.toInt(),
            description = description,
            centerId = centerId,
            academicYearId = academicYearId,
            stageCycleId = stageCycleId,
            subjectId = subjectId,
            trace = AuditTrace(
                updatedAt = Instant.fromEpochMilliseconds(updatedAtEpochMs),
                deviceId = deviceId,
                syncVersion = syncVersion,
            )
        )
    }

    private fun activeAcademicYearId(): Long? {
        return db.appDatabaseQueries.selectActiveAcademicYear().executeAsOneOrNull()?.id
    }

    private fun ensureActiveAcademicYearId(): Long {
        activeAcademicYearId()?.let { return it }
        val now = Clock.System.now().toEpochMilliseconds()
        return db.transactionWithResult {
            val centerId = db.appDatabaseQueries.selectAllCenters().executeAsList().firstOrNull()?.id
                ?: run {
                    db.appDatabaseQueries.upsertCenter(
                        id = null,
                        code = "default-center",
                        name = "Centro principal",
                        author_user_id = null,
                        created_at_epoch_ms = now,
                        updated_at_epoch_ms = now,
                        associated_group_id = null,
                        device_id = null,
                        sync_version = 0L,
                    )
                    db.appDatabaseQueries.lastInsertedId().executeAsOne()
                }
            db.appDatabaseQueries.upsertAcademicYear(
                id = null,
                center_id = centerId,
                name = "Curso actual",
                start_epoch_ms = 0L,
                end_epoch_ms = 4102444800000L,
                status = AcademicYearStatus.ACTIVE.name,
                is_active = 1L,
                archived_at_epoch_ms = null,
                author_user_id = null,
                created_at_epoch_ms = now,
                updated_at_epoch_ms = now,
                associated_group_id = null,
                device_id = null,
                sync_version = 0L,
            )
            db.appDatabaseQueries.lastInsertedId().executeAsOne()
        }
    }

    private fun academicYearIdForClass(classId: Long): Long? {
        return db.appDatabaseQueries.selectClassAcademicYearId(classId).executeAsOneOrNull()?.academic_year_id ?: ensureActiveAcademicYearId()
    }

    /**
     * Timestamp de la última matriculación/baja conocida localmente para (classId,
     * studentId), o null si no hay historial. Usado por la sincronización LAN para
     * blindar la mitad destructiva (bajas) de un snapshot de roster: solo se aplica
     * una baja si el snapshot entrante es al menos tan reciente como esta marca —
     * así una alta local muy reciente nunca se pierde por un snapshot stale llegado
     * tarde desde el otro dispositivo. Ver SqlDelightSyncAdapter.applyIncomingChangesLww
     * y KmpBridge.applyPulledChanges ("class_roster").
     */
    override suspend fun latestEnrollmentUpdatedAt(classId: Long, studentId: Long): Long? = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectLatestEnrollmentUpdatedAt(classId, studentId).executeAsOneOrNull()
    }

    override fun observeClasses(): Flow<List<SchoolClass>> {
        return db.appDatabaseQueries
            .selectAllClasses()
            .asFlow()
            .mapToList(Dispatchers.Default)
            .map { rows ->
                rows.map {
                    mapClassRow(
                        id = it.id,
                        name = it.name,
                        course = it.course,
                        description = it.description,
                        centerId = it.center_id,
                        academicYearId = it.academic_year_id,
                        stageCycleId = it.stage_cycle_id,
                        subjectId = it.subject_id,
                        updatedAtEpochMs = it.updated_at_epoch_ms,
                        deviceId = it.device_id,
                        syncVersion = it.sync_version,
                    )
                }
            }
    }

    override suspend fun listClasses(): List<SchoolClass> = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectAllClasses().executeAsList().map {
            mapClassRow(
                id = it.id,
                name = it.name,
                course = it.course,
                description = it.description,
                centerId = it.center_id,
                academicYearId = it.academic_year_id,
                stageCycleId = it.stage_cycle_id,
                subjectId = it.subject_id,
                updatedAtEpochMs = it.updated_at_epoch_ms,
                deviceId = it.device_id,
                syncVersion = it.sync_version,
            )
        }
    }

    override suspend fun listAllClasses(): List<SchoolClass> = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectAllClassesIncludingArchived().executeAsList().map {
            mapClassRow(
                id = it.id,
                name = it.name,
                course = it.course,
                description = it.description,
                centerId = it.center_id,
                academicYearId = it.academic_year_id,
                stageCycleId = it.stage_cycle_id,
                subjectId = it.subject_id,
                updatedAtEpochMs = it.updated_at_epoch_ms,
                deviceId = it.device_id,
                syncVersion = it.sync_version,
            )
        }
    }

    override suspend fun listClassesForAcademicYear(academicYearId: Long): List<SchoolClass> = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectClassesByAcademicYear(academicYearId).executeAsList().map {
            mapClassRow(
                id = it.id,
                name = it.name,
                course = it.course,
                description = it.description,
                centerId = it.center_id,
                academicYearId = it.academic_year_id,
                stageCycleId = it.stage_cycle_id,
                subjectId = it.subject_id,
                updatedAtEpochMs = it.updated_at_epoch_ms,
                deviceId = it.device_id,
                syncVersion = it.sync_version,
            )
        }
    }

    override suspend fun listCourseOverviews(): List<CourseOverview> = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectCourseOverview().executeAsList().map {
            CourseOverview(
                classId = it.class_id,
                name = it.name,
                course = it.course.toInt(),
                studentCount = it.student_count.toInt(),
                visibleColumnCount = it.visible_column_count.toInt(),
                pendingCellCount = it.pending_cell_count.toInt(),
                averageScore = it.average_score,
            )
        }
    }

    override suspend fun saveClass(
        id: Long?,
        name: String,
        course: Int,
        description: String?,
        centerId: Long?,
        academicYearId: Long?,
        stageCycleId: Long?,
        subjectId: Long?,
        updatedAtEpochMs: Long,
        deviceId: String?,
        syncVersion: Long,
    ): Long = withContext(Dispatchers.Default) {
        val now = if (updatedAtEpochMs > 0) updatedAtEpochMs else Clock.System.now().toEpochMilliseconds()
        val resolvedAcademicYearId = academicYearId ?: ensureActiveAcademicYearId()
        db.transactionWithResult {
            db.appDatabaseQueries.upsertClass(id, name, course.toLong(), description, centerId, resolvedAcademicYearId, stageCycleId, subjectId, now, deviceId, syncVersion)
            id ?: db.appDatabaseQueries.lastInsertedId().executeAsOne()
        }
    }

    override suspend fun deleteClass(classId: Long) = withContext(Dispatchers.Default) {
        db.transaction {
            // Con FK apagadas no hay cascada: se borran a mano las juntas del grupo y sus filas.
            db.evaluationSessionQueries.deleteSessionStudentsByClass(classId)
            db.evaluationSessionQueries.deleteSessionsByClass(classId)
            // Igual con las valoraciones del docente escritas para este grupo.
            db.appDatabaseQueries.deleteTermTeacherNotesByClass(classId)
            // Y las marcas Fuerte / Necesita apoyo de este grupo.
            db.studentGroupMarkQueries.deleteGroupMarksByClass(classId)
            db.appDatabaseQueries.deleteClass(classId)
        }
    }

    override suspend fun addStudentToClass(classId: Long, studentId: Long) = withContext(Dispatchers.Default) {
        val now = Clock.System.now().toEpochMilliseconds()
        val academicYearId = academicYearIdForClass(classId) ?: return@withContext
        db.transaction {
            db.appDatabaseQueries.insertClassStudent(classId, studentId)
            db.appDatabaseQueries.upsertStudentEnrollment(
                id = null,
                student_id = studentId,
                class_id = classId,
                academic_year_id = academicYearId,
                status = "ACTIVE",
                promotion_status = "PENDING",
                previous_enrollment_id = null,
                created_at_epoch_ms = now,
                updated_at_epoch_ms = now,
                device_id = null,
                sync_version = 0L,
            )
        }
    }

    override suspend fun promoteStudentToClass(
        sourceClassId: Long,
        targetClassId: Long,
        studentId: Long,
        promotionStatus: String,
    ) = withContext(Dispatchers.Default) {
        val now = Clock.System.now().toEpochMilliseconds()
        val academicYearId = academicYearIdForClass(targetClassId) ?: return@withContext
        val previousEnrollmentId = db.appDatabaseQueries.selectActiveEnrollmentId(sourceClassId, studentId).executeAsOneOrNull()
        db.transaction {
            db.appDatabaseQueries.insertClassStudent(targetClassId, studentId)
            db.appDatabaseQueries.upsertStudentEnrollment(
                id = null,
                student_id = studentId,
                class_id = targetClassId,
                academic_year_id = academicYearId,
                status = "ACTIVE",
                promotion_status = promotionStatus,
                previous_enrollment_id = previousEnrollmentId,
                created_at_epoch_ms = now,
                updated_at_epoch_ms = now,
                device_id = null,
                sync_version = 0L,
            )
        }
    }

    override suspend fun removeStudentFromClass(classId: Long, studentId: Long) = withContext(Dispatchers.Default) {
        val now = Clock.System.now().toEpochMilliseconds()
        db.transaction {
            db.appDatabaseQueries.removeClassStudent(classId, studentId)
            db.appDatabaseQueries.withdrawStudentEnrollment(now, classId, studentId)
        }
    }

    override suspend fun listStudentsInClass(classId: Long): List<Student> = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectStudentsByClass(classId).executeAsList().map {
            Student(
                id = it.id,
                firstName = it.first_name,
                lastName = it.last_name,
                email = it.email,
                photoPath = it.photo_path,
                isInjured = it.is_injured != 0L,
                sex = studentSexOrDefault(it.sex),
                sexSource = studentSexSourceOrDefault(it.sex_source),
                birthDate = localDateOrNull(it.birth_date_iso),
                trace = AuditTrace(
                    updatedAt = Instant.fromEpochMilliseconds(it.updated_at_epoch_ms),
                    deviceId = it.device_id,
                    syncVersion = it.sync_version,
                )
            )
        }
    }

    override fun observeStudentsInClass(classId: Long): Flow<List<Student>> {
        return db.appDatabaseQueries
            .selectStudentsByClass(classId)
            .asFlow()
            .mapToList(Dispatchers.Default)
            .map { rows ->
                rows.map {
                    Student(
                        id = it.id,
                        firstName = it.first_name,
                        lastName = it.last_name,
                        email = it.email,
                        photoPath = it.photo_path,
                        isInjured = it.is_injured != 0L,
                        sex = studentSexOrDefault(it.sex),
                        sexSource = studentSexSourceOrDefault(it.sex_source),
                        birthDate = localDateOrNull(it.birth_date_iso),
                        trace = AuditTrace(
                            updatedAt = Instant.fromEpochMilliseconds(it.updated_at_epoch_ms),
                            deviceId = it.device_id,
                            syncVersion = it.sync_version,
                        )
                    )
                }
            }
    }
}

class EvaluationsRepositorySqlDelight(
    private val db: AppDatabase,
) : EvaluationsRepository {
    private fun Long?.validRubricId(): Long? = this?.takeIf { it > 0L }

    override fun observeClassEvaluations(classId: Long): Flow<List<Evaluation>> {
        return db.appDatabaseQueries
            .selectEvaluationsByClass(classId)
            .asFlow()
            .mapToList(Dispatchers.Default)
            .map { rows ->
                rows.map {
                    Evaluation(
                        id = it.id,
                        classId = it.class_id,
                        code = it.code,
                        name = it.name,
                        type = it.type,
                        weight = it.weight,
                        formula = it.formula,
                        rubricId = it.rubric_id.validRubricId(),
                        description = it.description,
                        trace = AuditTrace(
                            authorUserId = it.author_user_id,
                            createdAt = Instant.fromEpochMilliseconds(it.created_at_epoch_ms),
                            updatedAt = Instant.fromEpochMilliseconds(it.updated_at_epoch_ms),
                            deviceId = it.device_id,
                            syncVersion = it.sync_version,
                            associatedGroupId = it.associated_group_id,
                        )
                    )
                }
            }
    }

    override suspend fun listClassEvaluations(classId: Long): List<Evaluation> = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectEvaluationsByClass(classId).executeAsList().map {
            Evaluation(
                id = it.id,
                classId = it.class_id,
                code = it.code,
                name = it.name,
                type = it.type,
                weight = it.weight,
                formula = it.formula,
                rubricId = it.rubric_id.validRubricId(),
                description = it.description,
                trace = AuditTrace(
                    authorUserId = it.author_user_id,
                    createdAt = Instant.fromEpochMilliseconds(it.created_at_epoch_ms),
                    updatedAt = Instant.fromEpochMilliseconds(it.updated_at_epoch_ms),
                    deviceId = it.device_id,
                    syncVersion = it.sync_version,
                    associatedGroupId = it.associated_group_id,
                )
            )
        }
    }

    override suspend fun getPendingEvaluationsSummary(classId: Long): PendingEvaluationsSummary = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectPendingEvaluationsSummary(classId).executeAsOne().let {
            PendingEvaluationsSummary(
                classId = it.class_id,
                evaluationCount = it.evaluation_count.toInt(),
                pendingCellCount = it.pending_cell_count.toInt(),
                completedCellCount = it.completed_cell_count.toInt(),
                completionPct = it.completion_pct.toInt(),
            )
        }
    }

    override suspend fun getEvaluation(evaluationId: Long): Evaluation? = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectEvaluationById(evaluationId).executeAsOneOrNull()?.let {
            Evaluation(
                id = it.id,
                classId = it.class_id,
                code = it.code,
                name = it.name,
                type = it.type,
                weight = it.weight,
                formula = it.formula,
                rubricId = it.rubric_id.validRubricId(),
                description = it.description,
                trace = AuditTrace(
                    authorUserId = it.author_user_id,
                    createdAt = Instant.fromEpochMilliseconds(it.created_at_epoch_ms),
                    updatedAt = Instant.fromEpochMilliseconds(it.updated_at_epoch_ms),
                    deviceId = it.device_id,
                    syncVersion = it.sync_version,
                    associatedGroupId = it.associated_group_id,
                )
            )
        }
    }

    override suspend fun saveEvaluation(
        id: Long?,
        classId: Long,
        code: String,
        name: String,
        type: String,
        weight: Double,
        formula: String?,
        rubricId: Long?,
        description: String?,
        authorUserId: Long?,
        createdAtEpochMs: Long,
        updatedAtEpochMs: Long,
        associatedGroupId: Long?,
        deviceId: String?,
        syncVersion: Long,
    ): Long = withContext(Dispatchers.Default) {
        val now = if (updatedAtEpochMs > 0) updatedAtEpochMs else Clock.System.now().toEpochMilliseconds()
        val created = if (createdAtEpochMs > 0) createdAtEpochMs else now
        db.transactionWithResult {
            db.appDatabaseQueries.upsertEvaluation(
                id, classId, code, name, type, weight, formula, rubricId.validRubricId(), description,
                authorUserId, created, now, associatedGroupId, deviceId, syncVersion
            )
            id ?: db.appDatabaseQueries.lastInsertedId().executeAsOne()
        }
    }

    override suspend fun deleteEvaluation(evaluationId: Long) = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.deleteEvaluation(evaluationId)
    }

    override suspend fun saveEvaluationCompetencyLink(
        id: Long?,
        evaluationId: Long,
        competencyId: Long,
        weight: Double,
        authorUserId: Long?,
    ): Long = withContext(Dispatchers.Default) {
        val now = Clock.System.now().toEpochMilliseconds()
        db.transactionWithResult {
            db.appDatabaseQueries.upsertEvaluationCompetencyLink(
                id,
                evaluationId,
                competencyId,
                weight,
                authorUserId,
                now,
                now,
                null, // associatedGroupId
                null, // deviceId
                0,    // syncVersion
            )
            id ?: db.appDatabaseQueries.lastInsertedId().executeAsOne()
        }
    }

    override suspend fun listEvaluationCompetencyLinks(evaluationId: Long): List<EvaluationCompetencyLink> = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectEvaluationCompetencyLinks(evaluationId).executeAsList().map {
            EvaluationCompetencyLink(
                id = it.id,
                evaluationId = it.evaluation_id,
                competencyId = it.competency_id,
                weight = it.weight,
                trace = AuditTrace(
                    authorUserId = it.author_user_id,
                    createdAt = Instant.fromEpochMilliseconds(it.created_at_epoch_ms),
                    updatedAt = Instant.fromEpochMilliseconds(it.updated_at_epoch_ms),
                    associatedGroupId = it.associated_group_id,
                    deviceId = it.device_id,
                    syncVersion = it.sync_version,
                ),
            )
        }
    }
}

class GradesRepositorySqlDelight(
    private val db: AppDatabase,
) : GradesRepository {
    private fun shouldApplyIncomingChange(
        existingUpdatedAtEpochMs: Long?,
        existingDeviceId: String?,
        incomingUpdatedAtEpochMs: Long,
        incomingDeviceId: String?,
    ): Boolean {
        val existingUpdatedAt = existingUpdatedAtEpochMs ?: return true
        if (incomingUpdatedAtEpochMs > existingUpdatedAt) return true
        if (incomingUpdatedAtEpochMs < existingUpdatedAt) return false
        val incoming = incomingDeviceId ?: ""
        val existing = existingDeviceId ?: ""
        return incoming >= existing
    }

    override suspend fun saveGrade(
        id: Long?,
        classId: Long,
        studentId: Long,
        columnId: String,
        evaluationId: Long?,
        value: Double?,
        evidence: String?,
        evidencePath: String?,
        rubricSelections: String?,
        createdAtEpochMs: Long,
        updatedAtEpochMs: Long,
        deviceId: String?,
        syncVersion: Long,
    ): Long = withContext(Dispatchers.Default) {
        val requestedNow = if (updatedAtEpochMs > 0) updatedAtEpochMs else Clock.System.now().toEpochMilliseconds()
        val existingRecord = db.appDatabaseQueries.selectGradeByStudentClassAndColumn(classId, studentId, columnId).executeAsOneOrNull()
        val existingValue = existingRecord?.value_

        // Escritura local: la profesora acaba de decidir este valor ahora mismo, no
        // se descarta nunca por LWW (esa comparacion es cosa de upsertGrade, el
        // camino de sync). Se garantiza monotonia frente a lo que ya hay en BD
        // -por ejemplo un registro con reloj adelantado llegado por sync- para que
        // esta escritura no quede "por detras" y una sync futura del valor viejo
        // no la pise a su vez.
        val now = maxOf(requestedNow, (existingRecord?.updated_at_epoch_ms ?: 0L) + 1)
        val created = if (createdAtEpochMs > 0) createdAtEpochMs else now

        db.transactionWithResult {
            db.appDatabaseQueries.upsertGrade(
                class_id = classId,
                student_id = studentId,
                column_id = columnId,
                evaluation_id = evaluationId,
                value_ = value,
                evidence = evidence,
                evidence_path = evidencePath,
                rubric_selections = rubricSelections,
                created_at_epoch_ms = created,
                updated_at_epoch_ms = now,
                device_id = deviceId,
                sync_version = syncVersion
            )
            
            if (existingValue != value) {
                db.appDatabaseQueries.insertNotebookCellAudit(
                    class_id = classId,
                    student_id = studentId,
                    column_id = columnId,
                    previous_numeric_value = existingValue,
                    new_numeric_value = value,
                    previous_text_value = null,
                    new_text_value = null,
                    action = if (existingValue == null) NotebookCellAuditAction.CREATED.name else NotebookCellAuditAction.UPDATED.name,
                    changed_at_epoch_ms = now,
                    author_user_id = null,
                    device_id = deviceId,
                    sync_version = syncVersion
                )
            }
            
            id ?: db.appDatabaseQueries.lastInsertedId().executeAsOne()
        }
    }

    override fun observeGradesForClass(classId: Long): Flow<List<Grade>> {
        return db.appDatabaseQueries.selectGradesByClass(classId) { id, classIdDb, studentIdDb, columnId, evaluationId, value, evidence, evidencePath, rubric_selections, createdAt, updatedAt, device_id, sync_version ->
            Grade(
                id = id,
                classId = classIdDb,
                studentId = studentIdDb,
                columnId = columnId,
                evaluationId = evaluationId,
                value = value,
                evidence = evidence,
                evidencePath = evidencePath,
                rubricSelections = rubric_selections,
                trace = AuditTrace(
                    createdAt = Instant.fromEpochMilliseconds(createdAt),
                    updatedAt = Instant.fromEpochMilliseconds(updatedAt),
                    deviceId = device_id,
                    syncVersion = sync_version,
                )
            )
        }.asFlow().mapToList(Dispatchers.Default)
    }

    override suspend fun upsertGrade(
        classId: Long,
        studentId: Long,
        columnId: String,
        evaluationId: Long?,
        value: Double?,
        evidence: String?,
        evidencePath: String?,
        rubricSelections: String?,
        updatedAtEpochMs: Long,
        deviceId: String?,
        syncVersion: Long,
    ) = withContext(Dispatchers.Default) {
        val now = if (updatedAtEpochMs > 0) updatedAtEpochMs else Clock.System.now().toEpochMilliseconds()
        val existing = db.appDatabaseQueries.selectGradeByStudentClassAndColumn(classId, studentId, columnId).executeAsOneOrNull()
        val canApply = shouldApplyIncomingChange(
            existingUpdatedAtEpochMs = existing?.updated_at_epoch_ms,
            existingDeviceId = existing?.device_id,
            incomingUpdatedAtEpochMs = now,
            incomingDeviceId = deviceId
        )
        if (!canApply) return@withContext

        db.appDatabaseQueries.upsertGrade(
            class_id = classId,
            student_id = studentId,
            column_id = columnId,
            evaluation_id = evaluationId ?: existing?.evaluation_id,
            value_ = value,
            evidence = evidence ?: existing?.evidence,
            evidence_path = evidencePath ?: existing?.evidence_path,
            rubric_selections = rubricSelections ?: existing?.rubric_selections,
            created_at_epoch_ms = now,
            updated_at_epoch_ms = now,
            device_id = deviceId,
            sync_version = syncVersion
        )
    }

    override suspend fun listGradesForClass(classId: Long): List<Grade> = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectGradesByClass(classId) { id, classIdDb, studentId, columnId, evaluationId, value, evidence, evidencePath, rubric_selections, createdAt, updatedAt, device_id, sync_version ->
            Grade(
                id = id,
                classId = classIdDb,
                studentId = studentId,
                columnId = columnId,
                evaluationId = evaluationId,
                value = value,
                evidence = evidence,
                evidencePath = evidencePath,
                rubricSelections = rubric_selections,
                trace = AuditTrace(
                    createdAt = Instant.fromEpochMilliseconds(createdAt),
                    updatedAt = Instant.fromEpochMilliseconds(updatedAt),
                    deviceId = device_id,
                    syncVersion = sync_version,
                )
            )
        }.executeAsList()
    }

    override suspend fun listGradesForStudentInClass(studentId: Long, classId: Long): List<Grade> = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectGradesByStudentAndClass(studentId, classId) { id, classIdDb, studentIdDb, columnId, evaluationId, value, evidence, evidencePath, rubric_selections, createdAt, updatedAt, device_id, sync_version ->
            Grade(
                id = id,
                classId = classIdDb,
                studentId = studentIdDb,
                columnId = columnId,
                evaluationId = evaluationId,
                value = value,
                evidence = evidence,
                evidencePath = evidencePath,
                rubricSelections = rubric_selections,
                trace = AuditTrace(
                    createdAt = Instant.fromEpochMilliseconds(createdAt),
                    updatedAt = Instant.fromEpochMilliseconds(updatedAt),
                    deviceId = device_id,
                    syncVersion = sync_version,
                )
            )
        }.executeAsList()
    }
}

class NotebookCellsRepositorySqlDelight(
    private val db: AppDatabase,
) : NotebookCellsRepository {
    override fun observeClassCells(classId: Long): Flow<List<PersistedNotebookCell>> {
        return db.appDatabaseQueries
            .selectNotebookCellsByClass(classId) { classIdDb, studentId, columnId, valueText, valueBool, valueIcon, valueOrdinal, displayValue, observedAtEpochMs, competencyCriteriaIdsCsv, effectiveWeight, countsTowardAverage, note, colorHex, attachmentUrisCsv, authorUserId, createdAt, updatedAt, associatedGroupId, device_id, sync_version ->
                PersistedNotebookCell(
                    classId = classIdDb,
                    studentId = studentId,
                    columnId = columnId,
                    textValue = valueText,
                    boolValue = valueBool?.let { it != 0L },
                    iconValue = valueIcon,
                    ordinalValue = valueOrdinal,
                    displayValue = displayValue,
                    observedAtEpochMs = observedAtEpochMs,
                    competencyCriteriaIds = competencyCriteriaIdsCsv?.split(",")?.mapNotNull { it.trim().toLongOrNull() } ?: emptyList(),
                    effectiveWeight = effectiveWeight,
                    countsTowardAverage = countsTowardAverage?.let { it != 0L },
                    annotation = com.migestor.shared.domain.NotebookCellAnnotation(
                        note = note,
                        colorHex = colorHex,
                        attachmentUris = attachmentUrisCsv?.split("|")?.filter { it.isNotBlank() } ?: emptyList(),
                    ),
                    trace = AuditTrace(
                        authorUserId = authorUserId,
                        createdAt = Instant.fromEpochMilliseconds(createdAt),
                        updatedAt = Instant.fromEpochMilliseconds(updatedAt),
                        associatedGroupId = associatedGroupId,
                        deviceId = device_id,
                        syncVersion = sync_version,
                    ),
                )
            }
            .asFlow()
            .mapToList(Dispatchers.Default)
    }

    override suspend fun listClassCells(classId: Long): List<PersistedNotebookCell> = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectNotebookCellsByClass(classId) { classIdDb, studentId, columnId, valueText, valueBool, valueIcon, valueOrdinal, displayValue, observedAtEpochMs, competencyCriteriaIdsCsv, effectiveWeight, countsTowardAverage, note, colorHex, attachmentUrisCsv, authorUserId, createdAt, updatedAt, associatedGroupId, device_id, sync_version ->
            PersistedNotebookCell(
                classId = classIdDb,
                studentId = studentId,
                columnId = columnId,
                textValue = valueText,
                boolValue = valueBool?.let { it != 0L },
                iconValue = valueIcon,
                ordinalValue = valueOrdinal,
                displayValue = displayValue,
                observedAtEpochMs = observedAtEpochMs,
                competencyCriteriaIds = competencyCriteriaIdsCsv?.split(",")?.mapNotNull { it.trim().toLongOrNull() } ?: emptyList(),
                effectiveWeight = effectiveWeight,
                countsTowardAverage = countsTowardAverage?.let { it != 0L },
                annotation = com.migestor.shared.domain.NotebookCellAnnotation(
                    note = note,
                    colorHex = colorHex,
                    attachmentUris = attachmentUrisCsv?.split("|")?.filter { it.isNotBlank() } ?: emptyList(),
                ),
                trace = AuditTrace(
                    authorUserId = authorUserId,
                    createdAt = Instant.fromEpochMilliseconds(createdAt),
                    updatedAt = Instant.fromEpochMilliseconds(updatedAt),
                    associatedGroupId = associatedGroupId,
                    deviceId = device_id,
                    syncVersion = sync_version,
                ),
            )
        }.executeAsList()
    }

    override suspend fun saveCell(
        classId: Long,
        studentId: Long,
        columnId: String,
        textValue: String?,
        boolValue: Boolean?,
        iconValue: String?,
        ordinalValue: String?,
        note: String?,
        colorHex: String?,
        attachmentUris: List<String>,
        authorUserId: Long?,
        associatedGroupId: Long?,
        updatedAtEpochMs: Long,
        deviceId: String?,
        syncVersion: Long,
    ) = withContext(Dispatchers.Default) {
        val now = if (updatedAtEpochMs > 0) updatedAtEpochMs else Clock.System.now().toEpochMilliseconds()

        // select + upsert + audit deben ser atomicos: sin transaccion, dos
        // escrituras concurrentes sobre la misma celda (edicion local mientras
        // aplica un cambio de sync LAN) pueden leer el mismo "existing" y la
        // segunda reconstruye la fila pisando los campos que puso la primera; un
        // crash entre el upsert y el audit dejaria ademas el historial incompleto.
        db.transaction {
            val existing = db.appDatabaseQueries.selectNotebookCellEntry(classId, studentId, columnId).executeAsOneOrNull()

            // Detect changes for audit
            val textChanged = textValue != null && textValue != existing?.value_text
            val boolChanged = boolValue != null && (boolValue != (existing?.value_bool == 1L))
            val iconChanged = iconValue != null && iconValue != existing?.value_icon
            val ordinalChanged = ordinalValue != null && ordinalValue != existing?.value_ordinal

            db.appDatabaseQueries.upsertNotebookCellEntry(
                class_id = classId,
                student_id = studentId,
                column_id = columnId,
                value_text = textValue ?: existing?.value_text,
                value_bool = boolValue?.let { if (it) 1L else 0L } ?: existing?.value_bool,
                value_icon = iconValue ?: existing?.value_icon,
                value_ordinal = ordinalValue ?: existing?.value_ordinal,
                display_value = existing?.display_value,
                observed_at_epoch_ms = existing?.observed_at_epoch_ms,
                competency_criteria_ids_csv = existing?.competency_criteria_ids_csv ?: "",
                effective_weight = existing?.effective_weight,
                counts_toward_average = existing?.counts_toward_average,
                note = note ?: existing?.note,
                color_hex = colorHex ?: existing?.color_hex,
                attachment_uris_csv = attachmentUris.takeIf { it.isNotEmpty() }?.joinToString("|") ?: existing?.attachment_uris_csv,
                author_user_id = authorUserId ?: existing?.author_user_id,
                created_at_epoch_ms = existing?.created_at_epoch_ms ?: now,
                updated_at_epoch_ms = now,
                associated_group_id = associatedGroupId ?: existing?.associated_group_id,
                device_id = deviceId,
                sync_version = syncVersion,
            )

            if (textChanged || boolChanged || iconChanged || ordinalChanged) {
                val prevText = listOfNotNull(existing?.value_text, existing?.value_icon, existing?.value_ordinal).joinToString(" | ")
                val nextText = listOfNotNull(textValue, iconValue, ordinalValue).joinToString(" | ")

                db.appDatabaseQueries.insertNotebookCellAudit(
                    class_id = classId,
                    student_id = studentId,
                    column_id = columnId,
                    previous_numeric_value = null,
                    new_numeric_value = null,
                    previous_text_value = prevText.takeIf { it.isNotBlank() },
                    new_text_value = nextText.takeIf { it.isNotBlank() },
                    action = if (existing == null) NotebookCellAuditAction.CREATED.name else NotebookCellAuditAction.UPDATED.name,
                    changed_at_epoch_ms = now,
                    author_user_id = authorUserId,
                    device_id = deviceId,
                    sync_version = syncVersion
                )
            }
        }
    }

    override fun observeCellAudit(
        classId: Long,
        studentId: Long,
        columnId: String
    ): Flow<List<NotebookCellAuditEvent>> {
        return db.appDatabaseQueries.selectNotebookCellAudit(classId, studentId, columnId) { id, classIdDb, studentIdDb, columnIdDb, prevNum, nextNum, prevText, nextText, action, changedAt, authorId, deviceId, syncVersion ->
            NotebookCellAuditEvent(
                id = id,
                classId = classIdDb,
                studentId = studentIdDb,
                columnId = columnIdDb,
                previousNumericValue = prevNum,
                newNumericValue = nextNum,
                previousTextValue = prevText,
                newTextValue = nextText,
                action = runCatching { NotebookCellAuditAction.valueOf(action) }.getOrDefault(NotebookCellAuditAction.UPDATED),
                changedAtEpochMs = changedAt,
                authorUserId = authorId,
                deviceId = deviceId,
                syncVersion = syncVersion
            )
        }.asFlow().mapToList(Dispatchers.Default)
    }
}

class RubricsRepositorySqlDelight(
    private val db: AppDatabase,
) : RubricsRepository {
    private fun shouldApplyIncomingChange(
        existingUpdatedAtEpochMs: Long?,
        existingDeviceId: String?,
        incomingUpdatedAtEpochMs: Long,
        incomingDeviceId: String?,
    ): Boolean {
        val existingUpdatedAt = existingUpdatedAtEpochMs ?: return true
        if (incomingUpdatedAtEpochMs > existingUpdatedAt) return true
        if (incomingUpdatedAtEpochMs < existingUpdatedAt) return false
        val incoming = incomingDeviceId ?: ""
        val existing = existingDeviceId ?: ""
        return incoming >= existing
    }

    override fun observeRubrics(): Flow<List<RubricDetail>> {
        val rubricsFlow = db.appDatabaseQueries.selectAllRubrics().asFlow().mapToList(Dispatchers.Default)
        val criteriaFlow = db.appDatabaseQueries.selectAllCriteria().asFlow().mapToList(Dispatchers.Default)
        val levelsFlow = db.appDatabaseQueries.selectAllLevels().asFlow().mapToList(Dispatchers.Default)

        return combine(rubricsFlow, criteriaFlow, levelsFlow) { rubricRows, criterionRows, levelRows ->
            val rubrics = rubricRows.map { 
                Rubric(
                    id = it.id, 
                    name = it.name, 
                    description = it.description,
                    classId = it.class_id,
                    teachingUnitId = it.teaching_unit_id,
                    trace = AuditTrace(
                        updatedAt = Instant.fromEpochMilliseconds(it.updated_at_epoch_ms),
                        deviceId = it.device_id,
                        syncVersion = it.sync_version,
                    )
                ) 
            }
            val criteria = criterionRows.map {
                RubricCriterion(
                    id = it.id,
                    rubricId = it.rubric_id,
                    description = it.description,
                    weight = it.weight,
                    order = it.sort_order.toInt(),
                    trace = AuditTrace(
                        updatedAt = Instant.fromEpochMilliseconds(it.updated_at_epoch_ms),
                        deviceId = it.device_id,
                        syncVersion = it.sync_version,
                    ),
                    visualKey = it.visual_key,
                    timingConfig = it.timing_config,
                )
            }
            val levels = levelRows.map {
                RubricLevel(
                    id = it.id,
                    criterionId = it.criterion_id,
                    name = it.name,
                    points = it.points.toInt(),
                    description = it.description,
                    order = it.sort_order.toInt(),
                    trace = AuditTrace(
                        updatedAt = Instant.fromEpochMilliseconds(it.updated_at_epoch_ms),
                        deviceId = it.device_id,
                        syncVersion = it.sync_version,
                    )
                )
            }
            buildRubrics(rubrics, criteria, levels)
        }
    }

    override suspend fun listRubrics(): List<RubricDetail> = withContext(Dispatchers.Default) {
        val rubrics = db.appDatabaseQueries.selectAllRubrics().executeAsList().map { 
            Rubric(
                id = it.id, 
                name = it.name, 
                description = it.description,
                classId = it.class_id,
                teachingUnitId = it.teaching_unit_id,
                trace = AuditTrace(
                    updatedAt = Instant.fromEpochMilliseconds(it.updated_at_epoch_ms),
                    deviceId = it.device_id,
                    syncVersion = it.sync_version,
                )
            ) 
        }
        val criteria = db.appDatabaseQueries.selectAllCriteria().executeAsList().map {
            RubricCriterion(
                id = it.id,
                rubricId = it.rubric_id,
                description = it.description,
                weight = it.weight,
                order = it.sort_order.toInt(),
                trace = AuditTrace(
                    updatedAt = Instant.fromEpochMilliseconds(it.updated_at_epoch_ms),
                    deviceId = it.device_id,
                    syncVersion = it.sync_version,
                ),
                visualKey = it.visual_key,
                timingConfig = it.timing_config,
            )
        }
        val levels = db.appDatabaseQueries.selectAllLevels().executeAsList().map {
            RubricLevel(
                id = it.id,
                criterionId = it.criterion_id,
                name = it.name,
                points = it.points.toInt(),
                description = it.description,
                order = it.sort_order.toInt(),
                trace = AuditTrace(
                    updatedAt = Instant.fromEpochMilliseconds(it.updated_at_epoch_ms),
                    deviceId = it.device_id,
                    syncVersion = it.sync_version,
                )
            )
        }
        buildRubrics(rubrics, criteria, levels)
    }

    override suspend fun getRubricDetail(rubricId: Long): RubricDetail? = withContext(Dispatchers.Default) {
        val rubric = db.appDatabaseQueries.selectRubricById(rubricId).executeAsOneOrNull()?.let {
            Rubric(
                id = it.id,
                name = it.name,
                description = it.description,
                classId = it.class_id,
                teachingUnitId = it.teaching_unit_id,
                trace = AuditTrace(
                    updatedAt = Instant.fromEpochMilliseconds(it.updated_at_epoch_ms),
                    deviceId = it.device_id,
                    syncVersion = it.sync_version,
                )
            )
        } ?: return@withContext null

        val criteria = listCriteriaByRubric(rubricId).map { criterion ->
            RubricCriterionWithLevels(
                criterion = criterion,
                levels = listLevelsByCriterion(criterion.id)
            )
        }
        RubricDetail(rubric = rubric, criteria = criteria)
    }

    override suspend fun saveRubric(
        id: Long?,
        name: String,
        description: String?,
        classId: Long?,
        teachingUnitId: Long?,
        createdAtEpochMs: Long,
        updatedAtEpochMs: Long,
        deviceId: String?,
        syncVersion: Long,
    ): Long = withContext(Dispatchers.Default) {
        val now = Clock.System.now().toEpochMilliseconds()
        val created = if (createdAtEpochMs == 0L) now else createdAtEpochMs
        val updated = if (updatedAtEpochMs == 0L) now else updatedAtEpochMs
        
        db.transactionWithResult {
            db.appDatabaseQueries.upsertRubric(
                id, 
                name, 
                description, 
                classId,
                teachingUnitId,
                created, 
                updated, 
                deviceId, 
                syncVersion
            )
            id ?: db.appDatabaseQueries.lastInsertedId().executeAsOne()
        }
    }

    override suspend fun deleteRubric(rubricId: Long) = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.deleteRubric(rubricId)
    }

    override suspend fun saveCriterion(
        id: Long?,
        rubricId: Long,
        description: String,
        weight: Double,
        order: Int,
        updatedAtEpochMs: Long,
        deviceId: String?,
        syncVersion: Long,
    ): Long = withContext(Dispatchers.Default) {
        val now = if (updatedAtEpochMs > 0) updatedAtEpochMs else Clock.System.now().toEpochMilliseconds()
        db.transactionWithResult {
            db.appDatabaseQueries.upsertCriterion(id, rubricId, description, weight, order.toLong(), now, deviceId, syncVersion)
            id ?: db.appDatabaseQueries.lastInsertedId().executeAsOne()
        }
    }

    override suspend fun saveCriterionPresentation(
        criterionId: Long,
        visualKey: String?,
        timingConfig: String?,
    ) = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.updateCriterionPresentation(
            visualKey?.takeIf { it.isNotBlank() },
            timingConfig?.takeIf { it.isNotBlank() },
            criterionId,
        )
    }

    override suspend fun deleteCriterion(criterionId: Long) = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.deleteCriterion(criterionId)
    }

    override suspend fun saveLevel(
        id: Long?,
        criterionId: Long,
        name: String,
        points: Int,
        description: String?,
        order: Int,
        updatedAtEpochMs: Long,
        deviceId: String?,
        syncVersion: Long,
    ): Long = withContext(Dispatchers.Default) {
        val now = if (updatedAtEpochMs > 0) updatedAtEpochMs else Clock.System.now().toEpochMilliseconds()
        db.transactionWithResult {
            db.appDatabaseQueries.upsertLevel(id, criterionId, name, points.toLong(), description, order.toLong(), now, deviceId, syncVersion)
            id ?: db.appDatabaseQueries.lastInsertedId().executeAsOne()
        }
    }

    override suspend fun deleteLevel(levelId: Long) = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.deleteLevel(levelId)
    }

    override suspend fun saveRubricAssessment(
        studentId: Long,
        evaluationId: Long,
        criterionId: Long,
        levelId: Long,
        updatedAtEpochMs: Long,
        deviceId: String?,
        syncVersion: Long,
    ): Double? = withContext(Dispatchers.Default) {
        val now = if (updatedAtEpochMs > 0) updatedAtEpochMs else Clock.System.now().toEpochMilliseconds()
        val existing = db.appDatabaseQueries
            .selectRubricAssessmentByKey(studentId, evaluationId, criterionId)
            .executeAsOneOrNull()
        val canApply = shouldApplyIncomingChange(
            existingUpdatedAtEpochMs = existing?.updated_at_epoch_ms,
            existingDeviceId = existing?.device_id,
            incomingUpdatedAtEpochMs = now,
            incomingDeviceId = deviceId
        )
        if (!canApply) {
            return@withContext db.appDatabaseQueries.selectWeightedRubricScore(studentId, evaluationId).executeAsOneOrNull()?.score
        }

        db.appDatabaseQueries.upsertRubricAssessment(
            studentId,
            evaluationId,
            criterionId,
            levelId,
            now,
            now,
            deviceId,
            syncVersion,
        )
        db.appDatabaseQueries.selectWeightedRubricScore(studentId, evaluationId).executeAsOneOrNull()?.score
    }

    override suspend fun saveRubricAssessmentMeasurement(
        studentId: Long,
        evaluationId: Long,
        criterionId: Long,
        measuredValue: Double?,
    ) = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.updateRubricAssessmentMeasurement(measuredValue, studentId, evaluationId, criterionId)
    }

    override suspend fun deleteRubricAssessment(
        studentId: Long,
        evaluationId: Long,
        criterionId: Long,
    ) = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.deleteRubricAssessment(studentId, evaluationId, criterionId)
    }

    override suspend fun deleteRubricAssessmentsForStudent(
        studentId: Long,
        evaluationId: Long,
    ) = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.deleteRubricAssessmentsForStudent(studentId, evaluationId)
    }

    override suspend fun listRubricAssessments(studentId: Long, evaluationId: Long): List<RubricAssessment> = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectRubricAssessments(studentId, evaluationId).executeAsList().map {
            RubricAssessment(
                studentId = it.student_id,
                evaluationId = it.evaluation_id,
                criterionId = it.criterion_id,
                levelId = it.level_id,
                trace = AuditTrace(
                    createdAt = Instant.fromEpochMilliseconds(it.created_at_epoch_ms),
                    updatedAt = Instant.fromEpochMilliseconds(it.updated_at_epoch_ms),
                    deviceId = it.device_id,
                    syncVersion = it.sync_version,
                ),
                measuredValue = it.measured_value,
            )
        }
    }

    override suspend fun listRubricAssessmentsForStudents(studentIds: List<Long>, evaluationId: Long): List<RubricAssessment> = withContext(Dispatchers.Default) {
        studentIds.distinct().chunked(500).flatMap { chunk -> db.appDatabaseQueries.selectRubricAssessmentsForStudents(evaluationId, chunk).executeAsList() }.map {
            RubricAssessment(
                studentId = it.student_id,
                evaluationId = it.evaluation_id,
                criterionId = it.criterion_id,
                levelId = it.level_id,
                trace = AuditTrace(
                    createdAt = Instant.fromEpochMilliseconds(it.created_at_epoch_ms),
                    updatedAt = Instant.fromEpochMilliseconds(it.updated_at_epoch_ms),
                    deviceId = it.device_id,
                    syncVersion = it.sync_version,
                ),
                measuredValue = it.measured_value,
            )
        }
    }

    override suspend fun getStudentEvaluation(studentId: Long, rubricId: Long, evaluationId: Long): Map<Long, Long> = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectStudentEvaluation(studentId, rubricId, evaluationId).executeAsList()
            .associate { it.criterion_id to it.level_id }
    }

    override suspend fun listCriteriaByRubric(rubricId: Long): List<RubricCriterion> = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectCriteriaByRubric(rubricId).executeAsList().map {
            RubricCriterion(
                id = it.id,
                rubricId = it.rubric_id,
                description = it.description,
                weight = it.weight,
                order = it.sort_order.toInt(),
                trace = AuditTrace(
                    updatedAt = Instant.fromEpochMilliseconds(it.updated_at_epoch_ms),
                    deviceId = it.device_id,
                    syncVersion = it.sync_version,
                ),
                visualKey = it.visual_key,
                timingConfig = it.timing_config,
            )
        }
    }

    override suspend fun listLevelsByCriterion(criterionId: Long): List<RubricLevel> = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectLevelsByCriterion(criterionId).executeAsList().map {
            RubricLevel(
                id = it.id,
                criterionId = it.criterion_id,
                name = it.name,
                points = it.points.toInt(),
                description = it.description,
                order = it.sort_order.toInt(),
                trace = AuditTrace(
                    updatedAt = Instant.fromEpochMilliseconds(it.updated_at_epoch_ms),
                    deviceId = it.device_id,
                    syncVersion = it.sync_version,
                )
            )
        }
    }
}

class AttendanceRepositorySqlDelight(
    private val db: AppDatabase,
) : AttendanceRepository {
    override fun observeAttendance(classId: Long): Flow<List<Attendance>> {
        return db.appDatabaseQueries
            .selectAttendanceByClass(classId)
            .asFlow()
            .mapToList(Dispatchers.Default)
            .map { rows ->
                rows.map {
                    Attendance(
                        id = it.id,
                        studentId = it.student_id,
                        classId = it.class_id,
                        date = Instant.fromEpochMilliseconds(it.date_epoch_ms),
                        status = it.status,
                        note = it.note,
                        hasIncident = it.has_incident != 0L,
                        followUpRequired = it.follow_up_required != 0L,
                        sessionId = it.session_id,
                        trace = AuditTrace(
                            updatedAt = Instant.fromEpochMilliseconds(it.updated_at_epoch_ms),
                            deviceId = it.device_id,
                            syncVersion = it.sync_version
                        )
                    )
                }
            }
    }

    override fun observeAttendanceByDate(classId: Long, dateEpochMs: Long): Flow<List<Attendance>> {
        return db.appDatabaseQueries
            .selectAttendanceByClassAndDate(classId, dateEpochMs)
            .asFlow()
            .mapToList(Dispatchers.Default)
            .map { rows ->
                rows.map {
                    Attendance(
                        id = it.id,
                        studentId = it.student_id,
                        classId = it.class_id,
                        date = Instant.fromEpochMilliseconds(it.date_epoch_ms),
                        status = it.status,
                        note = it.note,
                        hasIncident = it.has_incident != 0L,
                        followUpRequired = it.follow_up_required != 0L,
                        sessionId = it.session_id,
                        trace = AuditTrace(
                            updatedAt = Instant.fromEpochMilliseconds(it.updated_at_epoch_ms),
                            deviceId = it.device_id,
                            syncVersion = it.sync_version
                        )
                    )
                }
            }
    }

    override suspend fun listAttendance(classId: Long): List<Attendance> = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectAttendanceByClass(classId).executeAsList().map {
            Attendance(
                id = it.id,
                studentId = it.student_id,
                classId = it.class_id,
                date = Instant.fromEpochMilliseconds(it.date_epoch_ms),
                status = it.status,
                note = it.note,
                hasIncident = it.has_incident != 0L,
                followUpRequired = it.follow_up_required != 0L,
                sessionId = it.session_id,
                trace = AuditTrace(
                    updatedAt = Instant.fromEpochMilliseconds(it.updated_at_epoch_ms),
                    deviceId = it.device_id,
                    syncVersion = it.sync_version
                )
            )
        }
    }

    override suspend fun listAttendanceByDate(classId: Long, dateEpochMs: Long): List<Attendance> = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectAttendanceByClassAndDate(classId, dateEpochMs).executeAsList().map {
            Attendance(
                id = it.id,
                studentId = it.student_id,
                classId = it.class_id,
                date = Instant.fromEpochMilliseconds(it.date_epoch_ms),
                status = it.status,
                note = it.note,
                hasIncident = it.has_incident != 0L,
                followUpRequired = it.follow_up_required != 0L,
                sessionId = it.session_id,
                trace = AuditTrace(
                    updatedAt = Instant.fromEpochMilliseconds(it.updated_at_epoch_ms),
                    deviceId = it.device_id,
                    syncVersion = it.sync_version
                )
            )
        }
    }

    override suspend fun saveAttendance(
        id: Long?,
        studentId: Long,
        classId: Long,
        dateEpochMs: Long,
        status: String,
        note: String,
        hasIncident: Boolean,
        followUpRequired: Boolean,
        sessionId: Long?,
        updatedAtEpochMs: Long,
        deviceId: String?,
        syncVersion: Long,
    ): Long = withContext(Dispatchers.Default) {
        db.transactionWithResult {
            db.appDatabaseQueries.upsertAttendance(
                id,
                studentId,
                classId,
                dateEpochMs,
                status,
                note,
                if (hasIncident) 1 else 0,
                if (followUpRequired) 1 else 0,
                sessionId,
                updatedAtEpochMs,
                deviceId,
                syncVersion
            )
            id ?: db.appDatabaseQueries.lastInsertedId().executeAsOne()
        }
    }

    override suspend fun getAttendanceForClassBetweenDates(classId: Long, startDateMs: Long, endDateMs: Long): List<Attendance> = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectAttendanceForClassBetweenDates(classId, startDateMs, endDateMs).executeAsList().map {
            Attendance(
                id = it.id,
                studentId = it.student_id,
                classId = it.class_id,
                date = Instant.fromEpochMilliseconds(it.date_epoch_ms),
                status = it.status,
                note = it.note,
                hasIncident = it.has_incident != 0L,
                followUpRequired = it.follow_up_required != 0L,
                sessionId = it.session_id,
                trace = AuditTrace(
                    updatedAt = Instant.fromEpochMilliseconds(it.updated_at_epoch_ms),
                    deviceId = it.device_id,
                    syncVersion = it.sync_version
                )
            )
        }
    }
}

class StudentSupportMeasureRepositorySqlDelight(
    private val db: AppDatabase,
) : StudentSupportMeasureRepository {

    /**
     * `null` si la fila persiste un `level`/`measure_type`/`intensity` que ya no existe en el
     * enum actual (p.ej. datos de una version anterior del catalogo). Se descarta en vez de
     * lanzar: un `valueOf` fallido aqui cruzaria como excepcion Kotlin no capturada hacia Swift
     * y crashearia la app entera al cargar la ficha del alumno.
     */
    private fun rowToModel(row: com.migestor.data.db.SelectSupportMeasuresByStudent): StudentSupportMeasure? {
        val level = enumValueOfOrNull<SupportMeasureLevel>(row.level) ?: return null
        val measureType = enumValueOfOrNull<SupportMeasureType>(row.measure_type) ?: return null
        val intensity = row.intensity?.let { enumValueOfOrNull<SupportMeasureIntensity>(it) }
        return StudentSupportMeasure(
            id = row.id,
            studentId = row.student_id,
            level = level,
            measureType = measureType,
            startDate = LocalDate.parse(row.start_date_iso),
            endDate = localDateOrNull(row.end_date_iso),
            responsible = row.responsible,
            intensity = intensity,
            followUpNotes = row.follow_up_notes,
            documentRef = row.document_ref,
            reviewDue = localDateOrNull(row.review_due_iso),
            isActive = row.is_active != 0L,
            trace = AuditTrace(
                updatedAt = Instant.fromEpochMilliseconds(row.updated_at_epoch_ms),
                deviceId = row.device_id,
                syncVersion = row.sync_version,
            )
        )
    }

    override suspend fun listByStudent(studentId: Long): List<StudentSupportMeasure> = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectSupportMeasuresByStudent(studentId).executeAsList().mapNotNull(::rowToModel)
    }

    override suspend fun listActiveStudentIds(): Set<Long> = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectActiveSupportMeasureStudentIds().executeAsList().toSet()
    }

    override suspend fun save(
        id: Long?,
        studentId: Long,
        level: SupportMeasureLevel,
        measureType: SupportMeasureType,
        startDateIso: String,
        endDateIso: String?,
        responsible: String?,
        intensity: SupportMeasureIntensity?,
        followUpNotes: String,
        documentRef: String?,
        reviewDueIso: String?,
        isActive: Boolean,
        createdAtEpochMs: Long,
        updatedAtEpochMs: Long,
        deviceId: String?,
        syncVersion: Long,
    ): Long = withContext(Dispatchers.Default) {
        db.transactionWithResult {
            if (id != null) {
                // UPDATE en el sitio de los campos editables: preserva created_at_epoch_ms y
                // el estado de retirada (end_date_iso/is_active) de la fila existente en vez
                // de machacarlos con los valores por defecto que envia el bridge al editar.
                db.appDatabaseQueries.updateSupportMeasure(
                    level.name,
                    measureType.name,
                    startDateIso,
                    responsible,
                    intensity?.name,
                    followUpNotes,
                    documentRef,
                    reviewDueIso,
                    updatedAtEpochMs,
                    deviceId,
                    id,
                )
                id
            } else {
                db.appDatabaseQueries.upsertSupportMeasure(
                    null,
                    studentId,
                    level.name,
                    measureType.name,
                    startDateIso,
                    endDateIso,
                    responsible,
                    intensity?.name,
                    followUpNotes,
                    documentRef,
                    reviewDueIso,
                    if (isActive) 1 else 0,
                    createdAtEpochMs,
                    updatedAtEpochMs,
                    deviceId,
                    syncVersion,
                )
                db.appDatabaseQueries.lastInsertedId().executeAsOne()
            }
        }
    }

    override suspend fun retire(id: Long, endDateIso: String, updatedAtEpochMs: Long, deviceId: String?) = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.retireSupportMeasure(endDateIso, updatedAtEpochMs, deviceId, id)
    }

    override suspend fun delete(id: Long) = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.deleteSupportMeasure(id)
    }
}

/** Tareas del Manual de Inclusión (migración 45). */
class InclusionTaskRepositorySqlDelight(
    private val db: AppDatabase,
) : com.migestor.shared.repository.InclusionTaskRepository {

    /** `null` si la fase guardada ya no existe o la fecha no se puede leer: se descarta en vez de lanzar. */
    private fun rowToModel(row: com.migestor.data.db.Inclusion_tasks): com.migestor.shared.inclusion.InclusionTask? {
        val phase = runCatching { com.migestor.shared.inclusion.InclusionPhase.valueOf(row.phase) }.getOrNull() ?: return null
        val due = localDateOrNull(row.due_date_iso) ?: return null
        return com.migestor.shared.inclusion.InclusionTask(
            id = row.id,
            studentId = row.student_id,
            measureId = row.measure_id,
            templateKey = row.template_key,
            title = row.title,
            phase = phase,
            dueDate = due,
            dueIsCustom = row.due_is_custom != 0L,
            doneAt = localDateOrNull(row.done_at_iso),
            notes = row.notes,
            schoolYear = row.school_year,
            createdAtEpochMs = row.created_at,
            updatedAtEpochMs = row.updated_at,
        )
    }

    override suspend fun listByStudents(studentIds: List<Long>, schoolYear: String) = withContext(Dispatchers.Default) {
        if (studentIds.isEmpty()) return@withContext emptyList()
        // Troceado para no pasar del límite de parámetros de SQLite en grupos enormes.
        studentIds.distinct().chunked(500).flatMap { chunk ->
            db.appDatabaseQueries.selectInclusionTasksByStudents(chunk, schoolYear).executeAsList().mapNotNull(::rowToModel)
        }.sortedWith(compareBy({ it.dueDate }, { it.id }))
    }

    override suspend fun getById(id: Long) = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectInclusionTaskById(id).executeAsOneOrNull()?.let(::rowToModel)
    }

    override suspend fun insertTemplateIfAbsent(
        studentId: Long,
        measureId: Long?,
        templateKey: String,
        title: String,
        phase: com.migestor.shared.inclusion.InclusionPhase,
        dueDateIso: String,
        schoolYear: String,
        nowEpochMs: Long,
    ): Boolean = withContext(Dispatchers.Default) {
        db.transactionWithResult {
            db.appDatabaseQueries.insertInclusionTemplateTaskIfAbsent(
                studentId, measureId, templateKey, title, phase.name, dueDateIso, schoolYear, nowEpochMs, nowEpochMs,
            )
            db.appDatabaseQueries.inclusionChanges().executeAsOne() > 0L
        }
    }

    override suspend fun insertFreeTask(
        studentId: Long,
        title: String,
        phase: com.migestor.shared.inclusion.InclusionPhase,
        dueDateIso: String,
        notes: String,
        schoolYear: String,
        nowEpochMs: Long,
    ): Long = withContext(Dispatchers.Default) {
        // lastInsertedId dentro de la transacción (lección del bug rubricId = 0).
        db.transactionWithResult {
            db.appDatabaseQueries.insertInclusionFreeTask(studentId, title, phase.name, dueDateIso, notes, schoolYear, nowEpochMs, nowEpochMs)
            db.appDatabaseQueries.lastInsertedId().executeAsOne()
        }
    }

    override suspend fun insertFreeTasks(
        studentIds: List<Long>,
        title: String,
        phase: com.migestor.shared.inclusion.InclusionPhase,
        dueDateIso: String,
        notes: String,
        schoolYear: String,
        nowEpochMs: Long,
    ): List<Long> = withContext(Dispatchers.Default) {
        db.transactionWithResult {
            studentIds.map { studentId ->
                db.appDatabaseQueries.insertInclusionFreeTask(studentId, title, phase.name, dueDateIso, notes, schoolYear, nowEpochMs, nowEpochMs)
                db.appDatabaseQueries.lastInsertedId().executeAsOne()
            }
        }
    }

    override suspend fun setDone(id: Long, doneAtIso: String?, nowEpochMs: Long) = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.setInclusionTaskDone(doneAtIso, nowEpochMs, id)
        Unit
    }

    override suspend fun setDue(id: Long, dueDateIso: String, isCustom: Boolean, nowEpochMs: Long) = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.setInclusionTaskDue(dueDateIso, if (isCustom) 1L else 0L, nowEpochMs, id)
        Unit
    }

    override suspend fun updateDueIfNotCustom(id: Long, dueDateIso: String, nowEpochMs: Long): Boolean = withContext(Dispatchers.Default) {
        db.transactionWithResult {
            db.appDatabaseQueries.updateInclusionTaskDueIfNotCustom(dueDateIso, nowEpochMs, id)
            db.appDatabaseQueries.inclusionChanges().executeAsOne() > 0L
        }
    }

    override suspend fun delete(id: Long) = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.deleteInclusionTask(id)
        Unit
    }

    override suspend fun getInitialEvaluationDate(classId: Long, schoolYear: String): String? = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectInclusionGroupInitialEval(classId, schoolYear).executeAsOneOrNull()
    }

    override suspend fun setInitialEvaluationDate(classId: Long, schoolYear: String, dateIso: String) = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.upsertInclusionGroupInitialEval(classId, schoolYear, dateIso)
        Unit
    }
}

class StudentTutoringSessionRepositorySqlDelight(
    private val db: AppDatabase,
) : StudentTutoringSessionRepository {

    /**
     * `null` si la fila persiste un `channel` que ya no existe en el enum actual
     * (datos de una version anterior). Se descarta en vez de lanzar: un `valueOf`
     * fallido cruzaria como excepcion Kotlin no capturada hacia Swift y tumbaria
     * la app al abrir la ficha del alumno. Mismo criterio que las medidas de apoyo.
     */
    private fun rowToModel(
        id: Long,
        studentId: Long,
        dateIso: String,
        channel: String,
        attendees: String,
        topics: String,
        agreements: String,
        reviewDueIso: String?,
        isClosed: Long,
        updatedAtEpochMs: Long,
        deviceId: String?,
        syncVersion: Long,
    ): StudentTutoringSession? {
        val parsedChannel = enumValueOfOrNull<TutoringChannel>(channel) ?: return null
        return StudentTutoringSession(
            id = id,
            studentId = studentId,
            date = LocalDate.parse(dateIso),
            channel = parsedChannel,
            attendees = attendees,
            topics = topics,
            agreements = agreements,
            reviewDue = localDateOrNull(reviewDueIso),
            isClosed = isClosed != 0L,
            trace = AuditTrace(
                updatedAt = Instant.fromEpochMilliseconds(updatedAtEpochMs),
                deviceId = deviceId,
                syncVersion = syncVersion,
            )
        )
    }

    override suspend fun listByStudent(studentId: Long): List<StudentTutoringSession> = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectTutoringSessionsByStudent(studentId).executeAsList().mapNotNull {
            rowToModel(
                it.id, it.student_id, it.date_iso, it.channel, it.attendees, it.topics,
                it.agreements, it.review_due_iso, it.is_closed, it.updated_at_epoch_ms,
                it.device_id, it.sync_version,
            )
        }
    }

    override suspend fun listPendingReviews(onOrBeforeIso: String): List<StudentTutoringSession> = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectPendingTutoringReviews(onOrBeforeIso).executeAsList().mapNotNull {
            rowToModel(
                it.id, it.student_id, it.date_iso, it.channel, it.attendees, it.topics,
                it.agreements, it.review_due_iso, it.is_closed, it.updated_at_epoch_ms,
                it.device_id, it.sync_version,
            )
        }
    }

    override suspend fun save(
        id: Long?,
        studentId: Long,
        dateIso: String,
        channel: TutoringChannel,
        attendees: String,
        topics: String,
        agreements: String,
        reviewDueIso: String?,
        isClosed: Boolean,
        createdAtEpochMs: Long,
        updatedAtEpochMs: Long,
        deviceId: String?,
        syncVersion: Long,
    ): Long = withContext(Dispatchers.Default) {
        db.transactionWithResult {
            if (id != null) {
                db.appDatabaseQueries.updateTutoringSession(
                    dateIso,
                    channel.name,
                    attendees,
                    topics,
                    agreements,
                    reviewDueIso,
                    if (isClosed) 1 else 0,
                    updatedAtEpochMs,
                    deviceId,
                    id,
                )
                id
            } else {
                db.appDatabaseQueries.insertTutoringSession(
                    studentId,
                    dateIso,
                    channel.name,
                    attendees,
                    topics,
                    agreements,
                    reviewDueIso,
                    if (isClosed) 1 else 0,
                    createdAtEpochMs,
                    updatedAtEpochMs,
                    deviceId,
                    syncVersion,
                )
                db.appDatabaseQueries.lastInsertedId().executeAsOne()
            }
        }
    }

    override suspend fun delete(id: Long) = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.deleteTutoringSession(id)
    }
}

class QuickNotePhraseRepositorySqlDelight(
    private val db: AppDatabase,
) : com.migestor.shared.repository.QuickNotePhraseRepository {

    private fun rowToModel(
        id: String,
        groupKey: String,
        text: String,
        sortOrder: Long,
        isDeleted: Long,
        updatedAtEpochMs: Long,
        deviceId: String?,
        syncVersion: Long,
    ) = com.migestor.shared.domain.QuickNotePhrase(
        id = id,
        group = groupKey,
        text = text,
        order = sortOrder.toInt(),
        isDeleted = isDeleted != 0L,
        trace = AuditTrace(
            updatedAt = Instant.fromEpochMilliseconds(updatedAtEpochMs),
            deviceId = deviceId,
            syncVersion = syncVersion,
        ),
    )

    override suspend fun listAll(): List<com.migestor.shared.domain.QuickNotePhrase> = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectAllQuickNotePhrases(::rowToModel).executeAsList()
    }

    override suspend fun get(id: String): com.migestor.shared.domain.QuickNotePhrase? = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectQuickNotePhrase(id, ::rowToModel).executeAsOneOrNull()
    }

    override suspend fun save(phrase: com.migestor.shared.domain.QuickNotePhrase) = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.upsertQuickNotePhrase(
            id = phrase.id,
            group_key = phrase.group,
            text = phrase.text.trim(),
            sort_order = phrase.order.toLong(),
            is_deleted = if (phrase.isDeleted) 1L else 0L,
            updated_at_epoch_ms = phrase.trace.updatedAt.toEpochMilliseconds(),
            device_id = phrase.trace.deviceId,
        )
    }
}

class StudentTermTeacherNoteRepositorySqlDelight(
    private val db: AppDatabase,
) : StudentTermTeacherNoteRepository {

    private fun rowToModel(
        studentId: Long,
        classId: Long,
        termKey: String,
        note: String,
        updatedAtEpochMs: Long,
        deviceId: String?,
        syncVersion: Long,
    ) = StudentTermTeacherNote(
        studentId = studentId,
        classId = classId,
        termKey = termKey,
        note = note,
        trace = AuditTrace(
            updatedAt = Instant.fromEpochMilliseconds(updatedAtEpochMs),
            deviceId = deviceId,
            syncVersion = syncVersion,
        ),
    )

    override suspend fun get(studentId: Long, classId: Long, termKey: String): StudentTermTeacherNote? = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectTermTeacherNote(studentId, classId, termKey, ::rowToModel).executeAsOneOrNull()
    }

    override suspend fun listByClassAndTerm(classId: Long, termKey: String): List<StudentTermTeacherNote> = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectTermTeacherNotesByClassAndTerm(classId, termKey, ::rowToModel).executeAsList()
    }

    override suspend fun listAll(): List<StudentTermTeacherNote> = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectAllTermTeacherNotes(::rowToModel).executeAsList()
    }

    override suspend fun save(
        studentId: Long,
        classId: Long,
        termKey: String,
        note: String,
        updatedAtEpochMs: Long,
        deviceId: String?,
    ): StudentTermTeacherNote = withContext(Dispatchers.Default) {
        val sanitized = TeacherTermNoteKeys.sanitize(note)
        // Escritura y relectura en la misma transacción: se devuelve lo que quedó guardado.
        db.transactionWithResult {
            db.appDatabaseQueries.upsertTermTeacherNote(
                studentId, classId, termKey, sanitized, updatedAtEpochMs, updatedAtEpochMs, deviceId,
            )
            db.appDatabaseQueries.selectTermTeacherNote(studentId, classId, termKey, ::rowToModel).executeAsOne()
        }
    }

    override suspend fun delete(studentId: Long, classId: Long, termKey: String) = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.deleteTermTeacherNote(studentId, classId, termKey)
    }
}

class MeetingRepositorySqlDelight(
    private val db: AppDatabase,
) : MeetingRepository {

    /**
     * `null` si la fila persiste un `type` que ya no existe en el enum actual
     * (datos de una version anterior). Se descarta en vez de lanzar, mismo
     * criterio que las tutorias y las medidas de apoyo: un `valueOf` fallido
     * cruzaria como excepcion no capturada hacia Swift y tumbaria el modulo.
     */
    private fun meetingRowToModel(
        id: Long,
        title: String,
        dateIso: String,
        type: String,
        location: String,
        attendees: String,
        summary: String,
        isClosed: Long,
        updatedAtEpochMs: Long,
        deviceId: String?,
        syncVersion: Long,
        agreements: List<MeetingAgreement>,
    ): Meeting? {
        val parsedType = enumValueOfOrNull<MeetingType>(type) ?: return null
        return Meeting(
            id = id,
            title = title,
            date = LocalDate.parse(dateIso),
            type = parsedType,
            location = location,
            attendees = attendees,
            summary = summary,
            isClosed = isClosed != 0L,
            agreements = agreements,
            trace = AuditTrace(
                updatedAt = Instant.fromEpochMilliseconds(updatedAtEpochMs),
                deviceId = deviceId,
                syncVersion = syncVersion,
            )
        )
    }

    private fun agreementRowToModel(
        id: Long,
        meetingId: Long,
        description: String,
        responsible: String,
        dueIso: String?,
        isDone: Long,
        updatedAtEpochMs: Long,
        deviceId: String?,
        syncVersion: Long,
    ): MeetingAgreement = MeetingAgreement(
        id = id,
        meetingId = meetingId,
        description = description,
        responsible = responsible,
        due = localDateOrNull(dueIso),
        isDone = isDone != 0L,
        trace = AuditTrace(
            updatedAt = Instant.fromEpochMilliseconds(updatedAtEpochMs),
            deviceId = deviceId,
            syncVersion = syncVersion,
        )
    )

    private fun agreementsFor(meetingId: Long): List<MeetingAgreement> =
        db.appDatabaseQueries.selectAgreementsByMeeting(meetingId).executeAsList().map {
            agreementRowToModel(
                it.id, it.meeting_id, it.description, it.responsible, it.due_iso,
                it.is_done, it.updated_at_epoch_ms, it.device_id, it.sync_version,
            )
        }

    override suspend fun listAll(): List<Meeting> = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectAllMeetings().executeAsList().mapNotNull {
            meetingRowToModel(
                it.id, it.title, it.date_iso, it.type, it.location, it.attendees,
                it.summary, it.is_closed, it.updated_at_epoch_ms, it.device_id,
                it.sync_version, agreementsFor(it.id),
            )
        }
    }

    override suspend fun getById(id: Long): Meeting? = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectMeetingById(id).executeAsOneOrNull()?.let {
            meetingRowToModel(
                it.id, it.title, it.date_iso, it.type, it.location, it.attendees,
                it.summary, it.is_closed, it.updated_at_epoch_ms, it.device_id,
                it.sync_version, agreementsFor(it.id),
            )
        }
    }

    override suspend fun listPendingAgreements(onOrBeforeIso: String): List<MeetingAgreement> = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectPendingAgreements(onOrBeforeIso).executeAsList().map {
            agreementRowToModel(
                it.id, it.meeting_id, it.description, it.responsible, it.due_iso,
                it.is_done, it.updated_at_epoch_ms, it.device_id, it.sync_version,
            )
        }
    }

    override suspend fun saveMeeting(
        id: Long?,
        title: String,
        dateIso: String,
        type: MeetingType,
        location: String,
        attendees: String,
        summary: String,
        isClosed: Boolean,
        createdAtEpochMs: Long,
        updatedAtEpochMs: Long,
        deviceId: String?,
        syncVersion: Long,
    ): Long = withContext(Dispatchers.Default) {
        db.transactionWithResult {
            if (id != null) {
                db.appDatabaseQueries.updateMeeting(
                    title,
                    dateIso,
                    type.name,
                    location,
                    attendees,
                    summary,
                    if (isClosed) 1 else 0,
                    updatedAtEpochMs,
                    deviceId,
                    id,
                )
                id
            } else {
                db.appDatabaseQueries.insertMeeting(
                    title,
                    dateIso,
                    type.name,
                    location,
                    attendees,
                    summary,
                    if (isClosed) 1 else 0,
                    createdAtEpochMs,
                    updatedAtEpochMs,
                    deviceId,
                    syncVersion,
                )
                db.appDatabaseQueries.lastInsertedId().executeAsOne()
            }
        }
    }

    override suspend fun deleteMeeting(id: Long) = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.deleteMeeting(id)
    }

    override suspend fun saveAgreement(
        id: Long?,
        meetingId: Long,
        description: String,
        responsible: String,
        dueIso: String?,
        isDone: Boolean,
        createdAtEpochMs: Long,
        updatedAtEpochMs: Long,
        deviceId: String?,
        syncVersion: Long,
    ): Long = withContext(Dispatchers.Default) {
        db.transactionWithResult {
            if (id != null) {
                db.appDatabaseQueries.updateMeetingAgreement(
                    description,
                    responsible,
                    dueIso,
                    if (isDone) 1 else 0,
                    updatedAtEpochMs,
                    deviceId,
                    id,
                )
                id
            } else {
                db.appDatabaseQueries.insertMeetingAgreement(
                    meetingId,
                    description,
                    responsible,
                    dueIso,
                    if (isDone) 1 else 0,
                    createdAtEpochMs,
                    updatedAtEpochMs,
                    deviceId,
                    syncVersion,
                )
                db.appDatabaseQueries.lastInsertedId().executeAsOne()
            }
        }
    }

    override suspend fun deleteAgreement(id: Long) = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.deleteMeetingAgreement(id)
    }
}

class PlannerWeekPlanRepositorySqlDelight(
    private val db: AppDatabase,
) : PlannerWeekPlanRepository {

    // Las listas viajan como texto separado por saltos de linea. Se filtran los
    // vacios para que un campo en blanco no se convierta en una clave "".
    private fun encodeList(items: List<String>): String =
        items.filter { it.isNotBlank() }.joinToString("\n")

    private fun decodeList(raw: String): List<String> =
        raw.split("\n").map { it.trim() }.filter { it.isNotEmpty() }

    override suspend fun getPlan(classId: Long, year: Int, week: Int): PlannerWeekPlan? = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectWeekPlan(classId, year.toLong(), week.toLong()).executeAsOneOrNull()?.let {
            PlannerWeekPlan(
                id = it.id,
                classId = it.class_id,
                year = it.year.toInt(),
                week = it.week.toInt(),
                strategies = decodeList(it.strategies),
                instruments = decodeList(it.instruments),
                notes = it.notes,
                trace = AuditTrace(
                    updatedAt = Instant.fromEpochMilliseconds(it.updated_at_epoch_ms),
                    deviceId = it.device_id,
                    syncVersion = it.sync_version,
                )
            )
        }
    }

    override suspend fun save(
        id: Long?,
        classId: Long,
        year: Int,
        week: Int,
        strategies: List<String>,
        instruments: List<String>,
        notes: String,
        createdAtEpochMs: Long,
        updatedAtEpochMs: Long,
        deviceId: String?,
        syncVersion: Long,
    ): Long = withContext(Dispatchers.Default) {
        db.transactionWithResult {
            if (id != null) {
                db.appDatabaseQueries.updateWeekPlan(
                    encodeList(strategies),
                    encodeList(instruments),
                    notes,
                    updatedAtEpochMs,
                    deviceId,
                    id,
                )
                id
            } else {
                db.appDatabaseQueries.insertWeekPlan(
                    classId,
                    year.toLong(),
                    week.toLong(),
                    encodeList(strategies),
                    encodeList(instruments),
                    notes,
                    createdAtEpochMs,
                    updatedAtEpochMs,
                    deviceId,
                    syncVersion,
                )
                db.appDatabaseQueries.lastInsertedId().executeAsOne()
            }
        }
    }

    override suspend fun delete(id: Long) = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.deleteWeekPlan(id)
    }
}

class CompetenciesRepositorySqlDelight(
    private val db: AppDatabase,
) : CompetenciesRepository {
    override fun observeCompetencies(): Flow<List<CompetencyCriterion>> {
        return db.appDatabaseQueries
            .selectAllCompetencies()
            .asFlow()
            .mapToList(Dispatchers.Default)
            .map { rows ->
                rows.map {
                    CompetencyCriterion(
                        id = it.id,
                        code = it.code,
                        name = it.name,
                        description = it.description,
                        stageCycleId = it.stage_cycle_id,
                        trace = AuditTrace(
                            authorUserId = it.author_user_id,
                            createdAt = Instant.fromEpochMilliseconds(it.created_at_epoch_ms),
                            updatedAt = Instant.fromEpochMilliseconds(it.updated_at_epoch_ms),
                            associatedGroupId = it.associated_group_id,
                            deviceId = it.device_id,
                            syncVersion = it.sync_version
                        ),
                    )
                }
            }
    }

    override suspend fun listCompetencies(): List<CompetencyCriterion> = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectAllCompetencies().executeAsList().map {
            CompetencyCriterion(
                id = it.id,
                code = it.code,
                name = it.name,
                description = it.description,
                stageCycleId = it.stage_cycle_id,
                trace = AuditTrace(
                    authorUserId = it.author_user_id,
                    createdAt = Instant.fromEpochMilliseconds(it.created_at_epoch_ms),
                    updatedAt = Instant.fromEpochMilliseconds(it.updated_at_epoch_ms),
                    associatedGroupId = it.associated_group_id,
                    deviceId = it.device_id,
                    syncVersion = it.sync_version
                ),
            )
        }
    }

    override suspend fun saveCompetency(
        id: Long?,
        code: String,
        name: String,
        description: String?,
        stageCycleId: Long?,
        authorUserId: Long?,
        associatedGroupId: Long?,
        updatedAtEpochMs: Long,
        deviceId: String?,
        syncVersion: Long,
    ): Long = withContext(Dispatchers.Default) {
        val now = if (updatedAtEpochMs > 0) updatedAtEpochMs else Clock.System.now().toEpochMilliseconds()
        db.transactionWithResult {
            db.appDatabaseQueries.upsertCompetency(
                id,
                code,
                name,
                description,
                stageCycleId,
                authorUserId,
                now,
                now,
                associatedGroupId,
                deviceId,
                syncVersion,
            )
            id ?: db.appDatabaseQueries.lastInsertedId().executeAsOne()
        }
    }
}

class IncidentsRepositorySqlDelight(
    private val db: AppDatabase,
) : IncidentsRepository {
    override fun observeIncidents(classId: Long): Flow<List<Incident>> {
        return db.appDatabaseQueries
            .selectIncidentsByClass(classId)
            .asFlow()
            .mapToList(Dispatchers.Default)
            .map { rows ->
                rows.map {
                    Incident(
                        id = it.id,
                        classId = it.class_id,
                        studentId = it.student_id,
                        title = it.title,
                        detail = it.detail,
                        severity = it.severity,
                        date = Instant.fromEpochMilliseconds(it.date_epoch_ms),
                        trace = AuditTrace(
                            authorUserId = it.author_user_id,
                            createdAt = Instant.fromEpochMilliseconds(it.created_at_epoch_ms),
                            updatedAt = Instant.fromEpochMilliseconds(it.updated_at_epoch_ms),
                            associatedGroupId = it.associated_group_id,
                            deviceId = it.device_id,
                            syncVersion = it.sync_version,
                        ),
                    )
                }
            }
    }

    override suspend fun listIncidents(classId: Long): List<Incident> = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectIncidentsByClass(classId).executeAsList().map {
            Incident(
                id = it.id,
                classId = it.class_id,
                studentId = it.student_id,
                title = it.title,
                detail = it.detail,
                severity = it.severity,
                date = Instant.fromEpochMilliseconds(it.date_epoch_ms),
                trace = AuditTrace(
                    authorUserId = it.author_user_id,
                    createdAt = Instant.fromEpochMilliseconds(it.created_at_epoch_ms),
                    updatedAt = Instant.fromEpochMilliseconds(it.updated_at_epoch_ms),
                    associatedGroupId = it.associated_group_id,
                    deviceId = it.device_id,
                    syncVersion = it.sync_version,
                ),
            )
        }
    }

    override suspend fun saveIncident(
        id: Long?,
        classId: Long,
        studentId: Long?,
        title: String,
        detail: String?,
        severity: String,
        dateEpochMs: Long,
        authorUserId: Long?,
        updatedAtEpochMs: Long,
        deviceId: String?,
        syncVersion: Long,
    ): Long = withContext(Dispatchers.Default) {
        val now = if (updatedAtEpochMs > 0) updatedAtEpochMs else Clock.System.now().toEpochMilliseconds()
        db.transactionWithResult {
            db.appDatabaseQueries.upsertIncident(
                id,
                classId,
                studentId,
                title,
                detail,
                severity,
                dateEpochMs,
                authorUserId,
                now,
                now,
                classId,
                deviceId,
                syncVersion,
            )
            id ?: db.appDatabaseQueries.lastInsertedId().executeAsOne()
        }
    }

    override suspend fun deleteIncident(id: Long) = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.deleteIncident(id)
    }
}

class CalendarRepositorySqlDelight(
    private val db: AppDatabase,
) : CalendarRepository {
    override fun observeEvents(classId: Long?): Flow<List<CalendarEvent>> {
        return if (classId == null) {
            db.appDatabaseQueries.selectAllEvents().asFlow().mapToList(Dispatchers.Default).map { rows ->
                rows.map {
                    CalendarEvent(
                        id = it.id,
                        classId = it.class_id,
                        title = it.title,
                        description = it.description,
                        startAt = Instant.fromEpochMilliseconds(it.start_epoch_ms),
                        endAt = Instant.fromEpochMilliseconds(it.end_epoch_ms),
                        externalProvider = it.external_provider,
                        externalId = it.external_id,
                        trace = AuditTrace(
                            authorUserId = it.author_user_id,
                            createdAt = Instant.fromEpochMilliseconds(it.created_at_epoch_ms),
                            updatedAt = Instant.fromEpochMilliseconds(it.updated_at_epoch_ms),
                            associatedGroupId = it.associated_group_id,
                        ),
                    )
                }
            }
        } else {
            db.appDatabaseQueries.selectEventsByClass(classId).asFlow().mapToList(Dispatchers.Default).map { rows ->
                rows.map {
                    CalendarEvent(
                        id = it.id,
                        classId = it.class_id,
                        title = it.title,
                        description = it.description,
                        startAt = Instant.fromEpochMilliseconds(it.start_epoch_ms),
                        endAt = Instant.fromEpochMilliseconds(it.end_epoch_ms),
                        externalProvider = it.external_provider,
                        externalId = it.external_id,
                        trace = AuditTrace(
                            authorUserId = it.author_user_id,
                            createdAt = Instant.fromEpochMilliseconds(it.created_at_epoch_ms),
                            updatedAt = Instant.fromEpochMilliseconds(it.updated_at_epoch_ms),
                            associatedGroupId = it.associated_group_id,
                            deviceId = it.device_id,
                            syncVersion = it.sync_version
                        ),
                    )
                }
            }
        }
    }

    override suspend fun listEvents(classId: Long?): List<CalendarEvent> = withContext(Dispatchers.Default) {
        if (classId == null) {
            db.appDatabaseQueries.selectAllEvents().executeAsList().map {
                CalendarEvent(
                    id = it.id,
                    classId = it.class_id,
                    title = it.title,
                    description = it.description,
                    startAt = Instant.fromEpochMilliseconds(it.start_epoch_ms),
                    endAt = Instant.fromEpochMilliseconds(it.end_epoch_ms),
                    externalProvider = it.external_provider,
                    externalId = it.external_id,
                    trace = AuditTrace(
                        authorUserId = it.author_user_id,
                        createdAt = Instant.fromEpochMilliseconds(it.created_at_epoch_ms),
                        updatedAt = Instant.fromEpochMilliseconds(it.updated_at_epoch_ms),
                        associatedGroupId = it.associated_group_id,
                        deviceId = it.device_id,
                        syncVersion = it.sync_version
                    ),
                )
            }
        } else {
            db.appDatabaseQueries.selectEventsByClass(classId).executeAsList().map {
                CalendarEvent(
                    id = it.id,
                    classId = it.class_id,
                    title = it.title,
                    description = it.description,
                    startAt = Instant.fromEpochMilliseconds(it.start_epoch_ms),
                    endAt = Instant.fromEpochMilliseconds(it.end_epoch_ms),
                    externalProvider = it.external_provider,
                    externalId = it.external_id,
                    trace = AuditTrace(
                        authorUserId = it.author_user_id,
                        createdAt = Instant.fromEpochMilliseconds(it.created_at_epoch_ms),
                        updatedAt = Instant.fromEpochMilliseconds(it.updated_at_epoch_ms),
                        associatedGroupId = it.associated_group_id,
                        deviceId = it.device_id,
                        syncVersion = it.sync_version
                    ),
                )
            }
        }
    }

    override suspend fun saveEvent(
        id: Long?,
        classId: Long?,
        title: String,
        description: String?,
        startEpochMs: Long,
        endEpochMs: Long,
        externalProvider: String?,
        externalId: String?,
        authorUserId: Long?,
        updatedAtEpochMs: Long,
        deviceId: String?,
        syncVersion: Long,
    ): Long = withContext(Dispatchers.Default) {
        val now = if (updatedAtEpochMs > 0) updatedAtEpochMs else Clock.System.now().toEpochMilliseconds()
        db.transactionWithResult {
            db.appDatabaseQueries.upsertEvent(
                id,
                classId,
                title,
                description,
                startEpochMs,
                endEpochMs,
                externalProvider,
                externalId,
                authorUserId,
                now,
                now,
                classId,
                deviceId,
                syncVersion,
            )
            id ?: db.appDatabaseQueries.lastInsertedId().executeAsOne()
        }
    }

    override suspend fun deleteEvent(id: Long): Unit = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.deleteEvent(id)
    }
}

class ConfigurationTemplateRepositorySqlDelight(
    private val db: AppDatabase,
) : ConfigurationTemplateRepository {
    override fun observeTemplates(): Flow<List<ConfigTemplate>> {
        return db.appDatabaseQueries.selectAllConfigTemplates()
            .asFlow()
            .mapToList(Dispatchers.Default)
            .map { rows ->
                rows.map {
                    ConfigTemplate(
                        id = it.id,
                        centerId = it.center_id,
                        ownerUserId = it.owner_user_id,
                        name = it.name,
                        kind = ConfigTemplateKind.valueOf(it.kind),
                        trace = AuditTrace(
                            authorUserId = it.author_user_id,
                            createdAt = Instant.fromEpochMilliseconds(it.created_at_epoch_ms),
                            updatedAt = Instant.fromEpochMilliseconds(it.updated_at_epoch_ms),
                            associatedGroupId = it.associated_group_id,
                            deviceId = it.device_id,
                            syncVersion = it.sync_version,
                        ),
                    )
                }
            }
    }

    override suspend fun listTemplates(kind: ConfigTemplateKind?): List<ConfigTemplate> = withContext(Dispatchers.Default) {
        val rows = if (kind == null) {
            db.appDatabaseQueries.selectAllConfigTemplates().executeAsList()
        } else {
            db.appDatabaseQueries.selectTemplatesByKind(kind.name).executeAsList()
        }
        rows.map {
            ConfigTemplate(
                id = it.id,
                centerId = it.center_id,
                ownerUserId = it.owner_user_id,
                name = it.name,
                kind = ConfigTemplateKind.valueOf(it.kind),
                trace = AuditTrace(
                    authorUserId = it.author_user_id,
                    createdAt = Instant.fromEpochMilliseconds(it.created_at_epoch_ms),
                    updatedAt = Instant.fromEpochMilliseconds(it.updated_at_epoch_ms),
                    associatedGroupId = it.associated_group_id,
                    deviceId = it.device_id,
                    syncVersion = it.sync_version,
                ),
            )
        }
    }

    override suspend fun saveTemplate(
        id: Long?,
        centerId: Long?,
        ownerUserId: Long,
        name: String,
        kind: ConfigTemplateKind,
        authorUserId: Long?,
        associatedGroupId: Long?,
        updatedAtEpochMs: Long,
        deviceId: String?,
        syncVersion: Long,
    ): Long = withContext(Dispatchers.Default) {
        val now = if (updatedAtEpochMs > 0) updatedAtEpochMs else Clock.System.now().toEpochMilliseconds()
        db.transactionWithResult {
            db.appDatabaseQueries.upsertConfigTemplate(
                id,
                centerId,
                ownerUserId,
                name,
                kind.name,
                authorUserId,
                now,
                now,
                associatedGroupId,
                deviceId,
                syncVersion,
            )
            id ?: db.appDatabaseQueries.lastInsertedId().executeAsOne()
        }
    }

    override suspend fun saveTemplateVersion(
        id: Long?,
        templateId: Long,
        payloadJson: String,
        basedOnVersionId: Long?,
        sourceAcademicYearId: Long?,
        authorUserId: Long?,
        associatedGroupId: Long?,
        updatedAtEpochMs: Long,
        deviceId: String?,
        syncVersion: Long,
    ): Long = withContext(Dispatchers.Default) {
        val now = if (updatedAtEpochMs > 0) updatedAtEpochMs else Clock.System.now().toEpochMilliseconds()
        val nextVersion = db.appDatabaseQueries.nextConfigTemplateVersion(templateId).executeAsOne().toInt()
        db.transactionWithResult {
            db.appDatabaseQueries.upsertConfigTemplateVersion(
                id,
                templateId,
                nextVersion.toLong(),
                payloadJson,
                basedOnVersionId,
                sourceAcademicYearId,
                authorUserId,
                now,
                now,
                associatedGroupId,
                deviceId,
                syncVersion,
            )
            id ?: db.appDatabaseQueries.lastInsertedId().executeAsOne()
        }
    }

    override suspend fun listTemplateVersions(templateId: Long): List<ConfigTemplateVersion> = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectConfigTemplateVersions(templateId).executeAsList().map { row ->
            ConfigTemplateVersion(
                id = row.id,
                templateId = row.template_id,
                versionNumber = row.version_number.toInt(),
                payloadJson = row.payload_json,
                basedOnVersionId = row.based_on_version_id,
                sourceAcademicYearId = row.source_academic_year_id,
                trace = AuditTrace(
                    authorUserId = row.author_user_id,
                    createdAt = Instant.fromEpochMilliseconds(row.created_at_epoch_ms),
                    updatedAt = Instant.fromEpochMilliseconds(row.updated_at_epoch_ms),
                    associatedGroupId = row.associated_group_id,
                    deviceId = row.device_id,
                    syncVersion = row.sync_version,
                ),
            )
        }
    }

    override suspend fun cloneLatestVersionToTemplate(
        sourceTemplateId: Long,
        targetTemplateId: Long,
        sourceAcademicYearId: Long?,
        authorUserId: Long?,
    ): Long = withContext(Dispatchers.Default) {
        val latest = db.appDatabaseQueries.selectLatestConfigTemplateVersion(sourceTemplateId).executeAsOne()
        saveTemplateVersion(
            templateId = targetTemplateId,
            payloadJson = latest.payload_json,
            basedOnVersionId = latest.id,
            sourceAcademicYearId = sourceAcademicYearId ?: latest.source_academic_year_id,
            authorUserId = authorUserId,
            associatedGroupId = latest.associated_group_id,
        )
    }
}

class SubjectsRepositorySqlDelight(
    private val db: AppDatabase,
) : SubjectsRepository {
    override fun observeSubjects(): Flow<List<Subject>> {
        return db.appDatabaseQueries
            .selectAllSubjects()
            .asFlow()
            .mapToList(Dispatchers.Default)
            .map { rows ->
                rows.map {
                    Subject(
                        id = it.id,
                        code = it.code,
                        name = it.name,
                        stageCycleId = it.stage_cycle_id,
                        trace = AuditTrace(
                            updatedAt = Instant.fromEpochMilliseconds(it.updated_at_epoch_ms),
                            deviceId = it.device_id,
                            syncVersion = it.sync_version,
                        )
                    )
                }
            }
    }

    override suspend fun listSubjects(): List<Subject> = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectAllSubjects().executeAsList().map {
            Subject(
                id = it.id,
                code = it.code,
                name = it.name,
                stageCycleId = it.stage_cycle_id,
                trace = AuditTrace(
                    updatedAt = Instant.fromEpochMilliseconds(it.updated_at_epoch_ms),
                    deviceId = it.device_id,
                    syncVersion = it.sync_version,
                )
            )
        }
    }

    override suspend fun saveSubject(
        id: Long?,
        code: String,
        name: String,
        stageCycleId: Long?,
        updatedAtEpochMs: Long,
        deviceId: String?,
        syncVersion: Long,
    ): Long = withContext(Dispatchers.Default) {
        val now = if (updatedAtEpochMs > 0) updatedAtEpochMs else Clock.System.now().toEpochMilliseconds()
        db.transactionWithResult {
            db.appDatabaseQueries.upsertSubject(id, code, name, stageCycleId, now, deviceId, syncVersion)
            id ?: db.appDatabaseQueries.lastInsertedId().executeAsOne()
        }
    }

    override suspend fun deleteSubject(subjectId: Long) = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.deleteSubject(subjectId)
    }
}

class DashboardRepositorySqlDelight(
    private val db: AppDatabase,
) : DashboardRepository {
    override fun observeStats(): Flow<DashboardStats> {
        return db.appDatabaseQueries
            .selectDashboardStats()
            .asFlow()
            .mapToOne(Dispatchers.Default)
            .map {
                DashboardStats(
                    totalStudents = it.total_students.toInt(),
                    totalClasses = it.total_classes.toInt(),
                    totalEvaluations = it.total_evaluations.toInt(),
                    totalRubrics = it.total_rubrics.toInt(),
                    totalSessions = it.total_sessions.toInt(),
                )
            }
    }

    override suspend fun getStats(): DashboardStats = withContext(Dispatchers.Default) {
        val row = db.appDatabaseQueries.selectDashboardStats().executeAsOne()
        DashboardStats(
            totalStudents = row.total_students.toInt(),
            totalClasses = row.total_classes.toInt(),
            totalEvaluations = row.total_evaluations.toInt(),
            totalRubrics = row.total_rubrics.toInt(),
            totalSessions = row.total_sessions.toInt(),
        )
    }

    override suspend fun getTodaySnapshot(dayStartEpochMs: Long, dayEndEpochMs: Long): DashboardTodaySnapshot = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectDashboardTodaySnapshot(dayStartEpochMs, dayEndEpochMs).executeAsOne().let {
            DashboardTodaySnapshot(
                activeClassCount = it.active_class_count.toInt(),
                activeStudentCount = it.active_student_count.toInt(),
                todaySessionCount = it.today_session_count.toInt(),
                pendingEvaluationCount = it.pending_evaluation_count.toInt(),
                incidentCount = it.incident_count.toInt(),
            )
        }
    }
}

class BackupMetadataRepositorySqlDelight(
    private val db: AppDatabase,
) : BackupMetadataRepository {
    override fun observeBackups(): Flow<List<BackupEntry>> {
        return db.appDatabaseQueries
            .selectBackupEntries()
            .asFlow()
            .mapToList(Dispatchers.Default)
            .map { rows ->
                rows.map {
                    BackupEntry(
                        id = it.id,
                        path = it.path,
                        createdAt = Instant.fromEpochMilliseconds(it.created_at_epoch_ms),
                        platform = it.platform,
                        sizeBytes = it.size_bytes,
                    )
                }
            }
    }

    override suspend fun listBackups(): List<BackupEntry> = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectBackupEntries().executeAsList().map {
            BackupEntry(
                id = it.id,
                path = it.path,
                createdAt = Instant.fromEpochMilliseconds(it.created_at_epoch_ms),
                platform = it.platform,
                sizeBytes = it.size_bytes,
            )
        }
    }

    override suspend fun saveBackup(path: String, createdAtEpochMs: Long, platform: String, sizeBytes: Long): Long = withContext(Dispatchers.Default) {
        db.transactionWithResult {
            db.appDatabaseQueries.insertBackupEntry(path, createdAtEpochMs, platform, sizeBytes)
            db.appDatabaseQueries.lastInsertedId().executeAsOne()
        }
    }

    override suspend fun deleteBackup(id: Long) = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.deleteBackupEntry(id)
    }
}

/**
 * Tombstones genéricos de sincronización LAN: recuerdan cuándo se borró por
 * última vez una entidad (entity + entity_id, mismo par que viaja en
 * SyncChange) para que un upsert LWW más antiguo que ese borrado no la
 * resucite. Usado exclusivamente por la capa de sync (SqlDelightSyncAdapter en
 * desktop y KmpBridge.applyPulledChanges en Apple); no afecta al resto de la app.
 */
class SyncTombstoneRepositorySqlDelight(
    private val db: AppDatabase,
) {
    /** true si la entidad está borrada con un timestamp >= updatedAtEpochMs (el borrado gana o empata). */
    suspend fun isDeletedAtOrAfter(entity: String, entityId: String, updatedAtEpochMs: Long): Boolean =
        withContext(Dispatchers.Default) {
            val tombstone = db.appDatabaseQueries.selectSyncTombstone(entity, entityId).executeAsOneOrNull()
            tombstone != null && tombstone.deleted_at_epoch_ms >= updatedAtEpochMs
        }

    suspend fun recordTombstone(entity: String, entityId: String, deletedAtEpochMs: Long, deviceId: String?) =
        withContext(Dispatchers.Default) {
            db.appDatabaseQueries.upsertSyncTombstone(entity, entityId, deletedAtEpochMs, deviceId)
        }

    /** Se llama tras aplicar con éxito un upsert más reciente que cualquier borrado previo (deshace la resurrección). */
    suspend fun clearTombstone(entity: String, entityId: String) = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.deleteSyncTombstone(entity, entityId)
    }

    /** Avisos guardados, para volver a enviar los borrados de este Mac tras un reinicio. */
    suspend fun listTombstones(): List<SyncTombstoneRecord> = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectAllSyncTombstones().executeAsList().map { row ->
            SyncTombstoneRecord(
                entity = row.entity,
                entityId = row.entity_id,
                deletedAtEpochMs = row.deleted_at_epoch_ms,
                deviceId = row.device_id,
            )
        }
    }
}

data class SyncTombstoneRecord(
    val entity: String,
    val entityId: String,
    val deletedAtEpochMs: Long,
    val deviceId: String?,
)

private fun buildRubrics(
    rubrics: List<Rubric>,
    criteria: List<RubricCriterion>,
    levels: List<RubricLevel>,
): List<RubricDetail> {
    val levelsByCriterion = levels.groupBy { it.criterionId }
    val criteriaByRubric = criteria.groupBy { it.rubricId }

    return rubrics.map { rubric ->
        RubricDetail(
            rubric = rubric,
            criteria = criteriaByRubric[rubric.id].orEmpty().map { criterion ->
                RubricCriterionWithLevels(
                    criterion = criterion,
                    levels = levelsByCriterion[criterion.id].orEmpty(),
                )
            },
        )
    }
}

class AITrendsRepositorySqlDelight(
    private val db: AppDatabase,
) : AITrendsRepository {
    override suspend fun getStudentGradesHistory(classId: Long, studentId: Long): List<StudentGradeHistoryPoint> = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectStudentGradesHistory(classId, studentId).executeAsList().map {
            StudentGradeHistoryPoint(
                columnId = it.column_id,
                columnTitle = it.column_title,
                dateEpochMs = it.date_epoch_ms,
                score = it.score.toDoubleOrNull() ?: 0.0
            )
        }
    }

    override suspend fun getStudentAttendanceStats(classId: Long, studentId: Long): StudentAttendanceStats = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.countStudentAttendanceStats(classId, studentId).executeAsOne().let {
            StudentAttendanceStats(
                absentCount = it.absent_count,
                lateCount = it.late_count,
                totalRecords = it.total_records
            )
        }
    }

    override suspend fun getStudentIncidentsHistory(classId: Long, studentId: Long): List<StudentIncidentPoint> = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectStudentIncidentsHistory(classId, studentId).executeAsList().map {
            StudentIncidentPoint(
                id = it.id,
                title = it.title,
                detail = it.detail,
                severity = it.severity,
                dateEpochMs = it.date_epoch_ms
            )
        }
    }

    override suspend fun getCompetencyCoverage(classId: Long): List<CompetencyCoveragePoint> = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectCompetencyCoverage(classId).executeAsList().map {
            CompetencyCoveragePoint(
                id = it.id,
                code = it.code,
                name = it.name,
                columnsCount = it.columns_count
            )
        }
    }
}
