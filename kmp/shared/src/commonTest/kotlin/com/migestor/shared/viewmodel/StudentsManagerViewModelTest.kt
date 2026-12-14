package com.migestor.shared.viewmodel

import com.migestor.shared.domain.SchoolClass
import com.migestor.shared.domain.Student
import com.migestor.shared.domain.StudentSex
import com.migestor.shared.domain.StudentSexSource
import com.migestor.shared.repository.ClassesRepository
import com.migestor.shared.repository.StudentsRepository
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.runTest
import kotlinx.datetime.LocalDate
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

@OptIn(ExperimentalCoroutinesApi::class)
class StudentsManagerViewModelTest {
    @Test
    fun `confirmImport and deleteSelected suppress intermediate class queries and refresh once per batch`() = runTest {
        val studentsFlow = MutableStateFlow<List<Student>>(emptyList())
        val classesList = listOf(
            SchoolClass(id = 1L, name = "1 ESO A", course = 1),
            SchoolClass(id = 2L, name = "1 ESO B", course = 1),
        )
        val classesFlow = MutableStateFlow(classesList)
        val enrollments = mutableMapOf<Long, MutableSet<Long>>()
        var nextStudentId = 1L
        var listStudentsInClassCalls = 0

        val studentsRepo = object : StudentsRepository {
            override fun observeStudents(): Flow<List<Student>> = studentsFlow
            override suspend fun listStudents(): List<Student> = studentsFlow.value
            override suspend fun getStudent(studentId: Long): Student? =
                studentsFlow.value.firstOrNull { it.id == studentId }

            override suspend fun saveStudent(
                id: Long?, firstName: String, lastName: String, email: String?,
                photoPath: String?, isInjured: Boolean, sex: StudentSex,
                sexSource: StudentSexSource, birthDate: LocalDate?,
                updatedAtEpochMs: Long, deviceId: String?, syncVersion: Long,
            ): Long {
                val resolvedId = id ?: nextStudentId++
                val student = Student(id = resolvedId, firstName = firstName, lastName = lastName)
                studentsFlow.value = studentsFlow.value.filterNot { it.id == resolvedId } + student
                return resolvedId
            }

            override suspend fun deleteStudent(studentId: Long) {
                studentsFlow.value = studentsFlow.value.filterNot { it.id == studentId }
                enrollments.values.forEach { it.remove(studentId) }
            }
        }

        val classesRepo = object : ClassesRepository {
            override fun observeClasses(): Flow<List<SchoolClass>> = classesFlow
            override fun observeStudentsInClass(classId: Long): Flow<List<Student>> = flowOf(emptyList())
            override suspend fun listClasses(): List<SchoolClass> = classesFlow.value
            override suspend fun saveClass(
                id: Long?, name: String, course: Int, description: String?,
                centerId: Long?, academicYearId: Long?, stageCycleId: Long?, subjectId: Long?,
                updatedAtEpochMs: Long, deviceId: String?, syncVersion: Long,
            ): Long = 1L

            override suspend fun deleteClass(classId: Long) = Unit
            override suspend fun addStudentToClass(classId: Long, studentId: Long) {
                enrollments.getOrPut(classId) { mutableSetOf() }.add(studentId)
            }

            override suspend fun removeStudentFromClass(classId: Long, studentId: Long) {
                enrollments[classId]?.remove(studentId)
            }

            override suspend fun listStudentsInClass(classId: Long): List<Student> {
                listStudentsInClassCalls++
                val enrolledIds = enrollments[classId].orEmpty()
                return studentsFlow.value.filter { it.id in enrolledIds }
            }
        }

        val vmScope = CoroutineScope(SupervisorJob() + StandardTestDispatcher(testScheduler))
        val viewModel = StudentsManagerViewModel(
            studentsRepository = studentsRepo,
            classesRepository = classesRepo,
            scope = vmScope,
        )
        try {
            advanceUntilIdle()
            val callsAfterInit = listStudentsInClassCalls
            assertEquals(classesList.size, callsAfterInit)

            viewModel.loadImportPreview(
                List(8) { emptyList<String>() } + listOf(
                    listOf("1.", "LOPEZ ANA"),
                    listOf("2.", "RUIZ LUIS"),
                    listOf("3.", "GIL SARA"),
                    listOf("4.", "VEGA MARIO"),
                    listOf("5.", "PEREZ LUCIA"),
                )
            )
            var importedCount = 0
            viewModel.confirmImport(targetClassId = 1L) { importedCount = it }
            advanceUntilIdle()

            assertEquals(5, importedCount)
            // Exactamente una recarga O(C) tras el lote de 5 alumnos, no 5×C.
            assertEquals(callsAfterInit + classesList.size, listStudentsInClassCalls)
            val dataAfterImport = viewModel.state.value as StudentsUiState.Data
            assertEquals(5, dataAfterImport.studentsWithClasses.size)
            assertTrue(dataAfterImport.studentsWithClasses.all { it.assignedClasses.map { c -> c.id } == listOf(1L) })

            val callsAfterImport = listStudentsInClassCalls
            viewModel.selectAll(dataAfterImport.studentsWithClasses.map { it.student.id })
            var deletedCount = 0
            viewModel.deleteSelected { deletedCount = it }
            advanceUntilIdle()

            assertEquals(5, deletedCount)
            assertEquals(callsAfterImport + classesList.size, listStudentsInClassCalls)
            val dataAfterDelete = viewModel.state.value as StudentsUiState.Data
            assertTrue(dataAfterDelete.studentsWithClasses.isEmpty())
        } finally {
            vmScope.cancel()
        }
    }
}
