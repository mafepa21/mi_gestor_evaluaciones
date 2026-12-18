package com.migestor.shared.viewmodel

import com.migestor.shared.domain.Rubric
import com.migestor.shared.domain.RubricCriterion
import com.migestor.shared.domain.RubricLevel
import com.migestor.shared.domain.RubricDetail
import com.migestor.shared.domain.RubricCriterionWithLevels
import com.migestor.shared.domain.SchoolClass
import com.migestor.shared.repository.RubricsRepository
import com.migestor.shared.repository.ClassesRepository
import com.migestor.shared.repository.EvaluationsRepository
import com.migestor.shared.repository.NotebookRepository
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.launch
import com.migestor.shared.domain.NotebookColumnType
import com.migestor.shared.util.NotebookRefreshBus
import kotlinx.datetime.Clock
import kotlinx.datetime.Instant
import kotlin.random.Random
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

enum class RubricMode { BANK, BUILDER }

data class AssignRubricDialogState(
    val rubricId: Long,
    val rubricName: String,
    val selectedClassId: Long? = null,
    val availableTabs: List<String> = emptyList(),
    val selectedTab: String? = null,
    val createNewTab: Boolean = false,
    val newTabName: String = "",
    val errorMessage: String? = null
)

data class RubricUiState(
    val mode: RubricMode = RubricMode.BANK,
    val rubricName: String = "",
    val levels: List<RubricLevelState> = emptyList(),
    val criteria: List<RubricCriterionState> = emptyList(),
    val instructions: String = "",
    val autoSave: Boolean = true,
    val allowDecimals: Boolean = false,
    val selectedClassId: Long? = null,
    val selectedFilterClassId: Long? = null, // Filter for Bank Mode
    val allClasses: List<SchoolClass> = emptyList(),
    val totalWeight: Double = 0.0,
    val isSaving: Boolean = false,
    val savedRubrics: List<RubricDetail> = emptyList(),
    val selectedWorkspaceRubricId: Long? = null,
    val editingRubricId: Long? = null,
    val usageSummaries: Map<Long, RubricUsageSummary> = emptyMap(),
    val isUsageLoading: Boolean = false,
    val bulkEvaluationContextDialog: BulkEvaluationContextDialogState? = null,
    val pendingBulkEvaluationTarget: RubricBulkEvaluationTarget? = null,
    val isBankVisible: Boolean = true,
    val isConfigVisible: Boolean = false,
    val assignDialogState: AssignRubricDialogState? = null,
    val lastSavedTime: Instant? = null
)

data class RubricCriterionState(
    val id: Long? = null,
    val description: String = "",
    val weight: Double = 0.0,
    val order: Int = 0,
    val levelDescriptions: Map<String, String> = emptyMap(), // Map level uid to description
    /** Juego de dibujos por nivel; null = solo texto. */
    val visualKey: String? = null,
    /** Cortes del cronómetro (`RubricTiming`); null = sin cronómetro. */
    val timingConfig: String? = null,
)

data class RubricLevelState(
    val id: Long? = null,
    val uid: String = Random.nextLong().toString(),
    val name: String = "",
    val points: Int = 0,
    val order: Int = 0
)

class RubricsViewModel(
    private val rubricsRepository: RubricsRepository,
    private val classesRepository: ClassesRepository,
    private val evaluationsRepository: EvaluationsRepository,
    private val notebookRepository: NotebookRepository,
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
) {
    private val _uiState = MutableStateFlow(RubricUiState())
    val uiState: StateFlow<RubricUiState> = _uiState.asStateFlow()
    private val usageRefreshMutex = Mutex()
    private var usageRefreshJob: Job? = null
    private var isBulkSaving: Boolean = false
    private var hasLoadedInitialUsage: Boolean = false

    init {
        scope.launch {
            kotlinx.coroutines.flow.combine(
                classesRepository.observeClasses(),
                rubricsRepository.observeRubrics()
            ) { classes, rubrics -> classes to rubrics }
                .distinctUntilChanged()
                .collect { (classes, rubrics) ->
                    if (isBulkSaving) return@collect
                    _uiState.update { state ->
                        val selectedId = state.selectedWorkspaceRubricId
                        val nextSelection = when {
                            rubrics.isEmpty() -> null
                            selectedId != null && rubrics.any { it.rubric.id == selectedId } -> selectedId
                            else -> rubrics.first().rubric.id
                        }
                        state.copy(
                            allClasses = classes,
                            savedRubrics = rubrics,
                            selectedWorkspaceRubricId = nextSelection
                        )
                    }
                    val immediate = !hasLoadedInitialUsage
                    hasLoadedInitialUsage = true
                    refreshUsageSummaries(debounceMs = if (immediate) 0L else REACTIVE_USAGE_DEBOUNCE_MS)
                }
        }
        // Initialize with 3 dummy criteria and 3 levels each as per the design
        resetBuilder()
    }

    fun resetBuilder() {
        val defaultLevels = listOf(
            RubricLevelState(name = "Insuficiente", points = 1, order = 0),
            RubricLevelState(name = "Suficiente", points = 2, order = 1),
            RubricLevelState(name = "Notable", points = 3, order = 2),
            RubricLevelState(name = "Excelente", points = 4, order = 3)
        )
        
        val defaultCriteria = listOf(
            RubricCriterionState(
                description = "Técnica y Ejecución", 
                weight = 0.4, 
                order = 0,
                levelDescriptions = defaultLevels.associate { it.uid to "" }
            ),
            RubricCriterionState(
                description = "Puntualidad", 
                weight = 0.2, 
                order = 1,
                levelDescriptions = defaultLevels.associate { it.uid to "" }
            ),
            RubricCriterionState(
                description = "Creatividad", 
                weight = 0.4, 
                order = 2,
                levelDescriptions = defaultLevels.associate { it.uid to "" }
            )
        )
        
        _uiState.update { it.copy(
            mode = RubricMode.BUILDER,
            rubricName = "",
            levels = defaultLevels,
            criteria = defaultCriteria,
            totalWeight = 1.0,
            instructions = "",
            selectedClassId = null,
            editingRubricId = null
        ) }
    }

    fun setMode(mode: RubricMode) {
        _uiState.update { it.copy(mode = mode) }
    }

    fun setFilterClass(classId: Long?) {
        _uiState.update { state ->
            val filtered = state.savedRubrics.filter { rubric ->
                classId == null || rubric.rubric.classId == classId
            }
            val nextSelection = when {
                filtered.isEmpty() -> null
                state.selectedWorkspaceRubricId != null &&
                    filtered.any { it.rubric.id == state.selectedWorkspaceRubricId } -> state.selectedWorkspaceRubricId
                else -> filtered.first().rubric.id
            }
            state.copy(selectedFilterClassId = classId, selectedWorkspaceRubricId = nextSelection)
        }
    }

    fun selectWorkspaceRubric(rubricId: Long?) {
        _uiState.update { it.copy(selectedWorkspaceRubricId = rubricId) }
    }

    fun updateRubricName(name: String) {
        _uiState.update { it.copy(rubricName = name) }
    }

    fun updateInstructions(text: String) {
        _uiState.update { it.copy(instructions = text) }
    }

    fun updateAutoSave(enabled: Boolean) {
        _uiState.update { it.copy(autoSave = enabled) }
    }

    fun updateAllowDecimals(enabled: Boolean) {
        _uiState.update { it.copy(allowDecimals = enabled) }
    }

    fun selectClass(classId: Long?) {
        _uiState.update { it.copy(selectedClassId = classId) }
    }

    fun updateCriterionDescription(index: Int, description: String) {
        _uiState.update { state ->
            val newCriteria = state.criteria.toMutableList()
            newCriteria[index] = newCriteria[index].copy(description = description)
            state.copy(criteria = newCriteria)
        }
    }

    fun updateCriterionPresentation(index: Int, visualKey: String?, timingConfig: String?) {
        _uiState.update { state ->
            if (index !in state.criteria.indices) return@update state
            val newCriteria = state.criteria.toMutableList()
            newCriteria[index] = newCriteria[index].copy(
                visualKey = visualKey?.takeIf { it.isNotBlank() },
                timingConfig = timingConfig?.takeIf { it.isNotBlank() },
            )
            state.copy(criteria = newCriteria)
        }
    }

    fun updateCriterionWeight(index: Int, weight: Double) {
        _uiState.update { state ->
            val newCriteria = state.criteria.toMutableList()
            newCriteria[index] = newCriteria[index].copy(weight = weight)
            val newTotal = newCriteria.sumOf { it.weight }
            state.copy(criteria = newCriteria, totalWeight = newTotal)
        }
    }

    fun updateLevelName(index: Int, name: String) {
        _uiState.update { state ->
            val newLevels = state.levels.toMutableList()
            newLevels[index] = newLevels[index].copy(name = name)
            state.copy(levels = newLevels)
        }
    }

    fun updateLevelPoints(index: Int, points: Int) {
        _uiState.update { state ->
            val newLevels = state.levels.toMutableList()
            newLevels[index] = newLevels[index].copy(points = points)
            state.copy(levels = newLevels)
        }
    }

    fun updateLevelDescription(criterionIndex: Int, levelUid: String, description: String) {
        _uiState.update { state ->
            val newCriteria = state.criteria.toMutableList()
            val currentCriterion = newCriteria[criterionIndex]
            val newLevelDescriptions = currentCriterion.levelDescriptions.toMutableMap()
            newLevelDescriptions[levelUid] = description
            newCriteria[criterionIndex] = currentCriterion.copy(levelDescriptions = newLevelDescriptions)
            state.copy(criteria = newCriteria)
        }
    }

    fun addLevel() {
        _uiState.update { state ->
            val newIndex = state.levels.size
            val newLevel = RubricLevelState(
                name = "Nivel ${newIndex + 1}",
                points = newIndex + 1,
                order = newIndex
            )
            val newCriteria = state.criteria.map { c ->
                val newDesc = c.levelDescriptions.toMutableMap()
                newDesc[newLevel.uid] = ""
                c.copy(levelDescriptions = newDesc)
            }
            state.copy(levels = state.levels + newLevel, criteria = newCriteria)
        }
    }

    fun removeLevel(index: Int) {
        _uiState.update { state ->
            val levelToRemove = state.levels.getOrNull(index) ?: return@update state
            // Solo se reasigna `order` (posicion): `points` viaja con cada nivel y no debe
            // reescribirse por posicion tras un borrado, o una escala personalizada o
            // descendente (p. ej. Excelente=4, Bien=3, Suficiente=2, Insuficiente=1) queda
            // invertida/rota para el resto de niveles que sobreviven. Mismo criterio que
            // reorderLevels, que ya solo toca `order`.
            val newLevels = state.levels.toMutableList().apply { removeAt(index) }
                .mapIndexed { idx, level -> level.copy(order = idx) }

            val newCriteria = state.criteria.map { criterion ->
                val newDesc = criterion.levelDescriptions.toMutableMap()
                newDesc.remove(levelToRemove.uid)
                criterion.copy(levelDescriptions = newDesc)
            }
            state.copy(levels = newLevels, criteria = newCriteria)
        }
    }

    fun reorderLevels(from: Int, to: Int) {
        _uiState.update { state ->
            val newLevels = state.levels.toMutableList().apply {
                val item = removeAt(from)
                add(to, item)
            }.mapIndexed { idx, level -> level.copy(order = idx) }

            // With UIDs, we don't need to update criterion.levelDescriptions!
            state.copy(levels = newLevels)
        }
    }

    fun addCriterion() {
        _uiState.update { state ->
            val newC = RubricCriterionState(
                description = "Nuevo Criterio", 
                weight = 0.0, 
                order = state.criteria.size
            )
            state.copy(criteria = state.criteria + newC)
        }
        recalculateEqualWeights()
    }

    fun removeCriterion(index: Int) {
        _uiState.update { state ->
            val newCriteria = state.criteria.toMutableList().apply { removeAt(index) }
                .mapIndexed { idx, c -> c.copy(order = idx) }
            state.copy(criteria = newCriteria)
        }
        recalculateEqualWeights()
    }

    fun recalculateEqualWeights() {
        _uiState.update { state ->
            if (state.criteria.isEmpty()) return@update state
            val count = state.criteria.size
            val equalWeight = 1.0 / count
            
            // Redondear a 2 decimales para evitar problemas de coma flotante visuales (.33333...)
            // Pero asegurar que el último criterio ajusta el total a 1.0 exactamente
            val roundedWeight = (kotlin.math.round(equalWeight * 100) / 100.0)
            
            val newCriteria = state.criteria.mapIndexed { index, criterion ->
                if (index == count - 1) {
                    criterion.copy(weight = 1.0 - (roundedWeight * (count - 1)))
                } else {
                    criterion.copy(weight = roundedWeight)
                }
            }
            state.copy(criteria = newCriteria, totalWeight = 1.0)
        }
    }

    fun applyPresetLevels(preset: String) {
        val currentLevels = _uiState.value.levels
        val levels = when (preset) {
            "Estándar" -> listOf(
                RubricLevelState(name = "Excelente", points = 4, order = 0),
                RubricLevelState(name = "Bien", points = 3, order = 1),
                RubricLevelState(name = "Suficiente", points = 2, order = 2),
                RubricLevelState(name = "Insuficiente", points = 1, order = 3)
            )
            "Binario" -> listOf(
                RubricLevelState(name = "Conseguido", points = 1, order = 0),
                RubricLevelState(name = "No conseguido", points = 0, order = 1)
            )
            "Numérico" -> listOf(
                RubricLevelState(name = "10", points = 10, order = 0),
                RubricLevelState(name = "5", points = 5, order = 1),
                RubricLevelState(name = "0", points = 0, order = 2)
            )
            else -> return
        }
        
        _uiState.update { state ->
            val newCriteria = state.criteria.map { c ->
                val newDesc = levels.mapIndexed { idx, level ->
                    val previousLevel = currentLevels.getOrNull(idx)
                    val previousValue = previousLevel?.let { c.levelDescriptions[it.uid] }.orEmpty()
                    level.uid to previousValue
                }.toMap()
                c.copy(levelDescriptions = newDesc)
            }
            state.copy(levels = levels, criteria = newCriteria)
        }
    }

    fun loadImportedRubric(importedState: RubricUiState) {
        _uiState.update { state ->
            state.copy(
                rubricName = importedState.rubricName,
                levels = importedState.levels,
                criteria = importedState.criteria,
                totalWeight = 0.0, 
                instructions = importedState.instructions,
                selectedClassId = null // Reset selection on import
            )
        }
        recalculateEqualWeights()
    }

    fun loadRubric(rubricDetail: RubricDetail) {
        val rubric = rubricDetail.rubric
        
        // Fetch fresh data from DB to avoid stale combine emissions
        scope.launch {
            try {
                val freshCriteria = rubricsRepository.listCriteriaByRubric(rubric.id)
                val freshCriteriaWithLevels = freshCriteria.map { criterion ->
                    val levels = rubricsRepository.listLevelsByCriterion(criterion.id)
                    RubricCriterionWithLevels(criterion = criterion, levels = levels)
                }
                
                // Use a consistent mapping between DB levels and state levels
                val firstCriterionLevels = freshCriteriaWithLevels.firstOrNull()?.levels?.sortedBy { it.order } ?: emptyList()
                
                val stateLevels = firstCriterionLevels.map { dbLevel ->
                    RubricLevelState(
                        id = dbLevel.id,
                        name = dbLevel.name,
                        points = dbLevel.points,
                        order = dbLevel.order
                    )
                }

                val stateCriteria = freshCriteriaWithLevels.map { cwl ->
                    val dbCriterion = cwl.criterion
                    val dbLevels = cwl.levels
                    
                    val descriptions = mutableMapOf<String, String>()
                    dbLevels.forEach { dbLevel ->
                        val stateLevel = stateLevels.find { it.order == dbLevel.order }
                        if (stateLevel != null) {
                            descriptions[stateLevel.uid] = dbLevel.description ?: ""
                        }
                    }

                    RubricCriterionState(
                        id = dbCriterion.id,
                        description = dbCriterion.description,
                        weight = dbCriterion.weight,
                        order = dbCriterion.order,
                        levelDescriptions = descriptions
                    )
                }

                _uiState.update { state ->
                    state.copy(
                        rubricName = rubric.name,
                        instructions = rubric.description ?: "",
                        levels = stateLevels,
                        criteria = stateCriteria,
                        totalWeight = stateCriteria.sumOf { it.weight },
                        selectedClassId = rubric.classId,
                        selectedWorkspaceRubricId = rubric.id,
                        editingRubricId = rubric.id,
                        mode = RubricMode.BUILDER
                    )
                }
                recalculateEqualWeights()
            } catch (e: Exception) {
                // Fallback: use the data from the RubricDetail directly
                loadRubricFromDetail(rubricDetail)
            }
        }
    }
    
    private fun loadRubricFromDetail(rubricDetail: RubricDetail) {
        val rubric = rubricDetail.rubric
        val criteriaWithLevels = rubricDetail.criteria
        
        val firstCriterionLevels = criteriaWithLevels.firstOrNull()?.levels?.sortedBy { it.order } ?: emptyList()
        
        val stateLevels = firstCriterionLevels.map { dbLevel ->
            RubricLevelState(
                id = dbLevel.id,
                name = dbLevel.name,
                points = dbLevel.points,
                order = dbLevel.order
            )
        }

        val stateCriteria = criteriaWithLevels.map { cwl ->
            val dbCriterion = cwl.criterion
            val dbLevels = cwl.levels
            
            val descriptions = mutableMapOf<String, String>()
            dbLevels.forEach { dbLevel ->
                val stateLevel = stateLevels.find { it.order == dbLevel.order }
                if (stateLevel != null) {
                    descriptions[stateLevel.uid] = dbLevel.description ?: ""
                }
            }

            RubricCriterionState(
                id = dbCriterion.id,
                description = dbCriterion.description,
                weight = dbCriterion.weight,
                order = dbCriterion.order,
                levelDescriptions = descriptions,
                visualKey = dbCriterion.visualKey,
                timingConfig = dbCriterion.timingConfig,
            )
        }

        _uiState.update { state ->
            state.copy(
                rubricName = rubric.name,
                instructions = rubric.description ?: "",
                levels = stateLevels,
                criteria = stateCriteria,
                totalWeight = stateCriteria.sumOf { it.weight },
                selectedClassId = rubric.classId,
                selectedWorkspaceRubricId = rubric.id,
                editingRubricId = rubric.id,
                mode = RubricMode.BUILDER
            )
        }
        if (stateCriteria.all { it.weight <= 0.0 }) {
            recalculateEqualWeights()
        }
    }

    fun deleteRubric(rubricId: Long) {
        scope.launch {
            try {
                rubricsRepository.deleteRubric(rubricId)
                _uiState.update { state ->
                    val nextSelection = if (state.selectedWorkspaceRubricId == rubricId) {
                        state.savedRubrics.firstOrNull { it.rubric.id != rubricId }?.rubric?.id
                    } else {
                        state.selectedWorkspaceRubricId
                    }
                    state.copy(selectedWorkspaceRubricId = nextSelection)
                }
            } catch (e: Exception) {
                // Handle error
            }
        }
    }

    fun saveRubric(onComplete: (Boolean) -> Unit) {
        val state = _uiState.value
        _uiState.update { it.copy(isSaving = true) }

        scope.launch {
            isBulkSaving = true
            var savedSuccessfully = false
            try {
                val rubricId = rubricsRepository.saveRubric(
                    id = state.editingRubricId,
                    name = state.rubricName,
                    description = state.instructions.takeIf { it.isNotBlank() },
                    classId = state.selectedClassId?.toLong()
                )

                state.editingRubricId?.let { editingId ->
                    val retainedCriterionIds = state.criteria.mapNotNull { it.id }.toSet()
                    rubricsRepository.listCriteriaByRubric(editingId)
                        .filterNot { it.id in retainedCriterionIds }
                        .forEach { rubricsRepository.deleteCriterion(it.id) }
                }

                // Emparejar por `id` (estable, viaja con el nivel a traves de reordenar/editar),
                // no por `order`: la posicion cambia con cada reorderLevels, y reutilizar el id
                // que HABIA en esa posicion para un nivel DISTINTO reescribiria en sitio el
                // nombre/puntos de un nivel ya referenciado por evaluaciones guardadas -mismo
                // id, significado distinto- corrompiendo en silencio las notas ya calculadas.
                val retainedLevelIds = state.levels.mapNotNull { it.id }.toSet()
                state.criteria.forEach { c ->
                    if (c.id != null) {
                        rubricsRepository.listLevelsByCriterion(c.id)
                            .filterNot { it.id in retainedLevelIds }
                            .forEach { rubricsRepository.deleteLevel(it.id) }
                    }

                    val criterionId = rubricsRepository.saveCriterion(
                        id = c.id,
                        rubricId = rubricId,
                        description = c.description,
                        weight = c.weight,
                        order = c.order
                    )
                    rubricsRepository.saveCriterionPresentation(criterionId, c.visualKey, c.timingConfig)

                    state.levels.forEach { levelDef ->
                        rubricsRepository.saveLevel(
                            id = levelDef.id,
                            criterionId = criterionId,
                            name = levelDef.name,
                            points = levelDef.points,
                            description = c.levelDescriptions[levelDef.uid],
                            order = levelDef.order
                        )
                    }
                }

                // Refresh saved rubrics using a direct query (not the combine flow)
                // This avoids race conditions from intermediate combine emissions
                val freshRubrics = rubricsRepository.listRubrics()
                _uiState.update {
                    it.copy(
                        savedRubrics = freshRubrics,
                        selectedWorkspaceRubricId = rubricId,
                        editingRubricId = rubricId
                    )
                }

                // Si hay clase seleccionada, crear (o actualizar) la evaluacion vinculada a
                // esta rubrica. Sin comprobar si ya existe una "RUB-<id>" para esta
                // rubrica+clase, cada guardado de una rubrica ya asignada (p. ej. corregir un
                // texto) creaba una evaluacion NUEVA (id = null) ademas de la existente:
                // duplicados con weight=1.0 que desbalanceaban la nota final de la clase.
                state.selectedClassId?.let { classId ->
                    val evaluationCode = "RUB-${rubricId}"
                    val existingEvaluationId = evaluationsRepository.listClassEvaluations(classId)
                        .firstOrNull { it.code == evaluationCode }
                        ?.id
                    evaluationsRepository.saveEvaluation(
                        id = existingEvaluationId,
                        classId = classId,
                        code = evaluationCode,
                        name = state.rubricName,
                        type = "Rúbrica",
                        weight = 1.0,
                        formula = null,
                        rubricId = rubricId,
                        description = state.instructions.takeIf { it.isNotBlank() }
                    )
                }

                _uiState.update { it.copy(isSaving = false, lastSavedTime = Clock.System.now()) }
                savedSuccessfully = true
            } catch (e: Exception) {
                _uiState.update { it.copy(isSaving = false) }
            } finally {
                isBulkSaving = false
            }
            if (savedSuccessfully) {
                refreshUsageSummaries(debounceMs = 0L)
            }
            onComplete(savedSuccessfully)
        }
    }

    // --- Métodos para asignación de rúbrica a pestaña ---
    fun startAssignRubricToClass(rubric: Rubric) {
        _uiState.update { it.copy(
            assignDialogState = AssignRubricDialogState(
                rubricId = rubric.id,
                rubricName = rubric.name,
                selectedClassId = null
            )
        ) }
    }

    fun onAssignClassSelected(classId: Long) {
        if (classId <= 0L) {
            _uiState.update { state ->
                state.copy(
                    assignDialogState = state.assignDialogState?.copy(
                        selectedClassId = null,
                        availableTabs = emptyList(),
                        selectedTab = null,
                        createNewTab = false
                    )
                )
            }
            return
        }
        scope.launch {
            try {
                val tabs = notebookRepository.getTabNamesForClass(classId)
                _uiState.update { it.copy(
                    assignDialogState = it.assignDialogState?.copy(
                        selectedClassId = classId,
                        availableTabs = tabs,
                        selectedTab = tabs.firstOrNull(),
                        createNewTab = tabs.isEmpty(),
                        newTabName = if (tabs.isEmpty()) "Rúbricas" else it.assignDialogState.newTabName
                    )
                ) }
            } catch (e: Exception) {
                // Ignore
            }
        }
    }

    fun onAssignTabSelected(tabName: String) {
        _uiState.update { it.copy(
            assignDialogState = it.assignDialogState?.copy(
                selectedTab = tabName.takeIf { name -> name.isNotBlank() },
                createNewTab = false
            )
        ) }
    }

    fun onToggleCreateNewTab(create: Boolean) {
        _uiState.update { it.copy(
            assignDialogState = it.assignDialogState?.copy(createNewTab = create)
        ) }
    }

    fun onNewTabNameChanged(name: String) {
        _uiState.update { it.copy(
            assignDialogState = it.assignDialogState?.copy(newTabName = name)
        ) }
    }

    fun confirmAssignRubric() {
        val state = _uiState.value.assignDialogState ?: return
        scope.launch {
            _uiState.update {
                it.copy(assignDialogState = it.assignDialogState?.copy(errorMessage = null))
            }
            try {
                val requestedNewTabName = state.newTabName.trim().ifBlank { "Rúbricas" }
                val finalTabName = if (state.createNewTab) {
                    val classId = state.selectedClassId ?: throw Exception("No class selected")
                    notebookRepository.createTab(classId, requestedNewTabName)
                    requestedNewTabName
                } else {
                    state.selectedTab
                        ?: state.availableTabs.firstOrNull()
                        ?: requestedNewTabName.also {
                            val classId = state.selectedClassId ?: throw Exception("No class selected")
                            notebookRepository.createTab(classId, it)
                        }
                }

                val classId = state.selectedClassId ?: throw Exception("No class selected")
                notebookRepository.addColumnToTab(
                    classId = classId,
                    tabName = finalTabName,
                    columnName = state.rubricName,
                    columnType = NotebookColumnType.RUBRIC,
                    rubricId = state.rubricId
                )

                // Force notebook views to reload configuration (tabs/columns) and reflect
                // rubric assignments immediately, even if only config changed.
                NotebookRefreshBus.emitRefresh()
                
                dismissAssignDialog()
            } catch (e: Exception) {
                val detail = e.message?.trim().orEmpty()
                val message = if (detail.isEmpty()) {
                    "No se pudo asignar la rúbrica al cuaderno. Los datos siguen en esta pantalla."
                } else {
                    "No se pudo asignar la rúbrica al cuaderno. Los datos siguen en esta pantalla. $detail"
                }
                _uiState.update {
                    it.copy(assignDialogState = it.assignDialogState?.copy(errorMessage = message))
                }
            }
        }
    }

    fun dismissAssignDialog() {
        _uiState.update { it.copy(assignDialogState = null) }
    }

    fun requestBulkEvaluationForSelectedRubric() {
        val state = _uiState.value
        val selectedRubric = state.savedRubrics.firstOrNull { it.rubric.id == state.selectedWorkspaceRubricId } ?: return
        val summary = state.usageSummaries[selectedRubric.rubric.id]
            ?: RubricUsageSummary(selectedRubric.rubric.id, 0, 0, emptyList(), emptyList())

        when (summary.usageState) {
            RubricUsageState.UNUSED -> return
            RubricUsageState.SINGLE -> {
                val usage = summary.evaluationUsages.firstOrNull() ?: return
                scope.launch {
                    val target = resolveBulkEvaluationTarget(selectedRubric.rubric.id, usage)
                    _uiState.update { it.copy(pendingBulkEvaluationTarget = target) }
                }
            }
            RubricUsageState.MULTIPLE -> {
                _uiState.update {
                    it.copy(
                        bulkEvaluationContextDialog = BulkEvaluationContextDialogState(
                            rubricId = selectedRubric.rubric.id,
                            rubricName = selectedRubric.rubric.name,
                            options = summary.evaluationUsages
                        )
                    )
                }
            }
        }
    }

    fun dismissBulkEvaluationContextDialog() {
        _uiState.update { it.copy(bulkEvaluationContextDialog = null) }
    }

    fun confirmBulkEvaluationContext(evaluationId: Long) {
        val dialogState = _uiState.value.bulkEvaluationContextDialog ?: return
        val usage = dialogState.options.firstOrNull { it.evaluationId == evaluationId } ?: return
        scope.launch {
            val target = resolveBulkEvaluationTarget(dialogState.rubricId, usage)
            _uiState.update {
                it.copy(
                    bulkEvaluationContextDialog = null,
                    pendingBulkEvaluationTarget = target
                )
            }
        }
    }

    fun consumePendingBulkEvaluationTarget() {
        _uiState.update { it.copy(pendingBulkEvaluationTarget = null) }
    }

    fun toggleBank() {
        _uiState.update { it.copy(isBankVisible = !it.isBankVisible) }
    }

    fun toggleConfig() {
        _uiState.update { it.copy(isConfigVisible = !it.isConfigVisible) }
    }

    private suspend fun resolveBulkEvaluationTarget(
        rubricId: Long,
        usage: RubricEvaluationUsage
    ): RubricBulkEvaluationTarget {
        val columnId = notebookRepository.getColumnIdForEvaluation(usage.evaluationId)
        val tabId = if (columnId != null) {
            notebookRepository
                .getNotebookConfig(usage.classId)
                .columns
                .firstOrNull { it.id == columnId }
                ?.tabIds
                ?.singleOrNull()
        } else {
            null
        }

        return RubricBulkEvaluationTarget(
            classId = usage.classId,
            evaluationId = usage.evaluationId,
            rubricId = rubricId,
            columnId = columnId,
            tabId = tabId
        )
    }

    private fun refreshUsageSummaries(debounceMs: Long = 0L) {
        usageRefreshJob?.cancel()
        usageRefreshJob = scope.launch {
            if (debounceMs > 0L) {
                delay(debounceMs)
            }
            if (isBulkSaving) return@launch
            usageRefreshMutex.withLock {
                val currentState = _uiState.value
                if (currentState.savedRubrics.isEmpty()) {
                    _uiState.update { it.copy(usageSummaries = emptyMap(), isUsageLoading = false) }
                    return@withLock
                }

                _uiState.update { it.copy(isUsageLoading = true) }

                // Fetch class evaluations once per class — O(C) queries instead of O(R * C)
                val usagesByRubricId = mutableMapOf<Long, MutableList<RubricEvaluationUsage>>()
                for (schoolClass in currentState.allClasses) {
                    val classEvaluations = evaluationsRepository.listClassEvaluations(schoolClass.id)
                    for (evaluation in classEvaluations) {
                        val rubricId = evaluation.rubricId ?: continue
                        usagesByRubricId.getOrPut(rubricId) { mutableListOf() }.add(
                            RubricEvaluationUsage(
                                classId = schoolClass.id,
                                className = schoolClass.name,
                                evaluationId = evaluation.id,
                                evaluationName = evaluation.name,
                                evaluationType = evaluation.type,
                                weight = evaluation.weight
                            )
                        )
                    }
                }

                val summaries = currentState.savedRubrics.associate { rubricDetail ->
                    val usages = usagesByRubricId[rubricDetail.rubric.id]
                        ?.sortedWith(
                            compareBy<RubricEvaluationUsage> { it.className.lowercase() }
                                .thenBy { it.evaluationName.lowercase() }
                        )
                        ?: emptyList()

                    val distinctClassNames = usages.map { it.className }.distinct().sorted()
                    rubricDetail.rubric.id to RubricUsageSummary(
                        rubricId = rubricDetail.rubric.id,
                        classCount = distinctClassNames.size,
                        evaluationCount = usages.size,
                        linkedClassNames = distinctClassNames,
                        evaluationUsages = usages
                    )
                }

                _uiState.update {
                    it.copy(
                        usageSummaries = summaries,
                        isUsageLoading = false
                    )
                }
            }
        }
    }

    private companion object {
        const val REACTIVE_USAGE_DEBOUNCE_MS = 150L
    }
}
