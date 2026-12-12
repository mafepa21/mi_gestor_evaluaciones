package com.migestor.shared.viewmodel

import com.migestor.shared.domain.SchoolClass
import com.migestor.shared.domain.Student
import com.migestor.shared.repository.ClassesRepository
import com.migestor.shared.repository.StudentsRepository
import com.migestor.shared.usecase.XlsxImportPreview
import com.migestor.shared.usecase.XlsxStudentImporter
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.launch

data class StudentWithClasses(
    val student: Student,
    val assignedClasses: List<SchoolClass>
)

sealed interface StudentsUiState {
    data object Loading : StudentsUiState
    data class Data(
        val studentsWithClasses: List<StudentWithClasses>,
        val allClasses: List<SchoolClass>
    ) : StudentsUiState
    data class Error(val message: String) : StudentsUiState
}

class StudentsManagerViewModel(
    private val studentsRepository: StudentsRepository,
    private val classesRepository: ClassesRepository,
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
) {
    private val _state = MutableStateFlow<StudentsUiState>(StudentsUiState.Loading)
    val state: StateFlow<StudentsUiState> = _state.asStateFlow()

    private val _searchQuery = MutableStateFlow("")
    val searchQuery: StateFlow<String> = _searchQuery.asStateFlow()

    private val _selectedIds = MutableStateFlow<Set<Long>>(emptySet())
    val selectedIds: StateFlow<Set<Long>> = _selectedIds.asStateFlow()

    private val _importPreview = MutableStateFlow<XlsxImportPreview?>(null)
    val importPreview: StateFlow<XlsxImportPreview?> = _importPreview.asStateFlow()

    private val _importSelectedIds = MutableStateFlow<Set<Int>>(emptySet())
    val importSelectedIds: StateFlow<Set<Int>> = _importSelectedIds.asStateFlow()

    private val xlsxImporter = XlsxStudentImporter()
    private val bulkMutationDepth = MutableStateFlow(0)

    init {
        scope.launch {
            combine(
                studentsRepository.observeStudents(),
                classesRepository.observeClasses(),
                bulkMutationDepth
            ) { students, classes, depth ->
                Triple(students, classes, depth)
            }
                .catch { e -> _state.value = StudentsUiState.Error(e.message ?: "Error") }
                .collectLatest { (students, classes, depth) ->
                    // Durante importación/asignación/borrado masivo se omiten recargas intermedias;
                    // al cerrar el lote (depth vuelve a 0) se ejecuta una única recarga O(C).
                    if (depth > 0) return@collectLatest
                    if (_state.value is StudentsUiState.Data) {
                        delay(REACTIVE_DEBOUNCE_MS)
                    }
                    try {
                        // Query each class once — O(C) DB queries instead of O(S * C)
                        val classesByStudentId = mutableMapOf<Long, MutableList<SchoolClass>>()
                        for (schoolClass in classes) {
                            val enrolledStudents = classesRepository.listStudentsInClass(schoolClass.id)
                            for (enrolled in enrolledStudents) {
                                classesByStudentId.getOrPut(enrolled.id) { mutableListOf() }.add(schoolClass)
                            }
                        }
                        val studentsWithClasses = students.map { student ->
                            StudentWithClasses(
                                student = student,
                                assignedClasses = classesByStudentId[student.id].orEmpty()
                            )
                        }
                        _state.value = StudentsUiState.Data(
                            studentsWithClasses = studentsWithClasses,
                            allClasses = classes
                        )
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        _state.value = StudentsUiState.Error(e.message ?: "Error")
                    }
                }
        }
    }

    private inline fun runBulkMutation(block: () -> Unit) {
        bulkMutationDepth.update { it + 1 }
        try {
            block()
        } finally {
            bulkMutationDepth.update { (it - 1).coerceAtLeast(0) }
        }
    }

    fun search(query: String) {
        _searchQuery.value = query
    }

    fun assignToClass(student: Student, schoolClass: SchoolClass) {
        scope.launch {
            classesRepository.addStudentToClass(schoolClass.id, student.id)
        }
    }

    fun removeFromClass(student: Student, schoolClass: SchoolClass) {
        scope.launch {
            classesRepository.removeStudentFromClass(schoolClass.id, student.id)
        }
    }

    fun deleteStudent(studentId: Long) {
        scope.launch {
            studentsRepository.deleteStudent(studentId)
        }
    }

    fun toggleSelection(studentId: Long) {
        _selectedIds.update { current ->
            if (current.contains(studentId)) current - studentId else current + studentId
        }
    }

    fun selectAll(ids: List<Long>) {
        _selectedIds.update { current ->
            if (current.containsAll(ids)) current - ids.toSet() else current + ids
        }
    }

    fun clearSelection() {
        _selectedIds.value = emptySet()
    }

    fun assignSelectedToClass(schoolClass: SchoolClass, onComplete: (Int) -> Unit) {
        val ids = _selectedIds.value
        scope.launch {
            if (ids.isNotEmpty()) {
                runBulkMutation {
                    ids.forEach { studentId ->
                        classesRepository.addStudentToClass(schoolClass.id, studentId)
                    }
                }
            }
            onComplete(ids.size)
            clearSelection()
        }
    }

    fun deleteSelected(onComplete: (Int) -> Unit) {
        val ids = _selectedIds.value
        scope.launch {
            if (ids.isNotEmpty()) {
                runBulkMutation {
                    ids.forEach { studentId ->
                        studentsRepository.deleteStudent(studentId)
                    }
                }
            }
            onComplete(ids.size)
            clearSelection()
        }
    }

    fun loadImportPreview(rows: List<List<String>>) {
        val preview = xlsxImporter.parse(rows)
        _importPreview.value = preview
        _importSelectedIds.value = preview.students.map { it.rowNumber }.toSet()
    }

    fun toggleImportStudent(rowNumber: Int) {
        _importSelectedIds.update { current ->
            if (current.contains(rowNumber)) current - rowNumber else current + rowNumber
        }
    }

    fun selectAllImport(select: Boolean) {
        val preview = _importPreview.value ?: return
        _importSelectedIds.value = if (select) preview.students.map { it.rowNumber }.toSet() else emptySet()
    }

    fun confirmImport(targetClassId: Long?, onDone: (Int) -> Unit) {
        val preview    = _importPreview.value ?: return
        val selectedNums = _importSelectedIds.value
        val toImport   = preview.students.filter { it.rowNumber in selectedNums }

        scope.launch {
            var count = 0
            if (toImport.isNotEmpty()) {
                runBulkMutation {
                    for (student in toImport) {
                        val studentId = studentsRepository.saveStudent(
                            firstName = student.firstName,
                            lastName  = student.lastName
                        )
                        if (targetClassId != null) {
                            classesRepository.addStudentToClass(targetClassId, studentId)
                        }
                        count++
                    }
                }
            }
            _importPreview.value    = null
            _importSelectedIds.value = emptySet()
            onDone(count)
        }
    }

    fun clearImportPreview() {
        _importPreview.value     = null
        _importSelectedIds.value = emptySet()
    }

    fun addStudentManually(firstName: String, lastName: String, targetClassId: Long?, onDone: () -> Unit) {
        scope.launch {
            val studentId = studentsRepository.saveStudent(firstName = firstName, lastName = lastName)
            if (targetClassId != null) {
                classesRepository.addStudentToClass(targetClassId, studentId)
            }
            onDone()
        }
    }

    private companion object {
        const val REACTIVE_DEBOUNCE_MS = 120L
    }
}
