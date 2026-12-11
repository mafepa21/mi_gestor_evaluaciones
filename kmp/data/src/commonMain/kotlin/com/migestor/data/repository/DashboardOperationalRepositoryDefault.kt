package com.migestor.data.repository

import com.migestor.shared.domain.AgendaNavigationTarget
import com.migestor.shared.domain.Student
import com.migestor.shared.domain.Incident
import com.migestor.shared.domain.Attendance
import com.migestor.shared.domain.AgendaItem
import com.migestor.shared.domain.AlertItem
import com.migestor.shared.domain.DashboardFilters
import com.migestor.shared.domain.DashboardMode
import com.migestor.shared.domain.DashboardSessionContext
import com.migestor.shared.domain.DashboardSessionContextStatus
import com.migestor.shared.domain.DashboardSnapshot
import com.migestor.shared.domain.Evaluation
import com.migestor.shared.domain.Grade
import com.migestor.shared.domain.GroupSummary
import com.migestor.shared.domain.NotebookColumnDefinition
import com.migestor.shared.domain.PEOperationalItem
import com.migestor.shared.domain.QuickActionCommand
import com.migestor.shared.domain.QuickActionResult
import com.migestor.shared.domain.QuickActionType
import com.migestor.shared.domain.SessionJournalStatus
import com.migestor.shared.domain.SessionStatus
import com.migestor.shared.domain.TeacherSchedule
import com.migestor.shared.domain.TeacherScheduleSlot
import com.migestor.shared.domain.TodaySessionItem
import com.migestor.shared.repository.AttendanceRepository
import com.migestor.shared.repository.CalendarRepository
import com.migestor.shared.repository.ClassesRepository
import com.migestor.shared.repository.DashboardOperationalRepository
import com.migestor.shared.repository.EvaluationsRepository
import com.migestor.shared.repository.GradesRepository
import com.migestor.shared.repository.IncidentsRepository
import com.migestor.shared.repository.NotebookConfigRepository
import com.migestor.shared.repository.PlannerRepository
import com.migestor.shared.repository.RubricsRepository
import com.migestor.shared.repository.SessionJournalRepository
import com.migestor.shared.repository.TeacherScheduleRepository
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.withContext
import kotlinx.datetime.Clock
import kotlinx.datetime.DateTimeUnit
import kotlinx.datetime.Instant
import kotlinx.datetime.LocalDate
import kotlinx.datetime.TimeZone
import kotlinx.datetime.atStartOfDayIn
import kotlinx.datetime.isoDayNumber
import kotlinx.datetime.minus
import kotlinx.datetime.plus
import kotlinx.datetime.toLocalDateTime
import kotlin.math.roundToInt

class DashboardOperationalRepositoryDefault(
    private val classesRepository: ClassesRepository,
    private val attendanceRepository: AttendanceRepository,
    private val evaluationsRepository: EvaluationsRepository,
    private val gradesRepository: GradesRepository,
    private val notebookConfigRepository: NotebookConfigRepository,
    private val incidentsRepository: IncidentsRepository,
    private val calendarRepository: CalendarRepository,
    private val plannerRepository: PlannerRepository,
    private val rubricsRepository: RubricsRepository,
    private val teacherScheduleRepository: TeacherScheduleRepository,
    private val sessionJournalRepository: SessionJournalRepository,
) : DashboardOperationalRepository {

    override suspend fun getSnapshot(
        date: LocalDate,
        mode: DashboardMode,
        filters: DashboardFilters,
    ): DashboardSnapshot = withContext(Dispatchers.Default) {
        val now = Clock.System.now()
        val tz = TimeZone.currentSystemDefault()
        val dayStart = date.atStartOfDayIn(tz)
        val dayEnd = date.plus(1, DateTimeUnit.DAY).atStartOfDayIn(tz)
        val dateMinus7 = date.minus(7, DateTimeUnit.DAY).atStartOfDayIn(tz)
        val dateMinus30 = date.minus(30, DateTimeUnit.DAY).atStartOfDayIn(tz)

        val allClasses = classesRepository.listClasses()
        val classNameById = allClasses.associateBy({ it.id }, { it.name })
        val classCourseById = allClasses.associateBy({ it.id }, { it.course })

        // Contexto "qué clase tengo ahora": se deduce del horario fijo del
        // profesor, no del calendario, porque el horario es la fuente que
        // siempre está rellena cuando el profesor ha configurado el curso.
        val currentContext = resolveCurrentContext(
            date = date,
            now = now,
            tz = tz,
            classNameById = classNameById,
            classCourseById = classCourseById,
        )

        // El modo dejaba de ser decorativo aquí: hasta ahora `mode` entraba
        // como parámetro y solo se copiaba al snapshot devuelto, así que Clase
        // y Despacho producían exactamente los mismos datos y solo se
        // distinguían por el orden de las tarjetas en la interfaz de iPad.
        //
        // Ahora el modo decide el ALCANCE (cuántos grupos) y el HORIZONTE
        // (cuánto tiempo por delante):
        //  - CLASSROOM: solo el grupo que tengo delante, solo lo urgente.
        //  - OFFICE: todos los grupos, el trabajo acumulado de la semana.
        val classroomClassId = filters.classId ?: currentContext.classId?.takeIf {
            currentContext.status == DashboardSessionContextStatus.ACTIVE ||
                currentContext.status == DashboardSessionContextStatus.NEXT_TODAY
        }
        val isClassroom = mode == DashboardMode.CLASSROOM
        val scopedClassId = if (isClassroom) classroomClassId else filters.classId

        val targetClasses = scopedClassId?.let { id -> allClasses.filter { it.id == id } } ?: allClasses
        // Las 6 consultas por grupo se lanzan a la vez (antes, una tras otra:
        // con 8 grupos eran ~50 esperas seguidas en cada carga del panel).
        val perClass = coroutineScope {
            targetClasses.map { schoolClass ->
                async {
                    val id = schoolClass.id
                    val students = async { classesRepository.listStudentsInClass(id) }
                    val grades = async { gradesRepository.listGradesForClass(id) }
                    val evaluations = async { evaluationsRepository.listClassEvaluations(id) }
                    val columns = async { notebookConfigRepository.listColumns(id) }
                    val incidences = async { incidentsRepository.listIncidents(id) }
                    val attendance = async {
                        attendanceRepository.getAttendanceForClassBetweenDates(
                            classId = id,
                            startDateMs = dateMinus30.toEpochMilliseconds(),
                            endDateMs = dayEnd.toEpochMilliseconds(),
                        )
                    }
                    ClassDashboardData(
                        classId = id,
                        students = students.await(),
                        grades = grades.await(),
                        evaluations = evaluations.await(),
                        columns = columns.await(),
                        incidences = incidences.await(),
                        attendance = attendance.await(),
                    )
                }
            }.awaitAll()
        }
        val studentsByClass = perClass.associate { it.classId to it.students }
        val gradesByClass = perClass.associate { it.classId to it.grades }
        val evaluationsByClass = perClass.associate { it.classId to it.evaluations }
        val columnsByClass = perClass.associate { it.classId to it.columns }
        val incidencesByClass = perClass.associate { it.classId to it.incidences }
        val attendanceByClass = perClass.associate { it.classId to it.attendance }

        val todayEvents = calendarRepository.listEvents(classId = null)
            .asSequence()
            .filter { event -> event.startAt >= dayStart && event.startAt < dayEnd }
            .filter { event -> scopedClassId == null || event.classId == scopedClassId }
            .map { event ->
                val start = event.startAt.toLocalDateTime(tz)
                val end = event.endAt.toLocalDateTime(tz)
                TodaySessionItem(
                    id = event.id,
                    classId = event.classId,
                    groupName = classNameById[event.classId] ?: "Grupo sin clase",
                    timeLabel = "${start.hour.toString().padStart(2, '0')}:${start.minute.toString().padStart(2, '0')} - ${end.hour.toString().padStart(2, '0')}:${end.minute.toString().padStart(2, '0')}",
                    didacticUnit = event.title,
                    space = extractSpace(event.description),
                    sessionStatus = resolveSessionStatus(event.startAt, event.endAt, event.title, event.description, now),
                )
            }
            .sortedBy { it.timeLabel }
            .toList()

        val filteredTodaySessions = todayEvents.filter { session ->
            filters.sessionStatus.isNullOrBlank() || session.sessionStatus.equals(filters.sessionStatus, ignoreCase = true)
        }

        val riskStudentByClass = mutableMapOf<Long, Set<Long>>()
        val alerts = mutableListOf<AlertItem>()
        targetClasses.forEach { schoolClass ->
            val classId = schoolClass.id
            val students = studentsByClass[classId].orEmpty()
            val grades = gradesByClass[classId].orEmpty()
            val evaluations = evaluationsByClass[classId].orEmpty()
            val incidents = incidencesByClass[classId].orEmpty()
            val attendance = attendanceByClass[classId].orEmpty()

            val attendanceByStudent = attendance.groupBy { it.studentId }
            val riskStudents = mutableSetOf<Long>()
            students.forEach { student ->
                val absences = attendanceByStudent[student.id].orEmpty()
                    .count { isAbsenceStatus(it.status) }
                if (absences >= 3) {
                    riskStudents += student.id
                    alerts += AlertItem(
                        id = "absence_${classId}_${student.id}",
                        classId = classId,
                        studentId = student.id,
                        type = "faltas_acumuladas",
                        title = "${student.fullName} con faltas acumuladas",
                        detail = "$absences faltas en los últimos 30 días",
                        severity = "high",
                        priority = "high",
                        count = absences,
                    )
                }
            }

            val gradesByStudentEval = grades.mapNotNull { grade ->
                val evalId = grade.evaluationId ?: return@mapNotNull null
                Pair("${grade.studentId}_$evalId", grade)
            }.toMap()

            students.forEach { student ->
                val pending = evaluations.count { eval ->
                    gradesByStudentEval["${student.id}_${eval.id}"]?.value == null
                }
                if (pending >= 2) {
                    riskStudents += student.id
                    alerts += AlertItem(
                        id = "pending_eval_${classId}_${student.id}",
                        classId = classId,
                        studentId = student.id,
                        type = "sin_evaluar",
                        title = "${student.fullName} sin evaluar",
                        detail = "$pending evaluaciones pendientes",
                        severity = "medium",
                        priority = "high",
                        count = pending,
                    )
                }
            }

            riskStudentByClass[classId] = riskStudents

            val pendingRubrics = (
                evaluations.count { it.rubricId != null } -
                    grades.count { it.evaluationId != null && evaluations.any { e -> e.id == it.evaluationId && e.rubricId != null } }
                ).coerceAtLeast(0)
            if (pendingRubrics > 0) {
                alerts += AlertItem(
                    id = "instrument_${classId}",
                    classId = classId,
                    type = "instrumentos_pendientes",
                    title = "Instrumentos pendientes",
                    detail = "$pendingRubrics rúbricas sin registrar",
                    severity = "medium",
                    priority = "medium",
                    count = pendingRubrics,
                )
            }

            val recentIncidents = incidents.filter { it.date >= dateMinus7 }
            if (recentIncidents.isNotEmpty()) {
                alerts += AlertItem(
                    id = "incident_${classId}",
                    classId = classId,
                    type = "incidencias_recientes",
                    title = "Incidencias recientes",
                    detail = "${recentIncidents.size} incidencias en los últimos 7 días",
                    severity = "high",
                    priority = "medium",
                    count = recentIncidents.size,
                )
            }

            if (recentIncidents.any { it.severity.equals("high", ignoreCase = true) || it.severity.equals("critical", ignoreCase = true) }) {
                alerts += AlertItem(
                    id = "family_${classId}",
                    classId = classId,
                    type = "familias_sin_comunicar",
                    title = "Familias por comunicar",
                    detail = "Revisar comunicación a familias por incidencias recientes",
                    severity = "medium",
                    priority = "medium",
                    count = 1,
                )
            }
        }

        val filteredAlerts = alerts
            .filter { scopedClassId == null || it.classId == scopedClassId }
            .filter { filters.severity.isNullOrBlank() || it.severity.equals(filters.severity, ignoreCase = true) }
            .filter { filters.priority.isNullOrBlank() || it.priority.equals(filters.priority, ignoreCase = true) }
            // En Clase solo cabe lo urgente: con el grupo delante no se revisan
            // avisos de prioridad media ni recordatorios de papeleo.
            .filter { !isClassroom || severityScore(it.severity) >= 3 || priorityScore(it.priority) >= 3 }
            .sortedWith(compareByDescending<AlertItem> { priorityScore(it.priority) }.thenByDescending { severityScore(it.severity) }.thenBy { it.title })

        // El resumen por grupo compara grupos entre sí: es trabajo de despacho.
        // En Clase no se calcula, para no pagar el coste ni ofrecer la tarjeta.
        val groupSummaries = if (isClassroom) emptyList() else targetClasses.map { schoolClass ->
            val classId = schoolClass.id
            val students = studentsByClass[classId].orEmpty()
            val grades = gradesByClass[classId].orEmpty().filter { it.value != null }
            val evaluations = evaluationsByClass[classId].orEmpty()
            val attendance = attendanceByClass[classId].orEmpty()
            val totalRecords = attendance.size.coerceAtLeast(1)
            val presentRecords = attendance.count { it.status.equals("presente", ignoreCase = true) || it.status.equals("present", ignoreCase = true) }
            val attendancePct = ((presentRecords.toDouble() / totalRecords.toDouble()) * 100).roundToInt()

            val totalExpected = (students.size * evaluations.size).coerceAtLeast(1)
            val completedCount = grades.count { it.evaluationId != null }
            val evaluationCompletedPct = ((completedCount.toDouble() / totalExpected.toDouble()) * 100).roundToInt()
            val averageScore = grades.mapNotNull { it.value }.ifEmpty { listOf(0.0) }.average()
            val followUp = riskStudentByClass[classId].orEmpty().size
            val lastNotes = if (grades.isEmpty()) {
                "Sin notas recientes"
            } else {
                "${grades.takeLast(3).size} notas registradas"
            }
            GroupSummary(
                classId = classId,
                groupName = schoolClass.name,
                attendancePct = attendancePct,
                evaluationCompletedPct = evaluationCompletedPct,
                averageScore = (averageScore * 100.0).roundToInt() / 100.0,
                studentsInFollowUp = followUp,
                lastNotes = lastNotes,
            )
        }.sortedBy { it.groupName }

        val pendingAgenda = filteredAlerts.take(4).mapIndexed { index, alert ->
            val navigationTargets = resolveAgendaNavigationTargets(
                alert = alert,
                evaluationsByClass = evaluationsByClass,
                gradesByClass = gradesByClass,
                columnsByClass = columnsByClass,
            )
            AgendaItem(
                id = "agenda_alert_$index",
                classId = alert.classId,
                type = "recordatorio",
                title = alert.title,
                subtitle = alert.detail,
                timeLabel = "Hoy",
                status = "pendiente",
                navigationKind = if (navigationTargets.isNotEmpty()) "rubric" else "none",
                navigationTargets = navigationTargets,
            )
        }
        val sessionAgenda = filteredTodaySessions.mapIndexed { index, session ->
            AgendaItem(
                id = "agenda_session_$index",
                classId = session.classId,
                type = "sesion",
                title = "${session.groupName} · ${session.didacticUnit}",
                subtitle = "Estado: ${session.sessionStatus}",
                timeLabel = session.timeLabel,
                status = session.sessionStatus,
                navigationKind = "none",
            )
        }
        val plannerAgenda = if (isClassroom) emptyList() else plannerRepository.listSessionsInRange(
            groupId = scopedClassId,
            fromDate = date,
            toDate = date.plus(1, DateTimeUnit.DAY)
        ).mapIndexed { index, session ->
            AgendaItem(
                id = "agenda_plan_$index",
                classId = session.groupId,
                type = "revision",
                title = "${session.groupName} · P${session.period}",
                subtitle = session.activities.ifBlank { session.objectives.ifBlank { "Sin detalle" } },
                timeLabel = "P${session.period}",
                status = session.status.label.lowercase(),
                navigationKind = "none",
            )
        }
        // La agenda docente es la vista de la semana: en Clase se queda en las
        // sesiones de hoy del grupo que tengo delante, sin recordatorios ni
        // revisiones del Planner, que son horizonte de despacho.
        val agendaItems = if (isClassroom) {
            sessionAgenda
        } else {
            (sessionAgenda + plannerAgenda + pendingAgenda).distinctBy { it.id }.take(12)
        }

        val quickColumns = evaluationsByClass.values.flatten()
            .sortedByDescending { it.trace.updatedAt }
            .map { it.name }
            .distinct()
            .take(5)
        val quickRubrics = rubricsRepository.listRubrics()
            .sortedByDescending { it.rubric.trace.updatedAt }
            .map { it.rubric.name }
            .distinct()
            .take(5)

        val peItems = buildPeItems(
            classes = targetClasses.map { it.id },
            sessions = filteredTodaySessions,
            studentsByClass = studentsByClass,
            incidencesByClass = incidencesByClass,
            evaluationsByClass = evaluationsByClass,
            since = dateMinus7,
        )

        val nextSession = calendarRepository.listEvents(classId = scopedClassId)
            .filter { it.startAt >= now }
            .sortedBy { it.startAt }
            .firstOrNull()

        DashboardSnapshot(
            mode = mode,
            currentContext = currentContext,
            filters = filters,
            todayCount = filteredTodaySessions.size,
            alertsCount = filteredAlerts.size,
            // En Clase la agenda ya no lleva recordatorios, así que el contador
            // de pendientes se toma de los avisos urgentes del grupo en vez de
            // quedarse siempre a cero.
            pendingCount = if (isClassroom) {
                filteredAlerts.count { priorityScore(it.priority) >= 3 }
            } else {
                agendaItems.count { it.status.equals("pendiente", ignoreCase = true) }
            },
            nextSessionLabel = nextSession?.let { event ->
                val local = event.startAt.toLocalDateTime(tz)
                val className = classNameById[event.classId] ?: "Sin grupo"
                "${local.hour.toString().padStart(2, '0')}:${local.minute.toString().padStart(2, '0')} · $className"
            } ?: "Sin próxima sesión",
            todaySessions = filteredTodaySessions,
            alerts = filteredAlerts,
            quickColumns = quickColumns,
            quickRubrics = quickRubrics,
            groupSummaries = groupSummaries,
            agendaItems = agendaItems,
            peItems = peItems,
        )
    }

    /// Traducción a Kotlin de la resolución de "clase actual / siguiente" que
    /// hasta ahora vivía solo en Swift (`MacDashboardView.context(for:...)` y
    /// `nextContext(from:...)`), con la misma lógica: franja activa del día si
    /// la hay, si no la siguiente franja de hoy, y si no la primera franja del
    /// próximo día lectivo. Al vivir aquí, iPad y Mac comparten el resultado.
    private suspend fun resolveCurrentContext(
        date: LocalDate,
        now: Instant,
        tz: TimeZone,
        classNameById: Map<Long, String>,
        classCourseById: Map<Long, Int>,
    ): DashboardSessionContext {
        val schedule = runCatching { teacherScheduleRepository.getOrCreatePrimarySchedule() }.getOrNull()
            ?: return DashboardSessionContext(status = DashboardSessionContextStatus.NO_SCHEDULE)
        val slots = runCatching { teacherScheduleRepository.listScheduleSlots(schedule.id) }.getOrDefault(emptyList())
        if (slots.isEmpty()) {
            return DashboardSessionContext(status = DashboardSessionContextStatus.NO_SCHEDULE)
        }
        if (!isInsideSchoolYear(date, schedule)) {
            return DashboardSessionContext(status = DashboardSessionContextStatus.OUTSIDE_SCHOOL_YEAR)
        }

        val activeWeekdays = parseWeekdays(schedule.activeWeekdaysCsv)
        val today = date.dayOfWeek.isoDayNumber
        val nowMinutes = now.toLocalDateTime(tz).let { it.hour * 60 + it.minute }
        val sortedSlots = slots.sortedWith(compareBy({ it.dayOfWeek }, { it.startTime }, { it.endTime }))
        val todayIsLective = activeWeekdays.isEmpty() || activeWeekdays.contains(today)

        if (todayIsLective) {
            val activeSlot = sortedSlots.firstOrNull { slot ->
                slot.dayOfWeek == today && isNowInsideSlot(nowMinutes, slot)
            }
            if (activeSlot != null) {
                return buildSessionContext(
                    slot = activeSlot,
                    status = DashboardSessionContextStatus.ACTIVE,
                    date = date,
                    classNameById = classNameById,
                    classCourseById = classCourseById,
                    includeSession = true,
                )
            }

            val nextTodaySlot = sortedSlots.firstOrNull { slot ->
                slot.dayOfWeek == today && (parseMinutes(slot.startTime) ?: Int.MIN_VALUE) > nowMinutes
            }
            if (nextTodaySlot != null) {
                return buildSessionContext(
                    slot = nextTodaySlot,
                    status = DashboardSessionContextStatus.NEXT_TODAY,
                    date = date,
                    classNameById = classNameById,
                    classCourseById = classCourseById,
                    includeSession = true,
                )
            }
        }

        for (offset in 1..7) {
            val candidateDate = date.plus(offset, DateTimeUnit.DAY)
            val candidateDay = candidateDate.dayOfWeek.isoDayNumber
            if (activeWeekdays.isNotEmpty() && !activeWeekdays.contains(candidateDay)) continue
            val slot = sortedSlots.firstOrNull { it.dayOfWeek == candidateDay } ?: continue
            return buildSessionContext(
                slot = slot,
                status = DashboardSessionContextStatus.NEXT_OTHER_DAY,
                date = candidateDate,
                classNameById = classNameById,
                classCourseById = classCourseById,
                includeSession = false,
            )
        }

        return DashboardSessionContext(status = DashboardSessionContextStatus.NO_SCHEDULE)
    }

    private suspend fun buildSessionContext(
        slot: TeacherScheduleSlot,
        status: DashboardSessionContextStatus,
        date: LocalDate,
        classNameById: Map<Long, String>,
        classCourseById: Map<Long, Int>,
        includeSession: Boolean,
    ): DashboardSessionContext {
        val classId = slot.schoolClassId
        val session = if (includeSession) {
            runCatching {
                plannerRepository.listSessionsInRange(
                    groupId = classId,
                    fromDate = date,
                    toDate = date,
                )
            }.getOrDefault(emptyList()).firstOrNull { it.dayOfWeek == slot.dayOfWeek }
        } else {
            null
        }

        val journalLabel = session?.let { planned ->
            val summary = runCatching {
                sessionJournalRepository.listSummariesForSessions(listOf(planned.id)).firstOrNull()
            }.getOrNull()
            when (summary?.status) {
                SessionJournalStatus.COMPLETED -> "Diario cerrado"
                SessionJournalStatus.DRAFT -> "Diario en borrador"
                else -> null
            }
        }

        val subtitle = listOfNotNull(
            session?.objectives?.takeIf { it.isNotBlank() },
            session?.activities?.takeIf { it.isNotBlank() },
        ).joinToString(" · ")

        return DashboardSessionContext(
            status = status,
            classId = classId,
            className = classNameById[classId] ?: session?.groupName ?: "Grupo $classId",
            subjectLabel = classCourseById[classId]?.let { "${it}º" } ?: slot.subjectLabel.takeIf { it.isNotBlank() },
            unitLabel = session?.teachingUnitName?.takeIf { it.isNotBlank() } ?: slot.unitLabel?.takeIf { it.isNotBlank() },
            startTime = slot.startTime,
            endTime = slot.endTime,
            dayOfWeek = slot.dayOfWeek,
            scheduleSlotId = slot.id,
            sessionId = session?.id,
            sessionTitle = session?.teachingUnitName?.takeIf { it.isNotBlank() },
            sessionSubtitle = subtitle.takeIf { it.isNotBlank() },
            sessionStatusLabel = session?.let {
                if (it.status == SessionStatus.COMPLETED) "Impartida" else "Planificada"
            } ?: journalLabel,
            isFromPlannedSession = session != null,
        )
    }

    private fun isInsideSchoolYear(date: LocalDate, schedule: TeacherSchedule): Boolean {
        val start = runCatching { LocalDate.parse(schedule.startDateIso.take(10)) }.getOrNull()
        val end = runCatching { LocalDate.parse(schedule.endDateIso.take(10)) }.getOrNull()
        if (start == null || end == null) return true
        return date >= start && date <= end
    }

    private fun parseWeekdays(csv: String): Set<Int> =
        csv.split(",").mapNotNull { it.trim().toIntOrNull() }.toSet()

    private fun parseMinutes(time: String): Int? {
        val parts = time.split(":")
        if (parts.size < 2) return null
        val hour = parts[0].trim().toIntOrNull() ?: return null
        val minute = parts[1].trim().toIntOrNull() ?: return null
        return hour * 60 + minute
    }

    private fun isNowInsideSlot(nowMinutes: Int, slot: TeacherScheduleSlot): Boolean {
        val start = parseMinutes(slot.startTime) ?: return false
        val end = parseMinutes(slot.endTime) ?: return false
        return nowMinutes in start..end
    }

    private fun resolveAgendaNavigationTargets(
        alert: AlertItem,
        evaluationsByClass: Map<Long, List<Evaluation>>,
        gradesByClass: Map<Long, List<Grade>>,
        columnsByClass: Map<Long, List<NotebookColumnDefinition>>,
    ): List<AgendaNavigationTarget> {
        val classId = alert.classId ?: return emptyList()
        val studentId = alert.studentId ?: return emptyList()
        if (!alert.type.equals("sin_evaluar", ignoreCase = true)) return emptyList()

        val rubricEvaluations = evaluationsByClass[classId]
            .orEmpty()
            .filter { it.rubricId != null }
        if (rubricEvaluations.isEmpty()) return emptyList()

        val gradesByEvaluationId = gradesByClass[classId]
            .orEmpty()
            .asSequence()
            .filter { it.studentId == studentId && it.evaluationId != null }
            .associateBy { it.evaluationId!! }
        val columnsByEvaluationId = columnsByClass[classId]
            .orEmpty()
            .filter { it.evaluationId != null }
            .groupBy { it.evaluationId!! }

        return rubricEvaluations.mapNotNull { evaluation ->
            val rubricId = evaluation.rubricId ?: return@mapNotNull null
            val existingGrade = gradesByEvaluationId[evaluation.id]
            if (existingGrade?.value != null) return@mapNotNull null

            val column = columnsByEvaluationId[evaluation.id]
                .orEmpty()
                .firstOrNull { candidate ->
                    val candidateRubricId = candidate.rubricId
                    candidateRubricId == null || candidateRubricId == rubricId
                }
                ?: return@mapNotNull null

            AgendaNavigationTarget(
                id = "agenda_rubric_${classId}_${studentId}_${evaluation.id}",
                navigationKind = "rubric",
                label = listOf(evaluation.name, column.title)
                    .distinct()
                    .joinToString(" · ")
                    .ifBlank { "Rúbrica pendiente" },
                studentId = studentId,
                classId = classId,
                evaluationId = evaluation.id,
                rubricId = rubricId,
                columnId = column.id,
            )
        }
    }

    override suspend fun executeQuickAction(command: QuickActionCommand): QuickActionResult = withContext(Dispatchers.Default) {
        val nowMs = Clock.System.now().toEpochMilliseconds()
        when (command.type) {
            QuickActionType.PASS_LIST -> {
                val students = classesRepository.listStudentsInClass(command.classId)
                val status = command.attendanceStatus ?: "presente"
                students.forEach { student ->
                    attendanceRepository.saveAttendance(
                        studentId = student.id,
                        classId = command.classId,
                        dateEpochMs = nowMs,
                        status = status,
                        updatedAtEpochMs = nowMs,
                    )
                }
                QuickActionResult(
                    success = true,
                    message = "Lista registrada para ${students.size} alumnos",
                )
            }

            QuickActionType.REGISTER_OBSERVATION -> {
                incidentsRepository.saveIncident(
                    classId = command.classId,
                    studentId = command.studentId,
                    title = "Observación rápida",
                    detail = command.note ?: "Sin detalle",
                    severity = "low",
                    dateEpochMs = nowMs,
                    updatedAtEpochMs = nowMs,
                )
                QuickActionResult(success = true, message = "Observación registrada")
            }

            QuickActionType.QUICK_EVALUATION -> {
                val evaluationId = command.evaluationId
                    ?: return@withContext QuickActionResult(success = false, message = "Falta evaluationId")
                val studentId = command.studentId
                    ?: return@withContext QuickActionResult(success = false, message = "Falta studentId")
                gradesRepository.upsertGrade(
                    classId = command.classId,
                    studentId = studentId,
                    columnId = "eval_$evaluationId",
                    evaluationId = evaluationId,
                    value = command.score,
                    updatedAtEpochMs = nowMs,
                )
                QuickActionResult(success = true, message = "Evaluación rápida guardada")
            }
        }
    }

    private fun buildPeItems(
        classes: List<Long>,
        sessions: List<TodaySessionItem>,
        studentsByClass: Map<Long, List<com.migestor.shared.domain.Student>>,
        incidencesByClass: Map<Long, List<com.migestor.shared.domain.Incident>>,
        evaluationsByClass: Map<Long, List<com.migestor.shared.domain.Evaluation>>,
        since: Instant,
    ): List<PEOperationalItem> {
        val result = mutableListOf<PEOperationalItem>()

        val spaces = sessions.map { it.space }.filter { it.isNotBlank() && it != "Sin espacio" }.distinct()
        if (spaces.isNotEmpty()) {
            result += PEOperationalItem(
                id = "pe_spaces",
                classId = null,
                type = "espacios_ocupados",
                title = "Espacios ocupados hoy",
                detail = spaces.joinToString(", "),
                severity = "low",
            )
        }

        val injured = classes.flatMap { classId -> studentsByClass[classId].orEmpty().filter { it.isInjured } }
        if (injured.isNotEmpty()) {
            result += PEOperationalItem(
                id = "pe_exempt",
                classId = null,
                type = "exentos_adaptacion",
                title = "Alumnado exento/adaptación",
                detail = injured.take(5).joinToString(", ") { it.fullName },
                severity = "medium",
            )
        }

        val recentPhysicalIncidents = classes.flatMap { classId ->
            incidencesByClass[classId].orEmpty().filter {
                it.date >= since && (
                    it.title.contains("les", ignoreCase = true) ||
                        it.detail?.contains("les", ignoreCase = true) == true ||
                        it.title.contains("fís", ignoreCase = true) ||
                        it.detail?.contains("fís", ignoreCase = true) == true
                    )
            }
        }
        if (recentPhysicalIncidents.isNotEmpty()) {
            result += PEOperationalItem(
                id = "pe_incidents",
                classId = null,
                type = "incidencias_fisicas",
                title = "Incidencias físicas recientes",
                detail = "${recentPhysicalIncidents.size} incidencias en últimos 7 días",
                severity = "high",
            )
        }

        val activeTests = classes.flatMap { classId ->
            evaluationsByClass[classId].orEmpty().filter {
                it.rubricId != null ||
                    it.type.contains("prueba", ignoreCase = true) ||
                    it.name.contains("prueba", ignoreCase = true)
            }
        }
        if (activeTests.isNotEmpty()) {
            result += PEOperationalItem(
                id = "pe_tests",
                classId = null,
                type = "prueba_rubrica_activa",
                title = "Prueba/rúbrica activa",
                detail = activeTests.take(3).joinToString(", ") { it.name },
                severity = "medium",
            )
        }

        val materials = sessions
            .mapNotNull { session ->
                if (session.didacticUnit.contains("balon", ignoreCase = true)) "Balones"
                else if (session.didacticUnit.contains("gim", ignoreCase = true)) "Colchonetas"
                else null
            }
            .distinct()
        if (materials.isNotEmpty()) {
            result += PEOperationalItem(
                id = "pe_material",
                classId = null,
                type = "material_hoy",
                title = "Material necesario hoy",
                detail = materials.joinToString(", "),
                severity = "low",
            )
        }

        return result
    }

    private fun extractSpace(description: String?): String {
        if (description.isNullOrBlank()) return "Sin espacio"
        val trimmed = description.trim()
        val prefix = "espacio:"
        val lower = trimmed.lowercase()
        val index = lower.indexOf(prefix)
        if (index >= 0) {
            val value = trimmed.substring(index + prefix.length).trim()
            if (value.isNotBlank()) return value
        }
        return "Sin espacio"
    }

    private fun resolveSessionStatus(
        startAt: Instant,
        endAt: Instant,
        title: String,
        description: String?,
        now: Instant,
    ): String {
        if (endAt < now) return "cerrada"
        val text = (title + " " + (description ?: "")).lowercase()
        if (text.contains("incompleta") || text.contains("pendiente")) return "incompleta"
        if (text.contains("evalua") || text.contains("rúbrica") || text.contains("rubrica")) return "evaluable"
        if (startAt <= now && endAt >= now) return "evaluable"
        return "preparada"
    }

    private fun isAbsenceStatus(status: String): Boolean {
        val normalized = status.trim().lowercase()
        return normalized in setOf("ausente", "falta", "absent", "no asiste", "justificada")
    }

    private fun priorityScore(priority: String): Int = when (priority.lowercase()) {
        "high" -> 3
        "medium" -> 2
        "low" -> 1
        else -> 0
    }

    private fun severityScore(severity: String): Int = when (severity.lowercase()) {
        "critical" -> 4
        "high" -> 3
        "medium" -> 2
        "low" -> 1
        else -> 0
    }
}

/** Datos de un grupo para el panel, cargados en paralelo. */
private class ClassDashboardData(
    val classId: Long,
    val students: List<Student>,
    val grades: List<Grade>,
    val evaluations: List<Evaluation>,
    val columns: List<NotebookColumnDefinition>,
    val incidences: List<Incident>,
    val attendance: List<Attendance>,
)
