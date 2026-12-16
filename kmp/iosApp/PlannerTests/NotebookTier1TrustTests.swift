import XCTest
@testable import MiGestorKMPMac
import MiGestorKit

final class NotebookTier1TrustTests: XCTestCase {
    // MARK: - Formula Display Parity with Kotlin FormulaEvaluator

    func testFormulaDisplayShowsPendingDashInsteadOfZeroWhenSourceGradeIsMissing() {
        let colA = makeColumn(id: "col_a", title: "Examen A")
        let colB = makeColumn(id: "col_b", title: "Examen B")
        let calc = makeColumn(id: "calc_avg", title: "Media", type: .calculated, formula: "([col_a] + [col_b]) / 2")

        let row = makeRow(studentId: 1, grades: [("col_a", 8.0)])
        let data = makeData(columns: [colA, colB, calc], rows: [row])

        let result = NotebookFormulaDisplay.display(
            formula: calc.formula,
            item: NotebookTableRow(student: row.student, row: row, groupName: "Sin grupo"),
            data: data,
            gradeDrafts: [:]
        )

        XCTAssertEqual(result?.text, "—")
        XCTAssertEqual(result?.isError, false)
    }

    func testFormulaDisplayRespectsClearedOptimisticDraft() {
        let colA = makeColumn(id: "col_a", title: "Examen A")
        let colB = makeColumn(id: "col_b", title: "Examen B")
        let calc = makeColumn(id: "calc_avg", title: "Media", type: .calculated, formula: "([col_a] + [col_b]) / 2")

        let row = makeRow(studentId: 1, grades: [("col_a", 8.0), ("col_b", 6.0)])
        let data = makeData(columns: [colA, colB, calc], rows: [row])
        let tableRow = NotebookTableRow(student: row.student, row: row, groupName: "Sin grupo")

        let beforeClear = NotebookFormulaDisplay.display(
            formula: calc.formula,
            item: tableRow,
            data: data,
            gradeDrafts: [:]
        )
        XCTAssertEqual(beforeClear?.isError, false)
        XCTAssertEqual(beforeClear?.text, NotebookFormulaDisplay.formatResult(7.0))

        // Optimistic clear of col_b must NOT fall back to persisted 6.0 or default to 0.
        let afterClear = NotebookFormulaDisplay.display(
            formula: calc.formula,
            item: tableRow,
            data: data,
            gradeDrafts: ["1|col_b": ""]
        )
        XCTAssertEqual(afterClear?.text, "—")
        XCTAssertEqual(afterClear?.isError, false)
    }

    func testFormulaDisplayDistinguishesUnknownColumnAndDivisionByZeroAsErrors() {
        let colA = makeColumn(id: "col_a", title: "Examen A")
        let row = makeRow(studentId: 1, grades: [("col_a", 8.0)])
        let data = makeData(columns: [colA], rows: [row])
        let tableRow = NotebookTableRow(student: row.student, row: row, groupName: "Sin grupo")

        let unknown = NotebookFormulaDisplay.display(
            formula: "[col_a] + [col_inexistente]",
            item: tableRow,
            data: data,
            gradeDrafts: [:]
        )
        XCTAssertEqual(unknown?.isError, true)

        let divZero = NotebookFormulaDisplay.display(
            formula: "[col_a] / 0",
            item: tableRow,
            data: data,
            gradeDrafts: [:]
        )
        XCTAssertEqual(divZero?.isError, true)
    }

    func testFormulaDisplaySupportsKotlinSyntaxConventionsAndFourLevelRescaling() {
        let colA = makeColumn(id: "col_a", title: "Examen A")
        let colB = makeColumn(id: "col_b", title: "Escala 1-4", scaleKind: .fourLevel)
        // Level 4 on 1-4 rescales to 10.0
        let row = makeRow(studentId: 1, grades: [("col_a", 8.0), ("col_b", 4.0)])
        let data = makeData(columns: [colA, colB], rows: [row])
        let tableRow = NotebookTableRow(student: row.student, row: row, groupName: "Sin grupo")

        // Comma argument separator + FOUR_LEVEL rescale: PROMEDIO(8, 10) = 9
        let avgWithComma = NotebookFormulaDisplay.display(
            formula: "PROMEDIO([col_a],[col_b])",
            item: tableRow,
            data: data,
            gradeDrafts: [:]
        )
        XCTAssertEqual(avgWithComma?.isError, false)
        XCTAssertEqual(avgWithComma?.text, NotebookFormulaDisplay.formatResult(9.0))

        // Comma decimal separator: 8 * 1,25 = 10
        let decimalComma = NotebookFormulaDisplay.display(
            formula: "[col_a] * 1,25",
            item: tableRow,
            data: data,
            gradeDrafts: [:]
        )
        XCTAssertEqual(decimalComma?.isError, false)
        XCTAssertEqual(decimalComma?.text, NotebookFormulaDisplay.formatResult(10.0))

        // Single '=' comparison operator matching FormulaEvaluator.kt
        let singleEquals = NotebookFormulaDisplay.display(
            formula: "SI([col_a] = 8; 10; 0)",
            item: tableRow,
            data: data,
            gradeDrafts: [:]
        )
        XCTAssertEqual(singleEquals?.isError, false)
        XCTAssertEqual(singleEquals?.text, NotebookFormulaDisplay.formatResult(10.0))
    }

    // MARK: - Multi-Cell Pending Debounced Save Queue

    func testPendingGradeSaveQueueKeepsMultipleCellsWithoutOverwriting() {
        var queue = NotebookPendingGradeSaveQueue<String>()

        queue.enqueue(studentId: 1, columnId: "col_a", column: "A", value: "7.5")
        queue.enqueue(studentId: 2, columnId: "col_a", column: "A", value: "8.0")
        queue.enqueue(studentId: 1, columnId: "col_b", column: "B", value: "9.0")
        // Re-editing cell (1, col_a) replaces only that cell.
        queue.enqueue(studentId: 1, columnId: "col_a", column: "A", value: "7.8")

        XCTAssertEqual(queue.count, 3)

        // Flushing a single cell leaves the other two intact.
        let flushedSingle = queue.takeMatching(studentId: 2, columnId: "col_a")
        XCTAssertEqual(flushedSingle.count, 1)
        XCTAssertEqual(flushedSingle.first?.value, "8.0")
        XCTAssertEqual(queue.count, 2)

        // Flushing all drains remaining cells in insertion order.
        let flushedRest = queue.takeAll()
        XCTAssertEqual(flushedRest.map { "\($0.studentId)|\($0.columnId)=\($0.value)" }, [
            "1|col_a=7.8",
            "1|col_b=9.0",
        ])
        XCTAssertTrue(queue.isEmpty)
    }

    func testPendingGradeSaveQueueTakeMatchingNilColumnFlushesAllColumnsForStudentOnly() {
        var queue = NotebookPendingGradeSaveQueue<String>()

        queue.enqueue(studentId: 1, columnId: "col_a", column: "A", value: "6")
        queue.enqueue(studentId: 2, columnId: "col_a", column: "A", value: "9")
        queue.enqueue(studentId: 1, columnId: "col_b", column: "B", value: "7")

        let student1Entries = queue.takeMatching(studentId: 1, columnId: nil)
        XCTAssertEqual(student1Entries.map(\.columnId), ["col_a", "col_b"])
        XCTAssertEqual(queue.count, 1)

        let remaining = queue.takeAll()
        XCTAssertEqual(remaining.count, 1)
        XCTAssertEqual(remaining.first?.studentId, 2)
    }

    // MARK: - Helpers

    private var trace: AuditTrace {
        let now = Instant.companion.fromEpochMilliseconds(epochMilliseconds: 0)
        return AuditTrace(
            authorUserId: nil,
            createdAt: now,
            updatedAt: now,
            associatedGroupId: nil,
            deviceId: nil,
            syncVersion: 0
        )
    }

    private func makeColumn(
        id: String,
        title: String,
        type: NotebookColumnType = .numeric,
        scaleKind: NotebookScaleKind = .tenPoint,
        formula: String? = nil
    ) -> NotebookColumnDefinition {
        NotebookColumnDefinition(
            id: id,
            title: title,
            type: type,
            categoryKind: .evaluation,
            instrumentKind: .writtenTest,
            inputKind: .numeric010,
            evaluationId: nil,
            rubricId: nil,
            formula: formula,
            weight: 1.0,
            dateEpochMs: nil,
            unitOrSituation: nil,
            competencyCriteriaIds: [],
            scaleKind: scaleKind,
            tabIds: [],
            sessions: [],
            sharedAcrossTabs: true,
            colorHex: nil,
            iconName: nil,
            order: 0,
            widthDp: 112,
            categoryId: nil,
            ordinalLevels: [],
            availableIcons: [],
            countsTowardAverage: true,
            isPinned: false,
            isHidden: false,
            visibility: .visible,
            isLocked: false,
            isTemplate: false,
            emptyCellPolicy: .excludeFromAverage,
            trace: trace
        )
    }

    private func makeRow(studentId: Int64, grades: [(String, Double)]) -> NotebookRow {
        let student = Student(
            id: studentId,
            firstName: "Alumno",
            lastName: "\(studentId)",
            email: nil,
            photoPath: nil,
            isInjured: false,
            sex: .unspecified,
            sexSource: .unknown,
            birthDate: nil,
            trace: trace
        )
        let persistedGrades = grades.enumerated().map { index, item in
            Grade(
                id: Int64(index + 1),
                classId: 1,
                studentId: studentId,
                columnId: item.0,
                evaluationId: nil,
                value: KotlinDouble(value: item.1),
                evidence: nil,
                evidencePath: nil,
                rubricSelections: nil,
                trace: trace
            )
        }
        return NotebookRow(
            student: student,
            cells: [],
            weightedAverage: nil,
            averageExplanation: nil,
            persistedCells: [],
            persistedGrades: persistedGrades,
            evaluationExplanation: nil
        )
    }

    private func makeData(columns: [NotebookColumnDefinition], rows: [NotebookRow]) -> NotebookUiStateData {
        let sheet = NotebookSheet(
            classId: 1,
            tabs: [],
            columns: columns,
            columnCategories: [],
            rows: rows,
            workGroups: [],
            workGroupMembers: [],
            insights: []
        )
        return NotebookUiStateData(
            sheet: sheet,
            selectedColumnIds: [],
            isColumnSelectionMode: false,
            rubricEvaluationTarget: nil,
            activeCellEditor: nil,
            activeCell: nil,
            numericDrafts: [:],
            textDrafts: [:],
            checkDrafts: [:],
            workGroups: [],
            workGroupMembers: []
        )
    }
}
