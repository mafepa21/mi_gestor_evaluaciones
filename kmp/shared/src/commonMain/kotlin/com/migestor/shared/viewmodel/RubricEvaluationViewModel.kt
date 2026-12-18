package com.migestor.shared.viewmodel

import com.migestor.shared.domain.*
import com.migestor.shared.repository.*
import com.migestor.shared.util.CriterionStatement
import com.migestor.shared.util.EvaluationCriteriaReference
import com.migestor.shared.util.NotebookRefreshBus
import com.migestor.shared.util.RubricTiming
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*

data class RubricEvaluationUiState(
    val studentName: String = "",
    val rubricName: String = "",
    val rubricDetail: RubricDetail? = null,
    val selectedLevels: Map<Long, Long> = emptyMap(), // CriterionId -> LevelId
    /** Tiempos del cronómetro (segundos) por criterio. Solo en criterios con cortes. */
    val measuredValues: Map<Long, Double> = emptyMap(),
    val totalScore: Double = 0.0,
    val isLoading: Boolean = false,
    val isSaving: Boolean = false,
    val isSaveSuccessful: Boolean = false, // Para feedback visual (check verde)
    val shouldDismissDialog: Boolean = false, // Para cerrar diálogo (solo en guardado manual)
    val error: String? = null,
    val classId: Long = 0,
    val studentId: Long = 0,
    val evaluationId: Long = 0,
    val columnId: String? = null,
    val notes: String = "",
    val criterionLabel: String? = null,
    val criterionStatements: List<CriterionStatement> = emptyList()
) {
    companion object {
        fun default() = RubricEvaluationUiState()
    }
}

class RubricEvaluationViewModel(
    private val rubricsRepository: RubricsRepository,
    private val studentsRepository: StudentsRepository,
    private val evaluationsRepository: EvaluationsRepository,
    private val gradesRepository: GradesRepository,
    private val notebookRepository: NotebookRepository,
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
) {
    private val _uiState = MutableStateFlow(RubricEvaluationUiState())
    val uiState: StateFlow<RubricEvaluationUiState> = _uiState.asStateFlow()

    // Abrir la rubrica del alumno A (carga lenta) y luego la de B, sin cancelacion entre
    // ambas: si A tarda mas en responder que B, A puede terminar DESPUES y sobrescribir el
    // estado con sus datos mientras state.studentId ya es B (se fija de forma sincrona al
    // iniciar la carga) -"Guardar" persistiria entonces los niveles de A bajo el id de B.
    // Mismo patron que loadGeneration en NotebookViewModel: cada carga descarta su
    // resultado si una carga mas reciente ya se lanzo mientras esperaba.
    private var loadGeneration: Long = 0

    init {
        scope.launch {
            RubricEvaluationBus.events.collect { event ->
                val current = _uiState.value
                val rubricId = current.rubricDetail?.rubric?.id ?: return@collect
                if (event.studentId == current.studentId && event.rubricId == rubricId) {
                    // Actualizar en memoria sin re-fetch de DB (fast path)
                    _uiState.update { it.copy(selectedLevels = event.selectedLevels) }
                    calculateScore()
                }
            }
        }
    }


    fun loadEvaluation(studentId: Long, evaluationId: Long, rubricId: Long) {
        _uiState.update {
            it.copy(
                isLoading = true,
                error = null,
                studentId = studentId,
                evaluationId = evaluationId,
                columnId = null,
                isSaveSuccessful = false,
                shouldDismissDialog = false
            )
        }
        val myGeneration = ++loadGeneration
        scope.launch {
            try {
                val evaluationDeferred = async { evaluationsRepository.getEvaluation(evaluationId) }
                val studentDeferred = async { studentsRepository.getStudent(studentId) }
                val rubricDeferred = async { rubricsRepository.getRubricDetail(rubricId) }
                val assessmentsDeferred = async { rubricsRepository.listRubricAssessments(studentId, evaluationId) }

                val evaluation = evaluationDeferred.await()
                val classId = evaluation?.classId ?: 0L
                val student = studentDeferred.await()
                val rubricDetail = rubricDeferred.await()
                val initialAssessments = assessmentsDeferred.await()
                val initialSelectedLevels = initialAssessments.associate { it.criterionId to it.levelId }
                val initialMeasured = measuredValuesOf(initialAssessments)

                if (loadGeneration != myGeneration) return@launch
                _uiState.update { state ->
                    state.copy(
                        studentName = student?.fullName ?: "Alumno",
                        rubricName = rubricDetail?.rubric?.name ?: "Rúbrica",
                        rubricDetail = rubricDetail,
                        selectedLevels = initialSelectedLevels,
                        measuredValues = initialMeasured,
                        classId = classId,
                        criterionLabel = evaluationCriterionLabel(evaluation),
                        criterionStatements = evaluation?.let { EvaluationCriteriaReference.criterionStatements(it.name) } ?: emptyList(),
                        isLoading = false
                    )
                }
                calculateScore()
            } catch (e: Exception) {
                if (loadGeneration == myGeneration) {
                    _uiState.update { it.copy(isLoading = false, error = e.message) }
                }
            }
        }
    }

    fun loadForNotebookCell(studentId: Long, columnId: String, rubricId: Long, evaluationId: Long) {
        _uiState.update { it.copy(
            isLoading = true, 
            error = null,
            studentId = studentId, 
            evaluationId = evaluationId,
            columnId = columnId,
            isSaveSuccessful = false,
            shouldDismissDialog = false
        ) }

        val myGeneration = ++loadGeneration
        scope.launch {
            try {
                val evaluationDeferred = async { evaluationsRepository.getEvaluation(evaluationId) }
                val studentDeferred = async { studentsRepository.getStudent(studentId) }
                val rubricDeferred = async { rubricsRepository.getRubricDetail(rubricId) }
                val gradeDeferred = async { notebookRepository.getGradeForColumn(studentId, columnId) }
                val assessmentsDeferred = async { rubricsRepository.listRubricAssessments(studentId, evaluationId) }

                val evaluation = evaluationDeferred.await()
                val classId = evaluation?.classId ?: 0L
                val student = studentDeferred.await()
                val rubricDetail = rubricDeferred.await()
                val previousGrade = gradeDeferred.await()
                val assessments = assessmentsDeferred.await()

                // Si hay rubricSelections (JSON/String), parsearlo
                val initialSelectedLevels = if (!previousGrade?.rubricSelections.isNullOrBlank()) {
                    parseRubricSelections(previousGrade!!.rubricSelections!!)
                } else {
                    // Fallback a evaluaciones clásicas si no hay en el Cuaderno
                    assessments.associate { it.criterionId to it.levelId }
                }
                val initialMeasured = measuredValuesOf(assessments)

                if (loadGeneration != myGeneration) return@launch
                _uiState.update { state ->
                    state.copy(
                        studentName = student?.fullName ?: "Alumno",
                        rubricName = rubricDetail?.rubric?.name ?: "Rúbrica",
                        rubricDetail = rubricDetail,
                        selectedLevels = initialSelectedLevels,
                        measuredValues = initialMeasured,
                        notes = previousGrade?.evidence ?: "",
                        classId = classId,
                        criterionLabel = evaluationCriterionLabel(evaluation),
                        criterionStatements = evaluation?.let { EvaluationCriteriaReference.criterionStatements(it.name) } ?: emptyList(),
                        isLoading = false
                    )
                }
                calculateScore()
            } catch (e: Exception) {
                if (loadGeneration == myGeneration) {
                    _uiState.update { it.copy(isLoading = false, error = e.message) }
                }
            }
        }
    }

    /** Nivel elegido a mano. Si no cuadra con el tiempo medido, el tiempo deja de valer y se quita. */
    fun selectLevel(criterionId: Long, levelId: Long) {
        _uiState.update { state ->
            val measured = state.measuredValues[criterionId]
            val updatedMeasured = if (measured != null) {
                val criterion = state.rubricDetail?.criteria?.firstOrNull { it.criterion.id == criterionId }
                val timedLevel = criterion?.let { RubricTiming.parse(it.criterion.timingConfig)?.levelFor(measured, it.levels) }
                if (timedLevel?.id != levelId) state.measuredValues - criterionId else state.measuredValues
            } else {
                state.measuredValues
            }
            applyLevelToState(state.copy(measuredValues = updatedMeasured), criterionId, levelId)
        }
    }

    private fun applyLevelToState(state: RubricEvaluationUiState, criterionId: Long, levelId: Long): RubricEvaluationUiState {
        val newSelected = state.selectedLevels + (criterionId to levelId)
        val computedScore = try {
            val rubricDetail = state.rubricDetail
            if (rubricDetail == null) {
                state.totalScore
            } else if (newSelected.isEmpty()) {
                0.0
            } else {
                kotlin.math.round(rubricDetail.calculateScore(newSelected, state.measuredValues) * 100) / 100.0
            }
        } catch (e: Exception) {
            return state.copy(
                selectedLevels = newSelected,
                isSaveSuccessful = false,
                shouldDismissDialog = false,
                error = "Error al calcular nota: ${e.message}"
            )
        }
        return state.copy(
            selectedLevels = newSelected,
            totalScore = computedScore,
            isSaveSuccessful = false,
            shouldDismissDialog = false
        )
    }

    /**
     * Tiempo del cronómetro: pone el nivel según los cortes del criterio.
     * Devuelve el id del nivel elegido, o null si el criterio no tiene cortes válidos.
     */
    fun recordMeasurement(criterionId: Long, seconds: Double): Long? {
        val criterion = _uiState.value.rubricDetail?.criteria?.firstOrNull { it.criterion.id == criterionId } ?: return null
        val level = RubricTiming.parse(criterion.criterion.timingConfig)?.levelFor(seconds, criterion.levels) ?: return null
        _uiState.update { state ->
            applyLevelToState(
                state.copy(measuredValues = state.measuredValues + (criterionId to seconds)),
                criterionId,
                level.id
            )
        }
        return level.id
    }

    /** Quita el nivel elegido (y su tiempo medido, si lo tenía) del criterio. */
    fun deselectLevel(criterionId: Long) {
        _uiState.update { state ->
            if (criterionId !in state.selectedLevels && criterionId !in state.measuredValues) return@update state
            val newSelected = state.selectedLevels - criterionId
            val newMeasured = state.measuredValues - criterionId
            val computedScore = try {
                val rubricDetail = state.rubricDetail
                when {
                    rubricDetail == null -> state.totalScore
                    newSelected.isEmpty() -> 0.0
                    else -> kotlin.math.round(rubricDetail.calculateScore(newSelected, newMeasured) * 100) / 100.0
                }
            } catch (e: Exception) {
                return@update state.copy(
                    selectedLevels = newSelected,
                    measuredValues = newMeasured,
                    isSaveSuccessful = false,
                    shouldDismissDialog = false,
                    error = "Error al calcular nota: ${e.message}"
                )
            }
            state.copy(
                selectedLevels = newSelected,
                measuredValues = newMeasured,
                totalScore = computedScore,
                isSaveSuccessful = false,
                shouldDismissDialog = false
            )
        }
    }

    /** Borra el tiempo; el nivel elegido se queda (se puede cambiar a mano). */
    fun clearMeasurement(criterionId: Long) {
        _uiState.update {
            it.copy(measuredValues = it.measuredValues - criterionId, isSaveSuccessful = false, shouldDismissDialog = false)
        }
    }

    /**
     * Tiempo de equipo: pone [seconds] y su nivel en el criterio [criterionId] a cada alumno de
     * [studentIds] y lo guarda ya. Solo cambia ese criterio: los demás niveles, sus tiempos y el
     * texto de evidencia de cada alumno se conservan. El alumno abierto se salta (se guarda con su
     * propio Guardar). [onComplete] recibe los ids que no se pudieron guardar (hilo de fondo).
     */
    fun applyMeasurementToStudents(
        criterionId: Long,
        seconds: Double,
        studentIds: List<Long>,
        onComplete: (List<Long>) -> Unit,
    ) {
        val state = _uiState.value
        val rubricDetail = state.rubricDetail
        val criterion = rubricDetail?.criteria?.firstOrNull { it.criterion.id == criterionId }
        val level = criterion?.let { RubricTiming.parse(it.criterion.timingConfig)?.levelFor(seconds, it.levels) }
        val targets = studentIds.distinct().filter { it != state.studentId }
        if (rubricDetail == null || level == null || targets.isEmpty()) {
            onComplete(if (level == null) targets else emptyList())
            return
        }
        scope.launch {
            val failed = mutableListOf<Long>()
            val classId = if (state.classId > 0) state.classId
                else runCatching { evaluationsRepository.getEvaluation(state.evaluationId)?.classId }.getOrNull() ?: 0L
            val columnId = state.columnId?.takeIf { it.isNotBlank() }
                ?: runCatching { notebookRepository.getColumnIdForEvaluation(state.evaluationId) }.getOrNull()
                ?: "eval_${state.evaluationId}"
            for (studentId in targets) {
                try {
                    require(classId > 0) { "Sin clase" }
                    val grade = notebookRepository.getGradeForColumn(studentId, columnId)
                    val existingAssessments = rubricsRepository.listRubricAssessments(studentId, state.evaluationId)
                    val previous = grade?.rubricSelections?.takeIf { it.isNotBlank() }?.let { parseRubricSelections(it) }
                        ?: existingAssessments.associate { it.criterionId to it.levelId }
                    val selections = previous + (criterionId to level.id)
                    val measured = measuredValuesOf(existingAssessments) + (criterionId to seconds)
                    val score = kotlin.math.round(rubricDetail.calculateScore(selections, measured) * 100) / 100.0
                    notebookRepository.upsertGrade(
                        classId = classId,
                        studentId = studentId,
                        columnId = columnId,
                        evaluationId = state.evaluationId,
                        numericValue = score,
                        rubricSelections = selections.entries.joinToString(",") { "${it.key}:${it.value}" },
                        evidence = null, // null conserva el texto que ya tuviera
                    )
                    // Con el mismo nivel, la fila conserva su tiempo (upsertRubricAssessment).
                    selections.forEach { (cId, lId) ->
                        rubricsRepository.saveRubricAssessment(
                            studentId = studentId,
                            evaluationId = state.evaluationId,
                            criterionId = cId,
                            levelId = lId,
                        )
                    }
                    rubricsRepository.saveRubricAssessmentMeasurement(
                        studentId = studentId,
                        evaluationId = state.evaluationId,
                        criterionId = criterionId,
                        measuredValue = seconds,
                    )
                    RubricEvaluationBus.emit(
                        RubricEvaluationSavedEvent(
                            studentId = studentId,
                            rubricId = rubricDetail.rubric.id,
                            selectedLevels = selections,
                            score = score,
                            columnId = columnId,
                        )
                    )
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    failed += studentId
                }
            }
            if (failed.size < targets.size) {
                NotebookRefreshBus.emitRefresh()
            }
            onComplete(failed)
        }
    }

    private fun measuredValuesOf(assessments: List<RubricAssessment>): Map<Long, Double> =
        assessments.mapNotNull { a -> a.measuredValue?.let { a.criterionId to it } }.toMap()

    fun updateNotes(notes: String) {
        _uiState.update { it.copy(notes = notes, isSaveSuccessful = false, shouldDismissDialog = false) }
    }


    internal fun calculateScore() {
        _uiState.update { state ->
            val rubricDetail = state.rubricDetail ?: return@update state
            val selectedLevels = state.selectedLevels
            
            if (selectedLevels.isEmpty()) {
                return@update state.copy(totalScore = 0.0)
            }

            val score = rubricDetail.calculateScore(selectedLevels, state.measuredValues)
            state.copy(totalScore = kotlin.math.round(score * 100) / 100.0)
        }
    }

    fun save(manual: Boolean = true, emitNotebookRefresh: Boolean = true, onSuccess: () -> Unit) {
        val state = _uiState.value
        if (state.isSaving) return
        
        _uiState.update { it.copy(isSaving = true, error = null) }
        
        scope.launch {
            try {
                val computedScore = state.rubricDetail
                    ?.calculateScore(state.selectedLevels, state.measuredValues)
                    ?.let { kotlin.math.round(it * 100) / 100.0 }
                    ?: state.totalScore

                // Serializar selecciones a String (formato simple id:id,id:id)
                val selectionsString = state.selectedLevels.entries.joinToString(",") { "${it.key}:${it.value}" }
                val classId = if (state.classId > 0) {
                    state.classId
                } else {
                    evaluationsRepository.getEvaluation(state.evaluationId)?.classId ?: 0L
                }
                require(classId > 0) { "No se pudo resolver la clase de la evaluación ${state.evaluationId}" }

                val effectiveColumnId = state.columnId?.takeIf { it.isNotBlank() }
                    ?: notebookRepository.getColumnIdForEvaluation(state.evaluationId)
                    ?: "eval_${state.evaluationId}"

                if (state.selectedLevels.isEmpty()) {
                    // Sin niveles marcados: vaciar la nota (null, no 0.0) y borrar valoraciones previas.
                    notebookRepository.saveGrade(
                        classId = classId,
                        studentId = state.studentId,
                        columnId = effectiveColumnId,
                        evaluationId = state.evaluationId,
                        value = null
                    )
                    if (state.notes.isNotBlank()) {
                        gradesRepository.saveGrade(
                            classId = classId,
                            studentId = state.studentId,
                            columnId = effectiveColumnId,
                            evaluationId = state.evaluationId,
                            value = null,
                            evidence = state.notes,
                            rubricSelections = null
                        )
                    }
                    rubricsRepository.deleteRubricAssessmentsForStudent(
                        studentId = state.studentId,
                        evaluationId = state.evaluationId
                    )
                } else {
                    notebookRepository.upsertGrade(
                        classId = classId,
                        studentId = state.studentId,
                        columnId = effectiveColumnId,
                        evaluationId = state.evaluationId,
                        numericValue = computedScore,
                        rubricSelections = selectionsString,
                        evidence = state.notes.takeIf { it.isNotBlank() }
                    )

                    // 2. Eliminar criterios desmarcados y guardar los marcados.
                    val existingAssessments = rubricsRepository.listRubricAssessments(state.studentId, state.evaluationId)
                    for (existing in existingAssessments) {
                        if (existing.criterionId !in state.selectedLevels) {
                            rubricsRepository.deleteRubricAssessment(
                                studentId = state.studentId,
                                evaluationId = state.evaluationId,
                                criterionId = existing.criterionId
                            )
                        }
                    }
                    state.selectedLevels.forEach { (criterionId, levelId) ->
                        rubricsRepository.saveRubricAssessment(
                            studentId = state.studentId,
                            evaluationId = state.evaluationId,
                            criterionId = criterionId,
                            levelId = levelId
                        )
                    }
                    // Tiempo del cronómetro: va detrás porque necesita la fila de la valoración.
                    state.rubricDetail?.criteria
                        ?.filter { it.criterion.timingConfig != null && it.criterion.id in state.selectedLevels }
                        ?.forEach { timed ->
                            rubricsRepository.saveRubricAssessmentMeasurement(
                                studentId = state.studentId,
                                evaluationId = state.evaluationId,
                                criterionId = timed.criterion.id,
                                measuredValue = state.measuredValues[timed.criterion.id],
                            )
                        }
                }
                
                // 3. Ya no es necesario llamar por separado a gradesRepository.saveGrade 
                // ya que notebookRepository.upsertGrade lo hace internamente.
                // Sin embargo, para mantener compatibilidad con flujos de evaluación que NO son del cuaderno,
                // nos aseguramos de que el columnId esté bien formado.

                // 4. Sincronización de UI y Notificaciones
                // No llamamos a notebookRepository.upsertGrade de nuevo si state.columnId es redundante con effectiveColumnId
                
                // NOTIFICAR REFRESH
                if (emitNotebookRefresh) {
                    NotebookRefreshBus.emitRefresh()
                }
                
                // NOTIFICAR AL BUS PARA SINCRONIZACIÓN REACTIVA
                RubricEvaluationBus.emit(
                    RubricEvaluationSavedEvent(
                        studentId = state.studentId,
                        rubricId = state.rubricDetail?.rubric?.id ?: 0L,
                        selectedLevels = state.selectedLevels,
                        score = computedScore,
                        columnId = effectiveColumnId
                    )
                )

                _uiState.update { 
                    it.copy(
                        totalScore = computedScore,
                        isSaving = false, 
                        isSaveSuccessful = true,
                        shouldDismissDialog = manual
                    ) 
                }
                
                if (manual) {
                    onSuccess()
                }
            } catch (e: Exception) {
                _uiState.update { it.copy(isSaving = false, isSaveSuccessful = false, error = "Error al guardar: ${e.message}") }
            }
        }
    }

    // El texto del criterio curricular que evalua esta rubrica. Primero se busca el enunciado
    // oficial en EvaluationCriteriaReference por el titulo del instrumento (mismo catalogo que usa
    // el importador para la Rejilla de observacion, ver KmpBridge.swift). Si el instrumento no esta
    // en ese catalogo (otra materia/curso), se cae a la `description` de la evaluacion asociada. Un
    // bug de sync ya corregido pudo dejar ahi un volcado del propio objeto
    // (`Evaluation(id=..., description=Evaluation(...`) o la nota generica de importacion
    // ("Instrumento importado desde..."); ambas formas se ignoran en vez de mostrarse, cayendo a
    // codigo o nombre.
    private fun evaluationCriterionLabel(evaluation: Evaluation?): String? {
        evaluation ?: return null
        EvaluationCriteriaReference.criterionStatement(evaluation.name)?.let { return it }
        val description = evaluation.description?.trim()
        if (!description.isNullOrEmpty() &&
            !description.startsWith("Evaluation(id=") &&
            !description.contains("description=Evaluation(") &&
            !description.startsWith("Instrumento importado desde ")
        ) {
            return description
        }
        val code = evaluation.code.trim()
        if (code.isNotEmpty()) return code
        val name = evaluation.name.trim()
        if (name.isNotEmpty()) return name
        return null
    }

    private fun parseRubricSelections(selectionsString: String): Map<Long, Long> {
        return try {
            selectionsString.split(",")
                .filter { it.contains(":") }
                .associate { 
                    val parts = it.split(":")
                    parts[0].toLong() to parts[1].toLong()
                }
        } catch (e: Exception) {
            emptyMap()
        }
    }
}
