import SwiftUI
import MiGestorKit

@MainActor
enum NotebookKeyboardSession {
    private static var moveWithoutEditing = false

    static func requestMoveWithoutEditing() {
        moveWithoutEditing = true
    }

    static func consumeMoveWithoutEditing() -> Bool {
        let value = moveWithoutEditing
        moveWithoutEditing = false
        return value
    }
}

@MainActor
enum NotebookKeyboardEditBuffer {
    private static var capturedCellId: String?
    private(set) static var text = ""

    static func isCapturing(_ cellId: String) -> Bool {
        capturedCellId == cellId
    }

    static func replace(cellId: String, text: String) {
        capturedCellId = cellId
        self.text = text
        post(cellId: cellId, command: "set", text: text, direction: nil)
    }

    static func append(cellId: String, character: String) {
        guard capturedCellId == cellId else { return }
        text += character
        post(cellId: cellId, command: "set", text: text, direction: nil)
    }

    static func cancel(cellId: String) {
        guard capturedCellId == cellId else { return }
        capturedCellId = nil
        text = ""
        post(cellId: cellId, command: "cancel", text: nil, direction: nil)
    }

    static func finish(cellId: String, text committed: String) {
        guard capturedCellId == cellId else { return }
        capturedCellId = nil
        text = ""
        post(cellId: cellId, command: "sync", text: committed, direction: nil)
    }

    private static func post(cellId: String, command: String, text: String?, direction: String?) {
        var info: [String: String] = ["cellId": cellId, "command": command]
        if let text { info["text"] = text }
        if let direction { info["direction"] = direction }
        NotificationCenter.default.post(name: .notebookKeyboardEdit, object: nil, userInfo: info)
    }
}

/// Un solo observador de avisos para todo el grid (antes: 2 `onReceive` por celda).
/// Las celdas se registran al aparecer y se dan de baja al desaparecer.
@MainActor
final class NotebookCellNoticeRouter {
    static let shared = NotebookCellNoticeRouter()

    private struct Entry {
        let cellId: String
        let onBackground: () -> Void
        let onKeyboardEdit: (Notification) -> Void
    }

    private var entries: [UUID: Entry] = [:]
    private var observers: [NSObjectProtocol] = []

    private init() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .appleAppDidEnterBackground, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleBackground() }
        })
        observers.append(center.addObserver(forName: .notebookKeyboardEdit, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated { self?.handleKeyboardEdit(note) }
        })
    }

    func register(token: UUID, cellId: String, onBackground: @escaping () -> Void, onKeyboardEdit: @escaping (Notification) -> Void) {
        entries[token] = Entry(cellId: cellId, onBackground: onBackground, onKeyboardEdit: onKeyboardEdit)
    }

    func unregister(token: UUID) {
        entries[token] = nil
    }

    private func handleBackground() {
        // Solo guardan las celdas con edición pendiente; el resto sale sin hacer nada.
        for entry in Array(entries.values) { entry.onBackground() }
    }

    private func handleKeyboardEdit(_ note: Notification) {
        guard let id = note.userInfo?["cellId"] as? String else { return }
        for entry in Array(entries.values) where entry.cellId == id { entry.onKeyboardEdit(note) }
    }
}

extension Notification.Name {
    static let notebookKeyboardEdit = Notification.Name("notebook.keyboard.edit")
}

func notebookColumnAcceptsGradeKeyboard(_ column: NotebookColumnDefinition) -> Bool {
    guard !column.isLocked, column.type == .numeric else { return false }
    guard !column.inputKind.isStructuredInstrument else { return false }
    if column.instrumentKind == .physicalTest,
       column.inputKind == .time || column.inputKind == .distance || column.inputKind == .repetitions {
        return false
    }
    return true
}

extension NotebookModuleView {
    func cellFocusId(studentId: Int64, columnId: String) -> String {
        "\(studentId)|\(columnId)"
    }

    func presentFormulaEditor(for column: NotebookColumnDefinition) {
        formulaDraft = column.formula ?? ""
        formulaAIPrompt = ""
        formulaAIMessage = nil
        isFormulaAIGenerating = false
        focusedCellId = nil
        activeChoiceCellId = nil
        formulaEditRequest = NotebookFormulaEditRequest(columnId: column.id)
    }

    func saveFormula(_ column: NotebookColumnDefinition) {
        let trimmed = formulaDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = bridge.notebookState as? NotebookUiStateData else { return }
        let validation = NotebookFormulaEditorValidator.validate(
            formula: trimmed,
            targetColumn: column,
            availableColumns: data.sheet.columns,
            formulaColumns: data.sheet.columns.filter { $0.type == .calculated },
            previewRow: data.sheet.rows.first
        )
        guard validation.isValid else {
            formulaAIMessage = validation.errors.first?.message ?? "Revisa la fórmula antes de guardar."
            return
        }
        saveColumnMutation(
            column,
            formula: trimmed.isEmpty ? nil : trimmed,
            updatesFormula: true
        )
        formulaEditRequest = nil
        showToast(trimmed.isEmpty ? "Fórmula eliminada" : "Fórmula actualizada")
    }

    func generateFormulaWithAI(column: NotebookColumnDefinition, data: NotebookUiStateData) {
        let prompt = formulaAIPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        isFormulaAIGenerating = true
        formulaAIMessage = nil
        let columns = formulaReferenceColumns(for: column, data: data)
        let currentFormula = formulaDraft
        Task {
            do {
                let generation = try await formulaAIOrchestrator.generateWithTrace(
                    .formulaSuggestion(prompt, currentFormula, columns),
                    dataSource: "Cuaderno · fórmula asistida",
                    includedEvidence: columns.map(\.title)
                )
                guard case .formulaSuggestion(let formula) = generation.result else { return }
                await MainActor.run {
                    formulaDraft = formula
                    formulaAIMessage = generation.metadata.audit.usedFallback ? "Propuesta por reglas insertada. Revísala antes de guardar." : "Propuesta insertada. Revísala antes de guardar."
                    isFormulaAIGenerating = false
                }
            } catch {
                await MainActor.run {
                    formulaAIMessage = error.localizedDescription
                    isFormulaAIGenerating = false
                }
            }
        }
    }

    func openRubricIndividual(column: NotebookColumnDefinition, item: NotebookTableRow) {
        guard let rubricId = column.rubricId?.int64Value,
              let evaluationId = column.evaluationId?.int64Value else {
            showToast("Esta columna no tiene rúbrica/evaluación asociada.", style: .warning)
            return
        }
        let classId: Int64
        if let data = bridge.notebookState as? NotebookUiStateData {
            pendingRubricStudentOrder = filteredRows(data: data).map { $0.student.id }
            classId = data.sheet.classId
        } else {
            pendingRubricStudentOrder = [item.student.id]
            classId = bridge.notebookViewModel.currentClassId?.int64Value ?? 0
        }
        pendingRubricColumnId = column.id
        pendingRubricCurrentStudentId = item.student.id
        bridge.startRubricEvaluationCoordinator(
            columnId: column.id,
            rubricId: rubricId,
            classId: classId,
            evaluationId: evaluationId,
            studentIds: pendingRubricStudentOrder,
            currentStudentId: item.student.id
        )
        withAnimation(uiFeatureFlags.animation(.spring(response: 0.18, dampingFraction: 0.9))) {
            focusedCellId = nil
            activeChoiceCellId = nil
            inspectorSelection = NotebookInspectorSelection(studentId: item.student.id, columnId: column.id)
        }
        DispatchQueue.main.async {
            bridge.closeBulkRubricEvaluation()
            bridge.openRubricEvaluationFromNotebook(
                studentId: item.student.id,
                columnId: column.id,
                rubricId: rubricId,
                evaluationId: evaluationId
            )
        }
    }

    func openNextRubricStudentIfPossible() {
        guard let data = bridge.notebookState as? NotebookUiStateData else {
            resetPendingRubricSequence()
            bridge.closeRubricEvaluation()
            return
        }

        let visibleStudentIds = filteredRows(data: data).map { $0.student.id }
        switch bridge.advanceRubricEvaluationToNextStudent(visibleStudentIds: visibleStudentIds) {
        case .openedNext(let studentId, _):
            pendingRubricCurrentStudentId = studentId
            pendingRubricColumnId = bridge.rubricEvaluationCoordinator.context?.columnId
            pendingRubricStudentOrder = bridge.rubricEvaluationCoordinator.context?.studentIds ?? visibleStudentIds
            if let columnId = pendingRubricColumnId {
                inspectorSelection = NotebookInspectorSelection(studentId: studentId, columnId: columnId)
            }
        case .completed(let summary):
            resetPendingRubricSequence()
            showToast("Rúbrica completada para \(summary.evaluatedCount) alumno\(summary.evaluatedCount == 1 ? "" : "s").")
        case .closed:
            resetPendingRubricSequence()
        }
    }

    func resetPendingRubricSequence() {
        pendingRubricColumnId = nil
        pendingRubricCurrentStudentId = nil
        pendingRubricStudentOrder = []
        bridge.isNotebookRubricAutoAdvanceActive = false
        bridge.rubricEvaluationCoordinator.reset()
    }

    func openRubricBulk(column: NotebookColumnDefinition, data: NotebookUiStateData) {
        guard let evaluationId = column.evaluationId?.int64Value,
              let rubricId = column.rubricId?.int64Value else {
            showToast("Esta columna no tiene una rúbrica asociada", style: .warning)
            return
        }
        focusedCellId = nil
        activeChoiceCellId = nil
        bridge.startBulkRubricEvaluation(
            classId: data.sheet.classId,
            evaluationId: evaluationId,
            rubricId: rubricId,
            columnId: column.id,
            tabId: activeNotebookTabId(data: data)
        )
    }

    /// Abre la evaluación masiva de una lista de cotejo/rejilla para los alumnos visibles.
    func openStructuredBulk(column: NotebookColumnDefinition, data: NotebookUiStateData) {
        focusedCellId = nil
        activeChoiceCellId = nil
        let activeGroups = NotebookWorkGroupPolicy.activeGroups(
            groups: data.sheet.workGroups,
            members: data.sheet.workGroupMembers,
            tabs: data.sheet.tabs,
            activeTabId: activeNotebookTabId(data: data),
            mode: groupByWorkGroupMode == NotebookWorkGroupPolicy.modeNone
                ? NotebookWorkGroupPolicy.modeGeneral
                : groupByWorkGroupMode
        )
        var groupByStudentId: [Int64: (name: String, order: Int)] = [:]
        for (index, group) in activeGroups.enumerated() {
            let memberIds = NotebookWorkGroupPolicy.memberIds(
                group: group,
                members: data.sheet.workGroupMembers
            )
            for studentId in memberIds where groupByStudentId[studentId] == nil {
                groupByStudentId[studentId] = (name: group.name, order: index)
            }
        }
        let students = filteredRows(data: data).map { row in
            let groupInfo = groupByStudentId[row.student.id]
            return StructuredInstrumentBulkRequest.Student(
                id: row.student.id,
                name: "\(row.student.firstName) \(row.student.lastName)",
                sortName: "\(row.student.lastName) \(row.student.firstName)",
                workGroupName: groupInfo?.name,
                workGroupOrder: groupInfo?.order ?? .max
            )
        }
        structuredBulkRequest = StructuredInstrumentBulkRequest(
            id: "\(data.sheet.classId)-\(column.id)",
            classId: data.sheet.classId,
            columnId: column.id,
            title: column.title,
            students: students,
            initialGroupByWorkGroup: groupByWorkGroup
        )
    }

    func navigateFromFocused(direction: NotebookNavigationDirection, data: NotebookUiStateData) {
        let currentCellId = focusedCellId ?? activeChoiceCellId
        guard let currentCellId else { return }
        let parts = currentCellId.split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2,
              let studentId = Int64(parts[0]),
              let column = data.sheet.columns.first(where: { $0.id == parts[1] }) else {
            return
        }
        navigateCell(
            from: studentId,
            column: column,
            direction: direction,
            rows: filteredRows(data: data),
            segments: displaySegments(data: data).filter { !isFixedSegment($0) }
        )
    }

    func handleNotebookGridKey(_ command: NotebookGridKeyCommand, data: NotebookUiStateData) {
        switch command {
        case .copy:
            copySelectedCell(data: data)
        case .paste:
            pasteIntoSelectedCell(data: data)
        case .clear:
            clearOrBackspaceSelectedCell(data: data)
        case .move(let direction):
            moveKeyboardSelection(direction: direction, data: data)
        case .edit:
            beginKeyboardEdit(data: data)
        case .cancel:
            cancelKeyboardCapture()
        case .type(let text):
            typeIntoSelectedGrade(text, data: data)
        }
    }

    private func clearOrBackspaceSelectedCell(data: NotebookUiStateData) {
        if let captureId = keyboardCaptureCellId {
            let shortened = String(NotebookKeyboardEditBuffer.text.dropLast())
            NotebookKeyboardEditBuffer.replace(cellId: captureId, text: shortened)
            return
        }
        clearSelectedCell(data: data)
    }

    func moveKeyboardSelection(direction: NotebookNavigationDirection, data: NotebookUiStateData) {
        if keyboardCaptureCellId != nil {
            commitCapturedGrade(direction: direction, data: data)
            return
        }
        let rows = filteredRows(data: data)
        let segments = displaySegments(data: data).filter { !isFixedSegment($0) }
        let columns = navigableColumns(in: segments)
        guard !rows.isEmpty, !columns.isEmpty else { return }

        guard let selection = inspectorSelection,
              let column = data.sheet.columns.first(where: { $0.id == selection.columnId }),
              rows.contains(where: { $0.student.id == selection.studentId }) else {
            applyKeyboardSelection(studentId: rows[0].student.id, columnId: columns[0].id)
            return
        }

        NotebookKeyboardSession.requestMoveWithoutEditing()
        navigateCell(
            from: selection.studentId,
            column: column,
            direction: direction,
            rows: rows,
            segments: segments
        )
        notebookGridKeyboardFocused = true
    }

    func beginKeyboardEdit(data: NotebookUiStateData) {
        if keyboardCaptureCellId != nil {
            moveKeyboardSelection(direction: navigationDirection, data: data)
            return
        }
        guard let selection = inspectorSelection,
              let column = data.sheet.columns.first(where: { $0.id == selection.columnId }),
              notebookColumnAcceptsGradeKeyboard(column) else { return }
        let id = cellFocusId(studentId: selection.studentId, columnId: column.id)
        notebookGridKeyboardFocused = false
        focusMode = .editing
        focusedCellId = id
    }

    func cancelKeyboardCapture() {
        guard let captureId = keyboardCaptureCellId else { return }
        NotebookKeyboardEditBuffer.cancel(cellId: captureId)
        keyboardCaptureCellId = nil
        notebookGridKeyboardFocused = true
    }

    func commitCapturedGrade(direction: NotebookNavigationDirection?, data: NotebookUiStateData) {
        guard let captureId = keyboardCaptureCellId else { return }
        let parts = captureId.split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2,
              let studentId = Int64(parts[0]),
              let column = data.sheet.columns.first(where: { $0.id == parts[1] }),
              let item = filteredRows(data: data).first(where: { $0.student.id == studentId }) else {
            NotebookKeyboardEditBuffer.cancel(cellId: captureId)
            keyboardCaptureCellId = nil
            return
        }

        var text = NotebookKeyboardEditBuffer.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.count > 1, text.hasSuffix(",") || text.hasSuffix(".") {
            text.removeLast()
        }
        let previous = displayValue(for: item, column: column)
        NotebookKeyboardEditBuffer.finish(cellId: captureId, text: text)
        keyboardCaptureCellId = nil

        if previous != text {
            recordCellUndo(
                studentId: studentId,
                column: column,
                previousValue: previous,
                previousDisplayLabel: previous
            )
            bridge.saveColumnGrade(studentId: studentId, column: column, value: text)
            reloadNotebookRow(studentId)
        }

        if let direction {
            NotebookKeyboardSession.requestMoveWithoutEditing()
            navigateCell(
                from: studentId,
                column: column,
                direction: direction,
                rows: filteredRows(data: data),
                segments: displaySegments(data: data).filter { !isFixedSegment($0) }
            )
        }
        notebookGridKeyboardFocused = true
    }

    func commitKeyboardCaptureInPlace() {
        guard let data = bridge.notebookState as? NotebookUiStateData else {
            cancelKeyboardCapture()
            return
        }
        commitCapturedGrade(direction: nil, data: data)
    }

    func typeIntoSelectedGrade(_ raw: String, data: NotebookUiStateData) {
        guard let selection = inspectorSelection,
              let column = data.sheet.columns.first(where: { $0.id == selection.columnId }),
              notebookColumnAcceptsGradeKeyboard(column) else { return }
        let id = cellFocusId(studentId: selection.studentId, columnId: column.id)
        if keyboardCaptureCellId == id {
            NotebookKeyboardEditBuffer.append(cellId: id, character: raw)
            return
        }
        let seed = (raw == "," || raw == ".") ? "0\(raw)" : raw
        keyboardCaptureCellId = id
        NotebookKeyboardEditBuffer.replace(cellId: id, text: seed)
        notebookGridKeyboardFocused = true
    }

    func applyKeyboardSelection(studentId: Int64, columnId: String) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            inspectorSelection = NotebookInspectorSelection(studentId: studentId, columnId: columnId)
            selectedCellRange = NotebookCellRange(columnId: columnId, anchorStudentId: studentId, endStudentId: studentId)
            focusedCellId = nil
            activeChoiceCellId = nil
            focusMode = .normal
        }
        notebookGridKeyboardFocused = true
    }

    func navigableColumns(in segments: [NotebookDisplaySegment]) -> [NotebookColumnDefinition] {
        segments.compactMap { segment in
            guard case .column(let candidate) = segment else { return nil }
            return candidate
        }
    }

    func navigateCell(
        from studentId: Int64,
        column: NotebookColumnDefinition,
        direction: NotebookNavigationDirection,
        rows: [NotebookTableRow],
        segments: [NotebookDisplaySegment]
    ) {
        let moveWithoutEditing = NotebookKeyboardSession.consumeMoveWithoutEditing()
        let navigableColumns = navigableColumns(in: segments)

        guard !rows.isEmpty,
              !navigableColumns.isEmpty,
              let currentRowIndex = rows.firstIndex(where: { $0.student.id == studentId }),
              let currentColumnIndex = navigableColumns.firstIndex(where: { $0.id == column.id }) else {
            return
        }

        var nextRowIndex = currentRowIndex
        var nextColumnIndex = currentColumnIndex
        switch direction {
        case .up:
            nextRowIndex = max(currentRowIndex - 1, 0)
        case .down:
            nextRowIndex = min(currentRowIndex + 1, rows.count - 1)
        case .left:
            nextColumnIndex = max(currentColumnIndex - 1, 0)
        case .right:
            nextColumnIndex = min(currentColumnIndex + 1, navigableColumns.count - 1)
        }

        let nextStudentId = rows[nextRowIndex].student.id
        let nextColumn = navigableColumns[nextColumnIndex]
        let nextCellId = cellFocusId(studentId: nextStudentId, columnId: nextColumn.id)

        // Con la virtualización de filas, la celda destino puede no estar materializada:
        // se desplaza antes de enfocar para no perder el foco al bajar. Se mira antes del
        // scroll si la fila ya estaba montada: si lo estaba, sigue montada tras él.
        let targetRowWasMounted = gridScrollProxy.isRowMounted?(nextRowIndex) ?? false
        gridScrollProxy.scrollToRow?(nextRowIndex)
        navigationFocusWorkItem?.cancel()
        navigationFocusWorkItem = nil

        if moveWithoutEditing {
            applyKeyboardSelection(studentId: nextStudentId, columnId: nextColumn.id)
            return
        }

        inspectorSelection = NotebookInspectorSelection(studentId: nextStudentId, columnId: nextColumn.id)
        focusedCellId = nil
        activeChoiceCellId = nil

        let workItem = DispatchWorkItem {
            if nextColumn.type == .ordinal || nextColumn.type == .attendance || nextColumn.categoryKind == .attendance {
                activeChoiceCellId = nextCellId
            } else if nextColumn.type != .calculated && nextColumn.type != .rubric && nextColumn.type != .check {
                focusedCellId = nextCellId
            }
        }
        navigationFocusWorkItem = workItem
        if targetRowWasMounted {
            // Fila ya pintada: foco en la vuelta siguiente del bucle principal, sin
            // espera fija (basta con separar el `focusedCellId = nil` de arriba).
            DispatchQueue.main.async(execute: workItem)
        } else {
            // Respaldo: la fila destino aún no existe (fuera de la ventana virtualizada,
            // o viewport sin medir, donde `scrollToRow` no hace nada). Se deja tiempo a
            // que el scroll publique la ventana nueva y SwiftUI monte la fila.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: workItem)
        }
    }

}
