package com.migestor.shared.viewmodel

import com.migestor.shared.domain.Evaluation
import com.migestor.shared.domain.Grade
import com.migestor.shared.domain.NotebookCell
import com.migestor.shared.domain.NotebookCellInputKind
import com.migestor.shared.domain.NotebookAverageColumnConfig
import com.migestor.shared.domain.NotebookColumnDefinition
import com.migestor.shared.domain.NotebookColumnCategory
import com.migestor.shared.domain.NotebookInstrumentKind
import com.migestor.shared.domain.NotebookRow
import com.migestor.shared.domain.NotebookScaleKind
import com.migestor.shared.domain.NotebookColumnType
import com.migestor.shared.domain.NotebookColumnVisibility
import com.migestor.shared.domain.PersistedNotebookCell
import com.migestor.shared.domain.NotebookSheet
import com.migestor.shared.domain.NotebookWorkGroup
import com.migestor.shared.domain.NotebookTab
import com.migestor.shared.domain.SchoolClass
import com.migestor.shared.domain.Student
import com.migestor.shared.domain.visibleColumnsForTab
import com.migestor.shared.repository.ClassesRepository
import com.migestor.shared.repository.EvaluationsRepository
import com.migestor.shared.repository.GradesRepository
import com.migestor.shared.repository.NotebookRepository
import com.migestor.shared.repository.RubricsRepository
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.advanceTimeBy
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertSame
import kotlin.test.assertTrue

class NotebookViewModelTest {
    @Test
    fun `column selection updates selection state without changing rows or structure states`() = runTest {
        val classId = 1L
        val column = NotebookColumnDefinition(
            id = "col_1",
            title = "Control",
            type = NotebookColumnType.NUMERIC,
        )
        val student = Student(id = 10L, firstName = "Ada", lastName = "Lovelace")
        val repository = FakeNotebookRepository(
            snapshot = NotebookSheet(
                classId = classId,
                tabs = listOf(NotebookTab(id = "TAB_1", title = "Evaluación")),
                columns = listOf(column),
                rows = listOf(
                    NotebookRow(
                        student = student,
                        cells = listOf(NotebookCell(evaluationId = 100L, value = 7.5)),
                        weightedAverage = 7.5,
                    )
                ),
            )
        )
        val viewModel = createViewModel(repository)

        viewModel.selectClass(classId)
        advanceUntilIdle()
        val rowsBefore = viewModel.rowsState.value
        val structureBefore = viewModel.structureState.value

        viewModel.toggleColumnSelection(column.id)

        assertEquals(rowsBefore, viewModel.rowsState.value)
        assertEquals(structureBefore, viewModel.structureState.value)
        assertEquals(setOf(column.id), viewModel.selectionState.value.selectedColumnIds)
        assertTrue(viewModel.selectionState.value.isColumnSelectionMode)
    }

    @Test
    fun `non-grade mutations and single-cell edits preserve unchanged NotebookRow instances`() = runTest {
        val classId = 1L
        val column = NotebookColumnDefinition(
            id = "eval_100",
            title = "Control",
            type = NotebookColumnType.NUMERIC,
            evaluationId = 100L,
            tabIds = listOf("TAB_1"),
            weight = 1.0,
        )
        val student1 = Student(id = 10L, firstName = "Ada", lastName = "Lovelace")
        val student2 = Student(id = 20L, firstName = "Grace", lastName = "Hopper")
        val repository = FakeNotebookRepository(
            snapshot = NotebookSheet(
                classId = classId,
                tabs = listOf(NotebookTab(id = "TAB_1", title = "Evaluación")),
                columns = listOf(column),
                columnCategories = listOf(
                    NotebookColumnCategory(id = "cat_1", classId = classId, tabId = "TAB_1", name = "Bloque")
                ),
                rows = listOf(
                    NotebookRow(
                        student = student1,
                        cells = listOf(NotebookCell(evaluationId = 100L, value = 7.0)),
                        weightedAverage = 7.0,
                    ),
                    NotebookRow(
                        student = student2,
                        cells = listOf(NotebookCell(evaluationId = 100L, value = 9.0)),
                        weightedAverage = 9.0,
                    ),
                ),
            )
        )
        val viewModel = createViewModel(repository)

        viewModel.selectClass(classId)
        advanceUntilIdle()
        val initialRows = viewModel.rowsState.value.rows
        val row1Before = initialRows[0]
        val row2Before = initialRows[1]

        viewModel.setActiveCell(0, column.id)
        viewModel.saveTabFixedWidth("TAB_1", 180.0)
        viewModel.toggleColumnCategoryCollapsed("cat_1", true)
        viewModel.clearActiveCell()

        val rowsAfterNonGrade = viewModel.rowsState.value.rows
        assertSame(row1Before, rowsAfterNonGrade[0])
        assertSame(row2Before, rowsAfterNonGrade[1])

        viewModel.updateDraft(student1.id, column.id, NotebookColumnType.NUMERIC, "8.5")
        val rowsAfterEdit = viewModel.rowsState.value.rows
        assertEquals(8.5, rowsAfterEdit[0].weightedAverage)
        assertSame(row2Before, rowsAfterEdit[1])
    }

    @Test
    fun `addColumn assigns the selected tab to the saved column`() = runTest {
        val classId = 1L
        val tabs = listOf(
            NotebookTab(id = "TAB_1", title = "Evaluación"),
            NotebookTab(id = "TAB_2", title = "Bloques"),
        )
        val repository = FakeNotebookRepository(
            snapshot = NotebookSheet(
                classId = classId,
                tabs = tabs,
                columns = emptyList(),
                rows = emptyList(),
            )
        )
        val viewModel = createViewModel(repository)

        viewModel.selectClass(classId)
        advanceUntilIdle()
        viewModel.setSelectedTabId("TAB_2")
        viewModel.addColumn(name = "Examen", type = NotebookColumnType.NUMERIC.name, weight = 1.0)
        advanceUntilIdle()

        val saved = repository.savedColumns.last()
        assertEquals(listOf("TAB_2"), saved.tabIds)
        assertFalse(saved.sharedAcrossTabs)
    }

    @Test
    fun `addColumn assigns the column only to the first tab when there is no active tab`() = runTest {
        val classId = 1L
        val tabs = listOf(
            NotebookTab(id = "TAB_1", title = "Evaluación"),
            NotebookTab(id = "TAB_2", title = "Bloques"),
        )
        val repository = FakeNotebookRepository(
            snapshot = NotebookSheet(
                classId = classId,
                tabs = tabs,
                columns = emptyList(),
                rows = emptyList(),
            )
        )
        val viewModel = createViewModel(repository)

        viewModel.selectClass(classId)
        advanceUntilIdle()
        viewModel.setSelectedTabId(null)
        viewModel.addColumn(name = "Observación", type = NotebookColumnType.TEXT.name, weight = 1.0)
        advanceUntilIdle()

        val saved = repository.savedColumns.last()
        assertEquals(listOf("TAB_1"), saved.tabIds)
        assertFalse(saved.sharedAcrossTabs)
    }

    @Test
    fun `addColumn keeps rubric metadata when creating rubric columns`() = runTest {
        val classId = 1L
        val tabs = listOf(NotebookTab(id = "TAB_1", title = "Evaluación"))
        val repository = FakeNotebookRepository(
            snapshot = NotebookSheet(
                classId = classId,
                tabs = tabs,
                columns = emptyList(),
                rows = emptyList(),
            )
        )
        val viewModel = createViewModel(repository)

        viewModel.selectClass(classId)
        advanceUntilIdle()
        viewModel.setSelectedTabId("TAB_1")
        viewModel.addColumn(
            name = "Rúbrica técnica",
            type = NotebookColumnType.RUBRIC.name,
            weight = 1.0,
            rubricId = 42L
        )
        advanceUntilIdle()

        val saved = repository.savedColumns.last()
        assertEquals(NotebookColumnType.RUBRIC, saved.type)
        assertEquals(42L, saved.rubricId)
    }

    @Test
    fun `upsertRubricGrade passes evaluation id to repository`() = runTest {
        val classId = 1L
        val repository = FakeNotebookRepository(
            snapshot = NotebookSheet(
                classId = classId,
                tabs = emptyList(),
                columns = emptyList(),
                rows = emptyList(),
            )
        )
        val viewModel = createViewModel(repository)

        viewModel.selectClass(classId)
        advanceUntilIdle()
        viewModel.upsertRubricGrade(
            studentId = 7L,
            columnId = "",
            numericValue = 8.5,
            rubricSelections = """{"criterion_1":2}""",
            evaluationId = 123L
        )
        advanceUntilIdle()

        val call = repository.upsertGradeCalls.last()
        assertEquals("eval_123", call.columnId)
        assertEquals(123L, call.evaluationId)
        assertEquals(8.5, call.numericValue)
        assertEquals(1, repository.loadNotebookSnapshotCount)
    }

    @Test
    fun `addColumn keeps formula for calculated columns`() = runTest {
        val classId = 1L
        val tabs = listOf(NotebookTab(id = "TAB_1", title = "Evaluación"))
        val repository = FakeNotebookRepository(
            snapshot = NotebookSheet(
                classId = classId,
                tabs = tabs,
                columns = emptyList(),
                rows = emptyList(),
            )
        )
        val viewModel = createViewModel(repository)

        viewModel.selectClass(classId)
        advanceUntilIdle()
        viewModel.addColumn(
            name = "Final",
            type = NotebookColumnType.CALCULATED.name,
            weight = 1.0,
            formula = "REDONDEAR(1+1; 2)"
        )
        advanceUntilIdle()

        val saved = repository.savedColumns.last()
        assertEquals(NotebookColumnType.CALCULATED, saved.type)
        assertEquals("REDONDEAR(1+1; 2)", saved.formula)
    }

    @Test
    fun `invalid formula column is not saved`() = runTest {
        val classId = 1L
        val repository = FakeNotebookRepository(
            snapshot = NotebookSheet(
                classId = classId,
                tabs = emptyList(),
                columns = listOf(NotebookColumnDefinition(id = "eval_1", title = "Examen", type = NotebookColumnType.NUMERIC)),
                rows = emptyList(),
            )
        )
        val viewModel = createViewModel(repository)

        viewModel.selectClass(classId)
        advanceUntilIdle()
        viewModel.saveColumn(
            NotebookColumnDefinition(
                id = "formula_1",
                title = "Media",
                type = NotebookColumnType.CALCULATED,
                formula = "PROMEDIO([eval_1],[missing])",
            )
        )
        advanceUntilIdle()

        assertTrue(repository.savedColumns.none { it.id == "formula_1" })
    }

    @Test
    fun `circular formula column is not saved`() = runTest {
        val classId = 1L
        val repository = FakeNotebookRepository(
            snapshot = NotebookSheet(
                classId = classId,
                tabs = emptyList(),
                columns = listOf(
                    NotebookColumnDefinition(id = "eval_1", title = "Examen", type = NotebookColumnType.NUMERIC),
                    NotebookColumnDefinition(id = "formula_b", title = "B", type = NotebookColumnType.CALCULATED, formula = "[formula_a] + 1"),
                ),
                rows = emptyList(),
            )
        )
        val viewModel = createViewModel(repository)

        viewModel.selectClass(classId)
        advanceUntilIdle()
        viewModel.saveColumn(
            NotebookColumnDefinition(
                id = "formula_a",
                title = "A",
                type = NotebookColumnType.CALCULATED,
                formula = "[formula_b] + 1",
            )
        )
        advanceUntilIdle()

        assertTrue(repository.savedColumns.none { it.id == "formula_a" })
    }

    @Test
    fun `saveColumn preserves layout metadata`() = runTest {
        val classId = 1L
        val tabs = listOf(NotebookTab(id = "TAB_1", title = "Evaluación"))
        val repository = FakeNotebookRepository(
            snapshot = NotebookSheet(
                classId = classId,
                tabs = tabs,
                columns = emptyList(),
                rows = emptyList(),
            )
        )
        val viewModel = createViewModel(repository)

        viewModel.selectClass(classId)
        advanceUntilIdle()
        viewModel.saveColumn(
            NotebookColumnDefinition(
                id = "col_1",
                title = "Bloque",
                type = NotebookColumnType.TEXT,
                tabIds = listOf("TAB_1"),
                colorHex = "#FFAA00",
                order = 3,
                widthDp = 180.0
            )
        )
        advanceUntilIdle()

        val saved = repository.savedColumns.last()
        assertEquals(3, saved.order)
        assertEquals(180.0, saved.widthDp)
        assertEquals("#FFAA00", saved.colorHex)
    }

    @Test
    fun `visibleColumnsForTab only returns visible columns`() {
        val sheet = NotebookSheet(
            classId = 1L,
            tabs = listOf(NotebookTab(id = "TAB_1", title = "Evaluación")),
            columns = listOf(
                NotebookColumnDefinition(
                    id = "visible",
                    title = "Visible",
                    type = NotebookColumnType.NUMERIC,
                    tabIds = listOf("TAB_1"),
                    visibility = NotebookColumnVisibility.VISIBLE,
                ),
                NotebookColumnDefinition(
                    id = "hidden",
                    title = "Oculta",
                    type = NotebookColumnType.NUMERIC,
                    tabIds = listOf("TAB_1"),
                    visibility = NotebookColumnVisibility.HIDDEN,
                ),
                NotebookColumnDefinition(
                    id = "archived",
                    title = "Archivada",
                    type = NotebookColumnType.NUMERIC,
                    tabIds = listOf("TAB_1"),
                    visibility = NotebookColumnVisibility.ARCHIVED,
                    isHidden = true,
                ),
            ),
            rows = emptyList(),
        )

        assertEquals(listOf("visible"), sheet.visibleColumnsForTab("TAB_1").map { it.id })
    }

    @Test
    fun `class average uses configured weights`() {
        val viewModel = createViewModel(FakeNotebookRepository(emptyNotebookSheet()))
        val sheet = NotebookSheet(
            classId = 1L,
            tabs = emptyList(),
            columns = listOf(
                NotebookColumnDefinition(id = "eval_1", title = "Examen", type = NotebookColumnType.NUMERIC, evaluationId = 1L, weight = 40.0),
                NotebookColumnDefinition(id = "eval_2", title = "Rúbrica", type = NotebookColumnType.RUBRIC, evaluationId = 2L, weight = 60.0),
            ),
            rows = listOf(
                NotebookRow(
                    student = Student(id = 1L, firstName = "Ana", lastName = "Lopez"),
                    cells = listOf(NotebookCell(evaluationId = 1L, value = 5.0), NotebookCell(evaluationId = 2L, value = 10.0)),
                    weightedAverage = null,
                )
            )
        )

        assertEquals(8.0, viewModel.calculateClassAverage(sheet))
    }

    @Test
    fun `excluded columns do not affect class average`() {
        val viewModel = createViewModel(FakeNotebookRepository(emptyNotebookSheet()))
        val sheet = NotebookSheet(
            classId = 1L,
            tabs = emptyList(),
            columns = listOf(
                NotebookColumnDefinition(id = "eval_1", title = "Examen", type = NotebookColumnType.NUMERIC, evaluationId = 1L, weight = 100.0),
                NotebookColumnDefinition(id = "eval_2", title = "Extra", type = NotebookColumnType.NUMERIC, evaluationId = 2L, weight = 100.0, countsTowardAverage = false),
            ),
            rows = listOf(
                NotebookRow(
                    student = Student(id = 1L, firstName = "Ana", lastName = "Lopez"),
                    cells = listOf(NotebookCell(evaluationId = 1L, value = 7.0), NotebookCell(evaluationId = 2L, value = 1.0)),
                    weightedAverage = null,
                )
            )
        )

        assertEquals(7.0, viewModel.calculateClassAverage(sheet))
    }

    @Test
    fun `raw physical marks do not affect class average but scaled notes do`() {
        val viewModel = createViewModel(FakeNotebookRepository(emptyNotebookSheet()))
        val sheet = NotebookSheet(
            classId = 1L,
            tabs = emptyList(),
            columns = listOf(
                NotebookColumnDefinition(
                    id = "raw",
                    title = "Salto · marca",
                    type = NotebookColumnType.NUMERIC,
                    weight = 50.0,
                    instrumentKind = NotebookInstrumentKind.PHYSICAL_TEST,
                    scaleKind = NotebookScaleKind.DISTANCE,
                    countsTowardAverage = true,
                ),
                NotebookColumnDefinition(
                    id = "score",
                    title = "Salto · nota",
                    type = NotebookColumnType.NUMERIC,
                    weight = 50.0,
                    instrumentKind = NotebookInstrumentKind.PHYSICAL_TEST,
                    scaleKind = NotebookScaleKind.TEN_POINT,
                    countsTowardAverage = true,
                ),
            ),
            rows = listOf(
                NotebookRow(
                    student = Student(id = 1L, firstName = "Ana", lastName = "Lopez"),
                    cells = emptyList(),
                    persistedGrades = listOf(
                        Grade(id = 1L, classId = 1L, studentId = 1L, columnId = "raw", evaluationId = null, value = 180.0),
                        Grade(id = 2L, classId = 1L, studentId = 1L, columnId = "score", evaluationId = null, value = 8.5),
                    ),
                    weightedAverage = null,
                )
            )
        )

        assertEquals(8.5, viewModel.calculateClassAverage(sheet))
    }

    @Test
    fun `average column is recalculated with only the active tab columns`() = runTest {
        val classId = 1L
        val tabs = listOf(
            NotebookTab(id = "TAB_1", title = "Tema 1"),
            NotebookTab(id = "TAB_2", title = "Tema 2"),
        )
        val student = Student(id = 1L, firstName = "Ana", lastName = "Lopez")
        val repository = FakeNotebookRepository(
            snapshot = NotebookSheet(
                classId = classId,
                tabs = tabs,
                columns = listOf(
                    NotebookColumnDefinition(
                        id = "tema_1",
                        title = "Prueba tema 1",
                        type = NotebookColumnType.NUMERIC,
                        tabIds = listOf("TAB_1"),
                        weight = 1.0,
                    ),
                    NotebookColumnDefinition(
                        id = "tema_2",
                        title = "Prueba tema 2",
                        type = NotebookColumnType.NUMERIC,
                        tabIds = listOf("TAB_2"),
                        weight = 1.0,
                    ),
                ),
                rows = listOf(
                    NotebookRow(
                        student = student,
                        cells = emptyList(),
                        weightedAverage = null,
                        persistedGrades = listOf(
                            Grade(id = 1L, classId = classId, studentId = student.id, columnId = "tema_1", evaluationId = null, value = 6.0),
                            Grade(id = 2L, classId = classId, studentId = student.id, columnId = "tema_2", evaluationId = null, value = 9.0),
                        ),
                    )
                ),
            )
        )
        val viewModel = createViewModel(repository)

        viewModel.selectClass(classId)
        advanceUntilIdle()

        var data = viewModel.state.value as NotebookUiState.Data
        assertEquals(6.0, data.sheet.rows.first().weightedAverage)
        assertEquals(listOf("tema_1"), data.sheet.rows.first().averageExplanation?.included?.map { it.columnId })

        viewModel.setSelectedTabId("TAB_2")

        data = viewModel.state.value as NotebookUiState.Data
        assertEquals(9.0, data.sheet.rows.first().weightedAverage)
        assertEquals(listOf("tema_2"), data.sheet.rows.first().averageExplanation?.included?.map { it.columnId })
    }

    @Test
    fun `saveAverageConfiguration updates average settings without saveColumn path`() = runTest {
        val classId = 1L
        val repository = FakeNotebookRepository(
            snapshot = NotebookSheet(
                classId = classId,
                tabs = emptyList(),
                columns = listOf(
                    NotebookColumnDefinition(
                        id = "custom_numeric",
                        title = "Proyecto",
                        type = NotebookColumnType.NUMERIC,
                        evaluationId = null,
                        weight = 10.0,
                        countsTowardAverage = false,
                    )
                ),
                rows = emptyList(),
            )
        )
        val viewModel = createViewModel(repository)

        viewModel.selectClass(classId)
        advanceUntilIdle()
        viewModel.saveAverageConfiguration(
            listOf(
                NotebookAverageColumnConfig(
                    columnId = "custom_numeric",
                    countsTowardAverage = true,
                    weight = 35.0,
                )
            )
        )
        advanceUntilIdle()

        assertEquals(1, repository.savedAverageConfigurations.size)
        assertEquals(emptyList(), repository.savedColumns)
        assertEquals("custom_numeric", repository.savedAverageConfigurations.single().single().columnId)
    }

    @Test
    fun `saveWorkGroup keeps names unique within the same tab`() = runTest {
        val classId = 1L
        val tabs = listOf(NotebookTab(id = "TAB_1", title = "Evaluación"))
        val existingGroup = NotebookWorkGroup(
            id = 1L,
            classId = classId,
            tabId = "TAB_1",
            name = "Grupo 1",
            order = 0,
        )
        val repository = FakeNotebookRepository(
            snapshot = NotebookSheet(
                classId = classId,
                tabs = tabs,
                columns = emptyList(),
                rows = emptyList(),
                workGroups = listOf(existingGroup),
            )
        )
        val viewModel = createViewModel(repository)

        viewModel.selectClass(classId)
        advanceUntilIdle()
        viewModel.saveWorkGroup(name = "Grupo 1")
        advanceUntilIdle()

        assertEquals("Grupo 1 (2)", repository.savedWorkGroups.last().name)
        assertEquals(1, repository.savedWorkGroups.size)
    }

    @Test
    fun `saveWorkGroup auto creates a default tab if none exists`() = runTest {
        val classId = 1L
        val repository = FakeNotebookRepository(
            snapshot = NotebookSheet(
                classId = classId,
                tabs = emptyList(),
                columns = emptyList(),
                rows = emptyList(),
            )
        )
        val viewModel = createViewModel(repository)

        viewModel.selectClass(classId)
        advanceUntilIdle()
        viewModel.saveWorkGroup(name = "Grupo Auto")
        advanceUntilIdle()

        assertTrue(repository.savedTabs.isNotEmpty())
        assertEquals("Evaluación", repository.savedTabs.first().title)

        val savedGroup = repository.savedWorkGroups.single()
        assertEquals("Grupo Auto", savedGroup.name)
        assertEquals(repository.savedTabs.first().id, savedGroup.tabId)
    }

    @Test
    fun `saveWorkGroup honors explicit tabId`() = runTest {
        val classId = 1L
        val tabs = listOf(
            NotebookTab(id = "TAB_1", title = "Eval 1"),
            NotebookTab(id = "TAB_2", title = "Eval 2")
        )
        val repository = FakeNotebookRepository(
            snapshot = NotebookSheet(
                classId = classId,
                tabs = tabs,
                columns = emptyList(),
                rows = emptyList(),
            )
        )
        val viewModel = createViewModel(repository)
        viewModel.selectClass(classId)
        advanceUntilIdle()

        viewModel.saveWorkGroup(name = "Grupo Tab 2", tabId = "TAB_2", learningSituationId = 42L)
        advanceUntilIdle()

        val savedGroup = repository.savedWorkGroups.single()
        assertEquals("Grupo Tab 2", savedGroup.name)
        assertEquals("TAB_2", savedGroup.tabId)
        assertEquals(42L, savedGroup.learningSituationId)
    }

    @Test
    fun `replaceWorkGroups delegates to repository and preserves learningSituationId`() = runTest {
        val classId = 1L
        val tabs = listOf(NotebookTab(id = "TAB_1", title = "Eval 1"))
        val repository = FakeNotebookRepository(
            snapshot = NotebookSheet(
                classId = classId,
                tabs = tabs,
                columns = emptyList(),
                rows = emptyList(),
            )
        )
        val viewModel = createViewModel(repository)
        viewModel.selectClass(classId)
        advanceUntilIdle()

        val batch = listOf(
            com.migestor.shared.repository.NotebookWorkGroupBatchItem(
                name = "Equipo Alpha",
                studentIds = listOf(10L, 20L),
                learningSituationId = 99L
            ),
            com.migestor.shared.repository.NotebookWorkGroupBatchItem(
                name = "Equipo Beta",
                studentIds = listOf(30L),
                learningSituationId = 99L
            )
        )
        viewModel.replaceWorkGroups(tabId = "TAB_1", groups = batch, clearExisting = true)
        advanceUntilIdle()

        assertEquals(2, repository.savedWorkGroups.size)
        assertEquals("Equipo Alpha", repository.savedWorkGroups[0].name)
        assertEquals(99L, repository.savedWorkGroups[0].learningSituationId)
        assertEquals("Equipo Beta", repository.savedWorkGroups[1].name)
        assertEquals(99L, repository.savedWorkGroups[1].learningSituationId)
    }

    @Test
    fun `saveWorkGroup stores groups on the root tab when a child tab is selected`() = runTest {
        val classId = 1L
        val tabs = listOf(
            NotebookTab(id = "ROOT", title = "1ª Evaluación", order = 0),
            NotebookTab(id = "CHILD", title = "Unidad", order = 0, parentTabId = "ROOT"),
        )
        val repository = FakeNotebookRepository(
            snapshot = NotebookSheet(
                classId = classId,
                tabs = tabs,
                columns = emptyList(),
                rows = emptyList(),
            )
        )
        val viewModel = createViewModel(repository)
        viewModel.selectClass(classId)
        advanceUntilIdle()
        viewModel.setSelectedTabId("CHILD")

        viewModel.saveWorkGroup(name = "Equipo A", tabId = "CHILD", learningSituationId = 12L)
        advanceUntilIdle()

        val saved = repository.savedWorkGroups.single()
        assertEquals("ROOT", saved.tabId)
        assertEquals(12L, saved.learningSituationId)
    }

    @Test
    fun `assignStudentsToWorkGroup uses the group's own tab even if another tab is selected`() = runTest {
        val classId = 1L
        val group = NotebookWorkGroup(
            id = 9L,
            classId = classId,
            tabId = "ROOT",
            name = "Equipo A",
        )
        val repository = FakeNotebookRepository(
            snapshot = NotebookSheet(
                classId = classId,
                tabs = listOf(
                    NotebookTab(id = "ROOT", title = "1ª Evaluación"),
                    NotebookTab(id = "CHILD", title = "Unidad", parentTabId = "ROOT"),
                ),
                columns = emptyList(),
                rows = emptyList(),
                workGroups = listOf(group),
            )
        )
        val viewModel = createViewModel(repository)
        viewModel.selectClass(classId)
        advanceUntilIdle()
        viewModel.setSelectedTabId("CHILD")

        viewModel.assignStudentsToWorkGroup(groupId = 9L, studentIds = listOf(101L, 102L), tabId = "CHILD")
        advanceUntilIdle()

        assertEquals(listOf("ROOT" to 9L), repository.assignedWorkGroupCalls.map { it.tabId to it.groupId })
        assertEquals(listOf(101L, 102L), repository.assignedWorkGroupCalls.single().studentIds)
    }

    @Test
    fun `assignStudentsToWorkGroup en rafaga hace una sola recarga y actualiza el estado al instante`() = runTest {
        val classId = 1L
        val group = NotebookWorkGroup(id = 9L, classId = classId, tabId = "ROOT", name = "Equipo A")
        val repository = FakeNotebookRepository(
            snapshot = NotebookSheet(
                classId = classId,
                tabs = listOf(NotebookTab(id = "ROOT", title = "1ª Evaluación")),
                columns = emptyList(),
                rows = emptyList(),
                workGroups = listOf(group),
            )
        )
        val viewModel = createViewModel(
            repository,
            scope = CoroutineScope(SupervisorJob() + StandardTestDispatcher(testScheduler)),
        )
        viewModel.selectClass(classId)
        advanceUntilIdle()
        val loadsBefore = repository.loadNotebookSnapshotCount

        (101L..110L).forEach { studentId ->
            viewModel.assignStudentsToWorkGroup(groupId = 9L, studentIds = listOf(studentId), tabId = "ROOT")
        }
        val optimistic = (viewModel.state.value as NotebookUiState.Data).workGroupMembers
        assertEquals(10, optimistic.count { it.groupId == 9L })

        advanceUntilIdle()

        assertEquals(10, repository.assignedWorkGroupCalls.size)
        assertEquals(1, repository.loadNotebookSnapshotCount - loadsBefore)
    }

    @Test
    fun `deleteColumn by evaluation id deletes custom column id when found`() = runTest {
        val classId = 1L
        val evaluationId = 123L
        val customColumnId = "examen_1_1720000000000_2"
        val repository = FakeNotebookRepository(
            snapshot = NotebookSheet(
                classId = classId,
                tabs = emptyList(),
                columns = listOf(
                    NotebookColumnDefinition(
                        id = customColumnId,
                        title = "Examen",
                        type = NotebookColumnType.NUMERIC,
                        evaluationId = evaluationId,
                    )
                ),
                rows = emptyList(),
            )
        )
        val viewModel = createViewModel(repository)
        viewModel.selectClass(classId)
        advanceUntilIdle()

        viewModel.deleteColumn(evaluationId)
        advanceUntilIdle()

        assertEquals(listOf(customColumnId), repository.deletedColumnIds)
        assertEquals(emptyList(), repository.deletedEvaluationIds)
    }

    @Test
    fun `deleteColumn by evaluation id falls back to eval prefix when no custom column matches`() = runTest {
        val classId = 1L
        val evaluationId = 123L
        val repository = FakeNotebookRepository(
            snapshot = NotebookSheet(
                classId = classId,
                tabs = emptyList(),
                columns = emptyList(),
                rows = emptyList(),
            )
        )
        val viewModel = createViewModel(repository)
        viewModel.selectClass(classId)
        advanceUntilIdle()

        viewModel.deleteColumn(evaluationId)
        advanceUntilIdle()

        assertEquals(listOf("eval_123"), repository.deletedColumnIds)
        assertEquals(listOf(123L), repository.deletedEvaluationIds)
    }

    @Test
    fun `inline numeric save updates local state without reloading the full notebook`() = runTest {
        val classId = 1L
        val student = Student(id = 1L, firstName = "Ana", lastName = "Lopez")
        val column = NotebookColumnDefinition(
            id = "custom_numeric",
            title = "Proyecto",
            type = NotebookColumnType.NUMERIC,
        )
        val repository = FakeNotebookRepository(
            snapshot = NotebookSheet(
                classId = classId,
                tabs = emptyList(),
                columns = listOf(column),
                rows = listOf(
                    NotebookRow(
                        student = student,
                        cells = emptyList(),
                        weightedAverage = null,
                        persistedGrades = listOf(
                            Grade(
                                id = 1L,
                                classId = classId,
                                studentId = student.id,
                                columnId = column.id,
                                evaluationId = null,
                                value = 5.0,
                            )
                        ),
                    )
                ),
            )
        )
        val scope = CoroutineScope(SupervisorJob() + StandardTestDispatcher(testScheduler))
        val viewModel = createViewModel(repository, scope = scope)
        try {
            viewModel.selectClass(classId)
            advanceUntilIdle()
            assertEquals(1, repository.loadNotebookSnapshotCount)

            viewModel.saveColumnGrade(student.id, column, "8,5")
            advanceUntilIdle()
            advanceTimeBy(500)
            advanceUntilIdle()

            val data = viewModel.state.value as NotebookUiState.Data
            val grade = data.sheet.rows.single().persistedGrades.single { it.columnId == column.id }
            assertEquals(8.5, grade.value)
            assertEquals(1, repository.loadNotebookSnapshotCount)
            assertEquals(1, repository.saveGradeCalls.size)
        } finally {
            scope.cancel()
        }
    }

    @Test
    fun `texto no numerico no deja borrador ni guarda en columna numerica`() = runTest {
        val classId = 1L
        val student = Student(id = 1L, firstName = "Ana", lastName = "Lopez")
        val column = NotebookColumnDefinition(
            id = "custom_numeric",
            title = "Proyecto",
            type = NotebookColumnType.NUMERIC,
        )
        val repository = FakeNotebookRepository(
            snapshot = NotebookSheet(
                classId = classId,
                tabs = emptyList(),
                columns = listOf(column),
                rows = listOf(NotebookRow(student = student, cells = emptyList(), weightedAverage = null)),
            )
        )
        val scope = CoroutineScope(SupervisorJob() + StandardTestDispatcher(testScheduler))
        val viewModel = createViewModel(repository, scope = scope)
        try {
            viewModel.selectClass(classId)
            advanceUntilIdle()

            viewModel.saveColumnGrade(student.id, column, "8,5a")
            advanceUntilIdle()
            advanceTimeBy(500)
            advanceUntilIdle()

            val data = viewModel.state.value as NotebookUiState.Data
            assertEquals(null, data.numericDrafts[student.id to column.id])
            assertEquals(0, repository.saveGradeCalls.size)

            viewModel.saveColumnGrade(student.id, column, "8.5")
            advanceUntilIdle()
            assertEquals(8.5, repository.saveGradeCalls.single().value)
        } finally {
            scope.cancel()
        }
    }

    @Test
    fun `isValidNotebookNumericInput acepta numeros vacio y tiempos`() {
        assertEquals(true, isValidNotebookNumericInput(null, "8,5"))
        assertEquals(true, isValidNotebookNumericInput(null, "8.5"))
        assertEquals(true, isValidNotebookNumericInput(null, ""))
        assertEquals(true, isValidNotebookNumericInput(null, "  "))
        assertEquals(false, isValidNotebookNumericInput(null, "8,5a"))
        assertEquals(false, isValidNotebookNumericInput(null, "1:25"))
        assertEquals(true, isValidNotebookNumericInput(NotebookCellInputKind.TIME, "1:25"))
        assertEquals(false, isValidNotebookNumericInput(NotebookCellInputKind.TIME, "1:2x"))
    }

    @Test
    fun `inline save failure is visible and remains dirty until a later save succeeds`() = runTest {
        val classId = 1L
        val student = Student(id = 1L, firstName = "Ana", lastName = "Lopez")
        val column = NotebookColumnDefinition(
            id = "custom_numeric",
            title = "Proyecto",
            type = NotebookColumnType.NUMERIC,
        )
        val repository = FakeNotebookRepository(
            snapshot = NotebookSheet(
                classId = classId,
                tabs = emptyList(),
                columns = listOf(column),
                rows = listOf(NotebookRow(student = student, cells = emptyList(), weightedAverage = null)),
            )
        )
        val scope = CoroutineScope(SupervisorJob() + StandardTestDispatcher(testScheduler))
        val viewModel = createViewModel(repository, scope = scope)
        try {
            viewModel.selectClass(classId)
            advanceUntilIdle()

            repository.saveErrorMessage = "Persistencia no disponible"
            viewModel.saveColumnGrade(student.id, column, "8,5")
            advanceUntilIdle()

            assertEquals(NotebookViewModelSaveState.Failed, viewModel.notebookSaveState.value.state)
            assertTrue(viewModel.notebookSaveState.value.isDirty)
            assertFalse(viewModel.notebookSaveState.value.isSaving)
            assertFalse(viewModel.notebookSaveState.value.isSaved)

            repository.saveErrorMessage = null
            viewModel.saveColumnGrade(student.id, column, "9")
            advanceUntilIdle()

            assertEquals(NotebookViewModelSaveState.Saved, viewModel.notebookSaveState.value.state)
            assertFalse(viewModel.notebookSaveState.value.isDirty)
        } finally {
            scope.cancel()
        }
    }

    @Test
    fun `retrying full notebook save after failure clears the error and dirty state`() = runTest {
        val classId = 1L
        val student = Student(id = 1L, firstName = "Ana", lastName = "Lopez")
        val column = NotebookColumnDefinition(
            id = "custom_numeric",
            title = "Proyecto",
            type = NotebookColumnType.NUMERIC,
        )
        val repository = FakeNotebookRepository(
            snapshot = NotebookSheet(
                classId = classId,
                tabs = emptyList(),
                columns = listOf(column),
                rows = listOf(NotebookRow(student = student, cells = emptyList(), weightedAverage = null)),
            )
        )
        val scope = CoroutineScope(SupervisorJob() + StandardTestDispatcher(testScheduler))
        val viewModel = createViewModel(repository, scope = scope)
        try {
            viewModel.selectClass(classId)
            advanceUntilIdle()
            viewModel.updateDraft(student.id, column.id, NotebookColumnType.NUMERIC, "8,5")

            repository.saveErrorMessage = "Persistencia no disponible"
            assertFalse(viewModel.saveCurrentNotebook())
            advanceUntilIdle()
            assertEquals(NotebookViewModelSaveState.Failed, viewModel.notebookSaveState.value.state)
            assertTrue(viewModel.notebookSaveState.value.isDirty)

            repository.saveErrorMessage = null
            assertTrue(viewModel.saveCurrentNotebook())
            advanceUntilIdle()

            assertEquals(NotebookViewModelSaveState.Saved, viewModel.notebookSaveState.value.state)
            assertFalse(viewModel.notebookSaveState.value.isDirty)
            assertEquals(1, repository.saveGradeCalls.size)
            assertEquals(8.5, repository.saveGradeCalls.single().value)
        } finally {
            scope.cancel()
        }
    }

    @Test
    fun `saveCurrentNotebook does not overwrite a grade when the draft fails to parse`() = runTest {
        // Regresion: saveCurrentNotebook llamaba a saveGrade con
        // draft.replace(",", ".").toDoubleOrNull() sin el guard que si tiene
        // internalSaveGrade; un draft no vacio que no parsea ("7,,5") se
        // convertia en null y pisaba la nota ya guardada en BD con un valor vacio.
        val classId = 1L
        val student = Student(id = 1L, firstName = "Ana", lastName = "Lopez")
        val column = NotebookColumnDefinition(
            id = "custom_numeric",
            title = "Proyecto",
            type = NotebookColumnType.NUMERIC,
        )
        val repository = FakeNotebookRepository(
            snapshot = NotebookSheet(
                classId = classId,
                tabs = emptyList(),
                columns = listOf(column),
                rows = listOf(
                    NotebookRow(
                        student = student,
                        cells = emptyList(),
                        weightedAverage = null,
                        persistedGrades = listOf(
                            Grade(
                                id = 1L,
                                classId = classId,
                                studentId = student.id,
                                columnId = column.id,
                                evaluationId = null,
                                value = 7.5,
                            )
                        ),
                    )
                ),
            )
        )
        val scope = CoroutineScope(SupervisorJob() + StandardTestDispatcher(testScheduler))
        val viewModel = createViewModel(repository, scope = scope)
        try {
            viewModel.selectClass(classId)
            advanceUntilIdle()

            viewModel.updateDraft(student.id, column.id, NotebookColumnType.NUMERIC, "7,,5")

            val saved = viewModel.saveCurrentNotebook()
            advanceUntilIdle()

            assertEquals(true, saved)
            assertEquals(0, repository.saveGradeCalls.size, "No debe llamar a saveGrade con un draft no parseable")
        } finally {
            scope.cancel()
        }
    }

    @Test
    fun `direct evaluation grade save updates local state without observer reload`() = runTest {
        val classId = 1L
        val evaluationId = 9L
        val student = Student(id = 1L, firstName = "Ana", lastName = "Lopez")
        val column = NotebookColumnDefinition(
            id = "eval_$evaluationId",
            title = "Examen",
            type = NotebookColumnType.NUMERIC,
            evaluationId = evaluationId,
        )
        val repository = FakeNotebookRepository(
            snapshot = NotebookSheet(
                classId = classId,
                tabs = emptyList(),
                columns = listOf(column),
                rows = listOf(
                    NotebookRow(
                        student = student,
                        cells = listOf(NotebookCell(evaluationId = evaluationId, value = 5.0)),
                        weightedAverage = null,
                    )
                ),
            )
        )
        val scope = CoroutineScope(SupervisorJob() + StandardTestDispatcher(testScheduler))
        val viewModel = createViewModel(repository, scope = scope)
        try {
            viewModel.selectClass(classId)
            advanceUntilIdle()

            viewModel.saveGrade(student.id, evaluationId, 7.5)
            advanceUntilIdle()
            advanceTimeBy(500)
            advanceUntilIdle()

            val data = viewModel.state.value as NotebookUiState.Data
            val cell = data.sheet.rows.single().cells.single { it.evaluationId == evaluationId }
            assertEquals(7.5, cell.value)
            assertEquals(1, repository.loadNotebookSnapshotCount)
            assertEquals(1, repository.saveGradeCalls.size)
        } finally {
            scope.cancel()
        }
    }

    @Test
    fun `inline text save reconciles persisted cell locally`() = runTest {
        val classId = 1L
        val student = Student(id = 1L, firstName = "Ana", lastName = "Lopez")
        val column = NotebookColumnDefinition(
            id = "notes",
            title = "Observaciones",
            type = NotebookColumnType.TEXT,
        )
        val repository = FakeNotebookRepository(
            snapshot = NotebookSheet(
                classId = classId,
                tabs = emptyList(),
                columns = listOf(column),
                rows = listOf(
                    NotebookRow(
                        student = student,
                        cells = emptyList(),
                        weightedAverage = null,
                        persistedCells = listOf(
                            PersistedNotebookCell(
                                classId = classId,
                                studentId = student.id,
                                columnId = column.id,
                                textValue = "Anterior",
                                displayValue = "Anterior",
                            )
                        ),
                    )
                ),
            )
        )
        val scope = CoroutineScope(SupervisorJob() + StandardTestDispatcher(testScheduler))
        val viewModel = createViewModel(repository, scope = scope)
        try {
            viewModel.selectClass(classId)
            advanceUntilIdle()
            viewModel.saveColumnGrade(student.id, column, "Mejora")
            advanceUntilIdle()

            val data = viewModel.state.value as NotebookUiState.Data
            val cell = data.sheet.rows.single().persistedCells.single { it.columnId == column.id }
            assertEquals("Mejora", cell.textValue)
            assertEquals("Mejora", cell.displayValue)
            assertEquals(1, repository.savedCellCalls.size)
            assertEquals(1, repository.loadNotebookSnapshotCount)
        } finally {
            scope.cancel()
        }
    }

    @Test
    fun `a slower stale reload does not clobber the state written by a faster newer reload`() = runTest {
        // Reproduce la carrera real que dejaba el Checklist "congelado" en el Cuaderno: tras
        // guardar un instrumento estructurado, `refreshCurrentNotebook` (Swift) y el bus de
        // refresco de Kotlin disparan dos `selectClass(force = true)` casi simultáneos, sin
        // cancelarse entre sí. Si la carga más VIEJA en lanzarse tarda más en responder que la
        // más NUEVA, antes de este fix la vieja ganaba igualmente por terminar la última — este
        // test fuerza justo ese orden (vieja lenta, nueva rápida) con retrasos controlados por
        // tiempo virtual y comprueba que el estado final es el de la carga más reciente.
        val classId = 1L
        val column = NotebookColumnDefinition(
            id = "checklist_col",
            title = "Checklist",
            type = NotebookColumnType.TEXT,
        )
        val student = Student(id = 10L, firstName = "Ada", lastName = "Lovelace")

        fun sheetWithDisplayValue(displayValue: String) = NotebookSheet(
            classId = classId,
            tabs = listOf(NotebookTab(id = "TAB_1", title = "Evaluación")),
            columns = listOf(column),
            rows = listOf(
                NotebookRow(
                    student = student,
                    cells = emptyList(),
                    weightedAverage = null,
                    persistedCells = listOf(
                        PersistedNotebookCell(
                            classId = classId,
                            studentId = student.id,
                            columnId = column.id,
                            displayValue = displayValue,
                        )
                    ),
                )
            ),
        )

        val initialSheet = sheetWithDisplayValue("Pendiente")
        val staleSheet = sheetWithDisplayValue("3/7")
        val freshSheet = sheetWithDisplayValue("5/7")

        val repository = FakeNotebookRepository(
            snapshot = initialSheet,
            // 1ª llamada: carga inicial de selectClass(classId). 2ª: la recarga "vieja" (lenta,
            // 500ms virtuales). 3ª: la recarga "nueva" (rápida, 50ms virtuales), lanzada después
            // de la vieja pero que debe terminar antes y ganar.
            snapshotQueue = mutableListOf(initialSheet, staleSheet, freshSheet),
            delayQueueMs = mutableListOf(0L, 500L, 50L),
        )
        val dispatcher = StandardTestDispatcher(testScheduler)
        val scope = CoroutineScope(SupervisorJob() + dispatcher)
        val viewModel = createViewModel(repository, scope = scope)

        try {
            viewModel.selectClass(classId)
            advanceUntilIdle()

            viewModel.selectClass(classId, force = true) // vieja: arranca ya, tardará 500ms
            advanceTimeBy(10) // deja que arranque sin terminar
            viewModel.selectClass(classId, force = true) // nueva: arranca después, tardará 50ms
            advanceUntilIdle()

            val finalState = viewModel.state.value
            check(finalState is NotebookUiState.Data) { "Se esperaba NotebookUiState.Data, fue $finalState" }
            val finalCell = finalState.sheet.rows.single().persistedCells.first { it.columnId == column.id }
            assertEquals("5/7", finalCell.displayValue)
        } finally {
            scope.cancel()
        }
    }

    @Test
    fun `varias recargas forzadas seguidas cancelan las anteriores y dejan solo la mas reciente`() = runTest {
        val classId = 1L
        val column = NotebookColumnDefinition(id = "col_texto", title = "Texto", type = NotebookColumnType.TEXT)
        val student = Student(id = 10L, firstName = "Ada", lastName = "Lovelace")
        fun sheet(displayValue: String) = NotebookSheet(
            classId = classId,
            tabs = emptyList(),
            columns = listOf(column),
            rows = listOf(
                NotebookRow(
                    student = student,
                    cells = emptyList(),
                    weightedAverage = null,
                    persistedCells = listOf(
                        PersistedNotebookCell(classId = classId, studentId = student.id, columnId = column.id, displayValue = displayValue)
                    ),
                )
            ),
        )
        val repository = FakeNotebookRepository(
            snapshot = sheet("inicial"),
            snapshotQueue = mutableListOf(sheet("inicial"), sheet("r1"), sheet("r2"), sheet("r3")),
            delayQueueMs = mutableListOf(0L, 100L, 100L, 100L),
        )
        val scope = CoroutineScope(SupervisorJob() + StandardTestDispatcher(testScheduler))
        val viewModel = createViewModel(repository, scope = scope)
        try {
            viewModel.selectClass(classId)
            advanceUntilIdle()
            val completedBefore = repository.completedLoadNotebookSnapshotCount

            viewModel.selectClass(classId, force = true)
            advanceTimeBy(10)
            viewModel.selectClass(classId, force = true)
            advanceTimeBy(10)
            viewModel.selectClass(classId, force = true)
            advanceUntilIdle()

            assertEquals(1, repository.completedLoadNotebookSnapshotCount - completedBefore, "Solo debe terminar la última carga")
            val finalState = viewModel.state.value
            check(finalState is NotebookUiState.Data) { "Una carga cancelada no debe acabar en error: $finalState" }
            assertEquals("r3", finalState.sheet.rows.single().persistedCells.single().displayValue)
        } finally {
            scope.cancel()
        }
    }

    @Test
    fun `con la recarga reactiva en pausa no se recarga y al reanudar hay una sola recarga`() = runTest {
        val classId = 1L
        val column = NotebookColumnDefinition(id = "col_texto", title = "Texto", type = NotebookColumnType.TEXT)
        val student = Student(id = 10L, firstName = "Ada", lastName = "Lovelace")
        fun sheet(displayValue: String) = NotebookSheet(
            classId = classId,
            tabs = emptyList(),
            columns = listOf(column),
            rows = listOf(
                NotebookRow(
                    student = student,
                    cells = emptyList(),
                    weightedAverage = null,
                    persistedCells = listOf(
                        PersistedNotebookCell(classId = classId, studentId = student.id, columnId = column.id, displayValue = displayValue)
                    ),
                )
            ),
        )
        val repository = FakeNotebookRepository(
            snapshot = sheet("nuevo"),
            snapshotQueue = mutableListOf(sheet("inicial")),
        )
        val scope = CoroutineScope(SupervisorJob() + StandardTestDispatcher(testScheduler))
        val viewModel = createViewModel(repository, scope = scope)
        try {
            viewModel.selectClass(classId)
            advanceUntilIdle()
            assertEquals(1, repository.loadNotebookSnapshotCount)

            viewModel.setReactiveReloadPaused(true)
            assertTrue(viewModel.isReactiveReloadPaused)

            // Dos cambios de notas (p. ej. autoguardados de la hoja masiva) y un aviso del bus.
            repository.emitExternalGradeChange(7.0)
            advanceTimeBy(500)
            advanceUntilIdle()
            repository.emitExternalGradeChange(8.0)
            advanceTimeBy(500)
            advanceUntilIdle()
            com.migestor.shared.util.NotebookRefreshBus.emitRefresh()
            advanceUntilIdle()
            assertEquals(1, repository.loadNotebookSnapshotCount, "En pausa no debe recargar")
            assertEquals(
                "inicial",
                (viewModel.state.value as NotebookUiState.Data).sheet.rows.single().persistedCells.single().displayValue,
            )

            viewModel.setReactiveReloadPaused(false)
            advanceTimeBy(500)
            advanceUntilIdle()
            assertFalse(viewModel.isReactiveReloadPaused)
            assertEquals(2, repository.loadNotebookSnapshotCount, "Al reanudar debe haber exactamente una recarga")
            assertEquals(
                "nuevo",
                (viewModel.state.value as NotebookUiState.Data).sheet.rows.single().persistedCells.single().displayValue,
            )

            // Reanudar otra vez no recarga de nuevo.
            viewModel.setReactiveReloadPaused(false)
            advanceUntilIdle()
            assertEquals(2, repository.loadNotebookSnapshotCount)
        } finally {
            scope.cancel()
        }
    }

    @Test
    fun `reanudar sin cambios durante la pausa no recarga`() = runTest {
        val repository = FakeNotebookRepository(snapshot = emptyNotebookSheet())
        val scope = CoroutineScope(SupervisorJob() + StandardTestDispatcher(testScheduler))
        val viewModel = createViewModel(repository, scope = scope)
        try {
            viewModel.selectClass(1L)
            advanceUntilIdle()
            viewModel.setReactiveReloadPaused(true)
            advanceTimeBy(500)
            advanceUntilIdle()
            viewModel.setReactiveReloadPaused(false)
            advanceUntilIdle()
            assertEquals(1, repository.loadNotebookSnapshotCount)
        } finally {
            scope.cancel()
        }
    }

    @Test
    fun `cambiar de clase resetea la pausa de recarga reactiva`() = runTest {
        val repository = FakeNotebookRepository(snapshot = emptyNotebookSheet())
        val scope = CoroutineScope(SupervisorJob() + StandardTestDispatcher(testScheduler))
        val viewModel = createViewModel(repository, scope = scope)
        try {
            viewModel.selectClass(1L)
            advanceUntilIdle()
            viewModel.setReactiveReloadPaused(true)
            repository.emitExternalGradeChange(6.0)
            advanceTimeBy(500)
            advanceUntilIdle()
            assertEquals(1, repository.loadNotebookSnapshotCount)

            viewModel.selectClass(2L)
            advanceUntilIdle()
            assertFalse(viewModel.isReactiveReloadPaused, "Un cambio de clase debe quitar la pausa")
            assertEquals(2, repository.loadNotebookSnapshotCount)

            // Lo pendiente era de la clase anterior: reanudar no provoca otra recarga.
            viewModel.setReactiveReloadPaused(false)
            advanceUntilIdle()
            assertEquals(2, repository.loadNotebookSnapshotCount)

            // Y la recarga reactiva vuelve a funcionar en la clase nueva.
            repository.emitExternalGradeChange(9.0)
            advanceTimeBy(500)
            advanceUntilIdle()
            assertEquals(3, repository.loadNotebookSnapshotCount)
        } finally {
            scope.cancel()
        }
    }

    @Test
    fun `calculated column clears its draft when the formula can no longer be evaluated`() = runTest {
        // Regresion: si la formula fallaba (variable ausente, p. ej. tras borrar la nota
        // que referenciaba), `getOrNull() ?: return@forEach` dejaba el draft calculado
        // anterior intacto -la celda y la media seguian mostrando el valor caduco en vez
        // de vaciarse cuando ya no se podia recalcular. Se reproduce con dos snapshots de
        // BD (antes/despues de borrar la nota base) en vez de updateDraft: el
        // recalculo optimista de updateDraft usa el sheet en memoria justo antes de su
        // propio upsertLocalGrade y no ejercita este camino (un detalle no relacionado
        // con este bug); un reload real desde BD si lo hace.
        val classId = 1L
        val student = Student(id = 1L, firstName = "Ana", lastName = "Lopez")
        val sourceColumn = NotebookColumnDefinition(id = "nota_base", title = "Nota base", type = NotebookColumnType.NUMERIC)
        val calcColumn = NotebookColumnDefinition(id = "calc_col", title = "Calculada", type = NotebookColumnType.CALCULATED, formula = "[nota_base]*2")

        val initialSnapshot = NotebookSheet(
            classId = classId,
            tabs = emptyList(),
            columns = listOf(sourceColumn, calcColumn),
            rows = listOf(
                NotebookRow(
                    student = student,
                    cells = emptyList(),
                    weightedAverage = null,
                    persistedGrades = listOf(
                        Grade(id = 1L, classId = classId, studentId = student.id, columnId = "nota_base", evaluationId = null, value = 5.0),
                    ),
                )
            ),
        )
        // Tras borrar la nota base: sin grade para "nota_base", pero con el ultimo valor
        // calculado (10.0) todavia persistido para "calc_col" -asi quedaba antes de este
        // fix: el reload dejaba ese valor caduco intacto porque la formula ya no podia
        // resolver [nota_base].
        val afterDeleteSnapshot = NotebookSheet(
            classId = classId,
            tabs = emptyList(),
            columns = listOf(sourceColumn, calcColumn),
            rows = listOf(
                NotebookRow(
                    student = student,
                    cells = emptyList(),
                    weightedAverage = null,
                    persistedGrades = listOf(
                        Grade(id = 2L, classId = classId, studentId = student.id, columnId = "calc_col", evaluationId = null, value = 10.0),
                    ),
                )
            ),
        )

        val repository = FakeNotebookRepository(
            snapshot = initialSnapshot,
            snapshotQueue = mutableListOf(initialSnapshot, afterDeleteSnapshot),
            delayQueueMs = mutableListOf(0L, 0L),
        )
        val scope = CoroutineScope(SupervisorJob() + StandardTestDispatcher(testScheduler))
        val viewModel = createViewModel(repository, scope = scope)
        try {
            viewModel.selectClass(classId)
            advanceUntilIdle()

            val dataBefore = viewModel.state.value as NotebookUiState.Data
            assertEquals("10.0", dataBefore.numericDrafts[student.id to "calc_col"])

            viewModel.selectClass(classId, force = true)
            advanceUntilIdle()

            val dataAfter = viewModel.state.value as NotebookUiState.Data
            assertEquals(
                null,
                dataAfter.numericDrafts[student.id to "calc_col"],
                "El draft calculado debe vaciarse, no quedarse con el valor caduco (10.0)"
            )
            assertEquals(
                null,
                dataAfter.sheet.rows.first().weightedAverage,
                "La media tampoco debe conservar la nota persistida caduca de la columna calculada"
            )
        } finally {
            scope.cancel()
        }
    }

    @Test
    fun `live edit and clear on source column updates calculated column and weighted average`() = runTest {
        val classId = 1L
        val student = Student(id = 1L, firstName = "Ana", lastName = "Lopez")
        val colA = NotebookColumnDefinition(
            id = "col_a",
            title = "Parte A",
            type = NotebookColumnType.NUMERIC,
            countsTowardAverage = false,
        )
        val colB = NotebookColumnDefinition(
            id = "col_b",
            title = "Parte B",
            type = NotebookColumnType.NUMERIC,
            countsTowardAverage = false,
        )
        val calcCol = NotebookColumnDefinition(
            id = "calc_final",
            title = "Final",
            type = NotebookColumnType.CALCULATED,
            formula = "([col_a] + [col_b]) / 2",
            weight = 1.0,
            countsTowardAverage = true,
        )
        val snapshot = NotebookSheet(
            classId = classId,
            tabs = emptyList(),
            columns = listOf(colA, colB, calcCol),
            rows = listOf(
                NotebookRow(
                    student = student,
                    cells = emptyList(),
                    weightedAverage = null,
                    persistedGrades = listOf(
                        Grade(id = 1L, classId = classId, studentId = student.id, columnId = "col_a", evaluationId = null, value = 8.0),
                        Grade(id = 2L, classId = classId, studentId = student.id, columnId = "col_b", evaluationId = null, value = 6.0),
                    ),
                )
            ),
        )
        val scope = CoroutineScope(SupervisorJob() + StandardTestDispatcher(testScheduler))
        val viewModel = createViewModel(FakeNotebookRepository(snapshot), scope = scope)
        try {
            viewModel.selectClass(classId)
            advanceUntilIdle()

            val initial = viewModel.state.value as NotebookUiState.Data
            assertEquals("7.0", initial.numericDrafts[student.id to "calc_final"])
            assertEquals(7.0, initial.sheet.rows.first().weightedAverage)

            viewModel.updateDraft(student.id, "col_b", NotebookColumnType.NUMERIC, "10")
            val afterEdit = viewModel.state.value as NotebookUiState.Data
            assertEquals("9.0", afterEdit.numericDrafts[student.id to "calc_final"])
            assertEquals(9.0, afterEdit.sheet.rows.first().weightedAverage)

            viewModel.updateDraft(student.id, "col_b", NotebookColumnType.NUMERIC, "")
            val afterClear = viewModel.state.value as NotebookUiState.Data
            assertEquals(null, afterClear.numericDrafts[student.id to "calc_final"])
            assertEquals(null, afterClear.sheet.rows.first().weightedAverage)
        } finally {
            scope.cancel()
        }
    }

    @Test
    fun `rubric evaluation event updates dependent calculated column and weighted average live`() = runTest {
        val classId = 1L
        val student = Student(id = 1L, firstName = "Ana", lastName = "Lopez")
        val rubricCol = NotebookColumnDefinition(
            id = "rubric_1",
            title = "Rúbrica",
            type = NotebookColumnType.RUBRIC,
            evaluationId = 10L,
            rubricId = 5L,
            countsTowardAverage = false,
        )
        val examCol = NotebookColumnDefinition(
            id = "exam_1",
            title = "Examen",
            type = NotebookColumnType.NUMERIC,
            countsTowardAverage = false,
        )
        val calcCol = NotebookColumnDefinition(
            id = "calc_mix",
            title = "Mixta",
            type = NotebookColumnType.CALCULATED,
            formula = "[rubric_1] * 0.5 + [exam_1] * 0.5",
            weight = 1.0,
            countsTowardAverage = true,
        )
        val snapshot = NotebookSheet(
            classId = classId,
            tabs = emptyList(),
            columns = listOf(rubricCol, examCol, calcCol),
            rows = listOf(
                NotebookRow(
                    student = student,
                    cells = listOf(NotebookCell(evaluationId = 10L, value = 6.0)),
                    weightedAverage = null,
                    persistedGrades = listOf(
                        Grade(id = 1L, classId = classId, studentId = student.id, columnId = "exam_1", evaluationId = null, value = 8.0),
                    ),
                )
            ),
        )
        val scope = CoroutineScope(SupervisorJob() + StandardTestDispatcher(testScheduler))
        val viewModel = createViewModel(FakeNotebookRepository(snapshot), scope = scope)
        try {
            viewModel.selectClass(classId)
            advanceUntilIdle()

            val before = viewModel.state.value as NotebookUiState.Data
            assertEquals("7.0", before.numericDrafts[student.id to "calc_mix"])
            assertEquals(7.0, before.sheet.rows.first().weightedAverage)

            RubricEvaluationBus.emit(
                RubricEvaluationSavedEvent(
                    studentId = student.id,
                    rubricId = 5L,
                    selectedLevels = emptyMap(),
                    score = 10.0,
                    columnId = "rubric_1",
                )
            )
            advanceUntilIdle()

            val after = viewModel.state.value as NotebookUiState.Data
            assertEquals("9.0", after.numericDrafts[student.id to "calc_mix"])
            assertEquals(9.0, after.sheet.rows.first().weightedAverage)
        } finally {
            scope.cancel()
        }
    }

    @Test
    fun `saveColumns persists multiple columns with a single reconciliation reload`() = runTest {
        val classId = 1L
        val col1 = NotebookColumnDefinition(id = "col_1", title = "C1", type = NotebookColumnType.NUMERIC, order = 0, isHidden = true, visibility = NotebookColumnVisibility.HIDDEN)
        val col2 = NotebookColumnDefinition(id = "col_2", title = "C2", type = NotebookColumnType.NUMERIC, order = 1, isHidden = true, visibility = NotebookColumnVisibility.HIDDEN)
        val col3 = NotebookColumnDefinition(id = "col_3", title = "C3", type = NotebookColumnType.NUMERIC, order = 2, isHidden = true, visibility = NotebookColumnVisibility.HIDDEN)
        val initialSnapshot = NotebookSheet(
            classId = classId,
            tabs = emptyList(),
            columns = listOf(col1, col2, col3),
            rows = emptyList(),
        )
        val repository = FakeNotebookRepository(initialSnapshot)
        val scope = CoroutineScope(SupervisorJob() + StandardTestDispatcher(testScheduler))
        val viewModel = createViewModel(repository, scope = scope)
        try {
            viewModel.selectClass(classId)
            advanceUntilIdle()
            val loadsAfterInit = repository.loadNotebookSnapshotCount

            val updated = listOf(
                col1.copy(isHidden = false, visibility = NotebookColumnVisibility.VISIBLE, order = 2),
                col2.copy(isHidden = false, visibility = NotebookColumnVisibility.VISIBLE, order = 0),
                col3.copy(isHidden = false, visibility = NotebookColumnVisibility.VISIBLE, order = 1),
            )
            viewModel.saveColumns(updated)
            advanceUntilIdle()

            assertEquals(3, repository.savedColumns.size)
            assertEquals(
                loadsAfterInit + 1,
                repository.loadNotebookSnapshotCount,
                "saveColumns debe disparar una única recarga de reconciliación para todo el lote"
            )
            assertEquals(listOf("col_1", "col_2", "col_3"), repository.savedColumns.map { it.id })
        } finally {
            scope.cancel()
        }
    }

    private fun createViewModel(
        repository: FakeNotebookRepository,
        scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined),
    ): NotebookViewModel {
        return NotebookViewModel(
            notebookRepository = repository,
            evaluationsRepository = FakeEvaluationsRepository(),
            rubricsRepository = FakeRubricsRepository(),
            scope = scope,
        )
    }

    private fun emptyNotebookSheet(): NotebookSheet =
        NotebookSheet(classId = 1L, tabs = emptyList(), columns = emptyList(), rows = emptyList())
}

private class FakeNotebookRepository(
    private val snapshot: NotebookSheet,
    // Permiten reproducir en test la carrera real entre recargas concurrentes de
    // `NotebookViewModel.selectClass`/`startObservingData`: cada llamada a `loadNotebookSnapshot`
    // consume el siguiente retraso/snapshot de la cola en vez de devolver siempre el mismo valor
    // al instante, para poder forzar que una carga "vieja" tarde más que una "nueva".
    private val snapshotQueue: MutableList<NotebookSheet>? = null,
    private val delayQueueMs: MutableList<Long>? = null,
) : NotebookRepository {
    private val studentChanges = MutableStateFlow<List<Student>>(emptyList())
    private val gradeChanges = MutableStateFlow<List<Grade>>(emptyList())

    val savedColumns = mutableListOf<NotebookColumnDefinition>()
    val savedAverageConfigurations = mutableListOf<List<NotebookAverageColumnConfig>>()
    val savedWorkGroups = mutableListOf<NotebookWorkGroup>()
    val upsertGradeCalls = mutableListOf<UpsertGradeCall>()
    val saveGradeCalls = mutableListOf<SaveGradeCall>()
    val savedCellCalls = mutableListOf<SaveCellCall>()
    val savedTabs = mutableListOf<NotebookTab>()
    var loadNotebookSnapshotCount = 0
    var saveErrorMessage: String? = null

    val deletedColumnIds = mutableListOf<String>()
    val deletedEvaluationIds = mutableListOf<Long>()

    override suspend fun loadNotebookSnapshot(classId: Long): NotebookSheet {
        loadNotebookSnapshotCount += 1
        // Se capturan retraso Y snapshot juntos, de forma síncrona, en el momento de la
        // LLAMADA (antes de suspender en el delay). Si se leyeran por separado (retraso ahora,
        // snapshot tras el delay), el orden de FINALIZACIÓN decidiría qué snapshot recibe cada
        // llamada en vez del orden de LANZAMIENTO, invalidando el propósito del test de carrera.
        val delayMs = delayQueueMs?.removeFirstOrNull()
        val nextSnapshot = snapshotQueue?.removeFirstOrNull() ?: snapshot
        if (delayMs != null && delayMs > 0) {
            kotlinx.coroutines.delay(delayMs)
        }
        // Solo cuenta las cargas que terminan: una cancelada salta en el `delay`.
        completedLoadNotebookSnapshotCount += 1
        return nextSnapshot
    }

    var completedLoadNotebookSnapshotCount = 0

    /** Simula un cambio de notas que no viene del Cuaderno (otra hoja, sincronización). */
    fun emitExternalGradeChange(value: Double) {
        gradeChanges.value = listOf(
            Grade(id = 99L, classId = 1L, studentId = 1L, columnId = "externa", evaluationId = null, value = value)
        )
    }
    override fun observeStudentChanges(classId: Long): Flow<List<Student>> = studentChanges
    override fun observeGradesForClass(classId: Long): Flow<List<com.migestor.shared.domain.Grade>> = gradeChanges
    override suspend fun addStudent(classId: Long, firstName: String, lastName: String, isInjured: Boolean): Student = Student(id = 1, firstName = firstName, lastName = lastName, isInjured = isInjured)
    override suspend fun removeStudent(classId: Long, studentId: Long) = Unit
    override suspend fun listStudentsInClass(classId: Long): List<Student> = emptyList()
    override suspend fun saveGrade(classId: Long, studentId: Long, columnId: String, evaluationId: Long?, value: Double?): Long {
        saveErrorMessage?.let { throw IllegalStateException(it) }
        saveGradeCalls += SaveGradeCall(classId, studentId, columnId, evaluationId, value)
        gradeChanges.value = listOf(Grade(id = 1L, classId = classId, studentId = studentId, columnId = columnId, evaluationId = evaluationId, value = value))
        return 1
    }
    override suspend fun saveTab(classId: Long, tab: NotebookTab) {
        savedTabs += tab
    }
    override suspend fun deleteTab(tabId: String) = Unit
    override suspend fun saveColumn(classId: Long, column: NotebookColumnDefinition) {
        savedColumns += column
    }
    override suspend fun saveAverageConfiguration(classId: Long, updates: List<NotebookAverageColumnConfig>) {
        savedAverageConfigurations += updates
    }
    override suspend fun previewDeleteColumn(classId: Long, columnId: String): com.migestor.shared.domain.NotebookDeletionImpact =
        com.migestor.shared.domain.NotebookDeletionImpact(
            targetId = columnId,
            targetName = columnId,
            targetKind = com.migestor.shared.domain.NotebookDeletionTargetKind.COLUMN,
            affectedColumnCount = 1,
            affectedGradeCount = 0,
            affectedFormulaColumnCount = 0,
            affectedAverageColumnCount = 0,
            hasLockedColumns = false,
        )
    override suspend fun deleteColumn(columnId: String) {
        deletedColumnIds += columnId
    }
    override suspend fun listColumnCategories(classId: Long, tabId: String?) = emptyList<NotebookColumnCategory>()
    override suspend fun saveColumnCategory(classId: Long, category: NotebookColumnCategory) = Unit
    override suspend fun previewDeleteColumnCategory(classId: Long, categoryId: String): com.migestor.shared.domain.NotebookDeletionImpact =
        com.migestor.shared.domain.NotebookDeletionImpact(
            targetId = categoryId,
            targetName = categoryId,
            targetKind = com.migestor.shared.domain.NotebookDeletionTargetKind.CATEGORY,
            affectedColumnCount = 0,
            affectedGradeCount = 0,
            affectedFormulaColumnCount = 0,
            affectedAverageColumnCount = 0,
            hasLockedColumns = false,
        )
    override suspend fun deleteColumnCategory(classId: Long, categoryId: String, preserveColumns: Boolean) = Unit
    override suspend fun toggleCategoryCollapsed(classId: Long, categoryId: String, isCollapsed: Boolean) = Unit
    override suspend fun reorderCategory(classId: Long, tabId: String, categoryId: String, targetCategoryId: String) = Unit
    override suspend fun assignColumnToCategory(classId: Long, columnId: String, categoryId: String?) = Unit
    override suspend fun deleteEvaluation(evaluationId: Long) {
        deletedEvaluationIds += evaluationId
    }
    override suspend fun duplicateConfigToClass(sourceClassId: Long, targetClassId: Long) = Unit
    override suspend fun listWorkGroups(classId: Long, tabId: String?): List<com.migestor.shared.domain.NotebookWorkGroup> = emptyList()
    override suspend fun saveWorkGroup(classId: Long, workGroup: com.migestor.shared.domain.NotebookWorkGroup): Long {
        savedWorkGroups += workGroup
        return savedWorkGroups.size.toLong()
    }
    override suspend fun deleteWorkGroup(groupId: Long) = Unit
    override suspend fun listWorkGroupMembers(classId: Long, tabId: String?): List<com.migestor.shared.domain.NotebookWorkGroupMember> = emptyList()
    data class AssignedWorkGroupCall(val tabId: String, val groupId: Long, val studentIds: List<Long>)
    val assignedWorkGroupCalls = mutableListOf<AssignedWorkGroupCall>()

    override suspend fun assignStudentsToWorkGroup(classId: Long, tabId: String, groupId: Long, studentIds: List<Long>) {
        assignedWorkGroupCalls += AssignedWorkGroupCall(tabId, groupId, studentIds)
    }
    override suspend fun clearStudentsFromWorkGroup(classId: Long, tabId: String, studentIds: List<Long>) = Unit
    override suspend fun replaceWorkGroups(
        classId: Long,
        tabId: String,
        groups: List<com.migestor.shared.repository.NotebookWorkGroupBatchItem>,
        clearExisting: Boolean,
    ) {
        if (clearExisting) {
            savedWorkGroups.removeAll { it.classId == classId && it.tabId == tabId }
        }
        groups.forEachIndexed { index, group ->
            savedWorkGroups += com.migestor.shared.domain.NotebookWorkGroup(
                id = (savedWorkGroups.size + 1).toLong(),
                classId = classId,
                tabId = tabId,
                name = group.name,
                order = index,
                learningSituationId = group.learningSituationId,
            )
        }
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
    ) {
        saveErrorMessage?.let { throw IllegalStateException(it) }
        savedCellCalls += SaveCellCall(
            classId = classId,
            studentId = studentId,
            columnId = columnId,
            textValue = textValue,
            boolValue = boolValue,
            iconValue = iconValue,
            ordinalValue = ordinalValue,
        )
    }
    override suspend fun getTabNamesForClass(classId: Long): List<String> = emptyList()
    override suspend fun createTab(classId: Long, tabName: String): String = ""
    override suspend fun addColumnToTab(classId: Long, tabName: String, columnName: String, columnType: NotebookColumnType, rubricId: Long?): String = ""
    override suspend fun getNotebookConfig(classId: Long) = com.migestor.shared.domain.NotebookConfig(
        classId = classId,
        tabs = snapshot.tabs,
        columns = snapshot.columns
    )
    override suspend fun getGradeForColumn(studentId: Long, columnId: String): com.migestor.shared.domain.Grade? = null
    override suspend fun getColumnIdForEvaluation(evaluationId: Long): String? = null
    override suspend fun upsertGrade(
        classId: Long,
        studentId: Long,
        columnId: String,
        evaluationId: Long?,
        numericValue: Double,
        rubricSelections: String?,
        evidence: String?,
        createdAtEpochMs: Long,
        updatedAtEpochMs: Long,
        deviceId: String?,
        syncVersion: Long,
    ) {
        upsertGradeCalls += UpsertGradeCall(
            classId = classId,
            studentId = studentId,
            columnId = columnId,
            evaluationId = evaluationId,
            numericValue = numericValue,
            rubricSelections = rubricSelections,
            evidence = evidence,
        )
    }

    override fun observeCellAudit(
        classId: Long,
        studentId: Long,
        columnId: String,
    ): Flow<List<com.migestor.shared.domain.NotebookCellAuditEvent>> = flowOf(emptyList())
}

private data class SaveGradeCall(
    val classId: Long,
    val studentId: Long,
    val columnId: String,
    val evaluationId: Long?,
    val value: Double?,
)

private data class SaveCellCall(
    val classId: Long,
    val studentId: Long,
    val columnId: String,
    val textValue: String?,
    val boolValue: Boolean?,
    val iconValue: String?,
    val ordinalValue: String?,
)

private data class UpsertGradeCall(
    val classId: Long,
    val studentId: Long,
    val columnId: String,
    val evaluationId: Long?,
    val numericValue: Double,
    val rubricSelections: String?,
    val evidence: String?,
)

private class FakeEvaluationsRepository : EvaluationsRepository {
    override fun observeClassEvaluations(classId: Long): Flow<List<Evaluation>> = flowOf(emptyList())
    override suspend fun listClassEvaluations(classId: Long): List<Evaluation> = emptyList()
    override suspend fun getEvaluation(evaluationId: Long): Evaluation? = null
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
    ): Long = 1
    override suspend fun deleteEvaluation(evaluationId: Long) = Unit
    override suspend fun saveEvaluationCompetencyLink(
        id: Long?,
        evaluationId: Long,
        competencyId: Long,
        weight: Double,
        authorUserId: Long?,
    ): Long = 1
    override suspend fun listEvaluationCompetencyLinks(evaluationId: Long) = emptyList<com.migestor.shared.domain.EvaluationCompetencyLink>()
}

private class FakeRubricsRepository : RubricsRepository {
    override fun observeRubrics() = flowOf(emptyList<com.migestor.shared.domain.RubricDetail>())
    override suspend fun listRubrics() = emptyList<com.migestor.shared.domain.RubricDetail>()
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
    ) = 1L
    override suspend fun deleteRubric(rubricId: Long) = Unit
    override suspend fun saveCriterion(
        id: Long?,
        rubricId: Long,
        description: String,
        weight: Double,
        order: Int,
        updatedAtEpochMs: Long,
        deviceId: String?,
        syncVersion: Long,
    ) = 1L
    override suspend fun deleteCriterion(criterionId: Long) = Unit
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
    ) = 1L
    override suspend fun deleteLevel(levelId: Long) = Unit
    override suspend fun saveRubricAssessment(
        studentId: Long,
        evaluationId: Long,
        criterionId: Long,
        levelId: Long,
        updatedAtEpochMs: Long,
        deviceId: String?,
        syncVersion: Long,
    ): Double? = null
    override suspend fun listRubricAssessments(studentId: Long, evaluationId: Long) = emptyList<com.migestor.shared.domain.RubricAssessment>()
    override suspend fun getStudentEvaluation(studentId: Long, rubricId: Long, evaluationId: Long) = emptyMap<Long, Long>()
    override suspend fun listCriteriaByRubric(rubricId: Long) = emptyList<com.migestor.shared.domain.RubricCriterion>()
    override suspend fun listLevelsByCriterion(criterionId: Long) = emptyList<com.migestor.shared.domain.RubricLevel>()
}
