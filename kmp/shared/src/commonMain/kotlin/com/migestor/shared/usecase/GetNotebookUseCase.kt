package com.migestor.shared.usecase

import com.migestor.shared.domain.NotebookCell
import com.migestor.shared.domain.NotebookRow
import com.migestor.shared.domain.Grade
import com.migestor.shared.domain.PersistedNotebookCell
import com.migestor.shared.formula.FormulaEvaluator
import com.migestor.shared.repository.ClassesRepository
import com.migestor.shared.repository.EvaluationsRepository
import com.migestor.shared.repository.GradesRepository
import com.migestor.shared.repository.NotebookCellsRepository

class GetNotebookUseCase(
    private val classesRepository: ClassesRepository,
    private val evaluationsRepository: EvaluationsRepository,
    private val gradesRepository: GradesRepository,
    private val notebookCellsRepository: NotebookCellsRepository,
    private val formulaEvaluator: FormulaEvaluator = FormulaEvaluator(),
) {
    suspend operator fun invoke(
        classId: Long,
        providedStudents: List<com.migestor.shared.domain.Student>? = null,
        providedEvaluations: List<com.migestor.shared.domain.Evaluation>? = null,
        providedGrades: List<Grade>? = null,
        providedCells: List<PersistedNotebookCell>? = null,
        computeAverages: Boolean = true,
    ): NotebookResult {
        require(classId > 0) { "ClassId inválido" }

        val students = providedStudents ?: classesRepository.listStudentsInClass(classId)
        val evaluations = providedEvaluations ?: evaluationsRepository.listClassEvaluations(classId)

        val allPersistedCells = providedCells ?: notebookCellsRepository.listClassCells(classId)
        val cellsByStudent = allPersistedCells.groupBy { it.studentId }
        val gradesByStudent = (providedGrades ?: gradesRepository.listGradesForClass(classId))
            .groupBy { it.studentId }

        val rows = students.map { student ->
            val grades = gradesByStudent[student.id].orEmpty()
            val valueByEvalId = HashMap<Long, Double?>(grades.size * 2)
            val valueByColumnId = HashMap<String, Double?>(grades.size * 2)
            for (grade in grades) {
                grade.evaluationId?.let { if (!valueByEvalId.containsKey(it)) valueByEvalId[it] = grade.value }
                grade.columnId?.let { if (!valueByColumnId.containsKey(it)) valueByColumnId[it] = grade.value }
            }
            val cells = evaluations.map { evaluation ->
                val value = valueByEvalId[evaluation.id] ?: valueByColumnId["eval_${evaluation.id}"]
                NotebookCell(
                    evaluationId = evaluation.id,
                    value = value,
                )
            }

            val average = if (computeAverages) {
                computeFinalAverage(cells = cells, evaluations = evaluations)
            } else {
                null
            }

            NotebookRow(
                student = student,
                cells = cells,
                weightedAverage = average,
                persistedCells = cellsByStudent[student.id] ?: emptyList(),
                persistedGrades = grades
            )
        }

        return NotebookResult(evaluations.map { it.id }, rows)
    }

    private fun computeFinalAverage(
        cells: List<NotebookCell>,
        evaluations: List<com.migestor.shared.domain.Evaluation>,
    ): Double? {
        if (evaluations.isEmpty()) return null

        val valueByEvalId = HashMap<Long, Double>(cells.size * 2)
        for (cell in cells) {
            cell.value?.let { valueByEvalId[cell.evaluationId] = it }
        }

        val weightedSum = evaluations.sumOf { evaluation ->
            val grade = valueByEvalId[evaluation.id] ?: 0.0
            grade * evaluation.weight
        }
        val totalWeight = evaluations.sumOf { it.weight }.takeIf { it > 0.0 } ?: return null

        val formulaEvaluation = evaluations.firstOrNull { !it.formula.isNullOrBlank() }
        if (formulaEvaluation?.formula != null) {
            val variables = evaluations.associate { evaluation ->
                evaluation.code to (valueByEvalId[evaluation.id] ?: 0.0)
            }
            return formulaEvaluator.evaluate(formulaEvaluation.formula, variables)
        }

        return weightedSum / totalWeight
    }
}

data class NotebookResult(
    val evaluationIds: List<Long>,
    val rows: List<NotebookRow>,
)
