import SwiftUI
import PhotosUI
import MiGestorKit
#if canImport(AppKit)
import AppKit
#endif

enum NotebookSignalsReload {
    static let failureMessage = "No se pudo actualizar el pase del cuaderno. Se mantiene lo que ya ves."

    static func map<Key: Hashable, Value>(loaded: [Key: Value]?, previous: [Key: Value], sameClass: Bool) -> [Key: Value] {
        if let loaded { return loaded }
        return sameClass ? previous : [:]
    }

    static func ids<T: Hashable>(loaded: Set<T>?, previous: Set<T>, sameClass: Bool) -> Set<T> {
        if let loaded { return loaded }
        return sameClass ? previous : []
    }
}

/// Si falla crear el seguimiento desde el plano, el aviso debe quedar visible en español
/// (sin fingir que se guardó la incidencia).
enum NotebookFollowUpSaveGate {
    static let saveFailureMessage =
        "No se pudo crear el seguimiento. Pulsa otra vez para reintentar."

    static func failureMessage(detail: String) -> String {
        let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return saveFailureMessage }
        return "\(saveFailureMessage) \(trimmed)"
    }
}

extension NotebookModuleView {
    func syncInspectorDraft() {
        guard let selection = inspectorSelection,
              let data = bridge.notebookState as? NotebookUiStateData,
              let item = filteredRows(data: data).first(where: { $0.student.id == selection.studentId }) else {
            inspectorState.resetDrafts()
            return
        }
        let persisted = item.row.persistedCells.first(where: { $0.columnId == selection.columnId })
        inspectorNoteDraft = persisted?.annotation?.note ?? ""
        inspectorIconDraft = persisted?.annotation?.icon ?? persisted?.iconValue ?? ""
        inspectorAttachmentUris = persisted?.annotation?.attachmentUris ?? []
    }

    /// Lanza una sola recarga de señales a la vez: cancela la anterior (p. ej. al cambiar de grupo
    /// coinciden onAppear, onChange y .task) y evita aplicar resultados de una petición vieja.
    func scheduleNotebookSignalsRefresh() {
        signalsRefreshTask?.cancel()
        signalsRefreshTask = Task { await refreshNotebookSignals() }
    }

    func refreshNotebookSignals() async {
        guard let classId = selectedClassId ?? bridge.notebookViewModel.currentClassId?.int64Value else { return }
        async let attendanceResult = try? bridge.attendanceRecords(for: classId, on: Date())
        async let incidentsResult = try? bridge.incidents(for: classId)
        async let supportMeasureResult = try? bridge.activeSupportMeasureStudentIds()

        let attendance = await attendanceResult
        let incidents = await incidentsResult
        let supportMeasureStudentIds = await supportMeasureResult
        let requestedId = classId
        let sameClass = notebookSignalsClassId == requestedId

        await MainActor.run {
            guard !Task.isCancelled else { return }
            guard (selectedClassId ?? bridge.notebookViewModel.currentClassId?.int64Value) == requestedId else { return }
            if attendance == nil || incidents == nil || supportMeasureStudentIds == nil {
                bridge.status = NotebookSignalsReload.failureMessage
            }
            let loadedAttendance = attendance.map { records in
                Dictionary(records.map { ($0.studentId, $0.status) }, uniquingKeysWith: { _, latest in latest })
            }
            let loadedIncidents = incidents.map { records in
                Dictionary(grouping: records.compactMap { $0.studentId?.int64Value }, by: { $0 }).mapValues(\.count)
            }
            todayAttendanceByStudentId = NotebookSignalsReload.map(
                loaded: loadedAttendance,
                previous: todayAttendanceByStudentId,
                sameClass: sameClass
            )
            incidentCountByStudentId = NotebookSignalsReload.map(
                loaded: loadedIncidents,
                previous: incidentCountByStudentId,
                sameClass: sameClass
            )
            activeSupportMeasureStudentIds = NotebookSignalsReload.ids(
                loaded: supportMeasureStudentIds,
                previous: activeSupportMeasureStudentIds,
                sameClass: sameClass
            )
            if attendance != nil || incidents != nil || supportMeasureStudentIds != nil {
                notebookSignalsClassId = requestedId
            }
        }
    }

    func attendanceStatusText(for studentId: Int64) -> String {
        todayAttendanceByStudentId[studentId] ?? "Sin pasar"
    }

    func isStudentInjured(_ student: Student) -> Bool {
        localInjuryStatuses[student.id] ?? student.isInjured
    }

    func markAttendance(for studentId: Int64, status: String) async {
        guard let classId = selectedClassId ?? bridge.notebookViewModel.currentClassId?.int64Value else { return }
        let canonicalStatus = NotebookAttendanceStatus.canonical(status)
        do {
            try await bridge.saveAttendance(studentId: studentId, classId: classId, on: Date(), status: canonicalStatus)
            await refreshNotebookSignals()
        } catch {
        }
    }

    @MainActor
    func toggleStudentInjuryStatus(_ student: Student) async {
        guard let classId = selectedClassId ?? bridge.notebookViewModel.currentClassId?.int64Value else { return }
        let previousValue = isStudentInjured(student)
        let newValue = !previousValue
        localInjuryStatuses[student.id] = newValue
        reloadNotebookRow(student.id)
        do {
            try await bridge.updateStudentInjuryStatus(
                studentId: student.id,
                isInjured: newValue,
                classId: classId
            )
            await bridge.selectStudentsClass(classId: classId)
            reloadNotebookRow(student.id)
            showToast(newValue ? "Alumno marcado con lesión" : "Lesión retirada")
        } catch {
            localInjuryStatuses[student.id] = previousValue
            reloadNotebookRow(student.id)
            showToast("No se pudo actualizar la lesión", style: .warning)
        }
    }

    func requestMarkAllVisibleStudentsPresent(data: NotebookUiStateData) {
        let visibleRows = filteredRows(data: data)
        guard !visibleRows.isEmpty else { return }
        if visibleRows.count > 5 {
            isMarkAllPresentDialogPresented = true
        } else {
            markAllVisibleStudentsPresent(data: data)
        }
    }

    func markAllVisibleStudentsPresent(data: NotebookUiStateData) {
        let visibleRows = filteredRows(data: data)
        guard !visibleRows.isEmpty,
              let classId = selectedClassId ?? bridge.notebookViewModel.currentClassId?.int64Value else { return }
        Task {
            let drafts = visibleRows.map { row in
                KmpBridge.AttendanceDraft(
                    studentId: row.student.id,
                    classId: classId,
                    date: Date(),
                    status: NotebookAttendanceStatus.present,
                    note: "",
                    hasIncident: false,
                    followUpRequired: nil,
                    sessionId: nil
                )
            }
            do {
                try await bridge.saveAttendanceBatch(records: drafts)
                await refreshNotebookSignals()
                await MainActor.run {
                    showToast("\(visibleRows.count) alumnos marcados como presentes")
                }
            } catch {
                await MainActor.run {
                    showToast("No se pudo marcar asistencia", style: .warning)
                }
            }
        }
    }

    func requestFillColumnFromSelectedCell(data: NotebookUiStateData) {
        guard let selected = selectedNotebookCell(data: data) else {
            showToast("Selecciona una celda para rellenar la columna", style: .warning)
            return
        }
        guard isToolbarEditableCellColumn(selected.column) else {
            showToast("Esta columna se edita desde su acción específica", style: .warning)
            return
        }
        let rows = filteredRows(data: data)
        let sourceStudentId = selectedCellRange?.anchorStudentId ?? selected.selection.studentId
        let otherRowsCount = fillTargetRows(rows: rows, columnId: selected.column.id, sourceStudentId: sourceStudentId).count
        guard otherRowsCount > 0 else {
            showToast("No hay más alumnos visibles para rellenar", style: .warning)
            return
        }
        if otherRowsCount > 5 {
            isFillColumnDialogPresented = true
        } else {
            fillColumnFromSelectedCell(data: data)
        }
    }

    func fillColumnFromSelectedCell(data: NotebookUiStateData) {
        guard let selected = selectedNotebookCell(data: data) else { return }
        let column = selected.column
        let rows = filteredRows(data: data)
        let sourceStudentId = selectedCellRange?.anchorStudentId ?? selected.selection.studentId
        let sourceRow = rows.first(where: { $0.student.id == sourceStudentId }) ?? selected.row
        let value = displayValue(for: sourceRow, column: column)
        let targetRows = fillTargetRows(rows: rows, columnId: column.id, sourceStudentId: sourceStudentId)
        guard !targetRows.isEmpty else { return }

        var changes: [NotebookCellUndoChange] = []
        for row in targetRows {
            let previousValue = displayValue(for: row, column: column)
            guard previousValue != value else { continue }
            changes.append(
                NotebookCellUndoChange(
                    studentId: row.student.id,
                    column: column,
                    previousValue: previousValue,
                    previousDisplayLabel: nil
                )
            )
            bridge.saveColumnGrade(studentId: row.student.id, column: column, value: value)
            reloadNotebookRow(row.student.id)
        }
        recordCellUndoBatch(changes)
        showToast(changes.isEmpty ? "Todas las celdas ya tenían ese valor" : "Rellenadas \(changes.count) celdas")
    }

    func fillTargetRows(rows: [NotebookTableRow], columnId: String, sourceStudentId: Int64) -> [NotebookTableRow] {
        if let range = selectedCellRange,
           range.columnId == columnId,
           let start = rows.firstIndex(where: { $0.student.id == range.anchorStudentId }),
           let end = rows.firstIndex(where: { $0.student.id == range.endStudentId }) {
            let slice = rows[min(start, end)...max(start, end)]
            if slice.count > 1 {
                return slice.filter { $0.student.id != sourceStudentId }
            }
        }
        return rows.filter { $0.student.id != sourceStudentId }
    }

    func cellIsInsideGradeRange(studentId: Int64, columnId: String, rows: [NotebookTableRow]) -> Bool {
        if let bounds = gridNavigationContext.selectedRangeBounds, bounds.columnId == columnId {
            guard let index = rows.firstIndex(where: { $0.student.id == studentId }) else { return false }
            return index >= bounds.lower && index <= bounds.upper
        }
        guard let range = selectedCellRange, range.columnId == columnId else { return false }
        guard let start = rows.firstIndex(where: { $0.student.id == range.anchorStudentId }),
              let end = rows.firstIndex(where: { $0.student.id == range.endStudentId }),
              let index = rows.firstIndex(where: { $0.student.id == studentId }) else {
            return false
        }
        return index >= min(start, end) && index <= max(start, end)
    }

    /// Resumen barato (un Int) de todo lo que, fuera de los datos de la fila, cambia su pintado:
    /// rango con shift, resaltados de columna/categoría, dirección de navegación, paridad de zebra
    /// (cambia al filtrar), nivel de riesgo, medida de apoyo y lesión.
    func notebookRowContextDigest(rows: [NotebookTableRow]) -> (Int, NotebookTableRow) -> Int {
        var rangeBounds: (columnId: String, lower: Int, upper: Int)?
        if let range = selectedCellRange,
           let start = rows.firstIndex(where: { $0.student.id == range.anchorStudentId }),
           let end = rows.firstIndex(where: { $0.student.id == range.endStudentId }) {
            rangeBounds = (range.columnId, min(start, end), max(start, end))
        }
        var base = Hasher()
        base.combine(selectedColumnId)
        base.combine(highlightedColumnId)
        base.combine(highlightedCategoryId)
        base.combine(navigationDirectionRaw)
        let baseDigest = base.finalize()
        let risks = riskLevelCache
        let supportIds = activeSupportMeasureStudentIds
        let injuries = localInjuryStatuses
        let attendance = todayAttendanceByStudentId
        return { index, item in
            let studentId = item.student.id
            var hasher = Hasher()
            hasher.combine(baseDigest)
            hasher.combine(index.isMultiple(of: 2))
            if let bounds = rangeBounds, index >= bounds.lower, index <= bounds.upper {
                hasher.combine(bounds.columnId)
            }
            hasher.combine(risks[studentId]?.rawValue)
            hasher.combine(supportIds.contains(studentId))
            hasher.combine(injuries[studentId] ?? item.student.isInjured)
            hasher.combine(attendance[studentId])
            return hasher.finalize()
        }
    }

    func notebookShiftClickIsDown() -> Bool {
        #if os(macOS)
        NSEvent.modifierFlags.contains(.shift)
        #else
        false
        #endif
    }

    func recordCellUndo(studentId: Int64, column: NotebookColumnDefinition, previousValue: String, previousDisplayLabel: String?) {
        recordCellUndoBatch([
            NotebookCellUndoChange(
                studentId: studentId,
                column: column,
                previousValue: previousValue,
                previousDisplayLabel: previousDisplayLabel
            )
        ])
    }

    func recordCellUndoBatch(_ changes: [NotebookCellUndoChange]) {
        guard !changes.isEmpty else { return }
        undoStack.append(NotebookCellUndoEntry(changes: changes))
        redoStack.removeAll()
        if undoStack.count > 10 {
            undoStack.removeFirst(undoStack.count - 10)
        }
        refreshNotebookEditMenu()
    }

    func undoLastCellChange() {
        restoreNotebookHistory(from: &undoStack, into: &redoStack, emptyMessage: "No hay cambios que deshacer", doneWord: "Deshecho")
    }

    func redoLastCellChange() {
        restoreNotebookHistory(from: &redoStack, into: &undoStack, emptyMessage: "No hay cambios que rehacer", doneWord: "Rehecho")
    }

    func restoreNotebookHistory(
        from source: inout [NotebookCellUndoEntry],
        into destination: inout [NotebookCellUndoEntry],
        emptyMessage: String,
        doneWord: String
    ) {
        guard let entry = source.popLast() else {
            showToast(emptyMessage, style: .warning)
            refreshNotebookEditMenu()
            return
        }
        // Las listas de cotejo se restauran por respuestas, en segundo plano. No tienen rehacer:
        // escribir su nota como texto dejaría las respuestas desalineadas.
        let structuredChanges = entry.changes.filter { $0.structuredSnapshot != nil }
        if !structuredChanges.isEmpty {
            restoreStructuredSnapshots(structuredChanges)
        }
        let rubricChanges = entry.changes.filter { $0.rubricSnapshot != nil }
        if !rubricChanges.isEmpty {
            restoreRubricSnapshots(rubricChanges)
        }
        let inverse = entry.changes.filter { $0.structuredSnapshot == nil && $0.rubricSnapshot == nil }.map { change -> NotebookCellUndoChange in
            let current = notebookHistoryDisplayValue(for: change)
            bridge.flushPendingColumnGradeSave(studentId: change.studentId, columnId: change.column.id)
            bridge.saveColumnGrade(studentId: change.studentId, column: change.column, value: change.previousValue)
            reloadNotebookRow(change.studentId)
            return NotebookCellUndoChange(
                studentId: change.studentId,
                column: change.column,
                previousValue: current,
                previousDisplayLabel: nil
            )
        }
        if !inverse.isEmpty {
            destination.append(NotebookCellUndoEntry(changes: inverse))
        }
        AppleInteractionFeedback.play(.success)
        if let first = entry.changes.first {
            withAnimation(reduceMotion ? nil : uiFeatureFlags.animation(.spring(response: 0.18, dampingFraction: 0.9))) {
                inspectorSelection = NotebookInspectorSelection(studentId: first.studentId, columnId: first.column.id)
                focusedCellId = nil
                activeChoiceCellId = nil
            }
        }
        if entry.changes.count > 1 {
            showToast("\(doneWord) el lote (\(entry.changes.count) celdas)")
        } else if let only = entry.changes.first {
            let label = only.previousDisplayLabel ?? only.previousValue
            showToast(label.isEmpty ? "\(doneWord)" : "\(doneWord): \(label)")
        }
        refreshNotebookEditMenu()
    }

    func notebookHistoryDisplayValue(for change: NotebookCellUndoChange) -> String {
        guard let data = bridge.notebookState as? NotebookUiStateData,
              let row = filteredRows(data: data).first(where: { $0.student.id == change.studentId }) else {
            return ""
        }
        return displayValue(for: row, column: change.column)
    }

    func refreshNotebookEditMenu() {
        let menu = NotebookEditMenuState.shared
        if let entry = undoStack.last {
            menu.undoTitle = notebookHistoryMenuTitle(prefix: "Deshacer", entry: entry)
            menu.canUndo = true
        } else {
            menu.undoTitle = "Deshacer"
            menu.canUndo = false
        }
        if let entry = redoStack.last {
            menu.redoTitle = notebookHistoryMenuTitle(prefix: "Rehacer", entry: entry)
            menu.canRedo = true
        } else {
            menu.redoTitle = "Rehacer"
            menu.canRedo = false
        }
    }

    func notebookHistoryMenuTitle(prefix: String, entry: NotebookCellUndoEntry) -> String {
        if entry.changes.count > 1 {
            return "\(prefix) \(entry.changes.count) notas"
        }
        guard let change = entry.changes.first else { return prefix }
        let name = notebookStudentFirstName(change.studentId)
        return name.isEmpty ? "\(prefix) nota" : "\(prefix) nota de \(name)"
    }

    func notebookStudentFirstName(_ studentId: Int64) -> String {
        guard let data = bridge.notebookState as? NotebookUiStateData,
              let student = data.sheet.rows.first(where: { $0.student.id == studentId })?.student else {
            return ""
        }
        let name = student.firstName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? student.fullName : name
    }

    func createFollowUp(for student: Student) async {
        guard let classId = selectedClassId ?? bridge.notebookViewModel.currentClassId?.int64Value else { return }
        do {
            _ = try await bridge.createIncident(
                classId: classId,
                studentId: student.id,
                title: "Seguimiento desde plano",
                detail: "Marcado desde el plano de clase del cuaderno."
            )
            try await bridge.saveAttendance(
                studentId: student.id,
                classId: classId,
                on: Date(),
                status: NotebookAttendanceStatus.canonical(todayAttendanceByStudentId[student.id] ?? NotebookAttendanceStatus.present),
                note: "Seguimiento abierto desde el plano.",
                hasIncident: true
            )
            await refreshNotebookSignals()
        } catch {
            bridge.status = NotebookFollowUpSaveGate.failureMessage(detail: error.localizedDescription)
        }
    }

    func importSelectedAttachment(from item: PhotosPickerItem) async {
        guard let data = try? await item.loadTransferable(type: Data.self),
              let classId = selectedClassId ?? bridge.notebookViewModel.currentClassId?.int64Value,
              let selection = inspectorSelection else { return }

        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("NotebookEvidence", isDirectory: true)
            .appendingPathComponent("\(classId)", isDirectory: true)
        guard let directory else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let filename = "\(selection.studentId)_\(selection.columnId)_\(Int(Date().timeIntervalSince1970)).jpg"
        let url = directory.appendingPathComponent(filename)
        do {
            try data.write(to: url, options: .atomic)
            await MainActor.run {
                inspectorAttachmentUris.append(url.path)
                selectedAttachmentPhoto = nil
            }
        } catch {
            await MainActor.run {
                selectedAttachmentPhoto = nil
            }
        }
    }

    func defaultSeatPositions(for rows: [NotebookTableRow]) -> [Int64: NotebookSeatPosition] {
        guard !rows.isEmpty else { return [:] }
        let columns = max(3, Int(ceil(sqrt(Double(rows.count)))))
        let horizontalStep = 0.76 / Double(max(columns - 1, 1))
        let verticalRows = Int(ceil(Double(rows.count) / Double(columns)))
        let verticalStep = 0.68 / Double(max(verticalRows - 1, 1))
        return Dictionary(uniqueKeysWithValues: rows.enumerated().map { index, item in
            let row = index / columns
            let column = index % columns
            let x = 0.12 + Double(column) * horizontalStep
            let y = 0.16 + Double(row) * verticalStep
            return (item.student.id, NotebookSeatPosition(x: x, y: y))
        })
    }

    func randomEligibleStudentId(from rows: [NotebookTableRow], data: NotebookUiStateData) -> Int64? {
        let presentRows = rows.filter { !attendanceStatusText(for: $0.student.id).localizedCaseInsensitiveContains("aus") }
        let eligibleRows = presentRows.isEmpty ? rows : presentRows
        guard !eligibleRows.isEmpty else { return nil }

        let participationColumns = data.sheet.columns.filter { $0.instrumentKind == .participation }
        guard !participationColumns.isEmpty else {
            return eligibleRows.map(\.student.id).randomElement()
        }

        // Aleatorio ponderado: prioriza a quienes tienen menos registros de participación.
        let weightedEntries = eligibleRows.map { row -> (studentId: Int64, weight: Double) in
            let recordCount = row.row.persistedCells.filter { cell in
                participationColumns.contains { $0.id == cell.columnId } &&
                    !(cell.textValue ?? cell.displayValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }.count
            return (row.student.id, 1.0 / Double(recordCount + 1))
        }

        let totalWeight = weightedEntries.reduce(0) { $0 + $1.weight }
        guard totalWeight > 0 else { return eligibleRows.map(\.student.id).randomElement() }

        var pick = Double.random(in: 0..<totalWeight)
        for entry in weightedEntries {
            if pick < entry.weight { return entry.studentId }
            pick -= entry.weight
        }
        return weightedEntries.last?.studentId
    }

    func gradableSeatingColumns(data: NotebookUiStateData) -> [NotebookColumnDefinition] {
        data.sheet.columns.filter { $0.type == .numeric && !$0.isLocked && $0.isVisibleInGrid }
    }

    func adjustSeatingGrade(studentId: Int64, column: NotebookColumnDefinition, delta: Double, data: NotebookUiStateData) {
        guard let row = filteredRows(data: data).first(where: { $0.student.id == studentId }) else { return }
        let currentText = displayValue(for: row, column: column)
        let current = Double(currentText.replacingOccurrences(of: ",", with: ".")) ?? 0
        var next = current + delta
        if column.inputKind == .numeric010 {
            next = min(10, max(0, next))
        }
        let rounded = (next * 100).rounded() / 100
        var formatted = String(format: "%.2f", rounded)
        while formatted.hasSuffix("0") { formatted.removeLast() }
        if formatted.hasSuffix(".") { formatted.removeLast() }

        recordCellUndo(studentId: studentId, column: column, previousValue: currentText, previousDisplayLabel: nil)
        bridge.saveColumnGrade(studentId: studentId, column: column, value: formatted)
        reloadNotebookRow(studentId)
        AppleInteractionFeedback.play(.selection)
    }

    func seatStorageKey() -> String? {
        guard let classId = selectedClassId ?? bridge.notebookViewModel.currentClassId?.int64Value else { return nil }
        return "notebook.seating.\(classId).\(bridge.selectedNotebookTabId ?? "all")"
    }

    func persistSeatPositions() {
        guard let key = seatStorageKey(),
              let encoded = try? JSONEncoder().encode(seatPositions) else { return }
        UserDefaults.standard.set(encoded, forKey: key)
    }

    func restoreSeatPositions() {
        guard let key = seatStorageKey() else {
            seatPositions = [:]
            return
        }
        if let data = UserDefaults.standard.data(forKey: key),
           let decoded = try? JSONDecoder().decode([Int64: NotebookSeatPosition].self, from: data) {
            seatPositions = decoded
        } else if let data = bridge.notebookState as? NotebookUiStateData {
            seatPositions = defaultSeatPositions(for: filteredRows(data: data))
        } else {
            seatPositions = [:]
        }
    }

    func toggleVoiceGradeDictation(data: NotebookUiStateData) {
        guard let selected = selectedNotebookCell(data: data), selected.column.type == .numeric else {
            showToast("Selecciona una celda numérica para dictar la nota", style: .warning)
            return
        }
        guard isToolbarEditableCellColumn(selected.column) else {
            showToast("Esta columna se edita desde su acción específica", style: .warning)
            return
        }
        voiceGradeDictationService.toggleListening { [self] grade in
            let previousValue = displayValue(for: selected.row, column: selected.column)
            var text = String(format: "%.2f", grade)
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
            recordCellUndo(studentId: selected.selection.studentId, column: selected.column, previousValue: previousValue, previousDisplayLabel: nil)
            bridge.saveColumnGrade(studentId: selected.selection.studentId, column: selected.column, value: text)
            reloadNotebookRow(selected.selection.studentId)
            showToast("Nota dictada: \(text)")
        }
    }

}

enum NotebookVoiceGradeParser {
    private static let wordValues: [String: Double] = [
        "cero": 0, "uno": 1, "una": 1, "un": 1, "dos": 2, "tres": 3, "cuatro": 4,
        "cinco": 5, "seis": 6, "siete": 7, "ocho": 8, "nueve": 9, "diez": 10
    ]

    /// Interpreta una frase dictada ("seis y medio", "siete coma cinco", "8") como nota 0-10.
    static func parseGrade(from rawText: String) -> Double? {
        let text = rawText.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        if let numeric = firstNumericToken(in: text) {
            return clampGrade(numeric)
        }

        let words = text
            .replacingOccurrences(of: ",", with: " ")
            .split(separator: " ")
            .map(String.init)

        guard let firstWord = words.first, let base = wordValues[firstWord] else { return nil }

        if words.contains("medio") || words.contains("media") {
            return clampGrade(base + 0.5)
        }
        if let decimalIndex = words.firstIndex(where: { $0 == "coma" || $0 == "con" }),
           decimalIndex + 1 < words.count,
           let decimalDigit = wordValues[words[decimalIndex + 1]] {
            return clampGrade(base + decimalDigit / 10)
        }
        return clampGrade(base)
    }

    private static func firstNumericToken(in text: String) -> Double? {
        let normalized = text.replacingOccurrences(of: ",", with: ".")
        guard let range = normalized.range(of: #"\d+(\.\d+)?"#, options: .regularExpression) else { return nil }
        return Double(normalized[range])
    }

    private static func clampGrade(_ value: Double) -> Double {
        min(10, max(0, value))
    }
}

#if canImport(UIKit)
import Speech
import AVFoundation

@MainActor
final class NotebookVoiceGradeDictationService: ObservableObject {
    @Published private(set) var isListening = false
    @Published private(set) var lastTranscript = ""
    @Published var errorMessage: String?

    // Se crean al primer dictado, no al abrir el Cuaderno: la primera vez que se
    // crea el reconocedor cuesta unos 45 ms en el hilo de la pantalla.
    private lazy var recognizer = SFSpeechRecognizer(locale: Locale(identifier: "es-ES"))
    private var audioEngine: AVAudioEngine?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var autoStopTask: Task<Void, Never>?

    func toggleListening(onResult: @escaping (Double) -> Void) {
        if isListening {
            finishListening(applying: onResult)
        } else {
            startListening(onResult: onResult)
        }
    }

    private func startListening(onResult: @escaping (Double) -> Void) {
        errorMessage = nil
        lastTranscript = ""

        SFSpeechRecognizer.requestAuthorization { [weak self] authStatus in
            Task { @MainActor in
                guard let self else { return }
                guard authStatus == .authorized else {
                    self.errorMessage = "Permiso de reconocimiento de voz denegado"
                    return
                }
                self.beginAudioSession(onResult: onResult)
            }
        }
    }

    private func beginAudioSession(onResult: @escaping (Double) -> Void) {
        guard let recognizer, recognizer.isAvailable else {
            errorMessage = "Reconocimiento de voz no disponible en este dispositivo"
            return
        }

        let audioSession = AVAudioSession.sharedInstance()
        do {
            try audioSession.setCategory(.record, mode: .measurement, options: .duckOthers)
            try audioSession.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            errorMessage = "No se pudo activar el micrófono"
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        recognitionRequest = request

        let audioEngine = audioEngine ?? AVAudioEngine()
        self.audioEngine = audioEngine
        let inputNode = audioEngine.inputNode
        let recordingFormat = inputNode.outputFormat(forBus: 0)
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: recordingFormat) { buffer, _ in
            request.append(buffer)
        }

        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            errorMessage = "No se pudo iniciar el micrófono"
            recognitionRequest = nil
            return
        }

        isListening = true

        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor in
                guard let self else { return }
                if let result {
                    self.lastTranscript = result.bestTranscription.formattedString
                    if result.isFinal {
                        self.finishListening(applying: onResult)
                    }
                } else if error != nil {
                    self.finishListening(applying: onResult)
                }
            }
        }

        autoStopTask?.cancel()
        autoStopTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard let self, !Task.isCancelled else { return }
            await MainActor.run {
                guard self.isListening else { return }
                self.finishListening(applying: onResult)
            }
        }
    }

    private func finishListening(applying onResult: @escaping (Double) -> Void) {
        let transcript = lastTranscript
        stopListening()
        if let grade = NotebookVoiceGradeParser.parseGrade(from: transcript) {
            onResult(grade)
        } else if !transcript.isEmpty {
            errorMessage = "No se entendió “\(transcript)” como nota"
        }
    }

    func stopListening() {
        autoStopTask?.cancel()
        autoStopTask = nil
        audioEngine?.stop()
        audioEngine?.inputNode.removeTap(onBus: 0)
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        recognitionRequest = nil
        recognitionTask = nil
        isListening = false
    }
}
#else
@MainActor
final class NotebookVoiceGradeDictationService: ObservableObject {
    @Published private(set) var isListening = false
    @Published var errorMessage: String?

    func toggleListening(onResult: @escaping (Double) -> Void) {
        errorMessage = "El dictado por voz solo está disponible en iPad"
    }

    func stopListening() {}
}
#endif
