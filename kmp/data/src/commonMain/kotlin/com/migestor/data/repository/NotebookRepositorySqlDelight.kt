package com.migestor.data.repository

import app.cash.sqldelight.Query
import app.cash.sqldelight.coroutines.asFlow
import app.cash.sqldelight.coroutines.mapToList
import com.migestor.data.db.AppDatabase
import com.migestor.shared.domain.*
import com.migestor.shared.repository.*
import com.migestor.shared.usecase.BuildNotebookSheetUseCase
import com.migestor.shared.usecase.Lock
import com.migestor.shared.usecase.NotebookSheetMemoryCache
import com.migestor.shared.usecase.notebookSheetCacheKey
import com.migestor.shared.usecase.withLock
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.withContext
import kotlinx.datetime.Clock
import kotlinx.datetime.Instant
import kotlinx.datetime.LocalDate

private fun notebookStudentSexOrDefault(value: String): StudentSex {
    return runCatching { StudentSex.valueOf(value) }.getOrDefault(StudentSex.UNSPECIFIED)
}

private fun notebookStudentSexSourceOrDefault(value: String): StudentSexSource {
    return runCatching { StudentSexSource.valueOf(value) }.getOrDefault(StudentSexSource.UNKNOWN)
}

private fun notebookLocalDateOrNull(value: String?): LocalDate? {
    return value?.let { runCatching { LocalDate.parse(it) }.getOrNull() }
}

class NotebookRepositorySqlDelight(
    private val db: AppDatabase,
    private val studentsRepository: StudentsRepository,
    private val classesRepository: ClassesRepository,
    private val evaluationsRepository: EvaluationsRepository,
    private val notebookConfigRepository: NotebookConfigRepository,
    private val buildNotebookSheetUseCase: BuildNotebookSheetUseCase,
    private val gradesRepository: GradesRepository,
    private val notebookCellsRepository: NotebookCellsRepository,
    private val sheetCache: NotebookSheetMemoryCache = NotebookSheetMemoryCache(),
) : NotebookRepository {

    private val tokenLock = Lock()
    private var dbChangeToken: Long = 0L
    private val fastSnapshotCache = LinkedHashMap<Long, Pair<Long, NotebookSheet>>()
    private val maxFastCacheEntries = 6

    // Listener ligero sobre las 9 fuentes de loadNotebookSnapshot: cualquier escritura SQLDelight
    // (desde este repositorio, SyncLAN, alumnado, evaluaciones, notas o celdas) incrementa el token
    // para que el fast-path nunca devuelva un snapshot obsoleto.
    private val dbMutationListener = Query.Listener {
        tokenLock.withLock {
            dbChangeToken += 1L
        }
    }

    init {
        val q = db.appDatabaseQueries
        q.selectStudentsByClass(0L).addListener(dbMutationListener)
        q.selectEvaluationsByClass(0L).addListener(dbMutationListener)
        q.selectTabsByClass(0L).addListener(dbMutationListener)
        q.selectColumnsByClass(0L).addListener(dbMutationListener)
        q.selectColumnCategoriesByClass(0L).addListener(dbMutationListener)
        q.selectWorkGroupsByClass(0L).addListener(dbMutationListener)
        q.selectWorkGroupMembersByClass(0L).addListener(dbMutationListener)
        q.selectGradesByClass(0L).addListener(dbMutationListener)
        q.selectNotebookCellsByClass(0L).addListener(dbMutationListener)
    }

    override suspend fun loadNotebookSnapshot(classId: Long): NotebookSheet = withContext(Dispatchers.Default) {
        // 0. Fast-path: si no hubo cambios en DB desde la última lectura de esta clase,
        // devolver el snapshot sin lanzar las 9 queries SQL ni ordenar claves.
        var fastHit: NotebookSheet? = null
        val tokenBefore = tokenLock.withLock {
            val token = dbChangeToken
            val cached = fastSnapshotCache.remove(classId)
            if (cached != null && cached.first == token) {
                fastSnapshotCache[classId] = cached
                fastHit = cached.second
            }
            token
        }
        fastHit?.let { return@withContext it }

        // 1. Cargar las 9 fuentes de datos en paralelo para minimizar latencia de DB.
        val students: List<Student>
        val evaluations: List<Evaluation>
        val tabs: List<NotebookTab>
        val columns: List<NotebookColumnDefinition>
        val columnCategories: List<NotebookColumnCategory>
        val groups: List<NotebookWorkGroup>
        val members: List<NotebookWorkGroupMember>
        val grades: List<Grade>
        val cells: List<PersistedNotebookCell>

        coroutineScope {
            val studentsD         = async { classesRepository.listStudentsInClass(classId) }
            val evaluationsD      = async { evaluationsRepository.listClassEvaluations(classId) }
            val tabsD             = async { notebookConfigRepository.listTabs(classId) }
            val columnsD          = async { notebookConfigRepository.listColumns(classId) }
            val columnCategoriesD = async { notebookConfigRepository.listColumnCategories(classId) }
            val groupsD           = async { notebookConfigRepository.listWorkGroups(classId) }
            val membersD          = async { notebookConfigRepository.listWorkGroupMembers(classId) }
            val gradesD           = async { gradesRepository.listGradesForClass(classId) }
            val cellsD            = async { notebookCellsRepository.listClassCells(classId) }
            students         = studentsD.await()
            evaluations      = evaluationsD.await()
            tabs             = tabsD.await()
            columns          = columnsD.await()
            columnCategories = columnCategoriesD.await()
            groups           = groupsD.await()
            members          = membersD.await()
            grades           = gradesD.await()
            cells            = cellsD.await()
        }

        // 2. Comprobar si el sheet ya está en caché por contenido (p. ej. si el cambio fue en otra clase).
        val cacheKey = notebookSheetCacheKey(
            classId    = classId,
            students   = students,
            tabs       = tabs,
            columns    = columns,
            categories = columnCategories,
            groups     = groups,
            members    = members,
            grades     = grades,
            cells      = cells,
        )
        val sheet = sheetCache.get(cacheKey) ?: buildNotebookSheetUseCase.build(
            classId           = classId,
            evaluations       = evaluations,
            students          = students,
            tabs              = tabs,
            configuredColumns = columns,
            columnCategories  = columnCategories,
            workGroups        = groups,
            workGroupMembers  = members,
            persistedGrades   = grades,
            persistedCells    = cells,
        ).also { built ->
            sheetCache.put(cacheKey, built)
        }

        // 3. Guardar en fast-cache solo si no hubo escrituras concurrentes durante la lectura.
        tokenLock.withLock {
            if (dbChangeToken == tokenBefore) {
                fastSnapshotCache.remove(classId)
                fastSnapshotCache[classId] = tokenBefore to sheet
                while (fastSnapshotCache.size > maxFastCacheEntries) {
                    fastSnapshotCache.remove(fastSnapshotCache.keys.first())
                }
            }
        }
        sheet
    }

    override suspend fun loadNotebookSummary(classId: Long): NotebookSummary = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectNotebookSummary(classId).executeAsOne().let {
            NotebookSummary(
                classId = it.class_id,
                studentCount = it.student_count.toInt(),
                visibleColumnCount = it.visible_column_count.toInt(),
                pendingCellCount = it.pending_cell_count.toInt(),
                averageScore = it.average_score,
            )
        }
    }

    override suspend fun listNotebookVisibleColumns(
        classId: Long,
        tabId: String?,
    ): List<NotebookVisibleColumnSummary> = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectNotebookVisibleColumns(classId, tabId).executeAsList().map {
            NotebookVisibleColumnSummary(
                id = it.id,
                title = it.title,
                type = NotebookColumnType.valueOf(it.type),
                evaluationId = it.evaluation_id,
                categoryId = it.category_id,
                order = it.sort_order.toInt(),
                widthDp = it.width_dp,
                isPinned = it.is_pinned == 1L,
            )
        }
    }

    override suspend fun listNotebookRowsPage(
        classId: Long,
        limit: Long,
        offset: Long,
    ): List<NotebookRowPageItem> = withContext(Dispatchers.Default) {
        db.appDatabaseQueries.selectNotebookRowsPage(
            classId = classId,
            limit = limit.coerceAtLeast(0),
            offset = offset.coerceAtLeast(0),
        ).executeAsList().map {
            NotebookRowPageItem(
                studentId = it.student_id,
                firstName = it.first_name,
                lastName = it.last_name,
                isInjured = it.is_injured != 0L,
                filledCellCount = it.filled_cell_count.toInt(),
                averageScore = it.average_score,
            )
        }
    }


    /** Invalida la caché de sheet para la clase indicada. Llamar tras cualquier mutación. */
    private fun invalidateCache(classId: Long) {
        tokenLock.withLock {
            dbChangeToken += 1L
            fastSnapshotCache.remove(classId)
        }
        sheetCache.invalidate(classId)
    }

    /** Invalida toda la caché de sheets (cuando la mutación no aporta classId). */
    private fun invalidateAllCaches() {
        tokenLock.withLock {
            dbChangeToken += 1L
            fastSnapshotCache.clear()
        }
        sheetCache.clear()
    }

    override fun observeStudentChanges(classId: Long): Flow<List<Student>> {
        return db.appDatabaseQueries
            .selectStudentsByClass(classId)
            .asFlow()
            .mapToList(Dispatchers.Default)
            .map { rows ->
                rows.map { row ->
                    Student(
                        id = row.id,
                        firstName = row.first_name,
                        lastName = row.last_name,
                        email = row.email,
                        photoPath = row.photo_path,
                        isInjured = row.is_injured != 0L,
                        sex = notebookStudentSexOrDefault(row.sex),
                        sexSource = notebookStudentSexSourceOrDefault(row.sex_source),
                        birthDate = notebookLocalDateOrNull(row.birth_date_iso),
                        trace = AuditTrace(
                            updatedAt = Instant.fromEpochMilliseconds(row.updated_at_epoch_ms),
                            deviceId = row.device_id,
                            syncVersion = row.sync_version
                        )
                    )
                }
            }
    }

    override fun observeGradesForClass(classId: Long): Flow<List<Grade>> {
        return gradesRepository.observeGradesForClass(classId)
    }

    override suspend fun addStudent(classId: Long, firstName: String, lastName: String, isInjured: Boolean): Student = withContext(Dispatchers.Default) {
        try {
            val studentId = studentsRepository.saveStudent(
                firstName = firstName,
                lastName = lastName,
                isInjured = isInjured
            )
            classesRepository.addStudentToClass(classId, studentId)
            Student(id = studentId, firstName = firstName, lastName = lastName, isInjured = isInjured)
        } finally {
            invalidateCache(classId)
        }
    }

    override suspend fun removeStudent(classId: Long, studentId: Long) {
        try {
            classesRepository.removeStudentFromClass(classId, studentId)
        } finally {
            invalidateCache(classId)
        }
    }

    override suspend fun listStudentsInClass(classId: Long): List<Student> {
        return classesRepository.listStudentsInClass(classId)
    }

    override suspend fun saveGrade(classId: Long, studentId: Long, columnId: String, evaluationId: Long?, value: Double?): Long {
        return try {
            gradesRepository.saveGrade(
                classId = classId,
                studentId = studentId,
                columnId = columnId,
                evaluationId = evaluationId,
                value = value
            )
        } finally {
            invalidateCache(classId)
        }
    }

    override suspend fun saveQueuedCellDrafts(classId: Long, drafts: List<NotebookQueuedCellDraft>) = withContext(Dispatchers.Default) {
        if (drafts.isEmpty()) return@withContext
        val now = Clock.System.now().toEpochMilliseconds()
        try {
            db.transaction {
                drafts.forEach { draft ->
                    when (draft.columnType) {
                        NotebookColumnType.NUMERIC -> saveQueuedNumericDraft(classId, draft, now)
                        NotebookColumnType.TEXT,
                        NotebookColumnType.ATTENDANCE -> saveQueuedTextDraft(classId, draft, now)
                        NotebookColumnType.CHECK -> saveQueuedBoolDraft(classId, draft, now)
                        NotebookColumnType.ICON -> saveQueuedIconDraft(classId, draft, now)
                        NotebookColumnType.ORDINAL -> saveQueuedOrdinalDraft(classId, draft, now)
                        else -> Unit
                    }
                }
            }
        } finally {
            invalidateCache(classId)
        }
    }

    private fun saveQueuedNumericDraft(classId: Long, draft: NotebookQueuedCellDraft, now: Long) {
        val raw = draft.value.trim()
        val numericValue = raw.replace(",", ".").toDoubleOrNull()
        if (raw.isNotEmpty() && numericValue == null) return

        val existing = db.appDatabaseQueries
            .selectGradeByStudentClassAndColumn(classId, draft.studentId, draft.columnId)
            .executeAsOneOrNull()
        db.appDatabaseQueries.upsertGrade(
            class_id = classId,
            student_id = draft.studentId,
            column_id = draft.columnId,
            evaluation_id = draft.evaluationId ?: existing?.evaluation_id,
            value_ = numericValue,
            evidence = existing?.evidence,
            evidence_path = existing?.evidence_path,
            rubric_selections = existing?.rubric_selections,
            created_at_epoch_ms = now,
            updated_at_epoch_ms = now,
            device_id = null,
            sync_version = 0L,
        )
        if (existing?.value_ != numericValue) {
            db.appDatabaseQueries.insertNotebookCellAudit(
                class_id = classId,
                student_id = draft.studentId,
                column_id = draft.columnId,
                previous_numeric_value = existing?.value_,
                new_numeric_value = numericValue,
                previous_text_value = null,
                new_text_value = null,
                action = if (existing == null) NotebookCellAuditAction.CREATED.name else NotebookCellAuditAction.UPDATED.name,
                changed_at_epoch_ms = now,
                author_user_id = null,
                device_id = null,
                sync_version = 0L,
            )
        }
    }

    private fun saveQueuedTextDraft(classId: Long, draft: NotebookQueuedCellDraft, now: Long) {
        saveQueuedCellDraft(classId, draft, now, textValue = draft.value)
    }

    private fun saveQueuedBoolDraft(classId: Long, draft: NotebookQueuedCellDraft, now: Long) {
        saveQueuedCellDraft(classId, draft, now, boolValue = draft.value.toBoolean())
    }

    private fun saveQueuedIconDraft(classId: Long, draft: NotebookQueuedCellDraft, now: Long) {
        saveQueuedCellDraft(classId, draft, now, iconValue = draft.value)
    }

    private fun saveQueuedOrdinalDraft(classId: Long, draft: NotebookQueuedCellDraft, now: Long) {
        saveQueuedCellDraft(classId, draft, now, ordinalValue = draft.value)
    }

    private fun saveQueuedCellDraft(
        classId: Long,
        draft: NotebookQueuedCellDraft,
        now: Long,
        textValue: String? = null,
        boolValue: Boolean? = null,
        iconValue: String? = null,
        ordinalValue: String? = null,
    ) {
        val existing = db.appDatabaseQueries
            .selectNotebookCellEntry(classId, draft.studentId, draft.columnId)
            .executeAsOneOrNull()
        val textChanged = textValue != null && textValue != existing?.value_text
        val boolChanged = boolValue != null && boolValue != (existing?.value_bool == 1L)
        val iconChanged = iconValue != null && iconValue != existing?.value_icon
        val ordinalChanged = ordinalValue != null && ordinalValue != existing?.value_ordinal

        db.appDatabaseQueries.upsertNotebookCellEntry(
            class_id = classId,
            student_id = draft.studentId,
            column_id = draft.columnId,
            value_text = textValue ?: existing?.value_text,
            value_bool = boolValue?.let { if (it) 1L else 0L } ?: existing?.value_bool,
            value_icon = iconValue ?: existing?.value_icon,
            value_ordinal = ordinalValue ?: existing?.value_ordinal,
            display_value = existing?.display_value,
            observed_at_epoch_ms = existing?.observed_at_epoch_ms,
            competency_criteria_ids_csv = existing?.competency_criteria_ids_csv ?: "",
            effective_weight = existing?.effective_weight,
            counts_toward_average = existing?.counts_toward_average,
            note = existing?.note,
            color_hex = existing?.color_hex,
            attachment_uris_csv = existing?.attachment_uris_csv,
            author_user_id = existing?.author_user_id,
            created_at_epoch_ms = existing?.created_at_epoch_ms ?: now,
            updated_at_epoch_ms = now,
            associated_group_id = existing?.associated_group_id,
            device_id = null,
            sync_version = 0L,
        )

        if (textChanged || boolChanged || iconChanged || ordinalChanged) {
            val prevText = listOfNotNull(existing?.value_text, existing?.value_icon, existing?.value_ordinal).joinToString(" | ")
            val nextText = listOfNotNull(textValue, iconValue, ordinalValue).joinToString(" | ")
            db.appDatabaseQueries.insertNotebookCellAudit(
                class_id = classId,
                student_id = draft.studentId,
                column_id = draft.columnId,
                previous_numeric_value = null,
                new_numeric_value = null,
                previous_text_value = prevText.takeIf { it.isNotBlank() },
                new_text_value = nextText.takeIf { it.isNotBlank() },
                action = if (existing == null) NotebookCellAuditAction.CREATED.name else NotebookCellAuditAction.UPDATED.name,
                changed_at_epoch_ms = now,
                author_user_id = null,
                device_id = null,
                sync_version = 0L,
            )
        }
    }

    override suspend fun saveTab(classId: Long, tab: NotebookTab) {
        try {
            notebookConfigRepository.saveTab(classId, tab)
        } finally {
            invalidateCache(classId)
        }
    }

    override suspend fun deleteTab(tabId: String) {
        // tabId no incluye classId directamente; invalida toda la caché de forma conservadora.
        try {
            notebookConfigRepository.deleteTab(tabId)
        } finally {
            invalidateAllCaches()
        }
    }

    override suspend fun saveColumn(classId: Long, column: NotebookColumnDefinition) {
        try {
            notebookConfigRepository.saveColumn(classId, column)
        } finally {
            invalidateCache(classId)
        }
    }

    override suspend fun saveAverageConfiguration(classId: Long, updates: List<NotebookAverageColumnConfig>) {
        try {
            notebookConfigRepository.saveAverageConfiguration(classId, updates)
        } finally {
            invalidateCache(classId)
        }
    }

    override suspend fun previewDeleteColumn(classId: Long, columnId: String): NotebookDeletionImpact = withContext(Dispatchers.Default) {
        val columnRow = db.appDatabaseQueries.selectColumnById(columnId).executeAsOneOrNull()
        val columnIds = columnIdsLinkedTo(columnId, columnRow?.evaluation_id)
        buildDeletionImpact(
            classId = classId,
            targetId = columnId,
            targetName = columnRow?.title ?: columnId,
            targetKind = NotebookDeletionTargetKind.COLUMN,
            targetColumnIds = columnIds,
        )
    }

    override suspend fun listWorkGroups(classId: Long, tabId: String?): List<NotebookWorkGroup> {
        return notebookConfigRepository.listWorkGroups(classId, tabId)
    }

    override suspend fun saveWorkGroup(classId: Long, workGroup: NotebookWorkGroup): Long {
        return try {
            notebookConfigRepository.saveWorkGroup(classId, workGroup)
        } finally {
            invalidateCache(classId)
        }
    }

    override suspend fun deleteWorkGroup(groupId: Long) {
        try {
            notebookConfigRepository.deleteWorkGroup(groupId)
        } finally {
            invalidateAllCaches()
        }
    }

    override suspend fun listWorkGroupMembers(classId: Long, tabId: String?): List<NotebookWorkGroupMember> {
        return notebookConfigRepository.listWorkGroupMembers(classId, tabId)
    }

    override suspend fun assignStudentsToWorkGroup(
        classId: Long,
        tabId: String,
        groupId: Long,
        studentIds: List<Long>,
    ) {
        try {
            notebookConfigRepository.assignStudentsToWorkGroup(classId, tabId, groupId, studentIds)
        } finally {
            invalidateCache(classId)
        }
    }

    override suspend fun clearStudentsFromWorkGroup(
        classId: Long,
        tabId: String,
        studentIds: List<Long>,
    ) {
        try {
            notebookConfigRepository.clearStudentsFromWorkGroup(classId, tabId, studentIds)
        } finally {
            invalidateCache(classId)
        }
    }

    override suspend fun replaceWorkGroups(
        classId: Long,
        tabId: String,
        groups: List<NotebookWorkGroupBatchItem>,
        clearExisting: Boolean,
    ) {
        try {
            notebookConfigRepository.replaceWorkGroups(classId, tabId, groups, clearExisting)
        } finally {
            invalidateCache(classId)
        }
    }

    override suspend fun deleteColumn(columnId: String) = withContext(Dispatchers.Default) {
        val columnRow = db.appDatabaseQueries.selectColumnById(columnId).executeAsOneOrNull()
        if (columnRow?.is_locked == 1L) {
            println("NotebookRepositorySqlDelight.deleteColumn skipped locked columnId=$columnId")
            return@withContext
        }
        val evaluationIdFromId = columnId.takeIf { it.startsWith("eval_") }
            ?.removePrefix("eval_")
            ?.toLongOrNull()
        val evaluationId = columnRow?.evaluation_id ?: evaluationIdFromId
        if (evaluationId == null && columnId.startsWith("eval_")) {
            println("NotebookRepositorySqlDelight.deleteColumn could not resolve evaluationId for columnId=$columnId")
        }

        val columnIdsToDelete = columnIdsLinkedTo(columnId, evaluationId)

        val classId = columnRow?.class_id
        try {
            db.transaction {
                columnIdsToDelete.forEach { id ->
                    if (classId != null) {
                        db.appDatabaseQueries.deleteGradesByClassAndColumnId(classId, id)
                    } else {
                        db.appDatabaseQueries.deleteGradesByColumnId(id)
                    }
                    db.appDatabaseQueries.deleteNotebookCellsByColumnId(id)
                }
            }
            columnIdsToDelete.forEach { id ->
                notebookConfigRepository.deleteColumn(id)
            }

            if (evaluationId != null && evaluationId > 0L) {
                evaluationsRepository.deleteEvaluation(evaluationId)
            }
        } finally {
            classId?.let { invalidateCache(it) } ?: invalidateAllCaches()
        }
    }

    override suspend fun listColumnCategories(classId: Long, tabId: String?): List<NotebookColumnCategory> {
        return notebookConfigRepository.listColumnCategories(classId, tabId)
    }

    override suspend fun saveColumnCategory(classId: Long, category: NotebookColumnCategory) {
        try {
            notebookConfigRepository.saveColumnCategory(classId, category)
        } finally {
            invalidateCache(classId)
        }
    }

    override suspend fun previewDeleteColumnCategory(classId: Long, categoryId: String): NotebookDeletionImpact = withContext(Dispatchers.Default) {
        val category = db.appDatabaseQueries.selectColumnCategoriesByClass(classId)
            .executeAsList()
            .firstOrNull { it.id == categoryId }
        val columnIds = db.appDatabaseQueries.selectColumnsByCategory(classId, categoryId)
            .executeAsList()
            .map { it.id }
            .toSet()
        buildDeletionImpact(
            classId = classId,
            targetId = categoryId,
            targetName = category?.name ?: categoryId,
            targetKind = NotebookDeletionTargetKind.CATEGORY,
            targetColumnIds = columnIds,
        )
    }

    override suspend fun deleteColumnCategory(classId: Long, categoryId: String, preserveColumns: Boolean) = withContext(Dispatchers.Default) {
        try {
            if (!preserveColumns) {
                db.appDatabaseQueries.selectColumnsByCategory(classId, categoryId).executeAsList()
                    .filter { it.is_locked != 1L }
                    .forEach { row ->
                        deleteColumn(row.id)
                    }
            }
            notebookConfigRepository.deleteColumnCategory(classId, categoryId, preserveColumns = preserveColumns)
        } finally {
            invalidateCache(classId)
        }
    }

    override suspend fun toggleCategoryCollapsed(classId: Long, categoryId: String, isCollapsed: Boolean) {
        try {
            notebookConfigRepository.toggleCategoryCollapsed(classId, categoryId, isCollapsed)
        } finally {
            invalidateCache(classId)
        }
    }

    override suspend fun reorderCategory(classId: Long, tabId: String, categoryId: String, targetCategoryId: String) {
        try {
            notebookConfigRepository.reorderCategory(classId, tabId, categoryId, targetCategoryId)
        } finally {
            invalidateCache(classId)
        }
    }

    override suspend fun assignColumnToCategory(classId: Long, columnId: String, categoryId: String?) {
        try {
            notebookConfigRepository.assignColumnToCategory(classId, columnId, categoryId)
        } finally {
            invalidateCache(classId)
        }
    }

    override suspend fun deleteEvaluation(evaluationId: Long) {
        try {
            evaluationsRepository.deleteEvaluation(evaluationId)
        } finally {
            invalidateAllCaches()
        }
    }

    override suspend fun duplicateConfigToClass(sourceClassId: Long, targetClassId: Long) {
        try {
            notebookConfigRepository.duplicateConfigToClass(sourceClassId, targetClassId)
        } finally {
            invalidateCache(targetClassId)
        }
    }

    override suspend fun getTabNamesForClass(classId: Long): List<String> = withContext(Dispatchers.Default) {
        notebookConfigRepository.listTabs(classId).map { it.title }
    }

    override suspend fun createTab(classId: Long, tabName: String): String = withContext(Dispatchers.Default) {
        try {
            val tabId = "TAB_${Clock.System.now().toEpochMilliseconds()}"
            val tab = NotebookTab(id = tabId, title = tabName)
            notebookConfigRepository.saveTab(classId, tab)
            tabId
        } finally {
            invalidateCache(classId)
        }
    }

    override suspend fun addColumnToTab(
        classId: Long,
        tabName: String,
        columnName: String,
        columnType: NotebookColumnType,
        rubricId: Long?
    ): String = withContext(Dispatchers.Default) {
        try {
            val tabs = notebookConfigRepository.listTabs(classId)
            val targetTab = tabs.find { it.title == tabName } ?: throw Exception("Tab not found")

            val columnId = "COL_${Clock.System.now().toEpochMilliseconds()}"

            var evaluationId: Long? = null
            if (columnType == NotebookColumnType.RUBRIC && rubricId != null) {
                evaluationId = evaluationsRepository.saveEvaluation(
                    id = null,
                    classId = classId,
                    code = "RBC_${Clock.System.now().toEpochMilliseconds()}",
                    name = columnName,
                    type = "Rúbrica",
                    weight = 1.0,
                    formula = null,
                    rubricId = rubricId,
                    description = "Generada desde el cuaderno",
                    authorUserId = null,
                    createdAtEpochMs = 0,
                    updatedAtEpochMs = 0,
                    associatedGroupId = null,
                    deviceId = null,
                    syncVersion = 0
                )
            }

            val column = NotebookColumnDefinition(
                id = evaluationId?.let { "eval_$it" } ?: columnId,
                title = columnName,
                type = columnType,
                evaluationId = evaluationId,
                rubricId = if (columnType == NotebookColumnType.RUBRIC) rubricId else null,
                tabIds = listOf(targetTab.id)
            )
            notebookConfigRepository.saveColumn(classId, column)
            evaluationId?.let { "eval_$it" } ?: columnId
        } finally {
            invalidateCache(classId)
        }
    }

    override suspend fun getNotebookConfig(classId: Long): NotebookConfig = withContext(Dispatchers.Default) {
        val tabs = notebookConfigRepository.listTabs(classId)
        val columns = notebookConfigRepository.listColumns(classId)
        val columnCategories = notebookConfigRepository.listColumnCategories(classId)
        val workGroups = notebookConfigRepository.listWorkGroups(classId)
        val workGroupMembers = notebookConfigRepository.listWorkGroupMembers(classId)
        NotebookConfig(classId, tabs, columns, columnCategories, workGroups, workGroupMembers)
    }

    override suspend fun getColumnIdForEvaluation(evaluationId: Long): String? = withContext(Dispatchers.Default) {
        val evaluation = evaluationsRepository.getEvaluation(evaluationId) ?: return@withContext null
        val columns = notebookConfigRepository.listColumns(evaluation.classId)
        columns.find { it.evaluationId == evaluationId }?.id
    }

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
    ): Unit = withContext(Dispatchers.Default) {
        try {
            // 1. Find the evaluation associated with the column
            var evalId: Long? = evaluationId?.takeIf { it > 0L }

            val columnRow = db.appDatabaseQueries.selectColumnById(columnId).executeAsOneOrNull()
            if (evalId == null && columnRow != null) {
                evalId = columnRow.evaluation_id
            } else if (evalId == null && columnId.startsWith("eval_")) {
                // Handle generated columns (e.g. from BuildNotebookSheetUseCase)
                evalId = columnId.removePrefix("eval_").toLongOrNull()
            }

            // 2. Delegate to gradesRepository which handles the DB upsert correctly using columnId.
            // ViewModels control NotebookRefreshBus emission at batch boundaries so bulk rubric
            // saves and optimistic edits do not trigger redundant full notebook reloads.
            gradesRepository.saveGrade(
                classId = classId,
                studentId = studentId,
                columnId = columnId,
                evaluationId = evalId,
                value = numericValue,
                rubricSelections = rubricSelections,
                evidence = evidence,
                createdAtEpochMs = createdAtEpochMs,
                updatedAtEpochMs = updatedAtEpochMs,
                deviceId = deviceId,
                syncVersion = syncVersion
            )
            Unit
        } finally {
            invalidateCache(classId)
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
        associatedGroupId: Long?
    ) {
        try {
            notebookCellsRepository.saveCell(
                classId = classId,
                studentId = studentId,
                columnId = columnId,
                textValue = textValue,
                boolValue = boolValue,
                iconValue = iconValue,
                ordinalValue = ordinalValue,
                note = note,
                colorHex = colorHex,
                attachmentUris = attachmentUris,
                authorUserId = authorUserId,
                associatedGroupId = associatedGroupId
            )
        } finally {
            invalidateCache(classId)
        }
    }

    private fun columnIdsLinkedTo(columnId: String, evaluationId: Long?): Set<String> {
        return buildSet {
            add(columnId)
            val resolvedEvaluationId = evaluationId ?: columnId.takeIf { it.startsWith("eval_") }
                ?.removePrefix("eval_")
                ?.toLongOrNull()
            if (resolvedEvaluationId != null && resolvedEvaluationId > 0L) {
                add("eval_$resolvedEvaluationId")
                db.appDatabaseQueries.selectColumnsByEvaluation(resolvedEvaluationId)
                    .executeAsList()
                    .forEach { add(it.id) }
            }
        }
    }

    private fun buildDeletionImpact(
        classId: Long,
        targetId: String,
        targetName: String,
        targetKind: NotebookDeletionTargetKind,
        targetColumnIds: Set<String>,
    ): NotebookDeletionImpact {
        val allColumns = db.appDatabaseQueries.selectColumnsByClass(classId).executeAsList()
        val affectedColumns = allColumns.filter { it.id in targetColumnIds }
        val affectedColumnIds = affectedColumns.map { it.id }.toSet()
        val affectedGradeCount = affectedColumnIds.sumOf { columnId ->
            db.appDatabaseQueries.countGradesByClassAndColumn(classId, columnId).executeAsOne().toInt()
        }
        val affectedFormulaColumnCount = allColumns
            .filter { it.id !in affectedColumnIds && it.type == NotebookColumnType.CALCULATED.name }
            .count { row ->
                val formula = row.formula.orEmpty()
                affectedColumnIds.any { id -> formula.contains("[$id]") || formula.contains(id) }
            }
        val affectedAverageColumnCount = affectedColumns.count { row ->
            row.type == NotebookColumnType.NUMERIC.name ||
                row.type == NotebookColumnType.RUBRIC.name ||
                row.type == NotebookColumnType.CALCULATED.name
        }

        return NotebookDeletionImpact(
            targetId = targetId,
            targetName = targetName,
            targetKind = targetKind,
            affectedColumnCount = affectedColumns.size,
            affectedGradeCount = affectedGradeCount,
            affectedFormulaColumnCount = affectedFormulaColumnCount,
            affectedAverageColumnCount = affectedAverageColumnCount,
            hasLockedColumns = affectedColumns.any { it.is_locked == 1L },
        )
    }

    override suspend fun getGradeForColumn(studentId: Long, columnId: String): Grade? = withContext(Dispatchers.Default) {
        val columnRow = db.appDatabaseQueries.selectColumnById(columnId).executeAsOneOrNull()

        if (columnRow != null) {
            val evalId = columnRow.evaluation_id
            val classId = columnRow.class_id
            val grades = gradesRepository.listGradesForStudentInClass(studentId, classId)

            evalId?.let { resolvedEvalId ->
                grades.firstOrNull { it.evaluationId == resolvedEvalId }?.let { return@withContext it }
            }
            return@withContext grades.firstOrNull { it.columnId == columnId }
        }

        if (!columnId.startsWith("eval_")) {
            return@withContext null
        }

        val evaluationId = columnId.removePrefix("eval_").toLongOrNull() ?: return@withContext null
        val evaluation = evaluationsRepository.getEvaluation(evaluationId) ?: return@withContext null

        gradesRepository.listGradesForStudentInClass(studentId, evaluation.classId).find {
            it.evaluationId == evaluationId || it.columnId == columnId
        }
    }

    override fun observeCellAudit(
        classId: Long,
        studentId: Long,
        columnId: String
    ): Flow<List<NotebookCellAuditEvent>> {
        return notebookCellsRepository.observeCellAudit(classId, studentId, columnId)
    }
}
