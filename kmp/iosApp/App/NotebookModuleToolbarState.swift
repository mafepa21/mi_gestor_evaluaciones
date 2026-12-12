import SwiftUI
import MiGestorKit

enum NotebookSaveBadge {
    static func showsFailure(splitFailed: Bool, inlineFailed: Bool) -> Bool {
        splitFailed || inlineFailed
    }
}

extension NotebookModuleView {
    var currentClass: SchoolClass? {
        bridge.classes.first(where: { $0.id == bridge.notebookViewModel.currentClassId?.int64Value ?? 0 })
    }

    var notebookSupportRefreshKey: String {
        "\(selectedClassId ?? -1)|\(bridge.selectedNotebookTabId ?? "all")"
    }

    var semanticInspectorIcons: [String] {
        ["", "checkmark.circle.fill", "star.fill", "exclamationmark.triangle.fill", "house.fill", "puzzlepiece.extension.fill", "pin.fill", "bubble.left.fill"]
    }

    /// Lo pinta `NotebookToolbarSaveStatus`, que observa el store por su cuenta.
    static func saveBadge(
        split: NotebookSaveState,
        inline: NotebookViewModelSaveState
    ) -> (text: String, icon: String, color: Color) {
        if NotebookSaveBadge.showsFailure(
            splitFailed: split.state == .failed,
            inlineFailed: inline == .failed
        ) {
            return ("Error al guardar", "exclamationmark.triangle.fill", .red)
        } else if split.isSaved {
            return ("Guardado", "checkmark.circle.fill", .secondary)
        } else if split.isSaving {
            return ("Guardando…", "arrow.triangle.2.circlepath", .secondary)
        } else if split.isDirty {
            return ("Sin guardar", "circle.dotted", Color.orange)
        }
        return ("Estado pendiente", "circle", .secondary)
    }

    /// Texto corto del estado de sync para la barra de estado del Cuaderno.
    /// Lo pinta `NotebookSyncStatusLabel`, que es la única vista que observa
    /// `DashboardBridgeStore`: un cambio de SyncLAN no recalcula el Cuaderno.
    static func syncStatusText(for state: SyncStatusBadgeState) -> String {
        switch state {
        case .inactivo:
            return "Sync inactiva"
        case .poniendoseAlDia:
            return "Poniéndose al día"
        case .sinConexion:
            return "Sin conexión"
        case .datosDistintos:
            return "Datos distintos"
        case .pendiente(let count):
            return "\(count) pnd."
        case .error:
            return "Sync con error"
        case .sincronizado:
            return "Sincronizado"
        }
    }

    var sortedClasses: [SchoolClass] {
        bridge.classes.sorted {
            if $0.course != $1.course { return $0.course < $1.course }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    var activeClassLabel: String {
        guard let currentClass else { return "Seleccionar clase" }
        return classLabel(for: currentClass)
    }

    func classLabel(for schoolClass: SchoolClass) -> String {
        "\(schoolClass.name) · \(schoolClass.course)º"
    }

    func headerContextLine(in data: NotebookUiStateData) -> String {
        let classText = activeClassLabel
        let groupText = selectedGroupId.flatMap { groupName(for: $0, in: data) } ?? "Grupo completo"
        let tabText = activeNotebookTab(data: data)?.title
        return [classText, tabText, groupText]
            .compactMap { value in
                let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return trimmed.isEmpty ? nil : trimmed
            }
            .joined(separator: " · ")
    }

    func orderedNotebookTabs(data: NotebookUiStateData) -> [NotebookTab] {
        let rootTabs = data.sheet.tabs.filter { $0.parentTabId == nil }
        let source = rootTabs.isEmpty ? data.sheet.tabs : rootTabs
        return source.sorted {
            if $0.order != $1.order { return $0.order < $1.order }
            return $0.id < $1.id
        }
    }

    func activeNotebookTabId(data: NotebookUiStateData) -> String? {
        let tabs = orderedNotebookTabs(data: data)
        // Un bloque (pestaña hija de una evaluación) también puede ser la pestaña activa.
        if let selected = bridge.selectedNotebookTabId,
           data.sheet.tabs.contains(where: { tab in
               tab.id == selected && (tab.parentTabId == nil || tabs.contains { root in root.id == tab.parentTabId })
           }) {
            return selected
        }
        return tabs.first?.id
    }

    /// Pestaña sobre la que trabaja «Cerrar evaluación»: la evaluación si la activa es un bloque.
    func closingEvaluationTabId(data: NotebookUiStateData) -> String? {
        let selected = bridge.selectedNotebookTabId
        return NotebookEvaluation.shared.evaluationTabId(tabs: data.sheet.tabs, tabId: selected) ?? selected
    }

    /// Pestaña de la barra de arriba que se marca: la evaluación si la activa es uno de sus bloques.
    func activeRootNotebookTabId(data: NotebookUiStateData) -> String? {
        guard let active = activeNotebookTabId(data: data) else { return nil }
        return data.sheet.tabs.first { $0.id == active }?.parentTabId ?? active
    }

    /// Evaluación que hay que mostrar con su fila de bloques, o `nil`.
    func activeEvaluationTab(data: NotebookUiStateData) -> NotebookTab? {
        guard let rootId = activeRootNotebookTabId(data: data),
              NotebookEvaluation.shared.isEvaluationTab(tabs: data.sheet.tabs, tabId: rootId) else { return nil }
        return data.sheet.tabs.first { $0.id == rootId }
    }

    /// «Ultimate aún no tiene notas…» si algún bloque con peso no tiene ninguna nota en el grupo.
    func evaluationEmptyBlocksMessage(data: NotebookUiStateData) -> String? {
        let rows = data.sheet.rows
        guard let first = rows.first?.evaluationExplanation else { return nil }
        let empty = first.blocks.filter { block in
            block.weightPercent > 0 && rows.allSatisfy { row in
                row.evaluationExplanation?.blocks.first { $0.tabId == block.tabId }?.average == nil
            }
        }
        guard !empty.isEmpty, empty.count < first.blocks.count else { return nil }
        let names = ListFormatter.localizedString(byJoining: empty.map(\.title))
        return empty.count == 1
            ? "\(names) aún no tiene notas. Las notas marcadas con * usan solo los demás bloques."
            : "\(names) aún no tienen notas. Las notas marcadas con * usan solo los demás bloques."
    }

    func evaluationBlockItems(data: NotebookUiStateData, evaluationTabId: String) -> [NotebookEvaluationBlockStrip.Block] {
        let evaluation = NotebookEvaluation.shared
        let blocks = evaluation.blocks(tabs: data.sheet.tabs, evaluationTabId: evaluationTabId)
        let percents = evaluation.weightPercents(blocks: blocks)
        return blocks.map { tab in
            NotebookEvaluationBlockStrip.Block(
                tab: tab,
                weightText: evaluation.formatPercent(value: percents[tab.id]?.doubleValue ?? 0)
            )
        }
    }

    func activeNotebookTab(data: NotebookUiStateData) -> NotebookTab? {
        guard let activeTabId = activeNotebookTabId(data: data) else { return nil }
        return data.sheet.tabs.first { $0.id == activeTabId }
    }

    func ensureActiveNotebookTab(data: NotebookUiStateData) {
        guard let activeTabId = activeNotebookTabId(data: data) else {
            if bridge.selectedNotebookTabId != nil {
                bridge.setSelectedNotebookTab(id: nil)
            }
            return
        }
        if bridge.selectedNotebookTabId != activeTabId {
            bridge.setSelectedNotebookTab(id: activeTabId)
        }
    }

    func scheduleActiveNotebookTabSync(data: NotebookUiStateData) {
        Task { @MainActor in
            await Task.yield()
            ensureActiveNotebookTab(data: data)
        }
    }

    func selectNotebookTab(_ tabId: String) {
        selectedGroupId = nil
        inspectorSelection = nil
        isInspectorPresented = false
        focusMode = .normal
        highlightedRandomStudentId = nil
        bridge.setSelectedNotebookTab(id: tabId)
    }

    func cycleNotebookTab(forward: Bool, data: NotebookUiStateData) {
        let tabs = orderedNotebookTabs(data: data)
        guard tabs.count > 1 else { return }
        let currentIndex = activeNotebookTabId(data: data).flatMap { id in tabs.firstIndex { $0.id == id } } ?? 0
        let count = tabs.count
        let nextIndex = forward
            ? (currentIndex + 1) % count
            : (currentIndex - 1 + count) % count
        selectNotebookTab(tabs[nextIndex].id)
    }

    func columnsOwnedByTab(_ tabId: String, data: NotebookUiStateData) -> [NotebookColumnDefinition] {
        data.sheet.columns
            .filter { $0.tabIds.contains(tabId) && !$0.sharedAcrossTabs }
            .sorted { $0.order < $1.order }
    }

    func requestCopyTabStructure(from sourceTab: NotebookTab) {
        pendingCopyTabStructureSource = sourceTab
    }

    func copyTabStructure(from sourceTab: NotebookTab, data: NotebookUiStateData) {
        let sourceColumns = columnsOwnedByTab(sourceTab.id, data: data)
        guard !sourceColumns.isEmpty else {
            showToast("“\(sourceTab.title)” no tiene columnas propias que copiar", style: .warning)
            return
        }
        for column in sourceColumns {
            bridge.addColumn(
                name: column.title,
                type: column.type.name,
                weight: column.weight,
                formula: column.formula,
                rubricId: column.rubricId?.int64Value,
                categoryId: column.categoryId,
                categoryKind: column.categoryKind,
                instrumentKind: column.instrumentKind,
                inputKind: column.inputKind,
                dateEpochMs: nil,
                unitOrSituation: column.unitOrSituation,
                competencyCriteriaIds: column.competencyCriteriaIds.map(\.int64Value),
                scaleKind: column.scaleKind,
                iconName: column.iconName,
                countsTowardAverage: column.countsTowardAverage,
                isPinned: column.isPinned,
                isHidden: false,
                visibility: .visible,
                isLocked: false,
                isTemplate: column.isTemplate
            )
        }
        showToast("Copiadas \(sourceColumns.count) columnas de estructura desde “\(sourceTab.title)” (sin notas)")
        scheduleToolbarStateSyncIfLoaded()
    }

    func clearNotebookRowFilters() {
        searchText = ""
        if NotebookColumnGradeSave.shouldPersistNow(.groupOrClassChange) {
            bridge.flushAnyPendingColumnGradeSave()
        }
        selectedGroupId = nil
        layoutState.setNotebookSearchText("")
        layoutState.setNotebookGroupFilter(nil)
    }

    func selectNotebookClass(_ classId: Int64) {
        guard bridge.notebookViewModel.currentClassId?.int64Value != classId else { return }
        selectedGroupId = nil
        isInspectorPresented = false
        inspectorSelection = nil
        inspectorNoteDraft = ""
        inspectorIconDraft = ""
        inspectorAttachmentUris = []
        focusMode = .normal
        highlightedRandomStudentId = nil
        searchText = ""
        selectedClassId = classId
        bridge.selectClass(id: classId)
    }

    func syncToolbarState(data: NotebookUiStateData) {
        let inspectorAvailable = inspectorSelection != nil || !managedColumns(data: data).isEmpty
        let canMarkAllPresent = !filteredRows(data: data).isEmpty

        layoutState.configureNotebookToolbar(
            inspectorAvailable: inspectorAvailable,
            isInspectorPresented: isInspectorPresented,
            addColumnAvailable: true,
            searchText: searchText,
            surfaceMode: surfaceMode.rawValue,
            selectedGroupId: selectedGroupId,
            availableGroups: groupedRows(data: data).map {
                NotebookToolbarGroupOption(id: $0.id, name: $0.name, studentCount: memberCount($0.id, in: data))
            },
            organizationMenuAvailable: true,
            canUndo: !undoStack.isEmpty,
            isAttendanceQuickMode: isAttendanceQuickMode,
            canMarkAllPresent: canMarkAllPresent,
            exportTextProvider: makeExportTextProvider(),
            onToggleInspector: {
                if inspectorSelection == nil {
                    openInspectorForSelection(data)
                }
                if inspectorSelection != nil {
                    isInspectorPresented.toggle()
                    focusMode = isInspectorPresented ? .reviewing : .normal
                }
            },
            onAddColumn: {
                addColumnContext = NotebookAddColumnContext(categoryId: nil, startsCreatingCategory: false)
            },
            onSearchChange: { value in
                searchText = value
            },
            onSurfaceModeChange: { value in
                surfaceMode = NotebookSurfaceMode(rawValue: value) ?? .grid
            },
            onGroupFilterChange: { value in
                selectedGroupId = value
            },
            onOpenOrganizationMenu: {
                isOrganizationMenuPresented = true
            },
            onUndo: {
                undoLastCellChange()
            },
            onToggleAttendanceQuickMode: {
                isAttendanceQuickMode.toggle()
                if isAttendanceQuickMode {
                    activeChoiceCellId = nil
                    focusedCellId = nil
                }
            },
            onMarkAllPresent: {
                requestMarkAllVisibleStudentsPresent(data: data)
            },
            onRefresh: {
                scheduleNotebookSignalsRefresh()
            },
            onGenerateSummary: {
                notebookSummarySheetRequest = NotebookSummarySheetRequest(targetColumnId: nil)
            },
            onExportSM: {
                isEducamosSMExportPresented = true
            },
            onImportComments: {
                isEvaluationCommentImportPresented = true
            }
        )

        macToolbarActions?.configure(
            canMarkAllPresent: canMarkAllPresent,
            canUndo: !undoStack.isEmpty,
            canToggleInspector: inspectorAvailable,
            isAttendanceQuickMode: isAttendanceQuickMode,
            isInspectorPresented: isInspectorPresented,
            isQuickKeypadPresented: isQuickKeypadPresented,
            addColumnAvailable: true,
            organizationMenuAvailable: true,
            groupManagementAvailable: true,
            exportTextProvider: makeExportTextProvider(),
            onMarkAllPresent: {
                requestMarkAllVisibleStudentsPresent(data: data)
            },
            onToggleAttendanceQuickMode: {
                isAttendanceQuickMode.toggle()
                if isAttendanceQuickMode {
                    activeChoiceCellId = nil
                    focusedCellId = nil
                }
            },
            onToggleQuickKeypad: {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                    isQuickKeypadPresented.toggle()
                }
            },
            onUndo: {
                undoLastCellChange()
            },
            onToggleInspector: {
                if inspectorSelection == nil {
                    openInspectorForSelection(data)
                }
                if inspectorSelection != nil {
                    isInspectorPresented.toggle()
                    focusMode = isInspectorPresented ? .reviewing : .normal
                }
            },
            onAddColumn: {
                addColumnContext = NotebookAddColumnContext(categoryId: nil, startsCreatingCategory: false)
            },
            onOpenOrganizationMenu: {
                isOrganizationMenuPresented = true
            },
            onOpenGroupManagement: {
                isGroupManagementPresented = true
            },
            onOpenAdvancedMenu: {
                isOrganizationMenuPresented = true
            },
            onGenerateSummary: {
                notebookSummarySheetRequest = NotebookSummarySheetRequest(targetColumnId: nil)
            },
            onRefresh: {
                scheduleNotebookSignalsRefresh()
            },
            onExportSM: {
                isEducamosSMExportPresented = true
            },
            onImportComments: {
                isEvaluationCommentImportPresented = true
            }
        )
    }

    /// Proveedor perezoso del texto de exportación: lee `bridge.notebookState` al
    /// exportar (nunca un `data` capturado al sincronizar la barra).
    func makeExportTextProvider() -> @MainActor () -> String {
        { [self] in
            guard let data = bridge.notebookState as? NotebookUiStateData else { return "" }
            return exportText(data: data)
        }
    }

    /// Elemento para los `ShareLink` de los menús: no evalúa `exportText` al montarlos.
    var notebookExportItem: NotebookExportTextItem {
        NotebookExportTextItem(makeText: makeExportTextProvider())
    }

    func syncToolbarStateIfLoaded() {
        guard !isMacInspectorOnly,
              let data = bridge.notebookState as? NotebookUiStateData else { return }
        syncToolbarState(data: data)
    }

    func scheduleToolbarStateSync(data: NotebookUiStateData) {
        guard !isMacInspectorOnly else { return }

        let nextKey = toolbarStateKey(data: data)
        guard lastToolbarStateKey != nextKey else { return }

        toolbarSyncTask?.cancel()
        toolbarSyncTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 50_000_000)
            guard !Task.isCancelled else { return }

            lastToolbarStateKey = nextKey
            PerfLog.measureSync("Cuaderno: barra de herramientas", thresholdMs: 30) {
                syncToolbarState(data: data)
            }
        }
    }

    func scheduleToolbarStateSyncIfLoaded() {
        guard !isMacInspectorOnly,
              let data = bridge.notebookState as? NotebookUiStateData else { return }
        scheduleToolbarStateSync(data: data)
    }

    func toolbarStateKey(data: NotebookUiStateData) -> String {
        let classKey = currentClass?.id ?? -1
        let groupKey = selectedGroupId ?? -1
        let tabKey = bridge.selectedNotebookTabId ?? "all"
        let managedColumnCount = managedColumns(data: data).count
        let inspectorAvailable = inspectorSelection != nil || managedColumnCount > 0
        return "\(classKey)|\(tabKey)|\(groupKey)|\(surfaceMode.rawValue)|\(managedColumnCount)|\(filteredRows(data: data).count)|\(inspectorAvailable)|\(isInspectorPresented)|\(isQuickKeypadPresented)|\(undoStack.count)|\(isAttendanceQuickMode)"
    }

    var notebookRiskRefreshKey: String {
        guard let data = bridge.notebookState as? NotebookUiStateData else {
            return "empty|\(selectedClassId ?? -1)"
        }
        let rows = filteredRows(data: data)
        return "\(selectedClassId ?? -1)|\(selectedGroupId ?? -1)|\(bridge.selectedNotebookTabId ?? "all")|\(rows.map { String($0.student.id) }.joined(separator: ","))"
    }

    @MainActor
    func precomputeRiskLevelsForVisibleRows() async {
        guard !isPrecomputingRiskLevels,
              let classId = selectedClassId,
              let data = bridge.notebookState as? NotebookUiStateData
        else { return }
        let rows = filteredRows(data: data)
        guard !rows.isEmpty else {
            riskLevelCache = [:]
            riskComputationKey = nil
            return
        }
        let key = notebookRiskRefreshKey
        guard riskComputationKey != key else { return }
        riskComputationKey = key
        isPrecomputingRiskLevels = true
        defer { isPrecomputingRiskLevels = false }

        var nextCache = riskLevelCache.filter { cached in
            rows.contains { $0.student.id == cached.key }
        }

        for item in rows where nextCache[item.student.id] == nil {
            if Task.isCancelled { return }
            do {
                let profile = try await bridge.loadStudentProfile(studentId: item.student.id, classId: classId)
                nextCache[item.student.id] = StudentRiskEvidenceBuilder.classify(profile: profile)
            } catch {
                nextCache[item.student.id] = .seguimientoNormal
            }
            await Task.yield()
        }
        riskLevelCache = nextCache
    }

}
