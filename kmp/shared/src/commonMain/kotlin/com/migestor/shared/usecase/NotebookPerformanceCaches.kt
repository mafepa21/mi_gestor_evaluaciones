package com.migestor.shared.usecase

import com.migestor.shared.domain.Grade
import com.migestor.shared.domain.NotebookAverageExplanation
import com.migestor.shared.domain.NotebookColumnCategory
import com.migestor.shared.domain.NotebookColumnDefinition
import com.migestor.shared.domain.NotebookColumnVisibility
import com.migestor.shared.domain.NotebookEvaluationExplanation
import com.migestor.shared.domain.NotebookRow
import com.migestor.shared.domain.NotebookSheet
import com.migestor.shared.domain.NotebookTab
import com.migestor.shared.domain.NotebookWorkGroup
import com.migestor.shared.domain.NotebookWorkGroupMember
import com.migestor.shared.domain.PersistedNotebookCell
import com.migestor.shared.domain.Student
import com.migestor.shared.domain.gradeValueFor
import kotlin.time.TimeSource

object NotebookPerformanceDebug {
    var enabled: Boolean = false

    inline fun <T> measure(label: String, block: () -> T): T {
        if (!enabled) return block()
        val mark = TimeSource.Monotonic.markNow()
        return block().also {
            println("NotebookPerf $label ${mark.elapsedNow().inWholeMilliseconds}ms")
        }
    }

    fun event(label: String, details: String = "") {
        if (enabled) {
            println("NotebookPerf $label${details.takeIf { it.isNotBlank() }?.let { " $it" } ?: ""}")
        }
    }
}

data class NotebookSheetCacheKey(
    val classId: Long,
    val configVersion: Int,
    val studentsVersion: Int,
    val columnsVersion: Int,
    val cellsVersion: Int,
    val rubricsVersion: Int,
)

class NotebookSheetMemoryCache(
    private val maxEntries: Int = 4,
) {
    private val lock = Lock()
    private val entries = LinkedHashMap<NotebookSheetCacheKey, NotebookSheet>()

    fun get(key: NotebookSheetCacheKey): NotebookSheet? {
        return lock.withLock {
            entries.remove(key)?.also { entries[key] = it }
        }
    }

    fun put(key: NotebookSheetCacheKey, sheet: NotebookSheet) {
        lock.withLock {
            entries[key] = sheet
            while (entries.size > maxEntries) {
                entries.remove(entries.keys.first())
            }
        }
    }

    fun invalidate(classId: Long) {
        lock.withLock {
            val iterator = entries.iterator()
            while (iterator.hasNext()) {
                if (iterator.next().key.classId == classId) {
                    iterator.remove()
                }
            }
        }
    }

    fun clear() {
        lock.withLock {
            entries.clear()
        }
    }
}

data class AverageCacheKey(
    val studentId: Long,
    val includedColumnIdsHash: Int,
    val valuesRevision: Long,
)

data class CachedEvaluationAverage(
    val evaluation: NotebookEvaluationExplanation?,
    val averageExplanation: NotebookAverageExplanation?,
)

class AverageCache(
    private val maxEntries: Int = 512,
) {
    private val lock = Lock()
    private val entries = LinkedHashMap<AverageCacheKey, NotebookAverageExplanation?>()
    private val evaluationEntries = LinkedHashMap<AverageCacheKey, CachedEvaluationAverage>()

    fun getOrPut(key: AverageCacheKey, compute: () -> NotebookAverageExplanation?): NotebookAverageExplanation? {
        lock.withLock {
            entries.remove(key)?.also {
                entries[key] = it
                NotebookPerformanceDebug.event("averageCache hit")
                return it
            }
        }
        NotebookPerformanceDebug.event("averageCache miss")
        val computed = compute()
        return lock.withLock {
            entries[key] = computed
            while (entries.size > maxEntries) {
                entries.remove(entries.keys.first())
            }
            computed
        }
    }

    fun getOrPutEvaluation(
        key: AverageCacheKey,
        compute: () -> CachedEvaluationAverage,
    ): CachedEvaluationAverage {
        lock.withLock {
            evaluationEntries.remove(key)?.also {
                evaluationEntries[key] = it
                NotebookPerformanceDebug.event("evaluationAverageCache hit")
                return it
            }
        }
        NotebookPerformanceDebug.event("evaluationAverageCache miss")
        val computed = compute()
        return lock.withLock {
            evaluationEntries[key] = computed
            while (evaluationEntries.size > maxEntries) {
                evaluationEntries.remove(evaluationEntries.keys.first())
            }
            computed
        }
    }

    private class PreparedAverageColumns(
        val includedColumnIdsHash: Int,
        val countingColumns: List<NotebookColumnDefinition>,
    )

    private fun prepareColumns(columns: List<NotebookColumnDefinition>): PreparedAverageColumns {
        val visibleColumns = columns.filter { it.visibility == NotebookColumnVisibility.VISIBLE && !it.isHidden }
        val includedColumnIdsHash = stableHashForAverage(
            visibleColumns.map { column ->
                "${column.id}:${column.title}:${column.weight}:${column.countsTowardAverage}:${column.visibility.name}:${column.isHidden}:${column.emptyCellPolicy.name}:${column.type.name}:${column.inputKind.name}:${column.scaleKind.name}:${column.formula}:${column.rubricId}"
            }
        )
        val countingColumns = visibleColumns.filter { it.countsTowardAverage() }
        return PreparedAverageColumns(
            includedColumnIdsHash = includedColumnIdsHash,
            countingColumns = countingColumns,
        )
    }

    private fun keyWithPrepared(
        row: NotebookRow,
        prepared: PreparedAverageColumns,
        calculatedValuesByColumnId: Map<String, Double>,
        numericDrafts: Map<Pair<Long, String>, String>,
    ): AverageCacheKey {
        val cellsByColumnId = if (row.persistedCells.isEmpty()) {
            emptyMap()
        } else {
            row.persistedCells.associateBy { it.columnId }
        }
        val gradesByColumnId = HashMap<String, com.migestor.shared.domain.Grade>(row.persistedGrades.size * 2)
        val gradesByEvalId = HashMap<Long, com.migestor.shared.domain.Grade>(row.persistedGrades.size * 2)
        for (grade in row.persistedGrades) {
            grade.columnId?.let { if (!gradesByColumnId.containsKey(it)) gradesByColumnId[it] = grade }
            grade.evaluationId?.let { if (!gradesByEvalId.containsKey(it)) gradesByEvalId[it] = grade }
        }

        var rev = 1125899906842597L
        for (column in prepared.countingColumns) {
            val value = row.gradeValueFor(column, calculatedValuesByColumnId, numericDrafts)
            val persistedCell = cellsByColumnId[column.id]
            val persistedGrade = gradesByColumnId[column.id]
                ?: column.evaluationId?.let { gradesByEvalId[it] }

            rev = rev * 31L + column.id.hashCode()
            rev = rev * 31L + (column.evaluationId?.hashCode() ?: 0)
            rev = rev * 31L + (value?.toBits() ?: 0L)
            rev = rev * 31L + (persistedCell?.displayValue?.hashCode() ?: 0)
            rev = rev * 31L + (persistedCell?.boolValue?.hashCode() ?: 0)
            rev = rev * 31L + (persistedCell?.textValue?.hashCode() ?: 0)
            rev = rev * 31L + (persistedCell?.ordinalValue?.hashCode() ?: 0)
            rev = rev * 31L + (persistedCell?.trace?.updatedAt?.toEpochMilliseconds() ?: 0L)
            rev = rev * 31L + (persistedGrade?.value?.toBits() ?: 0L)
            rev = rev * 31L + (persistedGrade?.rubricSelections?.hashCode() ?: 0)
            rev = rev * 31L + (persistedGrade?.trace?.updatedAt?.toEpochMilliseconds() ?: 0L)
        }
        return AverageCacheKey(
            studentId = row.student.id,
            includedColumnIdsHash = prepared.includedColumnIdsHash,
            valuesRevision = rev,
        )
    }

    fun key(
        row: NotebookRow,
        columns: List<NotebookColumnDefinition>,
        calculatedValuesByColumnId: Map<String, Double>,
        numericDrafts: Map<Pair<Long, String>, String> = emptyMap(),
    ): AverageCacheKey {
        return keyWithPrepared(
            row = row,
            prepared = prepareColumns(columns),
            calculatedValuesByColumnId = calculatedValuesByColumnId,
            numericDrafts = numericDrafts,
        )
    }

    private fun prepareEvaluationColumns(
        tabs: List<NotebookTab>,
        columns: List<NotebookColumnDefinition>,
        evaluationTabId: String,
    ): PreparedAverageColumns {
        val blocks = NotebookEvaluation.blocks(tabs, evaluationTabId)
        val familyColumns = NotebookEvaluation.columnsForEvaluation(tabs, columns, evaluationTabId)
        val hashParts = ArrayList<String>(1 + blocks.size + familyColumns.size)
        hashParts.add("evalTab:$evaluationTabId")
        for (block in blocks) {
            hashParts.add("block:${block.id}:${block.title}:${block.weight}:${block.order}")
        }
        for (column in familyColumns) {
            hashParts.add(
                "col:${column.id}:${column.title}:${column.weight}:${column.countsTowardAverage}:${column.visibility.name}:${column.isHidden}:${column.emptyCellPolicy.name}:${column.type.name}:${column.inputKind.name}:${column.scaleKind.name}:${column.formula}:${column.rubricId}:${column.tabIds.joinToString(",")}"
            )
        }
        return PreparedAverageColumns(
            includedColumnIdsHash = stableHashForAverage(hashParts),
            countingColumns = familyColumns.filter { it.countsTowardAverage() },
        )
    }

    fun explanationForStudent(
        row: NotebookRow,
        columns: List<NotebookColumnDefinition>,
        calculatedValuesByColumnId: Map<String, Double> = emptyMap(),
        numericDrafts: Map<Pair<Long, String>, String> = emptyMap(),
        compute: (NotebookRow, Map<String, Double>) -> NotebookAverageExplanation?,
    ): NotebookAverageExplanation? {
        val prepared = prepareColumns(columns)
        return getOrPut(
            keyWithPrepared(
                row = row,
                prepared = prepared,
                calculatedValuesByColumnId = calculatedValuesByColumnId,
                numericDrafts = numericDrafts,
            )
        ) {
            compute(row, calculatedValuesByColumnId)
        }
    }

    fun explanationsByStudent(
        rows: List<NotebookRow>,
        columns: List<NotebookColumnDefinition>,
        calculatedValuesByStudentId: Map<Long, Map<String, Double>> = emptyMap(),
        numericDrafts: Map<Pair<Long, String>, String> = emptyMap(),
        compute: (NotebookRow, Map<String, Double>) -> NotebookAverageExplanation?,
    ): Map<Long, NotebookAverageExplanation> {
        val prepared = prepareColumns(columns)
        val result = LinkedHashMap<Long, NotebookAverageExplanation>(rows.size * 2)
        for (row in rows) {
            val calculatedValues = calculatedValuesByStudentId[row.student.id].orEmpty()
            val explanation = getOrPut(
                keyWithPrepared(
                    row = row,
                    prepared = prepared,
                    calculatedValuesByColumnId = calculatedValues,
                    numericDrafts = numericDrafts,
                )
            ) {
                compute(row, calculatedValues)
            }
            if (explanation != null) {
                result[row.student.id] = explanation
            }
        }
        return result
    }

    fun evaluationResultsByStudent(
        rows: List<NotebookRow>,
        tabs: List<NotebookTab>,
        columns: List<NotebookColumnDefinition>,
        evaluationTabId: String,
        numericDrafts: Map<Pair<Long, String>, String> = emptyMap(),
        compute: (NotebookRow) -> CachedEvaluationAverage,
    ): Map<Long, CachedEvaluationAverage> {
        val prepared = prepareEvaluationColumns(tabs, columns, evaluationTabId)
        val result = LinkedHashMap<Long, CachedEvaluationAverage>(rows.size * 2)
        for (row in rows) {
            result[row.student.id] = getOrPutEvaluation(
                keyWithPrepared(
                    row = row,
                    prepared = prepared,
                    calculatedValuesByColumnId = emptyMap(),
                    numericDrafts = numericDrafts,
                )
            ) {
                compute(row)
            }
        }
        return result
    }

    fun evaluationResultForStudent(
        row: NotebookRow,
        tabs: List<NotebookTab>,
        columns: List<NotebookColumnDefinition>,
        evaluationTabId: String,
        numericDrafts: Map<Pair<Long, String>, String> = emptyMap(),
        compute: (NotebookRow) -> CachedEvaluationAverage,
    ): CachedEvaluationAverage {
        val prepared = prepareEvaluationColumns(tabs, columns, evaluationTabId)
        return getOrPutEvaluation(
            keyWithPrepared(
                row = row,
                prepared = prepared,
                calculatedValuesByColumnId = emptyMap(),
                numericDrafts = numericDrafts,
            )
        ) {
            compute(row)
        }
    }
}

fun notebookSheetCacheKey(
    classId: Long,
    students: List<Student>,
    tabs: List<NotebookTab>,
    columns: List<NotebookColumnDefinition>,
    categories: List<NotebookColumnCategory>,
    groups: List<NotebookWorkGroup>,
    members: List<NotebookWorkGroupMember>,
    grades: List<Grade>,
    cells: List<PersistedNotebookCell>,
): NotebookSheetCacheKey {
    val configVersion = stableHash(
        tabs.map { "${it.id}:${it.parentTabId}:${it.order}:${it.fixedColumnWidth}:${it.weight}:${it.title}" } +
            categories.map { "${it.id}:${it.tabId}:${it.order}:${it.isCollapsed}:${it.trace.updatedAt}" } +
            groups.map { "${it.id}:${it.tabId}:${it.order}:${it.learningSituationId}:${it.trace.updatedAt}" } +
            members.map { "${it.tabId}:${it.groupId}:${it.studentId}:${it.trace.updatedAt}" }
    )
    return NotebookSheetCacheKey(
        classId = classId,
        configVersion = configVersion,
        studentsVersion = stableHash(students.map { "${it.id}:${it.firstName}:${it.lastName}:${it.trace.updatedAt}" }),
        columnsVersion = stableHash(columns.map { "${it.id}:${it.order}:${it.weight}:${it.countsTowardAverage}:${it.visibility}:${it.updatedVersionString()}" }),
        cellsVersion = stableHash(cells.map { "${it.studentId}:${it.columnId}:${it.displayValue}:${it.boolValue}:${it.textValue}:${it.trace.updatedAt}" }),
        rubricsVersion = stableHash(grades.map { "${it.studentId}:${it.columnId}:${it.evaluationId}:${it.value}:${it.rubricSelections}:${it.trace.updatedAt}" }),
    )
}

private fun NotebookColumnDefinition.updatedVersionString(): String =
    "${title}:${type.name}:${categoryId}:${categoryKind.name}:${formula}:${rubricId}:${tabIds.joinToString(",")}:${sharedAcrossTabs}:${isPinned}:${isHidden}:${emptyCellPolicy.name}"

private fun stableHash(parts: List<String>): Int {
    var result = 1
    parts.sorted().forEach { part ->
        result = 31 * result + part.hashCode()
    }
    return result
}

private fun stableHashForAverage(parts: List<String>): Int = stableHash(parts)

private fun stableLongHashForAverage(parts: List<String>): Long {
    var result = 1125899906842597L
    parts.sorted().forEach { part ->
        result = 31L * result + part.hashCode().toLong()
    }
    return result
}
