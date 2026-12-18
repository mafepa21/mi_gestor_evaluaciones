package com.migestor.shared.viewmodel

import com.migestor.shared.usecase.NotebookEvaluation
import com.migestor.shared.workgroup.WorkGroupComposeHistoryInput
import com.migestor.shared.workgroup.WorkGroupMark
import com.migestor.shared.domain.*
import com.migestor.shared.formula.FormulaEvaluator
import com.migestor.shared.notebook.validateFormula
import com.migestor.shared.repository.*
import com.migestor.shared.usecase.*
import com.migestor.shared.util.NotebookRefreshBus
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.sync.withLock
import kotlinx.datetime.Clock
import kotlin.native.ObjCName

enum class NotebookViewModelSaveState { Saved, Unsaved, Saving, Failed }

private const val WORK_GROUP_RELOAD_DEBOUNCE_MS = 300L

class NotebookViewModel(
    private val notebookRepository: NotebookRepository,
    private val evaluationsRepository: EvaluationsRepository,
    private val rubricsRepository: RubricsRepository,
    private val studentImporter: StudentImporter = StudentImporter(),
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.Default),
    private val offloadComputationToBackground: Boolean = false,
) {
    private val _numericDrafts = MutableStateFlow<Map<Pair<Long, String>, String>>(emptyMap())
    private val _textDrafts = MutableStateFlow<Map<Pair<Long, String>, String>>(emptyMap())
    private val _checkDrafts = MutableStateFlow<Map<Pair<Long, String>, Boolean>>(emptyMap())
    private val _activeCell = MutableStateFlow<ActiveCell?>(null)
    private val _selectedTabId = MutableStateFlow<String?>(null)
    private val formulaEvaluator = FormulaEvaluator()
    private val averageCache = AverageCache()
    private val saveQueue = NotebookSaveQueue()
    private var saveQueueJob: Job? = null

    init {
        loadInitialData()
        observeRefreshSignals()
        observeRubricEvaluationEvents()
    }

    private val _isSyncing = MutableStateFlow(false)
    val isSyncing: StateFlow<Boolean> = _isSyncing.asStateFlow()

    private val _isDirty = MutableStateFlow(false)
    val isDirty: StateFlow<Boolean> = _isDirty.asStateFlow()
    private val _hasSaveError = MutableStateFlow(false)
    private val _pendingInlineSaves = MutableStateFlow(0)
    private val _pendingInlineCellSaves = MutableStateFlow<Set<Pair<Long, String>>>(emptySet())
    private var lastInlineSaveCompletedAtEpochMs: Long = 0L

    val saveState: StateFlow<NotebookViewModelSaveState> = combine(_isDirty, _isSyncing, _hasSaveError) { dirty, syncing, hasSaveError ->
        when {
            syncing -> NotebookViewModelSaveState.Saving
            hasSaveError -> NotebookViewModelSaveState.Failed
            dirty -> NotebookViewModelSaveState.Unsaved
            else -> NotebookViewModelSaveState.Saved
        }
    }.stateIn(scope, SharingStarted.WhileSubscribed(), NotebookViewModelSaveState.Saved)

    fun markDirty() { _isDirty.value = true }
    fun markClean() { _isDirty.value = false }
    fun setSyncing(syncing: Boolean) { _isSyncing.value = syncing }

    private fun beginInlineSave() {
        _hasSaveError.value = false
        _pendingInlineSaves.update { it + 1 }
        setSyncing(true)
    }

    private fun markSaveFailed() {
        _hasSaveError.value = true
        markDirty()
    }

    private fun markCellAsSaving(studentId: Long, columnId: String) {
        _pendingInlineCellSaves.update { it + (studentId to columnId) }
        beginInlineSave()
    }

    private fun markCellAsSaved(studentId: Long, columnId: String): Int {
        _pendingInlineCellSaves.update { it - (studentId to columnId) }
        lastInlineSaveCompletedAtEpochMs = Clock.System.now().toEpochMilliseconds()
        return endInlineSave()
    }

    private fun shouldSkipObserverReloadForInlineSave(): Boolean {
        if (_pendingInlineCellSaves.value.isNotEmpty()) return true
        val elapsed = Clock.System.now().toEpochMilliseconds() - lastInlineSaveCompletedAtEpochMs
        return elapsed in 0..1_000
    }

    private fun endInlineSave(): Int {
        _pendingInlineSaves.update { current -> (current - 1).coerceAtLeast(0) }
        val remaining = _pendingInlineSaves.value
        if (remaining == 0) {
            setSyncing(false)
        }
        return remaining
    }

    private val _state = MutableStateFlow<NotebookUiState>(NotebookUiState.Loading)
    val state: StateFlow<NotebookUiState> = _state.asStateFlow()

    val structureState: StateFlow<NotebookStructureState> = state
        .map { it.toStructureState() }
        .distinctUntilChanged()
        .stateIn(scope, SharingStarted.Eagerly, NotebookStructureState())

    val rowsState: StateFlow<NotebookRowsState> = state
        .map { it.toRowsState() }
        .distinctUntilChanged()
        .stateIn(scope, SharingStarted.Eagerly, NotebookRowsState())

    val selectionState: StateFlow<NotebookSelectionState> = state
        .map { it.toSelectionState() }
        .distinctUntilChanged()
        .stateIn(scope, SharingStarted.Eagerly, NotebookSelectionState())

    val notebookSaveState: StateFlow<NotebookSaveState> = combine(saveState, _isDirty, _isSyncing) { saveState, dirty, syncing ->
        NotebookSaveState(
            state = saveState,
            isDirty = dirty,
            isSaving = syncing,
            isSaved = saveState == NotebookViewModelSaveState.Saved,
        )
    }
        .distinctUntilChanged()
        .stateIn(scope, SharingStarted.Eagerly, NotebookSaveState())

    val inspectorState: StateFlow<NotebookInspectorState> = state
        .map { it.toInspectorState() }
        .distinctUntilChanged()
        .stateIn(scope, SharingStarted.Eagerly, NotebookInspectorState())

    val averageState: StateFlow<NotebookAverageState> = state
        .map { it.toAverageState() }
        .distinctUntilChanged()
        .stateIn(scope, SharingStarted.Eagerly, NotebookAverageState())

    private val _importResult = MutableStateFlow<ImportResult?>(null)
    val importResult: StateFlow<ImportResult?> = _importResult.asStateFlow()

    val userRubrics: Flow<List<RubricDetail>> = rubricsRepository.observeRubrics()

    private var activeClassId: Long? = null
    private var observerJob: Job? = null
    private var cachedEvaluations: List<Evaluation> = emptyList()
    private var cachedEvaluationsClassId: Long? = null

    // Guardar/instrumentos estructurados dispara varias recargas concurrentes de la misma
    // clase (Swift `refreshCurrentNotebook` + `NotebookRefreshBus` + el observador reactivo de
    // `startObservingData`), sin cancelación entre ellas. Sin este contador, la última lectura
    // en TERMINAR gana aunque sea la más vieja en LANZARSE, dejando el Cuaderno "congelado" en
    // un valor de un guardado anterior. Cada carga captura su generación antes del primer
    // `suspend` y descarta su resultado si una carga más reciente ya se lanzó mientras esperaba.
    private var loadGeneration: Long = 0
    // Carga completa en curso (`selectClass`). Una recarga nueva cancela la anterior para no
    // leer y montar el Cuaderno entero varias veces a la vez; `loadGeneration` sigue como red
    // de seguridad (la cancelación solo llega en el siguiente punto de suspensión).
    private var loadJob: Job? = null

    // Pausa explícita de la recarga reactiva (p. ej. con la hoja de evaluación masiva abierta:
    // cada autoguardado por alumno recargaría el Cuaderno de detrás). Mientras dura, los
    // cambios de BD y las señales de `NotebookRefreshBus` solo se anotan; al levantarla se
    // hace UNA recarga si llegó alguno. Un cambio de clase la resetea.
    private val _reactiveReloadPaused = MutableStateFlow(false)
    private val _reloadPendingWhilePaused = MutableStateFlow(false)
    val isReactiveReloadPaused: Boolean get() = _reactiveReloadPaused.value
    private val workGroupWriteMutex = kotlinx.coroutines.sync.Mutex()
    private var workGroupReloadJob: Job? = null
    private var activeWorkGroupWrites = 0

    private fun loadInitialData() {
        // Placeholder for initial data loading if needed
    }

    private fun observeRefreshSignals() {
        scope.launch {
            NotebookRefreshBus.refreshSignal.collect {
                if (_reactiveReloadPaused.value) {
                    _reloadPendingWhilePaused.value = true
                    return@collect
                }
                if (activeWorkGroupWrites > 0 || workGroupReloadJob?.isActive == true) {
                    return@collect
                }
                activeClassId?.let { selectClass(it, force = true) }
            }
        }
    }

    private fun observeRubricEvaluationEvents() {
        scope.launch {
            RubricEvaluationBus.events.collect { event ->
                if (_reactiveReloadPaused.value) {
                    _reloadPendingWhilePaused.value = true
                    return@collect
                }
                val columnId = event.columnId ?: return@collect
                
                _state.update { currentState ->
                    if (currentState !is NotebookUiState.Data) return@update currentState
                    
                    // Buscar el evaluationId asociado a esa columna
                    val evalId = currentState.sheet.columns.find { it.id == columnId }?.evaluationId ?: return@update currentState

                    val resolvedValue = if (event.selectedLevels.isEmpty()) null else event.score
                    val updatedRows = currentState.sheet.rows.map { row ->
                        if (row.student.id == event.studentId) {
                            val updatedCells = row.cells.map { cell ->
                                if (cell.evaluationId == evalId) {
                                    cell.copy(value = resolvedValue)
                                } else {
                                    cell
                                }
                            }
                            row.copy(cells = updatedCells)
                        } else {
                            row
                        }
                    }
                    val updatedSheet = currentState.sheet.copy(rows = updatedRows)
                    val recalculatedDrafts = _numericDrafts.value.toMutableMap()
                    recalculatedDrafts[event.studentId to columnId] = event.score.toString()
                    applyCalculatedDraftsForStudent(
                        studentId = event.studentId,
                        snapshot = updatedSheet,
                        evaluations = cachedEvaluations,
                        numericDrafts = recalculatedDrafts,
                    )
                    _numericDrafts.value = recalculatedDrafts
                    val sanitizedSheet = stripStaleCalculatedPersistedGrades(
                        sheet = updatedSheet,
                        numericDrafts = recalculatedDrafts,
                        onlyStudentId = event.studentId,
                    )
                    currentState.copy(
                        sheet = sanitizedSheet,
                        numericDrafts = recalculatedDrafts
                    ).withActiveTabAveragesForStudent(event.studentId)
                }
            }
        }
    }

    private fun buildDataState(
        snapshot: NotebookSheet,
        evaluations: List<Evaluation>,
        previous: NotebookUiState.Data? = null,
    ): NotebookUiState.Data {
        val numDrafts = mutableMapOf<Pair<Long, String>, String>()
        val txtDrafts = mutableMapOf<Pair<Long, String>, String>()
        val chkDrafts = mutableMapOf<Pair<Long, String>, Boolean>()
        val columnIdsByEvaluationId = snapshot.columns
            .filter { it.evaluationId != null }
            .groupBy { it.evaluationId!! }
            .mapValues { (_, cols) -> cols.map { it.id } }

        snapshot.rows.forEach { row ->
            val sId = row.student.id

            row.cells.forEach { cell ->
                if (cell.evaluationId != null && cell.value != null) {
                    numDrafts[sId to "eval_${cell.evaluationId}"] = cell.value.toString()
                }
            }

            row.persistedGrades.forEach { grade ->
                grade.value?.let { numDrafts[sId to grade.columnId] = it.toString() }
                grade.evaluationId?.let { evalId ->
                    grade.value?.let { value ->
                        numDrafts[sId to "eval_$evalId"] = value.toString()
                        columnIdsByEvaluationId[evalId]?.forEach { columnId ->
                            numDrafts[sId to columnId] = value.toString()
                        }
                    }
                }
            }

            row.persistedCells.forEach { cell ->
                cell.textValue?.let { txtDrafts[sId to cell.columnId] = it }
                cell.boolValue?.let { chkDrafts[sId to cell.columnId] = it }
                cell.iconValue?.let { txtDrafts[sId to cell.columnId] = it }
                cell.ordinalValue?.let { txtDrafts[sId to cell.columnId] = it }
            }
        }

        applyCalculatedDrafts(snapshot = snapshot, evaluations = evaluations, numericDrafts = numDrafts)
        val sanitizedSnapshot = stripStaleCalculatedPersistedGrades(
            sheet = snapshot,
            numericDrafts = numDrafts,
        )

        return NotebookUiState.Data(
            sheet = sanitizedSnapshot,
            selectedColumnIds = previous?.selectedColumnIds ?: emptySet(),
            isColumnSelectionMode = previous?.isColumnSelectionMode ?: false,
            rubricEvaluationTarget = previous?.rubricEvaluationTarget,
            activeCellEditor = previous?.activeCellEditor,
            activeCell = previous?.activeCell,
            numericDrafts = numDrafts,
            textDrafts = txtDrafts,
            checkDrafts = chkDrafts,
            workGroups = snapshot.workGroups,
            workGroupMembers = snapshot.workGroupMembers
        ).withActiveTabAverages()
    }

    val currentClassId: Long? get() = activeClassId

    /**
     * Pausa (o reanuda) la recarga reactiva del Cuaderno. Al reanudar, si llegó algún cambio
     * durante la pausa (propio o por sincronización), se hace exactamente una recarga.
     */
    fun setReactiveReloadPaused(paused: Boolean) {
        if (paused) {
            _reactiveReloadPaused.value = true
            return
        }
        if (!_reactiveReloadPaused.compareAndSet(expect = true, update = false)) return
        if (_reloadPendingWhilePaused.compareAndSet(expect = true, update = false)) {
            activeClassId?.let { selectClass(it, force = true) }
        }
    }

    private fun resetReactiveReloadPause() {
        _reactiveReloadPaused.value = false
        _reloadPendingWhilePaused.value = false
    }

    fun selectClass(classId: Long, force: Boolean = false) {
        if (!force && activeClassId == classId) return
        flushAllPendingColumnGradeSaves()
        // Otra clase: la pausa y lo pendiente eran de la anterior (la carga nueva ya es completa).
        if (activeClassId != classId) resetReactiveReloadPause()

        // Nunca emitir Loading si ya tenemos datos para esta clase.
        // Esto evita que refrescos forzados (sync, addColumn, etc.) destruyan
        // la jerarquía SwiftUI y los @State/@FocusState de las celdas en edición.
        val alreadyHasData = _state.value is NotebookUiState.Data && activeClassId == classId
        activeClassId = classId
        observerJob?.cancel()
        if (!alreadyHasData) {
            _state.value = NotebookUiState.Loading
        }

        val myGeneration = ++loadGeneration

        // Una recarga forzada nueva deja sin efecto la anterior: se cancela su trabajo.
        // Los guardados pendientes no viven en este Job (ver `flushAllPendingColumnGradeSaves`).
        loadJob?.cancel()
        loadJob = scope.launch {
            try {
                val snapshot = notebookRepository.loadNotebookSnapshot(classId)
                val evaluations = loadEvaluationsIfNeeded(
                    classId = classId,
                    snapshot = snapshot,
                    allowCachedForClass = false,
                )
                if (loadGeneration != myGeneration) return@launch
                val currentData = _state.value as? NotebookUiState.Data
                val freshDataState = if (offloadComputationToBackground) {
                    withContext(Dispatchers.Default) {
                        buildDataState(snapshot, evaluations, currentData)
                    }
                } else {
                    buildDataState(snapshot, evaluations, currentData)
                }
                if (loadGeneration != myGeneration) return@launch

                // Si hay un dirty en curso (usuario editando), preservar sus drafts
                // para no pisar valores que aún no han disparado su guardado.
                if (_isDirty.value && currentData != null) {
                    // .update{} en vez de leer .value y reasignarlo: si el usuario teclea
                    // otra celda (updateDraft, en otro hilo) justo entre leer y reasignar,
                    // una asignacion directa pisaria ese draft nuevo con un merge calculado
                    // antes de que existiera.
                    _numericDrafts.update { freshDataState.numericDrafts + it }
                    _textDrafts.update { freshDataState.textDrafts + it }
                    _checkDrafts.update { freshDataState.checkDrafts + it }
                    val mergedState = freshDataState.copy(
                        numericDrafts = _numericDrafts.value,
                        textDrafts = _textDrafts.value,
                        checkDrafts = _checkDrafts.value
                    )
                    val mergedWithAverages = if (offloadComputationToBackground) {
                        withContext(Dispatchers.Default) {
                            mergedState.withActiveTabAverages()
                        }
                    } else {
                        mergedState.withActiveTabAverages()
                    }
                    if (loadGeneration != myGeneration) return@launch
                    _state.value = mergedWithAverages
                } else {
                    _numericDrafts.value = freshDataState.numericDrafts
                    _textDrafts.value = freshDataState.textDrafts
                    _checkDrafts.value = freshDataState.checkDrafts
                    _state.value = freshDataState
                    markClean()
                }

                _selectedTabId.value = resolveSelectedTabId((_state.value as? NotebookUiState.Data)?.sheet?.tabs ?: emptyList())

                // Verificamos si seguimos registrados en la misma clase tras el suspend
                if (activeClassId == classId) {
                    startObservingData(classId)
                }
            } catch (e: CancellationException) {
                // Sustituida por una recarga más reciente: no es un error de carga.
                throw e
            } catch (e: Exception) {
                if (activeClassId == classId) {
                    _state.value = NotebookUiState.Error(e.message ?: "Error al cargar el cuaderno")
                }
            }
        }
    }

    private fun startObservingData(classId: Long) {
        observerJob?.cancel()
        observerJob = combine(
            notebookRepository.observeStudentChanges(classId),
            notebookRepository.observeGradesForClass(classId)
        ) { _, _ -> }
            .drop(1)
            .debounce(400) // Evita recargas ante ráfagas de cambios (ej: escritura rápida)
            .onEach {
                val currentState = _state.value
                if (currentState is NotebookUiState.Data) {
                    if (_reactiveReloadPaused.value) {
                        _reloadPendingWhilePaused.value = true
                        return@onEach
                    }
                    if (shouldSkipObserverReloadForInlineSave()) return@onEach
                    val myGeneration = ++loadGeneration
                    try {
                        val updatedSnapshot = notebookRepository.loadNotebookSnapshot(classId)
                        val evaluations = loadEvaluationsIfNeeded(
                            classId = classId,
                            snapshot = updatedSnapshot,
                            allowCachedForClass = true,
                        )
                        if (loadGeneration != myGeneration) return@onEach
                        val freshState = if (offloadComputationToBackground) {
                            withContext(Dispatchers.Default) {
                                buildDataState(updatedSnapshot, evaluations, currentState)
                            }
                        } else {
                            buildDataState(updatedSnapshot, evaluations, currentState)
                        }
                        if (loadGeneration != myGeneration) return@onEach

                        // Preservar los drafts del usuario si está en medio de una edición.
                        // Esto evita que el eco de nuestras propias escrituras en DB pise
                        // los valores locales de las celdas antes de que el usuario confirme.
                        if (_isDirty.value) {
                            // Mismo motivo que en selectClass: .update{} evita pisar un draft
                            // tecleado justo entre leer _numericDrafts.value y reasignarlo.
                            _numericDrafts.update { freshState.numericDrafts + it }
                            _textDrafts.update { freshState.textDrafts + it }
                            _checkDrafts.update { freshState.checkDrafts + it }
                            val mergedState = freshState.copy(
                                numericDrafts = _numericDrafts.value,
                                textDrafts = _textDrafts.value,
                                checkDrafts = _checkDrafts.value
                            )
                            val mergedWithAverages = if (offloadComputationToBackground) {
                                withContext(Dispatchers.Default) {
                                    mergedState.withActiveTabAverages()
                                }
                            } else {
                                mergedState.withActiveTabAverages()
                            }
                            if (loadGeneration != myGeneration) return@onEach
                            _state.value = mergedWithAverages
                        } else {
                            _numericDrafts.value = freshState.numericDrafts
                            _textDrafts.value = freshState.textDrafts
                            _checkDrafts.value = freshState.checkDrafts
                            _state.value = freshState
                        }
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        // Log o manejar error de actualización silenciosa
                    }
                }
            }.launchIn(scope)
    }

    fun addStudent(firstName: String, lastName: String, isInjured: Boolean = false) {
        val classId = activeClassId ?: return
        scope.launch {
            try {
                notebookRepository.addStudent(classId, firstName, lastName, isInjured)
                updateLocalStudentList()
            } catch (e: Exception) {
                // Manejar error
            }
        }
    }

    private fun updateLocalStudentList() {
        // Opcional: optimismo UI
        val currentState = _state.value
        if (currentState is NotebookUiState.Data) {
            // ... implementar lógica de optimismo si es necesario
        }
    }

    fun importStudents(content: String) {
        val classId = activeClassId ?: return
        scope.launch {
            val result = studentImporter.import(content)
            if (result is ImportResult.Success || result is ImportResult.PartialSuccess) {
                val studentsToImport = (result as? ImportResult.Success)?.students 
                    ?: (result as? ImportResult.PartialSuccess)?.students 
                    ?: emptyList()
                
                for (student in studentsToImport) {
                    notebookRepository.addStudent(classId, student.firstName, student.lastName, isInjured = false)
                }
            }
            _importResult.value = result
        }
    }

    fun deleteStudent(studentId: Long) {
        val classId = activeClassId ?: return
        scope.launch {
            try {
                notebookRepository.removeStudent(classId, studentId)
            } catch (e: Exception) {
                // Manejar error
            }
        }
    }

    fun saveGrade(studentId: Long, evaluationId: Long, value: Double?) {
        val classId = activeClassId ?: return
        val columnId = "eval_$evaluationId"
        _numericDrafts.update { drafts ->
            val key = studentId to columnId
            if (value == null) drafts - key else drafts + (key to value.toString())
        }
        updateEvaluationGradeLocally(
            studentId = studentId,
            columnId = columnId,
            evaluationId = evaluationId,
            value = value,
            rubricSelections = null,
        )
        markCellAsSaving(studentId, columnId)
        scope.launch {
            try {
                notebookRepository.saveGrade(
                    classId = classId,
                    studentId = studentId,
                    columnId = columnId,
                    evaluationId = evaluationId,
                    value = value
                )
            } catch (e: Exception) {
                // Manejar error
            } finally {
                if (markCellAsSaved(studentId, columnId) == 0) {
                    markClean()
                }
            }
        }
    }

    fun onRubricCellClicked(studentId: Long, columnId: String, rubricId: Long, evaluationId: Long) {
        val currentState = _state.value as? NotebookUiState.Data ?: return
        _state.value = currentState.copy(
            rubricEvaluationTarget = RubricEvaluationTarget(studentId, columnId, rubricId, evaluationId)
        )
    }

    fun clearRubricEvaluationTarget() {
        val currentState = _state.value as? NotebookUiState.Data ?: return
        _state.value = currentState.copy(rubricEvaluationTarget = null)
    }

    fun activateEditor(studentIndex: Int, student: com.migestor.shared.domain.Student, column: NotebookColumnDefinition, currentValue: String) {
        val currentState = _state.value as? NotebookUiState.Data ?: return
        _state.value = currentState.copy(
            activeCellEditor = ActiveCellEditor(studentIndex, student, column, currentValue)
        )
    }

    fun clearActiveEditor() {
        val currentState = _state.value as? NotebookUiState.Data ?: return
        _state.value = currentState.copy(activeCellEditor = null)
    }

    fun upsertRubricGrade(studentId: Long, columnId: String, numericValue: Double, rubricSelections: String, evaluationId: Long) {
        val classId = activeClassId ?: return
        val safeColumnId = columnId.ifBlank { "eval_$evaluationId" }
        _numericDrafts.update { drafts ->
            drafts + ((studentId to safeColumnId) to numericValue.toString())
        }
        updateEvaluationGradeLocally(
            studentId = studentId,
            columnId = safeColumnId,
            evaluationId = evaluationId,
            value = numericValue,
            rubricSelections = rubricSelections,
        )
        markCellAsSaving(studentId, safeColumnId)
        scope.launch {
            try {
                notebookRepository.upsertGrade(
                    classId = classId,
                    studentId = studentId,
                    columnId = safeColumnId,
                    evaluationId = evaluationId,
                    numericValue = numericValue,
                    rubricSelections = rubricSelections,
                    evidence = null
                )
            } catch (e: Exception) {
                // Manejar error
            } finally {
                if (markCellAsSaved(studentId, safeColumnId) == 0) {
                    markClean()
                }
            }
        }
    }

    fun saveTab(tab: NotebookTab) {
        val classId = activeClassId ?: return
        scope.launch {
            notebookRepository.saveTab(classId, tab)
            // Aquí podríamos forzar recarga del snapshot si queremos ver el cambio reflejado
            // selectClass(classId, force = true)
        }
    }

    fun saveTabFixedWidth(tabId: String, widthDp: Double) {
        val classId = activeClassId ?: return
        val currentState = _state.value as? NotebookUiState.Data ?: return
        val tab = currentState.sheet.tabs.firstOrNull { it.id == tabId } ?: return

        // Optimismo local: actualizar el ancho en el estado sin recargar el sheet completo.
        // El observer de cambios detectará la persistencia en background.
        updateDataStateWithoutAverages { state ->
            val updatedTabs = state.sheet.tabs.map {
                if (it.id == tabId) it.copy(fixedColumnWidth = widthDp) else it
            }
            state.copy(sheet = state.sheet.copy(tabs = updatedTabs))
        }

        scope.launch {
            notebookRepository.saveTab(classId, tab.copy(fixedColumnWidth = widthDp))
            // No selectClass: cambio puramente presentacional, el observer lo recogerá.
        }
    }

    fun deleteTab(tabId: String) {
        val classId = activeClassId ?: return
        val currentState = _state.value as? NotebookUiState.Data ?: return
        scope.launch {
            try {
                // Borrar una evaluación nunca borra sus bloques: pasan a ser pestañas sueltas
                // (con sus notas). Solo se borra la pestaña pedida y sus columnas propias.
                val tabs = currentState.sheet.tabs
                tabs.filter { it.parentTabId == tabId }.forEach { child ->
                    notebookRepository.saveTab(
                        classId,
                        child.copy(
                            parentTabId = null,
                            weight = null,
                            trace = child.trace.copy(updatedAt = Clock.System.now()),
                        ),
                    )
                }
                val removedTabIds = setOf(tabId)
                val columnsToAdjust = currentState.sheet.columns.filter { column ->
                    column.tabIds.any { it in removedTabIds } && !column.sharedAcrossTabs
                }
                columnsToAdjust.forEach { column ->
                    val remainingTabIds = column.tabIds.filterNot { it in removedTabIds }
                    if (remainingTabIds.isEmpty()) {
                        notebookRepository.deleteColumn(column.id)
                    } else {
                        notebookRepository.saveColumn(classId, column.copy(tabIds = remainingTabIds))
                    }
                }
                removedTabIds.sortedByDescending { it.length }.forEach { notebookRepository.deleteTab(it) }
                selectClass(classId, force = true)
            } catch (e: Exception) {
                // Manejar error
            }
        }
    }

    fun saveColumn(column: NotebookColumnDefinition) {
        val classId = activeClassId ?: return
        scope.launch {
            try {
                var columnToSave = column
                
                val shouldCreateEvaluation =
                    column.evaluationId == null &&
                    column.countsTowardAverage &&
                    (column.type == NotebookColumnType.NUMERIC || column.type == NotebookColumnType.RUBRIC) &&
                    (column.type != NotebookColumnType.RUBRIC || column.rubricId != null)

                if (shouldCreateEvaluation) {
                    val evaluationId = evaluationsRepository.saveEvaluation(
                        classId = classId,
                        code = if (column.type == NotebookColumnType.RUBRIC) {
                            "RBC_${Clock.System.now().toEpochMilliseconds()}"
                        } else {
                            "COL_${Clock.System.now().toEpochMilliseconds()}"
                        },
                        name = column.title,
                        type = if (column.type == NotebookColumnType.RUBRIC) "Rúbrica" else "Evaluación",
                        weight = column.weight,
                        rubricId = column.rubricId
                    )
                    columnToSave = column.copy(evaluationId = evaluationId)
                }

                val currentState = _state.value as? NotebookUiState.Data
                if (currentState != null && !isFormulaColumnValid(columnToSave, currentState)) {
                    return@launch
                }
                val tabs = currentState?.sheet?.tabs.orEmpty()
                val normalizedColumn = normalizeColumnPlacement(
                    column = columnToSave,
                    tabs = tabs,
                    selectedTabId = _selectedTabId.value
                )

                // Actualización optimista para reflejar color/ancho de columna al instante.
                updateDataState { state ->
                    val updatedColumns = state.sheet.columns
                        .filterNot { it.id == normalizedColumn.id }
                        .plus(normalizedColumn)
                        .sortedWith(compareBy<NotebookColumnDefinition> { it.order }.thenBy { it.id })
                    state.copy(sheet = state.sheet.copy(columns = updatedColumns))
                }

                notebookRepository.saveColumn(classId = classId, column = normalizedColumn)
                // Reconciliación silenciosa para mantener consistencia con persistencia/sync.
                selectClass(classId, force = true)
            } catch (e: Exception) {
                // Reconciliar estado en caso de error de persistencia tras optimismo.
                selectClass(classId, force = true)
            }
        }
    }

    /**
     * Persiste varias columnas modificadas (p. ej. mostrar todas las ocultas o reordenar)
     * en una sola actualización optimista y una única recarga de reconciliación.
     */
    fun saveColumns(columns: List<NotebookColumnDefinition>) {
        val classId = activeClassId ?: return
        if (columns.isEmpty()) return
        scope.launch {
            try {
                val currentState = _state.value as? NotebookUiState.Data
                val tabs = currentState?.sheet?.tabs.orEmpty()
                val normalizedColumns = mutableListOf<NotebookColumnDefinition>()
                for (column in columns) {
                    if (currentState != null && !isFormulaColumnValid(column, currentState)) {
                        continue
                    }
                    normalizedColumns += normalizeColumnPlacement(
                        column = column,
                        tabs = tabs,
                        selectedTabId = _selectedTabId.value
                    )
                }
                if (normalizedColumns.isEmpty()) return@launch

                val updatedById = normalizedColumns.associateBy { it.id }
                updateDataState { state ->
                    val merged = state.sheet.columns
                        .filterNot { it.id in updatedById }
                        .plus(normalizedColumns)
                        .sortedWith(compareBy<NotebookColumnDefinition> { it.order }.thenBy { it.id })
                    state.copy(sheet = state.sheet.copy(columns = merged))
                }

                for (column in normalizedColumns) {
                    notebookRepository.saveColumn(classId = classId, column = column)
                }
                selectClass(classId, force = true)
            } catch (e: Exception) {
                selectClass(classId, force = true)
            }
        }
    }

    fun saveAverageConfiguration(updates: List<NotebookAverageColumnConfig>) {
        val classId = activeClassId ?: return
        if (updates.isEmpty()) return
        scope.launch {
            try {
                val updatesById = updates.associateBy { it.columnId }
                updateDataState { state ->
                    val updatedColumns = state.sheet.columns.map { column ->
                        val update = updatesById[column.id] ?: return@map column
                        column.copy(
                            countsTowardAverage = update.countsTowardAverage,
                            weight = if (update.countsTowardAverage) update.weight else 0.0,
                            emptyCellPolicy = update.emptyCellPolicy ?: column.emptyCellPolicy,
                        )
                    }
                    state.copy(sheet = state.sheet.copy(columns = updatedColumns))
                }

                notebookRepository.saveAverageConfiguration(classId = classId, updates = updates)
                selectClass(classId, force = true)
            } catch (e: Exception) {
                selectClass(classId, force = true)
            }
        }
    }

    fun reorderColumns(columnId: String, targetColumnId: String) {
        val classId = activeClassId ?: return
        val currentState = _state.value as? NotebookUiState.Data ?: return

        val sortedColumns = currentState.sheet.columns
            .sortedWith(compareBy<NotebookColumnDefinition> { it.order }.thenBy { it.id })
            .toMutableList()

        val fromIndex = sortedColumns.indexOfFirst { it.id == columnId }
        val targetIndex = sortedColumns.indexOfFirst { it.id == targetColumnId }
        if (fromIndex < 0 || targetIndex < 0 || fromIndex == targetIndex) return

        val movedColumn = sortedColumns.removeAt(fromIndex)
        val adjustedTargetIndex = if (fromIndex < targetIndex) targetIndex - 1 else targetIndex
        sortedColumns.add(adjustedTargetIndex.coerceIn(0, sortedColumns.size), movedColumn)

        val reorderedColumns = sortedColumns.mapIndexed { index, column ->
            column.copy(order = index)
        }

        updateDataStateWithoutAverages { state ->
            state.copy(sheet = state.sheet.copy(columns = reorderedColumns))
        }

        scope.launch {
            try {
                reorderedColumns.forEach { column ->
                    notebookRepository.saveColumn(classId, column)
                }
                selectClass(classId, force = true)
            } catch (e: Exception) {
                selectClass(classId, force = true)
            }
        }
    }

    @ObjCName("deleteColumnById")
    fun deleteColumn(columnId: String) {
        val classId = activeClassId ?: return
        val currentState = _state.value as? NotebookUiState.Data ?: return

        // Optimismo: eliminamos visualmente de inmediato
        val updatedColumns = currentState.sheet.columns.filter { it.id != columnId }
        _state.value = currentState.copy(sheet = currentState.sheet.copy(columns = updatedColumns))

        scope.launch {
            try {
                // Primero intentamos borrar la columna
                notebookRepository.deleteColumn(columnId)
                selectClass(classId, force = true)
            } catch (e: Exception) {
                println("Error deleting column $columnId: ${e.message}")
                // Revertir en caso de fallo crítico
                selectClass(classId, force = true)
            }
        }
    }

    fun toggleColumnSelection(columnId: String) {
        val currentState = _state.value as? NotebookUiState.Data ?: return
        val newSelection = if (currentState.selectedColumnIds.contains(columnId)) {
            currentState.selectedColumnIds - columnId
        } else {
            currentState.selectedColumnIds + columnId
        }
        _state.value = currentState.copy(
            selectedColumnIds = newSelection,
            isColumnSelectionMode = newSelection.isNotEmpty()
        )
    }

    fun deleteSelectedColumns() {
        val currentState = _state.value as? NotebookUiState.Data ?: return
        val columnIds = currentState.selectedColumnIds
        if (columnIds.isEmpty()) return

        // Optimismo
        val updatedColumns = currentState.sheet.columns.filter { !columnIds.contains(it.id) }
        _state.value = currentState.copy(
            sheet = currentState.sheet.copy(columns = updatedColumns),
            selectedColumnIds = emptySet(),
            isColumnSelectionMode = false
        )

        scope.launch {
            try {
                columnIds.forEach { columnId ->
                    notebookRepository.deleteColumn(columnId)
                }
                activeClassId?.let { selectClass(it, force = true) }
            } catch (e: Exception) {
                activeClassId?.let { selectClass(it, force = true) }
            }
        }
    }

    fun setSelectedTabId(tabId: String?) {
        _selectedTabId.value = tabId?.takeIf { it.isNotBlank() }
        updateDataState { it }
    }

    fun clearColumnSelection() {
        val currentState = _state.value as? NotebookUiState.Data ?: return
        _state.value = currentState.copy(
            selectedColumnIds = emptySet(),
            isColumnSelectionMode = false
        )
    }

    fun clearImportResult() {
        _importResult.value = null
    }

    fun observeCellAudit(studentId: Long, columnId: String): Flow<List<NotebookCellAuditEvent>> {
        val classId = activeClassId ?: return emptyFlow()
        return notebookRepository.observeCellAudit(classId, studentId, columnId)
    }

    fun saveColumnGrade(studentId: Long, column: NotebookColumnDefinition, value: String) {
        activeClassId ?: return
        // Validar ANTES del borrador optimista: un texto no numérico no debe quedarse pintado.
        if (column.type == NotebookColumnType.NUMERIC && !isValidNotebookNumericInput(column.inputKind, value)) return
        // Optimistic update for immediate UI feedback without forcing full notebook reloads.
        updateDraft(studentId, column.id, column.type, value)
        markCellAsSaving(studentId, column.id)
        scope.launch {
            try {
                internalSaveGrade(studentId, column, value)
            } catch (e: Exception) {
                println("Error saving column grade: ${e.message}")
                markSaveFailed()
            } finally {
                if (markCellAsSaved(studentId, column.id) == 0 && !_hasSaveError.value) {
                    markClean()
                }
            }
        }
    }

    private suspend fun internalSaveGrade(studentId: Long, column: NotebookColumnDefinition, value: String) {
        val classId = activeClassId ?: return
        when (column.type) {
            NotebookColumnType.NUMERIC -> {
                val raw = value.trim()
                val numericValue = parseNotebookNumericValue(column, raw)
                if (raw.isNotEmpty() && numericValue == null) return
                notebookRepository.saveGrade(
                    classId = classId,
                    studentId = studentId,
                    columnId = column.id,
                    evaluationId = column.evaluationId,
                    value = numericValue
                )
            }
            NotebookColumnType.TEXT -> {
                notebookRepository.saveCell(classId, studentId, column.id, textValue = value)
            }
            NotebookColumnType.CHECK -> {
                notebookRepository.saveCell(classId, studentId, column.id, boolValue = value.toBoolean())
            }
            NotebookColumnType.ICON -> {
                notebookRepository.saveCell(classId, studentId, column.id, iconValue = value)
            }
            NotebookColumnType.ORDINAL -> {
                notebookRepository.saveCell(classId, studentId, column.id, ordinalValue = value)
            }
            NotebookColumnType.ATTENDANCE -> {
                notebookRepository.saveCell(classId, studentId, column.id, textValue = value)
            }
            else -> {}
        }
    }

    fun flushPendingColumnGradeSave(studentId: Long, columnId: String? = null) {
        flushQueuedColumnGradeDrafts(saveQueue.drain(studentId, columnId))
    }

    fun flushAllPendingColumnGradeSaves() {
        flushQueuedColumnGradeDrafts(saveQueue.drainAll())
    }

    private fun scheduleQueuedColumnGradeSave() {
        saveQueueJob?.cancel()
        saveQueueJob = scope.launch {
            delay(500)
            flushAllPendingColumnGradeSaves()
        }
    }

    private fun flushQueuedColumnGradeDrafts(drafts: List<Pair<CellKey, CellDraft>>) {
        if (drafts.isEmpty()) return
        saveQueueJob?.cancel()
        saveQueueJob = null
        val classId = activeClassId ?: return
        val queuedDrafts = drafts.map { (key, draft) ->
            NotebookQueuedCellDraft(
                studentId = key.studentId,
                columnId = key.columnId,
                columnType = draft.column.type,
                evaluationId = draft.column.evaluationId,
                value = draft.value,
            )
        }
        beginInlineSave()
        scope.launch {
            try {
                notebookRepository.saveQueuedCellDrafts(classId, queuedDrafts)
                markClean()
            } catch (e: Exception) {
                println("Error saving queued column grades: ${e.message}")
                markSaveFailed()
            } finally {
                endInlineSave()
            }
        }
    }

    suspend fun saveCurrentNotebook(): Boolean {
        flushAllPendingColumnGradeSaves()
        val classId = activeClassId ?: return false
        val currentState = _state.value as? NotebookUiState.Data ?: return false

        _hasSaveError.value = false
        setSyncing(true)
        return try {
            currentState.sheet.rows.forEach { row ->
                currentState.sheet.columns.forEach columnLoop@{ column ->
                    val key = row.student.id to column.id
                    when (column.type) {
                        NotebookColumnType.NUMERIC,
                        NotebookColumnType.RUBRIC -> {
                            val draft = currentState.numericDrafts[key]
                            if (draft != null) {
                                val raw = draft.trim()
                                val numericValue = parseNotebookNumericValue(column, raw)
                                // Mismo guard que internalSaveGrade: un draft no vacio que no
                                // parsea (p. ej. "7,,5") no debe guardarse como null, pisando
                                // la nota ya existente en BD con un valor vacio.
                                if (raw.isNotEmpty() && numericValue == null) return@columnLoop
                                notebookRepository.saveGrade(
                                    classId = classId,
                                    studentId = row.student.id,
                                    columnId = column.id,
                                    evaluationId = column.evaluationId,
                                    value = numericValue
                                )
                            }
                        }
                        NotebookColumnType.ATTENDANCE -> {
                            val draft = currentState.textDrafts[key] ?: currentState.numericDrafts[key]
                            if (draft != null) {
                                notebookRepository.saveCell(
                                    classId = classId,
                                    studentId = row.student.id,
                                    columnId = column.id,
                                    textValue = draft
                                )
                            }
                        }
                        NotebookColumnType.TEXT -> {
                            val draft = currentState.textDrafts[key]
                            if (draft != null) {
                                notebookRepository.saveCell(
                                    classId = classId,
                                    studentId = row.student.id,
                                    columnId = column.id,
                                    textValue = draft
                                )
                            }
                        }
                        NotebookColumnType.ICON -> {
                            val draft = currentState.textDrafts[key]
                            if (draft != null) {
                                notebookRepository.saveCell(
                                    classId = classId,
                                    studentId = row.student.id,
                                    columnId = column.id,
                                    iconValue = draft
                                )
                            }
                        }
                        NotebookColumnType.ORDINAL -> {
                            val draft = currentState.textDrafts[key]
                            if (draft != null) {
                                notebookRepository.saveCell(
                                    classId = classId,
                                    studentId = row.student.id,
                                    columnId = column.id,
                                    ordinalValue = draft
                                )
                            }
                        }
                        NotebookColumnType.CHECK -> {
                            val draft = currentState.checkDrafts[key]
                            if (draft != null) {
                                notebookRepository.saveCell(
                                    classId = classId,
                                    studentId = row.student.id,
                                    columnId = column.id,
                                    boolValue = draft
                                )
                            }
                        }
                        else -> Unit
                    }
                }
            }

            markClean()
            NotebookRefreshBus.emitRefresh()
            true
        } catch (e: Exception) {
            println("Error saving notebook: ${e.message}")
            markSaveFailed()
            false
        } finally {
            setSyncing(false)
        }
    }

    fun updateDraft(studentId: Long, columnId: String, type: NotebookColumnType, value: Any) {
        val valStr = value.toString()
        val boolValue = when(value) {
            is Boolean -> value
            is String -> value.toBoolean()
            else -> false
        }
        when (type) {
            NotebookColumnType.NUMERIC -> {
                _numericDrafts.update { it + ((studentId to columnId) to valStr) }
            }
            NotebookColumnType.CHECK -> {
                _checkDrafts.update { it + ((studentId to columnId) to boolValue) }
            }
            else -> {
                _textDrafts.update { it + ((studentId to columnId) to valStr) }
            }
        }
        markDirty()
        
        // Optimismo: actualizamos primero el sheet local y despues recalculamos las columnas
        // calculadas sobre ese estado actualizado para que las formulas y la media usen el
        // valor recien editado (o vacio si se borro la nota).
        updateDataStateForStudent(studentId) { currentState ->
            val updatedRows = currentState.sheet.rows.map { row ->
                if (row.student.id == studentId) {
                    val column = currentState.sheet.columns.firstOrNull { it.id == columnId }
                    val updatedCells = row.cells.map { cell ->
                        if (cell.evaluationId != null && (columnId == "eval_${cell.evaluationId}" || column?.evaluationId == cell.evaluationId)) {
                            cell.copy(value = parseNotebookNumericValue(column?.inputKind, valStr))
                        } else cell
                    }
                    row.copy(
                        cells = updatedCells,
                        persistedGrades = row.persistedGrades.upsertLocalGrade(
                            classId = currentState.sheet.classId,
                            studentId = studentId,
                            targetColumnId = columnId,
                            targetEvaluationId = column?.evaluationId,
                            type = type,
                            value = valStr,
                            rubricSelections = null,
                            inputKind = column?.inputKind,
                        ),
                        persistedCells = row.persistedCells.upsertLocalCell(
                            classId = currentState.sheet.classId,
                            studentId = studentId,
                            columnId = columnId,
                            type = type,
                            value = valStr,
                            boolValue = boolValue
                        )
                    )
                } else row
            }
            val updatedSheet = currentState.sheet.copy(rows = updatedRows)
            val updatedNumericDrafts = if (
                type == NotebookColumnType.NUMERIC ||
                type == NotebookColumnType.RUBRIC ||
                type == NotebookColumnType.CHECK ||
                type == NotebookColumnType.ORDINAL
            ) {
                val recalculated = _numericDrafts.value.toMutableMap()
                applyCalculatedDraftsForStudent(
                    studentId = studentId,
                    snapshot = updatedSheet,
                    evaluations = cachedEvaluations,
                    numericDrafts = recalculated,
                )
                _numericDrafts.value = recalculated
                recalculated
            } else {
                _numericDrafts.value
            }
            val sanitizedSheet = stripStaleCalculatedPersistedGrades(
                sheet = updatedSheet,
                numericDrafts = updatedNumericDrafts,
                onlyStudentId = studentId,
            )
            currentState.copy(
                sheet = sanitizedSheet,
                numericDrafts = updatedNumericDrafts,
                textDrafts = _textDrafts.value,
                checkDrafts = _checkDrafts.value
            )
        }
    }

    private fun updateEvaluationGradeLocally(
        studentId: Long,
        columnId: String,
        evaluationId: Long,
        value: Double?,
        rubricSelections: String?,
    ) {
        updateDataStateForStudent(studentId) { currentState ->
            val updatedRows = currentState.sheet.rows.map { row ->
                if (row.student.id != studentId) return@map row
                val updatedCells = row.cells.map { cell ->
                    if (cell.evaluationId == evaluationId) cell.copy(value = value) else cell
                }
                row.copy(
                    cells = updatedCells,
                    persistedGrades = row.persistedGrades.upsertLocalGrade(
                        classId = currentState.sheet.classId,
                        studentId = studentId,
                        targetColumnId = columnId,
                        targetEvaluationId = evaluationId,
                        type = NotebookColumnType.NUMERIC,
                        value = value?.toString().orEmpty(),
                        rubricSelections = rubricSelections,
                    )
                )
            }
            val updatedSheet = currentState.sheet.copy(rows = updatedRows)
            val recalculated = _numericDrafts.value.toMutableMap()
            applyCalculatedDraftsForStudent(
                studentId = studentId,
                snapshot = updatedSheet,
                evaluations = cachedEvaluations,
                numericDrafts = recalculated,
            )
            _numericDrafts.value = recalculated
            val sanitizedSheet = stripStaleCalculatedPersistedGrades(
                sheet = updatedSheet,
                numericDrafts = recalculated,
                onlyStudentId = studentId,
            )
            currentState.copy(
                sheet = sanitizedSheet,
                numericDrafts = recalculated,
                textDrafts = _textDrafts.value,
                checkDrafts = _checkDrafts.value,
            )
        }
    }

    private fun List<Grade>.upsertLocalGrade(
        classId: Long,
        studentId: Long,
        targetColumnId: String,
        targetEvaluationId: Long?,
        type: NotebookColumnType,
        value: String,
        rubricSelections: String?,
        inputKind: NotebookCellInputKind? = null,
    ): List<Grade> {
        if (type != NotebookColumnType.NUMERIC && type != NotebookColumnType.RUBRIC) return this
        val numericValue = parseNotebookNumericValue(inputKind, value)
        fun Grade.matchesTarget(): Boolean {
            return columnId == targetColumnId || (targetEvaluationId != null && evaluationId == targetEvaluationId)
        }
        val updated = map { grade ->
            if (grade.matchesTarget()) {
                grade.copy(
                    columnId = targetColumnId,
                    evaluationId = targetEvaluationId ?: grade.evaluationId,
                    value = numericValue,
                    rubricSelections = rubricSelections ?: grade.rubricSelections,
                )
            } else {
                grade
            }
        }
        if (updated.any { it.matchesTarget() }) return updated
        return updated + Grade(
            id = 0L,
            classId = classId,
            studentId = studentId,
            columnId = targetColumnId,
            evaluationId = targetEvaluationId,
            value = numericValue,
            rubricSelections = rubricSelections,
        )
    }

    private fun parseNotebookNumericValue(
        column: NotebookColumnDefinition,
        value: String,
    ): Double? = parseNotebookNumericValue(column.inputKind, value)

    private fun parseNotebookNumericValue(
        inputKind: NotebookCellInputKind?,
        value: String,
    ): Double? = parseNotebookNumericText(inputKind, value)

    private fun List<PersistedNotebookCell>.upsertLocalCell(
        classId: Long,
        studentId: Long,
        columnId: String,
        type: NotebookColumnType,
        value: String,
        boolValue: Boolean,
    ): List<PersistedNotebookCell> {
        if (type == NotebookColumnType.NUMERIC || type == NotebookColumnType.RUBRIC || type == NotebookColumnType.CALCULATED) {
            return this
        }
        fun PersistedNotebookCell.updated(): PersistedNotebookCell {
            return when (type) {
                NotebookColumnType.CHECK -> copy(boolValue = boolValue, displayValue = boolValue.toString())
                NotebookColumnType.ICON -> copy(iconValue = value, displayValue = value)
                NotebookColumnType.ORDINAL -> copy(ordinalValue = value, displayValue = value)
                else -> copy(textValue = value, displayValue = value)
            }
        }

        val updated = map { cell ->
            if (cell.columnId == columnId) cell.updated() else cell
        }
        if (updated.any { it.columnId == columnId }) return updated

        val newCell = PersistedNotebookCell(
            classId = classId,
            studentId = studentId,
            columnId = columnId,
        ).updated()
        return updated + newCell
    }

    fun setActiveCell(studentIndex: Int, columnId: String) {
        _activeCell.value = ActiveCell(studentIndex, columnId)
        updateDataStateWithoutAverages { it.copy(activeCell = _activeCell.value) }
    }

    fun clearActiveCell() {
        _activeCell.value = null
        updateDataStateWithoutAverages { it.copy(activeCell = null) }
    }

    fun confirmAndAdvance(studentIndex: Int, column: NotebookColumnDefinition, value: String) {
        activeClassId ?: return
        val currentState = _state.value as? NotebookUiState.Data ?: return
        val row = visibleRowsFor(currentState).getOrNull(studentIndex) ?: return
        val student = row.student

        // 1. Optimistic local update
        updateDraft(student.id, column.id, column.type, value)

        // 2. Advance focus immediately
        val nextIndex = if (studentIndex < visibleRowsFor(currentState).size - 1) studentIndex + 1 else null
        _activeCell.value = nextIndex?.let { ActiveCell(it, column.id) }
        updateDataStateWithoutAverages { it.copy(
            activeCell = _activeCell.value,
            activeCellEditor = null // Cierra el editor si estaba abierto
        ) }

        // 3. Persistent save in background
        markCellAsSaving(student.id, column.id)
        scope.launch {
            try {
                internalSaveGrade(student.id, column, value)
            } catch (e: Exception) {
                println("Error in confirmAndAdvance: ${e.message}")
                // In case of error, we might want to notify or revert
            } finally {
                if (markCellAsSaved(student.id, column.id) == 0) {
                    markClean()
                }
            }
        }
    }

    fun moveToPreviousStudent(studentIndex: Int, columnId: String) {
        if (studentIndex > 0) {
            _activeCell.value = ActiveCell(studentIndex - 1, columnId)
            updateDataStateWithoutAverages { it.copy(activeCell = _activeCell.value) }
        }
    }

    private fun updateDataStateWithoutAverages(transform: (NotebookUiState.Data) -> NotebookUiState.Data) {
        _state.update { currentState ->
            if (currentState is NotebookUiState.Data) transform(currentState) else currentState
        }
    }

    private fun updateDataState(transform: (NotebookUiState.Data) -> NotebookUiState.Data) {
        _state.update { currentState ->
            if (currentState is NotebookUiState.Data) transform(currentState).withActiveTabAverages() else currentState
        }
    }

    private fun updateDataStateForStudent(
        studentId: Long,
        transform: (NotebookUiState.Data) -> NotebookUiState.Data,
    ) {
        _state.update { currentState ->
            if (currentState is NotebookUiState.Data) {
                transform(currentState).withActiveTabAveragesForStudent(studentId)
            } else {
                currentState
            }
        }
    }

    private suspend fun loadEvaluationsIfNeeded(
        classId: Long,
        snapshot: NotebookSheet,
        allowCachedForClass: Boolean,
    ): List<Evaluation> {
        val hasCalculatedColumns = snapshot.columns.any {
            it.type == NotebookColumnType.CALCULATED && !it.formula.isNullOrBlank()
        }
        if (!hasCalculatedColumns) {
            cachedEvaluations = emptyList()
            cachedEvaluationsClassId = classId
            return emptyList()
        }
        if (allowCachedForClass && cachedEvaluationsClassId == classId && cachedEvaluations.isNotEmpty()) {
            return cachedEvaluations
        }
        val loaded = evaluationsRepository.listClassEvaluations(classId)
        cachedEvaluations = loaded
        cachedEvaluationsClassId = classId
        return loaded
    }

    private fun NotebookUiState.Data.withActiveTabAverages(): NotebookUiState.Data {
        val tabId = activeAverageTabId(sheet.tabs)
        if (NotebookEvaluation.isEvaluationTab(sheet.tabs, tabId)) return withEvaluationAverages(tabId!!)
        val averageColumns = sheet.columns.filter { columnIsVisibleInAverageTab(it, tabId) }
        val explanationsByStudentId = averageCache.explanationsByStudent(
            rows = sheet.rows,
            columns = averageColumns,
            numericDrafts = numericDrafts,
        ) { row, _ ->
            row.computeAverageExplanation(
                columns = averageColumns,
                numericDrafts = numericDrafts,
            )
        }
        var anyChanged = false
        val updatedRows = sheet.rows.map { row ->
            val explanation = explanationsByStudentId[row.student.id]
            val newAverage = explanation?.average
            if (row.weightedAverage == newAverage &&
                row.averageExplanation == explanation &&
                row.evaluationExplanation == null
            ) {
                row
            } else {
                anyChanged = true
                row.copy(
                    weightedAverage = newAverage,
                    averageExplanation = explanation,
                    evaluationExplanation = null,
                )
            }
        }
        if (!anyChanged) return this
        return copy(sheet = sheet.copy(rows = updatedRows))
    }

    private fun NotebookUiState.Data.withActiveTabAveragesForStudent(studentId: Long): NotebookUiState.Data {
        val rowIndex = sheet.rows.indexOfFirst { it.student.id == studentId }
        if (rowIndex < 0) return this
        val row = sheet.rows[rowIndex]
        val tabId = activeAverageTabId(sheet.tabs)
        val updatedRow = if (NotebookEvaluation.isEvaluationTab(sheet.tabs, tabId)) {
            val evaluationTabId = tabId!!
            val familyColumns = NotebookEvaluation.columnsForEvaluation(sheet.tabs, sheet.columns, evaluationTabId)
            val cached = averageCache.evaluationResultForStudent(
                row = row,
                tabs = sheet.tabs,
                columns = sheet.columns,
                evaluationTabId = evaluationTabId,
                numericDrafts = numericDrafts,
            ) { targetRow ->
                val evaluation = NotebookEvaluation.explain(
                    row = targetRow,
                    tabs = sheet.tabs,
                    columns = sheet.columns,
                    evaluationTabId = evaluationTabId,
                    numericDrafts = numericDrafts,
                )
                val pooled = targetRow.computeAverageExplanation(columns = familyColumns, numericDrafts = numericDrafts)
                CachedEvaluationAverage(
                    evaluation = evaluation,
                    averageExplanation = pooled?.copy(average = evaluation?.average),
                )
            }
            val newAverage = cached.evaluation?.average
            if (row.weightedAverage == newAverage &&
                row.averageExplanation == cached.averageExplanation &&
                row.evaluationExplanation == cached.evaluation
            ) {
                return this
            }
            row.copy(
                weightedAverage = newAverage,
                averageExplanation = cached.averageExplanation,
                evaluationExplanation = cached.evaluation,
            )
        } else {
            val averageColumns = sheet.columns.filter { columnIsVisibleInAverageTab(it, tabId) }
            val explanation = averageCache.explanationForStudent(
                row = row,
                columns = averageColumns,
                numericDrafts = numericDrafts,
            ) { targetRow, _ ->
                targetRow.computeAverageExplanation(
                    columns = averageColumns,
                    numericDrafts = numericDrafts,
                )
            }
            val newAverage = explanation?.average
            if (row.weightedAverage == newAverage &&
                row.averageExplanation == explanation &&
                row.evaluationExplanation == null
            ) {
                return this
            }
            row.copy(
                weightedAverage = newAverage,
                averageExplanation = explanation,
                evaluationExplanation = null,
            )
        }
        val updatedRows = sheet.rows.toMutableList()
        updatedRows[rowIndex] = updatedRow
        return copy(sheet = sheet.copy(rows = updatedRows))
    }

    /**
     * Resumen de una evaluación: la Media es la nota de evaluación (por bloques y sus pesos).
     * La explicación de columnas se mantiene para quien la lee (cierre, informes), con la
     * nota de evaluación como media.
     */
    private fun NotebookUiState.Data.withEvaluationAverages(evaluationTabId: String): NotebookUiState.Data {
        val familyColumns = NotebookEvaluation.columnsForEvaluation(sheet.tabs, sheet.columns, evaluationTabId)
        val cachedByStudentId = averageCache.evaluationResultsByStudent(
            rows = sheet.rows,
            tabs = sheet.tabs,
            columns = sheet.columns,
            evaluationTabId = evaluationTabId,
            numericDrafts = numericDrafts,
        ) { row ->
            val evaluation = NotebookEvaluation.explain(
                row = row,
                tabs = sheet.tabs,
                columns = sheet.columns,
                evaluationTabId = evaluationTabId,
                numericDrafts = numericDrafts,
            )
            val pooled = row.computeAverageExplanation(columns = familyColumns, numericDrafts = numericDrafts)
            CachedEvaluationAverage(
                evaluation = evaluation,
                averageExplanation = pooled?.copy(average = evaluation?.average),
            )
        }
        var anyChanged = false
        val updatedRows = sheet.rows.map { row ->
            val cached = cachedByStudentId[row.student.id]
            val newAverage = cached?.evaluation?.average
            val newAverageExplanation = cached?.averageExplanation
            val newEvaluation = cached?.evaluation
            if (row.weightedAverage == newAverage &&
                row.averageExplanation == newAverageExplanation &&
                row.evaluationExplanation == newEvaluation
            ) {
                row
            } else {
                anyChanged = true
                row.copy(
                    weightedAverage = newAverage,
                    averageExplanation = newAverageExplanation,
                    evaluationExplanation = newEvaluation,
                )
            }
        }
        if (!anyChanged) return this
        return copy(sheet = sheet.copy(rows = updatedRows))
    }

    private fun activeAverageTabId(tabs: List<NotebookTab>): String? {
        return _selectedTabId.value
            ?.takeIf { selected -> tabs.any { it.id == selected } }
            ?: tabs.firstOrNull()?.id
    }

    private fun columnIsVisibleInAverageTab(
        column: NotebookColumnDefinition,
        tabId: String?,
    ): Boolean {
        if (tabId == null) return true
        return column.tabIds.contains(tabId) || (column.sharedAcrossTabs && column.tabIds.isEmpty())
    }

    private fun isFormulaColumnValid(
        column: NotebookColumnDefinition,
        state: NotebookUiState.Data,
    ): Boolean {
        val formula = column.formula?.trim().orEmpty()
        if (column.type != NotebookColumnType.CALCULATED || formula.isEmpty()) return true
        val columns = state.sheet.columns.filterNot { it.id == column.id } + column
        return validateFormula(
            formula = formula,
            targetColumnId = column.id,
            availableColumns = columns,
            formulaColumns = columns.filter { it.type == NotebookColumnType.CALCULATED },
        ).isValid
    }

    fun duplicateConfigToClass(targetClassId: Long) {
        val sourceClassId = activeClassId ?: return
        scope.launch {
            notebookRepository.duplicateConfigToClass(sourceClassId, targetClassId)
        }
    }

    // Statistics functions for GroupSummaryBar
    fun calculateClassAverage(sheet: NotebookSheet): Double {
        val rows = sheet.rows
        if (rows.isEmpty()) return 0.0

        val averages = rows.mapNotNull { row -> weightedAverageForRow(row, sheet.columns) }
        return if (averages.isNotEmpty()) averages.average() else 0.0
    }

    fun countUnevaluatedStudents(sheet: NotebookSheet): Int {
        val evaluableCols = sheet.columns.filter { it.countsTowardAverage() }
        if (evaluableCols.isEmpty()) return 0
        
        return sheet.rows.count { row ->
            evaluableCols.any { col ->
                row.gradeValueFor(col) == null
            }
        }
    }

    fun countApproved(sheet: NotebookSheet, threshold: Double = 5.0): Int {
        return sheet.rows.count { row ->
            val avg = weightedAverageForRow(row, sheet.columns)
            (avg ?: 0.0) >= threshold
        }
    }

    private fun weightedAverageForRow(
        row: NotebookRow,
        columns: List<NotebookColumnDefinition>,
    ): Double? {
        row.averageExplanation?.average?.let { return it }
        row.weightedAverage?.let { return it }

        val included = columns
            .filter { it.countsTowardAverage() }
            .mapNotNull { column ->
                val value = row.gradeValueFor(column)
                    ?: if (column.emptyCellPolicy == NotebookEmptyCellPolicy.COUNT_AS_ZERO) 0.0 else null
                value?.let { it to column.weight }
            }
        val totalWeight = included.sumOf { it.second }
        if (totalWeight <= 0.0) return null
        return included.sumOf { (value, weight) -> value * weight } / totalWeight
    }

    // --- New Methods for iOS Column Management ---

    fun addColumn(
        name: String,
        type: String,
        weight: Double,
        formula: String? = null,
        rubricId: Long? = null,
        categoryId: String? = null,
        categoryKind: NotebookColumnCategoryKind = NotebookColumnCategoryKind.CUSTOM,
        instrumentKind: NotebookInstrumentKind = NotebookInstrumentKind.CUSTOM,
        inputKind: NotebookCellInputKind = NotebookCellInputKind.TEXT,
        dateEpochMs: Long? = null,
        unitOrSituation: String? = null,
        competencyCriteriaIds: List<Long> = emptyList(),
        scaleKind: NotebookScaleKind = NotebookScaleKind.CUSTOM,
        iconName: String? = null,
        countsTowardAverage: Boolean = true,
        isPinned: Boolean = false,
        isHidden: Boolean = false,
        visibility: NotebookColumnVisibility = NotebookColumnVisibility.VISIBLE,
        isLocked: Boolean = false,
        isTemplate: Boolean = false
    ) {
        val classId = activeClassId ?: return
        scope.launch {
            try {
                val columnType = try {
                    NotebookColumnType.valueOf(type.uppercase())
                } catch (e: Exception) {
                    NotebookColumnType.NUMERIC
                }

                if (columnType == NotebookColumnType.RUBRIC && rubricId == null) {
                    return@launch
                }

                val currentState = _state.value as? NotebookUiState.Data
                val tabs = currentState?.sheet?.tabs.orEmpty()
                val resolvedTabIds = resolveTabIdsForColumn(tabs, _selectedTabId.value)

                val needsEvaluation = columnType == NotebookColumnType.NUMERIC || columnType == NotebookColumnType.RUBRIC
                val evaluationId = if (needsEvaluation) {
                    evaluationsRepository.saveEvaluation(
                        classId = classId,
                        code = "COL_${Clock.System.now().toEpochMilliseconds()}",
                        name = name,
                        type = if (columnType == NotebookColumnType.RUBRIC) "Rúbrica" else "Evaluación",
                        weight = weight,
                        formula = null,
                        rubricId = rubricId
                    )
                } else {
                    null
                }

                val columnId = if (evaluationId != null) {
                    "eval_$evaluationId"
                } else {
                    "COL_${Clock.System.now().toEpochMilliseconds()}"
                }

                val normalizedFormula = if (columnType == NotebookColumnType.CALCULATED) {
                    normalizeFormulaReferencesForSave(
                        formula = formula,
                        columns = currentState?.sheet?.columns.orEmpty()
                    )
                } else {
                    null
                }

                // 2. Create and save column definition
                val columnDef = NotebookColumnDefinition(
                    id = columnId,
                    title = name,
                    type = columnType,
                    categoryKind = categoryKind,
                    instrumentKind = instrumentKind,
                    inputKind = inputKind,
                    evaluationId = evaluationId,
                    rubricId = rubricId,
                    weight = weight,
                    formula = normalizedFormula,
                    dateEpochMs = dateEpochMs,
                    unitOrSituation = unitOrSituation,
                    competencyCriteriaIds = competencyCriteriaIds,
                    scaleKind = scaleKind,
                    tabIds = resolvedTabIds,
                    sharedAcrossTabs = false,
                    iconName = iconName,
                    order = -1,
                    widthDp = 132.0,
                    categoryId = categoryId,
                    countsTowardAverage = countsTowardAverage,
                    isPinned = isPinned,
                    isHidden = isHidden,
                    visibility = visibility,
                    isLocked = isLocked,
                    isTemplate = isTemplate
                )
                if (currentState != null && !isFormulaColumnValid(columnDef, currentState)) {
                    println("Invalid formula column '${columnDef.title}': ${columnDef.formula}")
                    return@launch
                }
                notebookRepository.saveColumn(classId, columnDef)
                selectClass(classId, force = true)
            } catch (e: Exception) {
                println("Error adding column: ${e.message}")
            }
        }
    }

    fun saveCellAnnotation(
        studentId: Long,
        columnId: String,
        note: String?,
        iconValue: String? = null,
        attachmentUris: List<String> = emptyList(),
    ) {
        val classId = activeClassId ?: return

        // Actualización optimista inmediata en memoria para que la UI responda al instante
        updateDataStateWithoutAverages { currentState ->
            val updatedRows = currentState.sheet.rows.map { row ->
                if (row.student.id == studentId) {
                    val resolvedIcon = if (iconValue?.isBlank() == true) null else iconValue
                    val updatedPersistedCells = row.persistedCells.map { cell ->
                        if (cell.columnId == columnId) {
                            val currentAnnotation = cell.annotation
                            val finalIcon = resolvedIcon ?: (if (iconValue != null) null else currentAnnotation?.icon)
                            val finalNote = note ?: currentAnnotation?.note
                            val newAnnotation = NotebookCellAnnotation(
                                note = finalNote,
                                icon = finalIcon,
                                colorHex = currentAnnotation?.colorHex,
                                attachmentUris = if (attachmentUris.isNotEmpty()) attachmentUris else (currentAnnotation?.attachmentUris ?: emptyList())
                            )
                            cell.copy(
                                iconValue = finalIcon,
                                annotation = newAnnotation
                            )
                        } else cell
                    }
                    val hasCell = updatedPersistedCells.any { it.columnId == columnId }
                    val finalCells = if (!hasCell) {
                        val newAnnotation = NotebookCellAnnotation(
                            note = note,
                            icon = resolvedIcon,
                            attachmentUris = attachmentUris
                        )
                        updatedPersistedCells + PersistedNotebookCell(
                            classId = classId,
                            studentId = studentId,
                            columnId = columnId,
                            iconValue = resolvedIcon,
                            annotation = newAnnotation
                        )
                    } else updatedPersistedCells
                    row.copy(persistedCells = finalCells)
                } else row
            }
            currentState.copy(sheet = currentState.sheet.copy(rows = updatedRows))
        }

        scope.launch {
            try {
                notebookRepository.saveCell(
                    classId = classId,
                    studentId = studentId,
                    columnId = columnId,
                    note = note,
                    iconValue = iconValue,
                    attachmentUris = attachmentUris
                )
                NotebookRefreshBus.emitRefresh()
            } catch (e: Exception) {
                println("Error saving notebook cell annotation: ${e.message}")
            }
        }
    }

    fun saveColumnCategory(name: String, categoryId: String? = null) {
        val classId = activeClassId ?: return
        val currentState = _state.value as? NotebookUiState.Data ?: return
        val tabId = _selectedTabId.value ?: currentState.sheet.tabs.firstOrNull()?.id ?: return
        scope.launch {
            val existing = currentState.sheet.columnCategories.firstOrNull { it.id == categoryId }
            val nextOrder = currentState.sheet.columnCategories
                .filter { it.tabId == tabId }
                .maxOfOrNull { it.order }?.plus(1) ?: 0
            val resolvedId = existing?.id
                ?: categoryId?.takeIf { it.isNotBlank() }
                ?: "cat_${Clock.System.now().toEpochMilliseconds()}"
            val baseName = name.trim().ifBlank { existing?.name ?: "Categoría ${nextOrder + 1}" }
            val resolvedName = resolveUniqueCategoryName(
                proposed = baseName,
                currentState = currentState,
                tabId = tabId,
                editingCategoryId = existing?.id
            )
            notebookRepository.saveColumnCategory(
                classId = classId,
                category = NotebookColumnCategory(
                    id = resolvedId,
                    classId = classId,
                    tabId = tabId,
                    name = resolvedName,
                    order = existing?.order ?: nextOrder,
                    isCollapsed = existing?.isCollapsed ?: false,
                    trace = existing?.trace ?: AuditTrace()
                )
            )
            selectClass(classId, force = true)
        }
    }

    fun deleteColumnCategory(categoryId: String, preserveColumns: Boolean = true) {
        val classId = activeClassId ?: return
        scope.launch {
            notebookRepository.deleteColumnCategory(classId, categoryId, preserveColumns)
            selectClass(classId, force = true)
        }
    }

    fun toggleColumnCategoryCollapsed(categoryId: String, isCollapsed: Boolean) {
        val classId = activeClassId ?: return

        // Optimismo local: reflejar el estado colapsado sin recargar el sheet completo.
        updateDataStateWithoutAverages { state ->
            val updatedCategories = state.sheet.columnCategories.map {
                if (it.id == categoryId) it.copy(isCollapsed = isCollapsed) else it
            }
            state.copy(sheet = state.sheet.copy(columnCategories = updatedCategories))
        }

        scope.launch {
            notebookRepository.toggleCategoryCollapsed(classId, categoryId, isCollapsed)
            // No selectClass: cambio presentacional, el observer lo recogerá.
        }
    }

    fun reorderColumnCategory(categoryId: String, targetCategoryId: String) {
        val classId = activeClassId ?: return
        val currentState = _state.value as? NotebookUiState.Data ?: return
        val tabId = _selectedTabId.value ?: currentState.sheet.tabs.firstOrNull()?.id ?: return
        scope.launch {
            notebookRepository.reorderCategory(classId, tabId, categoryId, targetCategoryId)
            selectClass(classId, force = true)
        }
    }

    fun assignColumnToCategory(columnId: String, categoryId: String?) {
        val classId = activeClassId ?: return
        val currentState = _state.value as? NotebookUiState.Data ?: return
        val tabs = currentState.sheet.tabs
        val activeTabId = _selectedTabId.value?.takeIf { selected ->
            tabs.any { it.id == selected }
        } ?: tabs.firstOrNull()?.id
        val currentColumns = currentState.sheet.columns
            .sortedWith(compareBy<NotebookColumnDefinition> { it.order }.thenBy { it.id })
            .toMutableList()

        val fromIndex = currentColumns.indexOfFirst { it.id == columnId }
        if (fromIndex < 0) return

        val moved = currentColumns.removeAt(fromIndex).copy(categoryId = categoryId)
        val destinationIndex = when {
            categoryId == null -> fromIndex.coerceIn(0, currentColumns.size)
            else -> {
                val lastSameCategoryIndex = currentColumns.indexOfLast { candidate ->
                    candidate.categoryId == categoryId &&
                        columnIsVisibleInTab(candidate, activeTabId)
                }
                if (lastSameCategoryIndex >= 0) lastSameCategoryIndex + 1 else fromIndex.coerceIn(0, currentColumns.size)
            }
        }.coerceIn(0, currentColumns.size)

        currentColumns.add(destinationIndex, moved)
        val reorderedColumns = currentColumns.mapIndexed { index, column ->
            column.copy(order = index)
        }

        updateDataStateWithoutAverages { state ->
            state.copy(sheet = state.sheet.copy(columns = reorderedColumns))
        }

        scope.launch {
            try {
                reorderedColumns.forEach { col ->
                    notebookRepository.saveColumn(classId, col)
                }
                selectClass(classId, force = true)
            } catch (e: Exception) {
                selectClass(classId, force = true)
            }
        }
    }

    @ObjCName("deleteColumnByEvaluationId")
    fun deleteColumn(columnId: Long) {
        val classId = activeClassId ?: return
        scope.launch {
            try {
                val config = notebookRepository.getNotebookConfig(classId)
                val column = config.columns.find { it.evaluationId == columnId }
                
                if (column != null) {
                    notebookRepository.deleteColumn(column.id)
                } else {
                    notebookRepository.deleteEvaluation(columnId)
                    val columnIdStr = "eval_$columnId"
                    notebookRepository.deleteColumn(columnIdStr)
                }

                loadNotebookSnapshot()
            } catch (e: Exception) {
                println("Error deleting column: ${e.message}")
            }
        }
    }

    fun updateColumnWeight(columnId: Long, newWeight: Double) {
        val classId = activeClassId ?: return
        scope.launch {
            try {
                val existingEval = evaluationsRepository.getEvaluation(columnId) ?: return@launch
                
                // Update weight in evaluation
                evaluationsRepository.saveEvaluation(
                    id = existingEval.id,
                    classId = existingEval.classId,
                    code = existingEval.code,
                    name = existingEval.name,
                    type = existingEval.type,
                    weight = newWeight,
                    formula = existingEval.formula,
                    rubricId = existingEval.rubricId,
                    description = existingEval.description
                )

                // Update weight in column definition (find by evaluationId)
                val currentState = _state.value
                if (currentState is NotebookUiState.Data) {
                    val columnDef = currentState.sheet.columns.find { it.evaluationId == columnId }
                    if (columnDef != null) {
                        notebookRepository.saveColumn(classId, columnDef.copy(weight = newWeight))
                    }
                }

                loadNotebookSnapshot()
            } catch (e: Exception) {
                println("Error updating column weight: ${e.message}")
            }
        }
    }

    private fun resolveUniqueCategoryName(
        proposed: String,
        currentState: NotebookUiState.Data,
        tabId: String,
        editingCategoryId: String?
    ): String {
        val normalized = proposed.trim()
        if (normalized.isEmpty()) return proposed
        val siblingNames = currentState.sheet.columnCategories
            .filter { it.tabId == tabId && it.id != editingCategoryId }
            .map { it.name.trim().lowercase() }
            .toSet()
        if (normalized.lowercase() !in siblingNames) return normalized

        var suffix = 2
        while (true) {
            val candidate = "$normalized $suffix"
            if (candidate.lowercase() !in siblingNames) return candidate
            suffix += 1
        }
    }

    private fun loadNotebookSnapshot() {
        activeClassId?.let { selectClass(it, force = true) }
    }

    private fun resolveSelectedTabId(tabs: List<NotebookTab>): String? {
        val selectedTabId = _selectedTabId.value?.takeIf { tabId ->
            tabs.any { it.id == tabId }
        }
        if (selectedTabId != null) return selectedTabId

        val rootTabs = tabs.filter { it.parentTabId == null }.sortedWith(compareBy<NotebookTab> { it.order }.thenBy { it.id })
        val firstRoot = rootTabs.firstOrNull()
        val firstChild = firstRoot?.let { root -> tabs.firstOrNull { it.parentTabId == root.id } }
        return firstChild?.id ?: firstRoot?.id ?: tabs.firstOrNull()?.id
    }

    fun saveWorkGroup(
        name: String,
        groupId: Long? = null,
        studentIds: List<Long> = emptyList(),
        learningSituationId: Long? = null,
        tabId: String? = null,
    ) {
        val classId = activeClassId ?: return
        val currentState = _state.value as? NotebookUiState.Data ?: return
        scope.launch {
            val existing = currentState.sheet.workGroups.firstOrNull { it.id == groupId }
            val resolvedTabId = existing?.tabId
                ?: NotebookWorkGroupPolicy.canonicalTabId(
                    tabs = currentState.sheet.tabs,
                    requestedTabId = tabId,
                    selectedTabId = _selectedTabId.value,
                )
                ?: currentState.sheet.tabs.firstOrNull()?.id
                ?: run {
                    val tabName = "Evaluación"
                    val newTabId = "TAB_${Clock.System.now().toEpochMilliseconds()}"
                    val newTab = NotebookTab(id = newTabId, title = tabName)
                    notebookRepository.saveTab(classId, newTab)
                    newTabId
                }
            val nextOrder = currentState.sheet.workGroups.filter { it.tabId == resolvedTabId }.maxOfOrNull { it.order }?.plus(1) ?: 0
            val baseName = name.trim().ifBlank { existing?.name ?: "Grupo ${nextOrder + 1}" }
            val uniqueName = buildUniqueWorkGroupName(
                baseName = baseName,
                tabId = resolvedTabId,
                workGroups = currentState.sheet.workGroups,
                excludedGroupId = groupId,
            )
            val savedId = notebookRepository.saveWorkGroup(
                classId = classId,
                workGroup = NotebookWorkGroup(
                    id = existing?.id ?: groupId ?: 0L,
                    classId = classId,
                    tabId = resolvedTabId,
                    name = uniqueName,
                    order = existing?.order ?: nextOrder,
                    learningSituationId = when (learningSituationId) {
                        -1L -> null
                        null -> existing?.learningSituationId
                        else -> learningSituationId
                    },
                    trace = existing?.trace ?: AuditTrace()
                )
            )
            if (studentIds.isNotEmpty()) {
                notebookRepository.assignStudentsToWorkGroup(classId, resolvedTabId, savedId, studentIds)
            }
            selectClass(classId, force = true)
        }
    }

    fun replaceWorkGroups(
        tabId: String,
        groups: List<NotebookWorkGroupBatchItem>,
        clearExisting: Boolean = false,
    ) {
        val classId = activeClassId ?: return
        val currentState = _state.value as? NotebookUiState.Data
        val resolvedTabId = NotebookWorkGroupPolicy.canonicalTabId(
            tabs = currentState?.sheet?.tabs.orEmpty(),
            requestedTabId = tabId,
            selectedTabId = _selectedTabId.value,
        ) ?: tabId
        scope.launch {
            notebookRepository.replaceWorkGroups(
                classId = classId,
                tabId = resolvedTabId,
                groups = groups,
                clearExisting = clearExisting,
            )
            selectClass(classId, force = true)
        }
    }

    fun autoComposeWorkGroups(
        groupCount: Int,
        strategy: String,
        mixSex: Boolean,
        spreadInjured: Boolean,
        learningSituationId: Long? = null,
        tabId: String? = null,
        clearExisting: Boolean = true,
        skill: WorkGroupSkillRequest? = null,
        history: WorkGroupComposeHistoryInput? = null,
    ): List<ComposedWorkGroup> {
        if (activeClassId == null) return emptyList()
        val currentState = _state.value as? NotebookUiState.Data ?: return emptyList()
        val resolvedTabId = NotebookWorkGroupPolicy.canonicalTabId(
            tabs = currentState.sheet.tabs,
            requestedTabId = tabId,
            selectedTabId = _selectedTabId.value,
        ) ?: currentState.sheet.tabs.firstOrNull()?.id ?: return emptyList()
        val parsedStrategy = when (strategy) {
            "homogeneous_grade" -> WorkGroupComposeStrategy.HOMOGENEOUS_GRADE
            "random_balanced" -> WorkGroupComposeStrategy.RANDOM_BALANCED
            "skill_level" -> WorkGroupComposeStrategy.SKILL_LEVEL
            else -> WorkGroupComposeStrategy.HETEROGENEOUS_GRADE
        }
        val technique = workGroupDimensionScores(skill?.techniqueColumnIds.orEmpty())
        val behaviour = workGroupDimensionScores(skill?.behaviourColumnIds.orEmpty())
        val leadership = workGroupDimensionScores(skill?.leadershipColumnIds.orEmpty())
        val signalsByStudent = history?.studentSignals.orEmpty().associateBy { it.studentId }
        val pairPenaltiesMap = history?.pairPenalties.orEmpty().associate { penalty ->
            val key = if (penalty.studentA <= penalty.studentB) {
                penalty.studentA to penalty.studentB
            } else {
                penalty.studentB to penalty.studentA
            }
            key to penalty.weight
        }
        val inputs = currentState.sheet.rows.map { row ->
            val id = row.student.id
            val signal = signalsByStudent[id]
            WorkGroupStudentInput(
                studentId = id,
                average = row.weightedAverage,
                sex = row.student.sex,
                isInjured = row.student.isInjured,
                technique = technique[id],
                behaviour = behaviour[id],
                leadership = leadership[id],
                mark = skill?.markFor(id) ?: WorkGroupMark.NONE,
                disruptiveWeight = signal?.disruptiveCount ?: 0,
                passiveWeight = signal?.passiveCount ?: 0,
                cooperativeWeight = signal?.cooperativeCount ?: 0,
            )
        }
        val composed = ComposeWorkGroupsUseCase().compose(
            students = inputs,
            options = WorkGroupComposeOptions(
                groupCount = groupCount,
                strategy = parsedStrategy,
                mixSex = mixSex,
                spreadInjured = spreadInjured,
                oneLeaderPerGroup = skill?.oneLeaderPerGroup ?: true,
                spreadLowBehaviour = skill?.spreadLowBehaviour ?: true,
                avoidRepeatedGroups = history?.avoidRepeatedGroups ?: true,
                pairPenalties = pairPenaltiesMap,
                useFeedbackComments = history?.useFeedbackComments ?: true,
            ),
        )
        val situationId = learningSituationId?.takeUnless { it == -1L }
        replaceWorkGroups(
            tabId = resolvedTabId,
            groups = composed.map { group ->
                NotebookWorkGroupBatchItem(
                    name = group.name,
                    studentIds = group.studentIds,
                    learningSituationId = situationId,
                )
            },
            clearExisting = clearExisting,
        )
        return composed
    }

    /** Columnas con nota que se pueden usar para Técnica, Comportamiento o Liderazgo. */
    fun workGroupSkillCandidateColumns(): List<NotebookColumnDefinition> {
        val currentState = _state.value as? NotebookUiState.Data ?: return emptyList()
        return WorkGroupSkillColumns.candidates(currentState.sheet.columns)
    }

    /** Ids de las columnas que parecen de ese apartado (sugerencia inicial). */
    fun workGroupSkillSuggestion(dimension: WorkGroupSkillDimension): List<String> {
        val currentState = _state.value as? NotebookUiState.Data ?: return emptyList()
        return WorkGroupSkillColumns.suggest(currentState.sheet.columns, dimension)
    }

    /** Lo mismo que [workGroupDimensionScores] en lista, para Swift. */
    fun workGroupDimensionScoreList(columnIds: List<String>): List<WorkGroupStudentScore> =
        workGroupDimensionScores(columnIds).map { (studentId, score) -> WorkGroupStudentScore(studentId, score) }

    /** Nota de 0 a 10 por alumno con esas columnas (media de las que tienen nota). */
    fun workGroupDimensionScores(columnIds: List<String>): Map<Long, Double> {
        val currentState = _state.value as? NotebookUiState.Data ?: return emptyMap()
        return WorkGroupSkillColumns.scores(
            rows = currentState.sheet.rows,
            columns = currentState.sheet.columns,
            columnIds = columnIds,
            numericDrafts = currentState.numericDrafts,
        )
    }

    fun renameWorkGroup(groupId: Long, name: String) {
        saveWorkGroup(name = name, groupId = groupId)
    }

    fun assignStudentToWorkGroup(groupName: String?, studentId: Long) {
        val currentState = _state.value as? NotebookUiState.Data ?: return
        val tabId = _selectedTabId.value ?: currentState.sheet.tabs.firstOrNull()?.id ?: return
        val groupId = groupName?.let { name ->
            currentState.sheet.workGroups.firstOrNull { it.tabId == tabId && it.name == name }?.id
        }
        assignStudentsToWorkGroup(groupId = groupId, studentIds = listOf(studentId), tabId = tabId)
    }

    fun deleteWorkGroup(groupId: Long) {
        val classId = activeClassId ?: return
        scope.launch {
            notebookRepository.deleteWorkGroup(groupId)
            selectClass(classId, force = true)
        }
    }

    private fun buildUniqueWorkGroupName(
        baseName: String,
        tabId: String,
        workGroups: List<NotebookWorkGroup>,
        excludedGroupId: Long? = null,
    ): String {
        val existingNames = workGroups
            .asSequence()
            .filter { it.tabId == tabId && it.id != excludedGroupId }
            .map { it.name.trim().lowercase() }
            .toSet()

        if (!existingNames.contains(baseName.lowercase())) {
            return baseName
        }

        var suffix = 2
        var candidate = "$baseName ($suffix)"
        while (existingNames.contains(candidate.lowercase())) {
            suffix += 1
            candidate = "$baseName ($suffix)"
        }
        return candidate
    }

    fun assignStudentsToWorkGroup(groupId: Long?, studentIds: List<Long>, tabId: String? = null) {
        val classId = activeClassId ?: return
        val currentState = _state.value as? NotebookUiState.Data ?: return
        val groupTabId = groupId?.let { id -> currentState.sheet.workGroups.firstOrNull { it.id == id }?.tabId }
        val resolvedTabId = groupTabId
            ?: NotebookWorkGroupPolicy.canonicalTabId(
                tabs = currentState.sheet.tabs,
                requestedTabId = tabId,
                selectedTabId = _selectedTabId.value,
            )
            ?: currentState.sheet.tabs.firstOrNull()?.id
            ?: return
        // Estado local inmediato: el tablero no espera a la recarga completa del cuaderno.
        applyWorkGroupMembershipLocally(resolvedTabId, groupId, studentIds, classId)
        activeWorkGroupWrites += 1
        scope.launch {
            try {
                // Serializa los guardados para que una ráfaga de arrastres conserve el orden.
                workGroupWriteMutex.withLock {
                    if (groupId == null) {
                        notebookRepository.clearStudentsFromWorkGroup(classId, resolvedTabId, studentIds)
                    } else {
                        notebookRepository.assignStudentsToWorkGroup(classId, resolvedTabId, groupId, studentIds)
                    }
                }
                scheduleWorkGroupReload(classId)
            } finally {
                activeWorkGroupWrites = (activeWorkGroupWrites - 1).coerceAtLeast(0)
            }
        }
    }

    private fun applyWorkGroupMembershipLocally(
        tabId: String,
        groupId: Long?,
        studentIds: List<Long>,
        classId: Long,
    ) {
        val moved = studentIds.toSet()
        _state.update { current ->
            if (current !is NotebookUiState.Data) return@update current
            val kept = current.sheet.workGroupMembers.filterNot { it.tabId == tabId && it.studentId in moved }
            val added = if (groupId == null) {
                emptyList()
            } else {
                studentIds.distinct().map {
                    NotebookWorkGroupMember(classId = classId, tabId = tabId, groupId = groupId, studentId = it)
                }
            }
            val members = kept + added
            current.copy(
                sheet = current.sheet.copy(workGroupMembers = members),
                workGroupMembers = members,
            )
        }
    }

    /** Una sola recarga completa tras una ráfaga de cambios de grupo (cada nuevo cambio reinicia la espera). */
    private fun scheduleWorkGroupReload(classId: Long) {
        if (_reactiveReloadPaused.value) {
            _reloadPendingWhilePaused.value = true
            return
        }
        workGroupReloadJob?.cancel()
        workGroupReloadJob = scope.launch {
            delay(WORK_GROUP_RELOAD_DEBOUNCE_MS)
            if (_reactiveReloadPaused.value) {
                _reloadPendingWhilePaused.value = true
                return@launch
            }
            if (activeClassId == classId) selectClass(classId, force = true)
        }
    }

    private fun resolveTabIdsForColumn(
        tabs: List<NotebookTab>,
        selectedTabId: String?,
    ): List<String> {
        val validSelectedTabId = selectedTabId?.takeIf { tabId ->
            tabs.any { it.id == tabId }
        }

        return when {
            validSelectedTabId != null -> listOf(validSelectedTabId)
            tabs.isNotEmpty() -> listOf(tabs.first().id)
            else -> emptyList()
        }
    }

    private fun normalizeColumnPlacement(
        column: NotebookColumnDefinition,
        tabs: List<NotebookTab>,
        selectedTabId: String?,
    ): NotebookColumnDefinition {
        val resolvedTabIds = when {
            column.tabIds.isNotEmpty() && tabs.isNotEmpty() -> {
                column.tabIds.filter { tabId -> tabs.any { it.id == tabId } }
                    .ifEmpty { resolveTabIdsForColumn(tabs, selectedTabId) }
            }
            column.tabIds.isNotEmpty() -> column.tabIds
            else -> resolveTabIdsForColumn(tabs, selectedTabId)
        }

        val resolvedOrder = when {
            column.order >= 0 -> column.order
            tabs.isNotEmpty() -> _state.value.let { state ->
                val currentColumns = (state as? NotebookUiState.Data)?.sheet?.columns.orEmpty()
                currentColumns.maxOfOrNull { it.order }?.plus(1) ?: 0
            }
            else -> 0
        }
        val resolvedWidth = if (column.widthDp > 0.0) column.widthDp else 132.0

        return column.copy(
            tabIds = resolvedTabIds,
            sharedAcrossTabs = column.sharedAcrossTabs && column.tabIds.isEmpty(),
            order = resolvedOrder,
            widthDp = resolvedWidth
        )
    }

    private fun collectTabAndDescendantIds(tabs: List<NotebookTab>, tabId: String): Set<String> {
        val childrenByParent = tabs.groupBy { it.parentTabId }
        val collected = mutableSetOf<String>()

        fun visit(currentId: String) {
            if (!collected.add(currentId)) return
            childrenByParent[currentId].orEmpty().forEach { visit(it.id) }
        }

        visit(tabId)
        return collected
    }

    private fun applyCalculatedDrafts(
        snapshot: NotebookSheet,
        evaluations: List<Evaluation>,
        numericDrafts: MutableMap<Pair<Long, String>, String>,
    ) {
        val calculatedColumns = snapshot.columns.filter {
            it.type == NotebookColumnType.CALCULATED && !it.formula.isNullOrBlank()
        }
        if (calculatedColumns.isEmpty()) return

        for (row in snapshot.rows) {
            applyCalculatedDraftsForRow(
                row = row,
                columns = snapshot.columns,
                calculatedColumns = calculatedColumns,
                evaluations = evaluations,
                numericDrafts = numericDrafts,
            )
        }
    }

    private fun applyCalculatedDraftsForStudent(
        studentId: Long,
        snapshot: NotebookSheet,
        evaluations: List<Evaluation>,
        numericDrafts: MutableMap<Pair<Long, String>, String>,
    ) {
        val calculatedColumns = snapshot.columns.filter {
            it.type == NotebookColumnType.CALCULATED && !it.formula.isNullOrBlank()
        }
        if (calculatedColumns.isEmpty()) return
        val row = snapshot.rows.firstOrNull { it.student.id == studentId } ?: return
        applyCalculatedDraftsForRow(
            row = row,
            columns = snapshot.columns,
            calculatedColumns = calculatedColumns,
            evaluations = evaluations,
            numericDrafts = numericDrafts,
        )
    }

    private fun applyCalculatedDraftsForRow(
        row: NotebookRow,
        columns: List<NotebookColumnDefinition>,
        calculatedColumns: List<NotebookColumnDefinition>,
        evaluations: List<Evaluation>,
        numericDrafts: MutableMap<Pair<Long, String>, String>,
    ) {
        val studentId = row.student.id
        val cellValueByEvalId = HashMap<Long, Double?>(row.cells.size * 2)
        for (cell in row.cells) {
            if (!cellValueByEvalId.containsKey(cell.evaluationId)) {
                cellValueByEvalId[cell.evaluationId] = cell.value
            }
        }
        val gradeValueByEvalId = HashMap<Long, Double?>(row.persistedGrades.size * 2)
        val gradeValueByColumnId = HashMap<String, Double?>(row.persistedGrades.size * 2)
        for (grade in row.persistedGrades) {
            grade.evaluationId?.let { evalId ->
                if (!gradeValueByEvalId.containsKey(evalId)) {
                    gradeValueByEvalId[evalId] = grade.value
                }
            }
            if (!gradeValueByColumnId.containsKey(grade.columnId)) {
                gradeValueByColumnId[grade.columnId] = grade.value
            }
        }

        val vars = HashMap<String, Double>(evaluations.size + columns.size)
        for (evaluation in evaluations) {
            val value = resolveEvaluationValue(
                studentId = studentId,
                evaluationId = evaluation.id,
                numericDrafts = numericDrafts,
                cellValueByEvalId = cellValueByEvalId,
                gradeValueByEvalId = gradeValueByEvalId,
                gradeValueByColumnId = gradeValueByColumnId,
            )
            if (value != null) {
                vars[evaluation.code] = value
            }
        }
        for (column in columns) {
            if (column.type == NotebookColumnType.CALCULATED) continue
            val value = resolveColumnNumericValue(
                studentId = studentId,
                row = row,
                column = column,
                numericDrafts = numericDrafts,
                cellValueByEvalId = cellValueByEvalId,
                gradeValueByEvalId = gradeValueByEvalId,
                gradeValueByColumnId = gradeValueByColumnId,
            )
            if (value != null) {
                vars[column.id] = value
            }
        }

        for (column in calculatedColumns) {
            val formula = column.formula ?: continue
            val result = runCatching { formulaEvaluator.evaluate(formula, vars) }.getOrNull()
            if (result != null) {
                numericDrafts[studentId to column.id] = result.toString()
                vars[column.id] = result
            } else {
                // La formula fallo (variable ausente tras borrar la nota que referenciaba,
                // division por cero, ...): no debe conservarse un valor calculado stale de
                // un draft/persistencia anterior. Se vacia para que la celda y la media
                // dejen de contar ese valor caduco, en vez de seguir mostrandolo como si
                // siguiera siendo valido.
                numericDrafts.remove(studentId to column.id)
            }
        }
    }

    private fun stripStaleCalculatedPersistedGrades(
        sheet: NotebookSheet,
        numericDrafts: Map<Pair<Long, String>, String>,
        onlyStudentId: Long? = null,
    ): NotebookSheet {
        val calculatedIds = sheet.columns
            .asSequence()
            .filter { it.type == NotebookColumnType.CALCULATED && !it.formula.isNullOrBlank() }
            .map { it.id }
            .toSet()
        if (calculatedIds.isEmpty()) return sheet
        var changed = false
        val updatedRows = sheet.rows.map { row ->
            if (onlyStudentId != null && row.student.id != onlyStudentId) return@map row
            val filteredGrades = row.persistedGrades.filterNot { grade ->
                grade.columnId in calculatedIds && !numericDrafts.containsKey(row.student.id to grade.columnId)
            }
            if (filteredGrades.size == row.persistedGrades.size) {
                row
            } else {
                changed = true
                row.copy(persistedGrades = filteredGrades)
            }
        }
        return if (changed) sheet.copy(rows = updatedRows) else sheet
    }

    private fun resolveEvaluationValue(
        studentId: Long,
        evaluationId: Long,
        numericDrafts: Map<Pair<Long, String>, String>,
        cellValueByEvalId: Map<Long, Double?>,
        gradeValueByEvalId: Map<Long, Double?>,
        gradeValueByColumnId: Map<String, Double?>,
    ): Double? {
        val generatedColumnId = "eval_$evaluationId"
        val key = studentId to generatedColumnId
        if (numericDrafts.containsKey(key)) {
            return parseDraftNumber(numericDrafts[key])
        }
        return cellValueByEvalId[evaluationId]
            ?: gradeValueByEvalId[evaluationId]
            ?: gradeValueByColumnId[generatedColumnId]
    }

    private fun resolveColumnNumericValue(
        studentId: Long,
        row: NotebookRow,
        column: NotebookColumnDefinition,
        numericDrafts: Map<Pair<Long, String>, String>,
        cellValueByEvalId: Map<Long, Double?>,
        gradeValueByEvalId: Map<Long, Double?>,
        gradeValueByColumnId: Map<String, Double?>,
    ): Double? {
        val directKey = studentId to column.id
        if (numericDrafts.containsKey(directKey)) {
            return parseDraftNumber(numericDrafts[directKey])?.let { column.rescaleNumericGrade(it) }
        }
        val evalRaw = column.evaluationId?.let { evalId ->
            val evalKey = studentId to "eval_$evalId"
            if (numericDrafts.containsKey(evalKey)) {
                return parseDraftNumber(numericDrafts[evalKey])?.let { column.rescaleNumericGrade(it) }
            }
            cellValueByEvalId[evalId]
                ?: gradeValueByColumnId[column.id]
                ?: gradeValueByEvalId[evalId]
        } ?: gradeValueByColumnId[column.id]
        if (evalRaw != null) {
            return column.rescaleNumericGrade(evalRaw)
        }
        return row.gradeValueFor(column = column, numericDrafts = numericDrafts)
    }

    private fun parseDraftNumber(raw: String?): Double? {
        return raw?.replace(",", ".")?.toDoubleOrNull()
    }

    private fun normalizeFormulaReferencesForSave(
        formula: String?,
        columns: List<NotebookColumnDefinition>,
    ): String? {
        val rawFormula = formula
            ?.trim()
            ?.takeIf { it.isNotEmpty() }
            ?: return null
        val columnsById = columns.associateBy { it.id }
        val columnsByTitle = columns.associateBy { it.title.trim().lowercase() }
        val referenceRegex = Regex("""\[([^\]]+)]""")
        return referenceRegex.replace(rawFormula) { match ->
            val rawReference = match.groupValues[1].trim()
            val resolvedColumn = columnsById[rawReference]
                ?: columnsByTitle[rawReference.lowercase()]
            if (resolvedColumn != null) {
                "[${resolvedColumn.id}]"
            } else {
                match.value
            }
        }
    }

    private fun columnIsVisibleInTab(column: NotebookColumnDefinition, tabId: String?): Boolean {
        if (tabId.isNullOrBlank()) return false
        return column.tabIds.contains(tabId) || (column.sharedAcrossTabs && column.tabIds.isEmpty())
    }

    private fun visibleRowsFor(state: NotebookUiState.Data): List<NotebookRow> {
        return state.sheet.groupedRowsFor(_selectedTabId.value)
            .flatMap { it.rows }
    }
}

data class ActiveCellEditor(
    val studentIndex: Int,
    val student: com.migestor.shared.domain.Student,
    val column: NotebookColumnDefinition,
    val currentValue: String
)

data class RubricEvaluationTarget(
    val studentId: Long,
    val columnId: String,
    val rubricId: Long,
    val evaluationId: Long
)

data class ActiveCell(
    val studentIndex: Int,
    val columnId: String
)

sealed interface NotebookUiState {
    data object Loading : NotebookUiState
    data class Data(
        val sheet: NotebookSheet,
        val selectedColumnIds: Set<String> = emptySet(),
        val isColumnSelectionMode: Boolean = false,
        val rubricEvaluationTarget: RubricEvaluationTarget? = null,
        val activeCellEditor: ActiveCellEditor? = null,
        val activeCell: ActiveCell? = null,
        val numericDrafts: Map<Pair<Long, String>, String> = emptyMap(),
        val textDrafts: Map<Pair<Long, String>, String> = emptyMap(),
        val checkDrafts: Map<Pair<Long, String>, Boolean> = emptyMap(),
        val workGroups: List<NotebookWorkGroup> = emptyList(),
        val workGroupMembers: List<NotebookWorkGroupMember> = emptyList(),
    ) : NotebookUiState
    data class Error(val message: String) : NotebookUiState
}

data class NotebookStructureState(
    val classId: Long? = null,
    val tabs: List<NotebookTab> = emptyList(),
    val columns: List<NotebookColumnDefinition> = emptyList(),
    val categories: List<NotebookColumnCategory> = emptyList(),
    val workGroups: List<NotebookWorkGroup> = emptyList(),
    val workGroupMembers: List<NotebookWorkGroupMember> = emptyList(),
    val isLoading: Boolean = true,
    val errorMessage: String? = null,
)

data class NotebookRowsState(
    val classId: Long? = null,
    val rows: List<NotebookRow> = emptyList(),
    val numericDrafts: Map<Pair<Long, String>, String> = emptyMap(),
    val textDrafts: Map<Pair<Long, String>, String> = emptyMap(),
    val checkDrafts: Map<Pair<Long, String>, Boolean> = emptyMap(),
    val isLoading: Boolean = true,
    val errorMessage: String? = null,
)

data class NotebookSelectionState(
    val selectedColumnIds: Set<String> = emptySet(),
    val isColumnSelectionMode: Boolean = false,
    val activeCell: ActiveCell? = null,
    val activeCellEditor: ActiveCellEditor? = null,
    val isLoading: Boolean = true,
    val errorMessage: String? = null,
)

data class NotebookSaveState(
    val state: NotebookViewModelSaveState = NotebookViewModelSaveState.Saved,
    val isDirty: Boolean = false,
    val isSaving: Boolean = false,
    val isSaved: Boolean = true,
)

data class NotebookInspectorState(
    val rubricEvaluationTarget: RubricEvaluationTarget? = null,
    val activeCellEditor: ActiveCellEditor? = null,
    val activeCell: ActiveCell? = null,
    val isLoading: Boolean = true,
    val errorMessage: String? = null,
)

data class NotebookAverageState(
    val classId: Long? = null,
    val averagesByStudentId: Map<Long, Double> = emptyMap(),
    val explanationsByStudentId: Map<Long, NotebookAverageExplanation> = emptyMap(),
    val isLoading: Boolean = true,
    val errorMessage: String? = null,
)

private fun NotebookUiState.toStructureState(): NotebookStructureState = when (this) {
    is NotebookUiState.Data -> NotebookStructureState(
        classId = sheet.classId,
        tabs = sheet.tabs,
        columns = sheet.columns,
        categories = sheet.columnCategories,
        workGroups = workGroups,
        workGroupMembers = workGroupMembers,
        isLoading = false,
    )
    is NotebookUiState.Error -> NotebookStructureState(isLoading = false, errorMessage = message)
    NotebookUiState.Loading -> NotebookStructureState()
}

private fun NotebookUiState.toRowsState(): NotebookRowsState = when (this) {
    is NotebookUiState.Data -> NotebookRowsState(
        classId = sheet.classId,
        rows = sheet.rows,
        numericDrafts = numericDrafts,
        textDrafts = textDrafts,
        checkDrafts = checkDrafts,
        isLoading = false,
    )
    is NotebookUiState.Error -> NotebookRowsState(isLoading = false, errorMessage = message)
    NotebookUiState.Loading -> NotebookRowsState()
}

private fun NotebookUiState.toSelectionState(): NotebookSelectionState = when (this) {
    is NotebookUiState.Data -> NotebookSelectionState(
        selectedColumnIds = selectedColumnIds,
        isColumnSelectionMode = isColumnSelectionMode,
        activeCell = activeCell,
        activeCellEditor = activeCellEditor,
        isLoading = false,
    )
    is NotebookUiState.Error -> NotebookSelectionState(isLoading = false, errorMessage = message)
    NotebookUiState.Loading -> NotebookSelectionState()
}

private fun NotebookUiState.toInspectorState(): NotebookInspectorState = when (this) {
    is NotebookUiState.Data -> NotebookInspectorState(
        rubricEvaluationTarget = rubricEvaluationTarget,
        activeCellEditor = activeCellEditor,
        activeCell = activeCell,
        isLoading = false,
    )
    is NotebookUiState.Error -> NotebookInspectorState(isLoading = false, errorMessage = message)
    NotebookUiState.Loading -> NotebookInspectorState()
}

private fun NotebookUiState.toAverageState(): NotebookAverageState = when (this) {
    is NotebookUiState.Data -> NotebookAverageState(
        classId = sheet.classId,
        averagesByStudentId = sheet.rows.mapNotNull { row ->
            row.weightedAverage?.let { average -> row.student.id to average }
        }.toMap(),
        explanationsByStudentId = sheet.rows.mapNotNull { row ->
            row.averageExplanation?.let { explanation -> row.student.id to explanation }
        }.toMap(),
        isLoading = false,
    )
    is NotebookUiState.Error -> NotebookAverageState(isLoading = false, errorMessage = message)
    NotebookUiState.Loading -> NotebookAverageState()
}

/** Valor numérico de un texto de nota (acepta coma o punto; con TIME también «1:25»). Null si no es número. */
private fun parseNotebookNumericText(
    inputKind: NotebookCellInputKind?,
    value: String,
): Double? {
    val raw = value.trim()
    if (raw.isEmpty()) return null
    if (inputKind != NotebookCellInputKind.TIME) {
        return raw.replace(",", ".").toDoubleOrNull()
    }

    val normalized = raw.replace('.', ',')
    val minuteParts = normalized.split(':')
    if (minuteParts.size == 2) {
        val minutes = minuteParts[0].replace(',', '.').toDoubleOrNull() ?: return null
        val secondParts = minuteParts[1].split(',')
        val seconds = secondParts.firstOrNull()?.toDoubleOrNull() ?: return null
        val fraction = secondParts.drop(1).firstOrNull()?.let { "0.$it".toDoubleOrNull() } ?: 0.0
        return (minutes * 60.0 + seconds + fraction).takeIf { it.isFinite() && it >= 0.0 }
    }

    return raw.replace(',', '.').toDoubleOrNull()
}

/** Vacío o número válido. Lo usa Swift para avisar antes de guardar una nota que no lo es. */
fun isValidNotebookNumericInput(inputKind: NotebookCellInputKind?, value: String): Boolean =
    value.isBlank() || parseNotebookNumericText(inputKind, value) != null
