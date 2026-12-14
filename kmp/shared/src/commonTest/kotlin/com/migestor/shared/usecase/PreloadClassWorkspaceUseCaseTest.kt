package com.migestor.shared.usecase

import com.migestor.shared.domain.Attendance
import com.migestor.shared.domain.DashboardFilters
import com.migestor.shared.domain.DashboardMode
import com.migestor.shared.domain.DashboardSnapshot
import com.migestor.shared.domain.NotebookSheet
import com.migestor.shared.domain.QuickActionCommand
import com.migestor.shared.domain.QuickActionResult
import com.migestor.shared.domain.SchoolClass
import com.migestor.shared.domain.Student
import com.migestor.shared.repository.AttendanceRepository
import com.migestor.shared.repository.ClassesRepository
import com.migestor.shared.repository.DashboardOperationalRepository
import com.migestor.shared.repository.NotebookRowPageItem
import com.migestor.shared.repository.NotebookSummary
import com.migestor.shared.repository.NotebookVisibleColumnSummary
import com.migestor.shared.viewmodel.FakeRubricEvalNotebookRepository
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.test.runTest
import kotlinx.datetime.LocalDate
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class PreloadClassWorkspaceUseCaseTest {
    @Test
    fun `preloads only critical class workspace data`() = runTest {
        val calls = mutableListOf<String>()
        val useCase = PreloadClassWorkspaceUseCase(
            preloadDashboard = { classId, date ->
                calls += "dashboard:$classId:$date"
            },
            preloadNotebookStructure = { classId ->
                calls += "notebook-structure:$classId"
            },
            preloadStudents = { classId ->
                calls += "students:$classId"
            },
            preloadTodayAttendance = { classId, dayStartEpochMs ->
                calls += "today-attendance:$classId:$dayStartEpochMs"
            },
            todayProvider = { LocalDate(2026, 6, 19) },
            dayStartEpochMsProvider = { 1_797_619_200_000L },
        )

        val result = useCase(classId = 42L)

        assertEquals(42L, result.classId)
        assertTrue(result.dashboardLoaded)
        assertTrue(result.notebookStructureLoaded)
        assertTrue(result.studentsLoaded)
        assertTrue(result.todayAttendanceLoaded)
        assertEquals(
            listOf(
                "dashboard:42:2026-06-19",
                "notebook-structure:42",
                "students:42",
                "today-attendance:42:1797619200000",
            ).sorted(),
            calls.sorted(),
        )
    }

    @Test
    fun `returns partial preload flags when one source fails`() = runTest {
        val calls = mutableListOf<String>()
        val useCase = PreloadClassWorkspaceUseCase(
            preloadDashboard = { classId, _ ->
                calls += "dashboard:$classId"
            },
            preloadNotebookStructure = {
                calls += "notebook-structure"
                error("Notebook structure unavailable")
            },
            preloadStudents = { classId ->
                calls += "students:$classId"
            },
            preloadTodayAttendance = { classId, _ ->
                calls += "today-attendance:$classId"
            },
            todayProvider = { LocalDate(2026, 6, 19) },
            dayStartEpochMsProvider = { 1_797_619_200_000L },
        )

        val result = useCase(classId = 7L)

        assertEquals(7L, result.classId)
        assertTrue(result.dashboardLoaded)
        assertFalse(result.notebookStructureLoaded)
        assertTrue(result.studentsLoaded)
        assertTrue(result.todayAttendanceLoaded)
        assertEquals(
            listOf("dashboard:7", "notebook-structure", "students:7", "today-attendance:7").sorted(),
            calls.sorted(),
        )
    }

    @Test
    fun `repository constructor warms loadNotebookSnapshot instead of throwaway summary queries`() = runTest {
        val notebookCalls = mutableListOf<String>()
        val dashboardRepo = object : DashboardOperationalRepository {
            override suspend fun getSnapshot(
                date: LocalDate,
                mode: DashboardMode,
                filters: DashboardFilters,
            ): DashboardSnapshot = DashboardSnapshot()

            override suspend fun executeQuickAction(command: QuickActionCommand): QuickActionResult =
                QuickActionResult(success = true, message = "")
        }
        val notebookRepo = object : FakeRubricEvalNotebookRepository() {
            override suspend fun loadNotebookSnapshot(classId: Long): NotebookSheet {
                notebookCalls += "loadNotebookSnapshot:$classId"
                return super.loadNotebookSnapshot(classId)
            }

            override suspend fun loadNotebookSummary(classId: Long): NotebookSummary {
                notebookCalls += "loadNotebookSummary:$classId"
                return super.loadNotebookSummary(classId)
            }

            override suspend fun listNotebookVisibleColumns(
                classId: Long,
                tabId: String?,
            ): List<NotebookVisibleColumnSummary> {
                notebookCalls += "listNotebookVisibleColumns:$classId"
                return emptyList()
            }

            override suspend fun listNotebookRowsPage(
                classId: Long,
                limit: Long,
                offset: Long,
            ): List<NotebookRowPageItem> {
                notebookCalls += "listNotebookRowsPage:$classId"
                return emptyList()
            }
        }
        val classesRepo = object : ClassesRepository {
            override fun observeClasses(): Flow<List<SchoolClass>> = flowOf(emptyList())
            override fun observeStudentsInClass(classId: Long): Flow<List<Student>> = flowOf(emptyList())
            override suspend fun listClasses(): List<SchoolClass> = emptyList()
            override suspend fun saveClass(
                id: Long?, name: String, course: Int, description: String?,
                centerId: Long?, academicYearId: Long?, stageCycleId: Long?, subjectId: Long?,
                updatedAtEpochMs: Long, deviceId: String?, syncVersion: Long,
            ): Long = 1L
            override suspend fun deleteClass(classId: Long) = Unit
            override suspend fun addStudentToClass(classId: Long, studentId: Long) = Unit
            override suspend fun removeStudentFromClass(classId: Long, studentId: Long) = Unit
            override suspend fun listStudentsInClass(classId: Long): List<Student> = emptyList()
        }
        val attendanceRepo = object : AttendanceRepository {
            override fun observeAttendance(classId: Long): Flow<List<Attendance>> = flowOf(emptyList())
            override fun observeAttendanceByDate(classId: Long, dateEpochMs: Long): Flow<List<Attendance>> = flowOf(emptyList())
            override suspend fun listAttendance(classId: Long): List<Attendance> = emptyList()
            override suspend fun listAttendanceByDate(classId: Long, dateEpochMs: Long): List<Attendance> = emptyList()
            override suspend fun saveAttendance(
                id: Long?, studentId: Long, classId: Long, dateEpochMs: Long,
                status: String, note: String, hasIncident: Boolean, followUpRequired: Boolean,
                sessionId: Long?, updatedAtEpochMs: Long, deviceId: String?, syncVersion: Long,
            ): Long = 1L
            override suspend fun getAttendanceForClassBetweenDates(
                classId: Long, startDateMs: Long, endDateMs: Long,
            ): List<Attendance> = emptyList()
        }

        val useCase = PreloadClassWorkspaceUseCase(
            dashboardOperationalRepository = dashboardRepo,
            notebookRepository = notebookRepo,
            classesRepository = classesRepo,
            attendanceRepository = attendanceRepo,
        )

        val result = useCase(classId = 99L)

        assertTrue(result.notebookStructureLoaded)
        assertEquals(listOf("loadNotebookSnapshot:99"), notebookCalls)
    }
}
