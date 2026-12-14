import SwiftUI
import MiGestorKit


struct AttendanceWorkspaceView: View {
    let bridge: KmpBridge
    @ObservedObject var attendanceStore: AttendanceBridgeStore
    /// Lesiones activas hoy, para la etiqueta «hasta el 12 dic · Árbitro».
    @ObservedObject private var injuryStore = StudentInjuryStore.shared
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.uiFeatureFlags) private var uiFeatureFlags
    @EnvironmentObject var layoutState: WorkspaceLayoutState
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    @Binding var selectedClassId: Int64?
    @Binding var preselectedStudentId: Int64?
    let onOpenModule: (AppWorkspaceModule, Int64?, Int64?) -> Void

    init(
        bridge: KmpBridge,
        attendanceStore: AttendanceBridgeStore,
        selectedClassId: Binding<Int64?>,
        preselectedStudentId: Binding<Int64?>,
        onOpenModule: @escaping (AppWorkspaceModule, Int64?, Int64?) -> Void
    ) {
        self.bridge = bridge
        self.attendanceStore = attendanceStore
        self._selectedClassId = selectedClassId
        self._preselectedStudentId = preselectedStudentId
        self.onOpenModule = onOpenModule
    }

    @State var selectedDate = Date()
    @State var boardMode: AttendanceBoardMode = .day
    @State var selectedStatusFilter = AttendanceStatusOption.allFilterId
    @State var searchText = ""
    @State var selectedStudentId: Int64?
    @State var historySelection: AttendanceHistorySelection?
    @State var recordsByStudentId: [Int64: KmpBridge.AttendanceRecordSnapshot] = [:]
    @State var classOverviews: [KmpBridge.AttendanceClassOverview] = []
    @State var savingStudentIds: Set<Int64> = []
    @State var savingInjuryStudentIds: Set<Int64> = []
    @State var localInjuryStatuses: [Int64: Bool] = [:]
    @State var saveRevisionByStudentId: [Int64: Int] = [:]
    @State var history: [KmpBridge.AttendanceRecordSnapshot] = []
    @State var incidents: [Incident] = []
    @State var sessions: [KmpBridge.AttendanceSessionSnapshot] = []
    @State var selectedAttendanceSessionId: Int64?
    @State var noteDraft = ""
    @State var noteEditContext: AttendanceNoteEditContext?
    @FocusState var isNoteFieldFocused: Bool
    @State var bulkUndo: AttendanceBulkUndo?
    @State var keyboardRowStudentId: Int64?
    @FocusState var isRollCallFocused: Bool
    @State var bulkUndoDismissTask: Task<Void, Never>?
    @Environment(\.undoManager) private var undoManager
    @State var isAttendanceInspectorPresented = false
    @State var showAllPresent = false
    @State var showOnlyExceptions = false
    @State var classSelectionTask: Task<Void, Never>?
    @State var incidentHeatmapFacts: KmpBridge.ChartFacts?
    @State var isLoadingIncidentHeatmap = false
    @State var incidentHeatmapTask: Task<Void, Never>?
    @State var dateReloadTask: Task<Void, Never>?

    var boardSummary: (present: Int, absent: Int, late: Int, untracked: Int) {
        var present = 0
        var absent = 0
        var late = 0
        var untracked = 0
        for student in attendanceStore.studentsInClass {
            let status = recordsByStudentId[student.id]?.status
            if AttendanceLogic.isPresentStatus(status) {
                present += 1
            } else if AttendanceLogic.isAbsentStatus(status) {
                absent += 1
            } else if AttendanceLogic.isLateStatus(status) {
                late += 1
            }
            if (status ?? "").isEmpty {
                untracked += 1
            }
        }
        return (present, absent, late, untracked)
    }

    var filteredRows: [AttendanceEntryRow] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let isAllStatus = selectedStatusFilter == AttendanceStatusOption.allFilterId
        return attendanceStore.studentsInClass.compactMap { student in
            let record = recordsByStudentId[student.id]
            if !isAllStatus && record?.status != selectedStatusFilter {
                return nil
            }
            if !query.isEmpty {
                let fullName = "\(student.firstName) \(student.lastName)"
                if !fullName.localizedCaseInsensitiveContains(query) {
                    return nil
                }
            }
            return AttendanceEntryRow(
                id: student.id,
                student: student,
                isInjured: isStudentInjured(student),
                record: record,
                injuryBadge: injuryStore.activeByStudent[student.id].map { StudentInjuryText.badge($0) }
            )
        }
    }

    func isStudentInjured(_ student: Student) -> Bool {
        localInjuryStatuses[student.id] ?? student.isInjured
    }

    var exceptionRows: [AttendanceEntryRow] {
        filteredRows.filter(AttendanceLogic.isRowUnresolved)
            .sorted { AttendanceLogic.exceptionPriority($0) < AttendanceLogic.exceptionPriority($1) }
    }

    var presentRows: [AttendanceEntryRow] {
        filteredRows.filter { !AttendanceLogic.isRowUnresolved($0) }
    }

    var displayRows: [AttendanceEntryRow] {
        showOnlyExceptions ? exceptionRows : filteredRows
    }

    var selectedStudent: Student? {
        attendanceStore.studentsInClass.first(where: { $0.id == selectedStudentId })
    }

    var selectedAttendance: KmpBridge.AttendanceRecordSnapshot? {
        guard let selectedStudentId else { return nil }
        return recordsByStudentId[selectedStudentId]
    }

    var selectedInspectionAttendance: KmpBridge.AttendanceRecordSnapshot? {
        historySelection?.record ?? selectedAttendance
    }

    var inspectorDate: Date {
        historySelection?.date ?? selectedDate
    }

    var selectedClass: SchoolClass? {
        selectedClassId.flatMap { classId in attendanceStore.classes.first(where: { $0.id == classId }) }
    }

    var monthDates: [Date] {
        let calendar = Calendar.current
        guard let interval = calendar.dateInterval(of: .month, for: selectedDate) else {
            return [selectedDate.stripTime]
        }
        let dayCount = calendar.dateComponents([.day], from: interval.start, to: interval.end).day ?? 0
        return (0..<dayCount).compactMap { calendar.date(byAdding: .day, value: $0, to: interval.start) }
    }

    var visibleHistoryRows: [Student] {
        attendanceStore.studentsInClass.filter { student in
            let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            let matchesSearch = query.isEmpty || student.fullName.localizedCaseInsensitiveContains(query)
            let matchesStatus = selectedStatusFilter == AttendanceStatusOption.allFilterId || history.contains {
                $0.studentId == student.id && $0.status == selectedStatusFilter
            }
            return matchesSearch && matchesStatus
        }
    }

    var isInspectorPresented: Bool {
        (selectedStudentId != nil || historySelection != nil) && !layoutState.isFocusModeEnabled
    }

    var averageOverviewRate: Int {
        guard !classOverviews.isEmpty else { return 0 }
        return classOverviews.map(\.attendanceRate).reduce(0, +) / classOverviews.count
    }

    var criticalAlerts: [AttendanceAlert] {
        guard boardMode == .day else { return [] }
        let today = selectedDate.stripTime
        guard let windowStart = Calendar.current.date(byAdding: .day, value: -6, to: today) else { return [] }
        var alerts: [AttendanceAlert] = []
        for student in attendanceStore.studentsInClass {
            let recentAbsences = history.filter {
                $0.studentId == student.id
                    && $0.date.stripTime >= windowStart
                    && $0.date.stripTime <= today
                    && AttendanceLogic.isAbsentStatus($0.status)
            }.count
            if recentAbsences >= 3 {
                alerts.append(AttendanceAlert(
                    id: "\(student.id)-absences",
                    student: student,
                    message: "\(recentAbsences) ausencias en 7 días",
                    systemImage: "exclamationmark.triangle.fill",
                    tint: EvaluationDesign.danger
                ))
            }
            if localInjuryStatuses[student.id] ?? student.isInjured {
                alerts.append(AttendanceAlert(
                    id: "\(student.id)-injury",
                    student: student,
                    message: "Lesión activa",
                    systemImage: "cross.case.fill",
                    tint: .orange
                ))
            }
        }
        return alerts
    }


    var body: some View {
        Group {
            if #available(iOS 17.0, macOS 14.0, *) {
                #if os(iOS)
                if horizontalSizeClass == .compact {
                    attendanceWorkspacePrimaryPane
                        .sheet(isPresented: $isAttendanceInspectorPresented) {
                            NavigationStack {
                                attendanceInspector
                                    .toolbar {
                                        ToolbarItem(placement: .cancellationAction) {
                                            Button("Cerrar") {
                                                isAttendanceInspectorPresented = false
                                                selectedStudentId = nil
                                            }
                                        }
                                    }
                            }
                            .presentationDetents([.medium, .large])
                        }
                } else {
                    attendanceWorkspacePrimaryPane
                        .inspector(isPresented: $isAttendanceInspectorPresented) {
                            attendanceInspector
                                .inspectorColumnWidth(min: 300, ideal: 336, max: 420)
                        }
                }
                #else
                attendanceWorkspacePrimaryPane
                    .inspector(isPresented: $isAttendanceInspectorPresented) {
                        attendanceInspector
                            .inspectorColumnWidth(min: 300, ideal: 336, max: 420)
                    }
                #endif
            } else {
                attendanceWorkspacePrimaryPane
                    .sheet(isPresented: $isAttendanceInspectorPresented) {
                        attendanceInspector
                    }
            }
        }
        .reloadOnLanSync(.attendance) {
            await reloadClassOverviews()
            await reloadAttendance()
        }
        .task {
                await bridge.ensureClassesLoaded()
                if selectedClassId == nil {
                    selectedClassId = attendanceStore.classes.first?.id
                }
                await reloadClassOverviews()
                await syncClassSelection()
                if let preselectedStudentId {
                    selectedStudentId = preselectedStudentId
                    self.preselectedStudentId = nil
                }
                // El modo puede venir restaurado en .history sin que
                // selectedClassId llegue a cambiar, así que no basta con el
                // appOnChange.
                await reloadIncidentHeatmap()
            }
            .appOnChange(of: selectedClassId) { _ in
                classSelectionTask?.cancel()
                classSelectionTask = Task { await syncClassSelection() }
                incidentHeatmapFacts = nil
                incidentHeatmapTask?.cancel()
                incidentHeatmapTask = Task { await reloadIncidentHeatmap() }
            }
            .appOnChange(of: selectedDate) { _ in
                dateReloadTask?.cancel()
                dateReloadTask = Task {
                    await reloadClassOverviews()
                    guard !Task.isCancelled else { return }
                    await reloadAttendance()
                }
            }
            .appOnChange(of: boardMode) { _ in
                if boardMode == .courses {
                    selectedStudentId = nil
                    historySelection = nil
                }
                if boardMode == .history {
                    incidentHeatmapTask?.cancel()
                    incidentHeatmapTask = Task { await reloadIncidentHeatmap() }
                }
            }
            .appOnChange(of: selectedStudentId) { _ in
                commitPendingNote()
                noteDraft = selectedInspectionAttendance?.note ?? ""
                isAttendanceInspectorPresented = isInspectorPresented
            }
            .appOnChange(of: historySelection?.id) { _ in
                isAttendanceInspectorPresented = isInspectorPresented
            }
            .appOnChange(of: layoutState.isFocusModeEnabled) { _ in
                isAttendanceInspectorPresented = isInspectorPresented
            }
            .appOnChange(of: isAttendanceInspectorPresented) { presented in
                // Si el usuario cierra el inspector con el gesto del sistema (arrastrar
                // el borde) en vez de "Cerrar ficha", `selectedStudentId`/`historySelection`
                // seguían activos y volver a tocar el mismo alumno no disparaba el
                // appOnChange correspondiente, así que la ficha no reabría. Al detectar
                // ese cierre externo, limpiamos la selección para que quede consistente
                // con el inspector oculto.
                guard !presented, isInspectorPresented else { return }
                selectedStudentId = nil
                historySelection = nil
            }
            .onAppear(perform: syncAttendanceToolbar)
            .appOnChange(of: toolbarStateKey) { _ in
                syncAttendanceToolbar()
            }
            .onDisappear {
                layoutState.clearAttendanceToolbar()
                incidentHeatmapTask?.cancel()
            }
            .animation(uiFeatureFlags.inspectorAnimation(presented: isInspectorPresented), value: isInspectorPresented)
    }

    var attendanceWorkspacePrimaryPane: some View {
        VStack(spacing: 0) {
            if boardMode == .day {
                if !criticalAlerts.isEmpty {
                    criticalAlertsBanner
                }
                attendanceMetricsSubbar
            } else if boardMode == .courses {
                coursesOverviewToolbar
            }
            attendanceMainContent
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(appPageBackground(for: colorScheme))
        .overlay(alignment: .bottom) {
            if let bulkUndo {
                AttendanceUndoBanner(
                    message: "\(bulkUndo.entries.count) marcados como presentes",
                    onUndo: { Task { await undoBulkMarkPresent() } }
                )
                .padding(.bottom, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(uiFeatureFlags.animation(.easeInOut(duration: 0.2)), value: bulkUndo?.id)
    }

    var criticalAlertsBanner: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(criticalAlerts) { alert in
                    Button {
                        historySelection = nil
                        selectedStudentId = alert.student.id
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: alert.systemImage)
                                .font(.caption2.bold())
                            Text("\(alert.student.firstName) \(alert.student.lastName.prefix(1)).: \(alert.message)")
                                .font(.system(.caption2, design: .rounded).weight(.bold))
                        }
                        .foregroundStyle(alert.tint)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(alert.tint.opacity(0.12), in: Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Alerta: \(alert.student.fullName), \(alert.message)")
                    .accessibilityHint("Abre la ficha del alumno")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
        }
        .background(appPageBackground(for: colorScheme))
    }

    var attendanceMetricsSubbar: some View {
        let rows = filteredRows
        let exceptionCount = exceptionRows.count
        let summary = boardSummary

        let filterPicker = Picker("Filtro", selection: $showOnlyExceptions.animation(uiFeatureFlags.animation(.easeInOut(duration: 0.15)))) {
            Text("Todos (\(rows.count))").tag(false)
            Text("Con incidencias (\(exceptionCount))").tag(true)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.large)

        let summaryStats = HStack(spacing: 10) {
            Label("\(summary.present)", systemImage: "checkmark.circle.fill")
                .foregroundStyle(AppleDesignSystem.success)
            Label("\(summary.absent)", systemImage: "xmark.circle.fill")
                .foregroundStyle(AppleDesignSystem.danger)
            Label("\(summary.late)", systemImage: "clock.fill")
                .foregroundStyle(AppleDesignSystem.warning)
            if summary.untracked > 0 {
                Label("\(summary.untracked)", systemImage: "clock")
                    .foregroundStyle(Color.secondary)
            }
        }
        .font(.system(.caption, design: .rounded).weight(.bold))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(boardSummaryAccessibilityLabel)

        let markAllButton = Button {
            Task { await markAllPresent() }
        } label: {
            Label("Todos presentes", systemImage: "checkmark.circle")
                .font(.system(.caption, design: .rounded).weight(.bold))
                .lineLimit(1)
                .foregroundStyle(AppleDesignSystem.success)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(AppleDesignSystem.success.opacity(0.12), in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut("p", modifiers: [.command, .shift])
        .accessibilityLabel("Marcar todos los alumnos filtrados como presentes")

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                filterPicker.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 8)
                summaryStats.fixedSize(horizontal: true, vertical: false)
                    .padding(.trailing, 4)
                markAllButton.fixedSize(horizontal: true, vertical: false)
            }

            VStack(alignment: .leading, spacing: 8) {
                filterPicker
                HStack(spacing: 8) {
                    summaryStats
                    Spacer(minLength: 8)
                    markAllButton
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(appPageBackground(for: colorScheme))
        .overlay(Divider().opacity(0.15), alignment: .bottom)
    }

    var boardSummaryAccessibilityLabel: String {
        var parts = [
            "\(boardSummary.present) presentes",
            "\(boardSummary.absent) ausentes",
            "\(boardSummary.late) retrasos"
        ]
        if boardSummary.untracked > 0 { parts.append("\(boardSummary.untracked) sin pasar") }
        return parts.joined(separator: ", ")
    }

    var coursesOverviewToolbar: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 12)], spacing: 12) {
            WorkspaceCompactStat(title: "Cursos", value: "\(classOverviews.count)", tint: .blue)
            WorkspaceCompactStat(title: "Alumnado", value: "\(classOverviews.map(\.studentCount).reduce(0, +))", tint: EvaluationDesign.success)
            WorkspaceCompactStat(title: "Pendientes hoy", value: "\(classOverviews.map(\.pendingTodayCount).reduce(0, +))", tint: AppleDesignSystem.warning)
            WorkspaceCompactStat(title: "Media", value: "\(averageOverviewRate)%", tint: .indigo)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(appPageBackground(for: colorScheme))
    }

    var attendanceContextSummary: String {
        let className = selectedClass?.name ?? "Todos los cursos"
        let filter = selectedStatusFilter == AttendanceStatusOption.allFilterId
            ? nil
            : AttendanceStatusOption.all.first(where: { $0.id == selectedStatusFilter })?.label
        return [className, boardMode.rawValue, filter].compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder
    var attendanceMainContent: some View {
        switch boardMode {
        case .courses:
            coursesOverviewContent
        case .day:
            dayRollCallContent
        case .matrix:
            if let classId = selectedClassId {
                AttendanceMatrixGridView(
                    bridge: bridge,
                    attendanceStore: attendanceStore,
                    selectedClassId: classId,
                    onSelectStudent: { student in
                        historySelection = nil
                        selectedStudentId = student.id
                        AppleInteractionFeedback.play(.selection)
                    }
                )
            } else {
                coursesOverviewContent
            }
        case .history:
            monthlyHistoryContent
        }
    }

    var coursesOverviewContent: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: 24)], spacing: 24) {
                ForEach(classOverviews) { overview in
                    Button {
                        selectedClassId = overview.id
                        boardMode = .day
                    } label: {
                        VStack(alignment: .leading, spacing: 16) {
                            HStack(alignment: .top) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(overview.schoolClass.name)
                                        .font(.headline.weight(.bold))
                                        .foregroundStyle(.primary)
                                    Text("\(overview.studentCount) alumnos")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text("\(overview.attendanceRate)%")
                                    .font(.system(.title, design: .rounded).weight(.black))
                                    .foregroundStyle(EvaluationDesign.success)
                            }

                            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                                overviewMiniStat("Presentes", overview.presentCount, EvaluationDesign.success)
                                overviewMiniStat("Ausencias", overview.absentCount, EvaluationDesign.danger)
                                overviewMiniStat("Retrasos", overview.lateCount, AppleDesignSystem.warning)
                                overviewMiniStat("Pendientes", overview.pendingTodayCount, .gray)
                            }
                        }
                        .padding(24)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(appCardBackground(for: colorScheme), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
    }

    var dayRollCallContent: some View {
        Group {
            if displayRows.isEmpty {
                WorkspaceEmptyState(
                    title: showOnlyExceptions ? "Sin incidencias ni ausencias" : "Sin alumnos visibles",
                    subtitle: showOnlyExceptions ? "Todos los alumnos están marcados como presentes." : "Ajusta el curso, búsqueda o filtro de estado."
                )
            } else {
                List {
                    ForEach(Array(displayRows.enumerated()), id: \.element.id) { index, row in
                        AttendanceCompactRow(
                            row: row,
                            index: index + 1,
                            isSelected: selectedStudentId == row.student.id,
                            isSaving: savingStudentIds.contains(row.student.id) || savingInjuryStudentIds.contains(row.student.id),
                            onPickStatus: { option in
                                Task { await updateAttendance(for: row.student, status: option.id) }
                            },
                            onClearStatus: {
                                Task { await updateAttendance(for: row.student, status: "") }
                            },
                            onSelect: {
                                if selectedStudentId == row.student.id {
                                    selectedStudentId = nil
                                    historySelection = nil
                                } else {
                                    historySelection = nil
                                    selectedStudentId = row.student.id
                                    AppleInteractionFeedback.play(.selection)
                                }
                            },
                            onToggleInjury: {
                                Task { await toggleStudentInjury(row.student) }
                            },
                            onQuickNote: {
                                historySelection = nil
                                selectedStudentId = row.student.id
                            },
                            onRegisterIncident: selectedClassId.map { classId in
                                {
                                    Task { await createAttendanceIncident(for: row.student.id, classId: classId, latestStatus: row.record?.status) }
                                }
                            },
                            isKeyboardFocused: isRollCallFocused && keyboardRowStudentId == row.student.id
                        )
                        .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 2, trailing: 16))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .modifier(RollCallKeyboardModifier(
                    isFocused: $isRollCallFocused,
                    onKey: handleRollCallKey
                ))
            }
        }
    }

    var monthlyHistoryContent: some View {
        // Scroll vertical externo + scroll horizontal solo para la rejilla: así
        // la tarjeta de patrones no se desplaza lateralmente al recorrer el mes.
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 24) {
                incidentPatternsCard
                    .padding(.horizontal, 24)
                    .padding(.top, 4)

                ScrollView(.horizontal) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 0) {
                            weekCellHeader("Alumno", width: 220)
                            ForEach(monthDates, id: \.self) { date in
                                weekCellHeader(Self.dayHeaderString(date), width: 48)
                            }
                        }

                        ForEach(visibleHistoryRows, id: \.id) { student in
                            LazyHStack(spacing: 0) {
                                Button {
                                    historySelection = nil
                                    selectedStudentId = student.id
                                } label: {
                                    HStack {
                                        Text(student.fullName)
                                            .font(.subheadline.weight(.semibold))
                                            .lineLimit(1)
                                        Spacer()
                                    }
                                    .padding(.horizontal, 12)
                                    .frame(width: 220, height: 48)
                                }
                                .buttonStyle(.plain)
                                .background(appCardBackground(for: colorScheme))

                                ForEach(monthDates, id: \.self) { date in
                                    let record = historyRecord(for: student.id, date: date)
                                    historyStatusCell(record: record, studentId: student.id, date: date)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 24)
                }
            }
            .padding(.bottom, 24)
        }
        .background(appPageBackground(for: colorScheme))
    }

    /// Heatmap de incidencias por semana y día lectivo. Reutiliza el mismo
    /// cálculo (`ChartKind.incidentHeatmap`) y el mismo render
    /// (`AnalyticsHeatmapView`) que la pantalla de Informes: aquí solo se trae
    /// al sitio donde el docente mira el histórico del grupo.
    @ViewBuilder
    var incidentPatternsCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Patrones de incidencias")
                    .font(.headline.weight(.bold))
                Text(incidentHeatmapFacts?.subtitle ?? "Concentración de incidencias por semana y día lectivo.")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            if isLoadingIncidentHeatmap {
                ProgressView()
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 24)
            } else if let facts = incidentHeatmapFacts, Self.hasIncidentData(facts) {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    ForEach(facts.metrics) { metric in
                        overviewMiniStat(metric.title, Int(metric.value) ?? 0, .orange)
                    }
                }

                AnalyticsHeatmapView(cells: facts.heatmapCells)
                    .frame(minHeight: 220)

                ForEach(facts.factLines, id: \.self) { line in
                    Text(line)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("Sin incidencias registradas en las últimas semanas de este grupo.")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 8)
            }
        }
        .padding(24)
        .frame(maxWidth: 720, alignment: .leading)
        .background(appCardBackground(for: colorScheme), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    /// `ChartFacts.hasEnoughData` vale `!cells.isEmpty`, y las celdas se generan
    /// siempre (una por semana y día, aunque valgan 0), así que nunca es falso.
    /// Para decidir si hay algo que enseñar hace falta mirar los valores: un
    /// grupo sin incidencias merece un empty state, no una rejilla de ceros con
    /// un "mayor concentración: S-3 · L con 0 incidencias".
    static func hasIncidentData(_ facts: KmpBridge.ChartFacts) -> Bool {
        facts.hasEnoughData && facts.heatmapCells.contains { $0.value > 0 }
    }

    /// Carga perezosa: solo cuando el docente entra en el histórico y hay grupo
    /// en foco. Se cancela y se relanza al cambiar de grupo para no dejar en
    /// pantalla el heatmap del grupo anterior.
    @MainActor
    func reloadIncidentHeatmap() async {
        guard boardMode == .history, let classId = selectedClassId else {
            incidentHeatmapFacts = nil
            return
        }
        isLoadingIncidentHeatmap = true
        defer { isLoadingIncidentHeatmap = false }
        do {
            let facts = try await bridge.buildChartFacts(
                classId: classId,
                request: KmpBridge.AnalyticsRequest(
                    chartKind: .incidentHeatmap,
                    timeRange: .last30Days,
                    selectedClassIds: [classId],
                    selectedClassNames: [],
                    prompt: nil,
                    querySummary: "Patrones de incidencias por día de la semana."
                )
            )
            guard !Task.isCancelled else { return }
            incidentHeatmapFacts = facts
        } catch {
            guard !Task.isCancelled else { return }
            incidentHeatmapFacts = nil
        }
    }


    @ViewBuilder
    var attendanceInspector: some View {
        if let student = selectedStudent {
            let studentIncidents = incidents.filter { $0.studentId?.int64Value == student.id }
            let recentStatuses = history.filter { $0.studentId == student.id }.sorted { $0.date > $1.date }
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    HStack(alignment: .top, spacing: 16) {
                        WorkspaceInspectorHero(
                            title: "\(student.firstName) \(student.lastName)",
                            subtitle: "Histórico de asistencia e incidencias"
                        )
                        Spacer()
                        Button {
                            selectedStudentId = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.body.weight(.bold))
                                .foregroundStyle(.secondary)
                                .frame(width: 32, height: 32)
                                .background(appCardBackground(for: colorScheme), in: Circle())
                        }
                        .buttonStyle(.plain)
                    }

                    WorkspaceMetricCard(
                        title: "Último estado",
                        value: selectedInspectionAttendance?.status ?? recentStatuses.first?.status ?? "Sin registros",
                        systemImage: "clock.badge.checkmark"
                    )

                    if let currentRecord = recordsByStudentId[student.id], !currentRecord.status.isEmpty {
                        Button {
                            Task { await updateAttendance(for: student, status: "") }
                        } label: {
                            Label("Desmarcar asistencia de hoy", systemImage: "arrow.counterclockwise")
                                .font(.subheadline.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                    }

                    if let latest = selectedInspectionAttendance ?? recentStatuses.first {
                        WorkspaceMetricCard(
                            title: "Seguimiento",
                            value: latest.followUpRequired ? "Requiere revisión" : "Sin seguimiento",
                            systemImage: latest.followUpRequired ? "arrow.triangle.branch" : "checkmark.circle"
                        )
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Educación Física")
                            .font(.headline)
                        // Lesión con fechas y papel (sustituye al interruptor «Lesión motriz activa»).
                        StudentInjuryCard(bridge: bridge, studentId: student.id, studentName: student.fullName)
                            .id(student.id)
                        .padding(12)
                        .background(appCardBackground(for: colorScheme), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Histórico reciente")
                            .font(.headline)
                        ForEach(Array(recentStatuses.prefix(6)), id: \.id) { attendance in
                            HStack {
                                Text(dateLabel(from: attendance.date))
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(attendance.status)
                                    .font(.subheadline.weight(.semibold))
                            }
                        }
                    }

                    if !sessions.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Sesiones del día")
                                .font(.headline)
                            ForEach(sessions) { entry in
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack {
                                        Text(entry.session.teachingUnitName)
                                            .font(.subheadline.weight(.bold))
                                        Spacer()
                                        Text("P\(entry.session.period)")
                                            .font(.caption.weight(.bold))
                                            .foregroundStyle(.secondary)
                                    }
                                    Text(entry.session.status.label)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                    if let journalSummary = entry.journalSummary {
                                        Text("Diario: \(journalSummary.status.name.capitalized) · clima \(journalSummary.climateScore)/5")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    } else {
                                        Text("Sin diario registrado todavía")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(16)
                                .background(appCardBackground(for: colorScheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Incidencias")
                            .font(.headline)
                        if studentIncidents.isEmpty {
                            Text("Sin incidencias asociadas")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(Array(studentIncidents.prefix(4)), id: \.id) { incident in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(incident.title)
                                        .font(.subheadline.weight(.bold))
                                    Text(incident.detail ?? "Sin detalle")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Nota de asistencia")
                            .font(.headline)
                        TextField("Observación rápida de la sesión…", text: $noteDraft, axis: .vertical)
                            .textFieldStyle(RoundedBorderTextFieldStyle())
                            .lineLimit(3, reservesSpace: true)
                            .focused($isNoteFieldFocused)
                            .disabled(selectedInspectionAttendance == nil)
                            .onSubmit { commitPendingNote() }
                        Text(selectedInspectionAttendance == nil
                             ? "Marca la asistencia para poder añadir una nota."
                             : "Se guarda sola al salir del campo.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .appOnChange(of: isNoteFieldFocused) { focused in
                        if focused {
                            noteEditContext = AttendanceNoteEditContext(
                                studentId: student.id,
                                date: inspectorDate,
                                record: selectedInspectionAttendance,
                                originalNote: noteDraft
                            )
                        } else {
                            commitPendingNote()
                        }
                    }
                    .onDisappear { commitPendingNote() }

                    HStack(spacing: 12) {
                        if let selectedClassId {
                            Button("Registrar incidencia") {
                                Task { await createAttendanceIncident(for: student.id, classId: selectedClassId, latestStatus: recentStatuses.first?.status) }
                            }
                            .buttonStyle(.borderedProminent)
                        }

                        Menu {
                            Button("Ficha del alumno", systemImage: "person.crop.circle") {
                                onOpenModule(.students, selectedClassId, student.id)
                            }
                            Button("Diario", systemImage: "book") {
                                onOpenModule(.diary, selectedClassId, student.id)
                            }
                            Button("Cuaderno", systemImage: "tablecells") {
                                onOpenModule(.notebook, selectedClassId, student.id)
                            }
                        } label: {
                            Label("Abrir en…", systemImage: "arrow.up.forward.app")
                        }
                        .menuStyle(.button)
                        .buttonStyle(.bordered)
                    }
                }
                .padding(24)
            }
        } else {
            WorkspaceEmptyState(
                title: "Selecciona un alumno",
                subtitle: "El inspector muestra histórico, patrón reciente e incidencias de asistencia. Con teclado: ↑↓ para moverte y P · A · R · M para pasar lista."
            )
        }
    }

    @MainActor
    func syncClassSelection() async {
        selectedStudentId = nil
        historySelection = nil
        localInjuryStatuses = [:]
        noteDraft = ""
        searchText = ""
        selectedStatusFilter = "TODOS"
        if selectedClassId == nil {
            recordsByStudentId = [:]
            history = []
            incidents = []
            sessions = []
        }
        await bridge.selectStudentsClass(classId: selectedClassId)
        guard !Task.isCancelled else { return }
        await reloadAttendance()
        guard !Task.isCancelled else { return }
        syncAttendanceToolbar()
    }

    @MainActor
    func reloadAttendance() async {
        guard let selectedClassId else { return }
        let records: [KmpBridge.AttendanceRecordSnapshot]
        do {
            records = try await bridge.attendanceRecords(for: selectedClassId, on: selectedDate)
        } catch {
            bridge.status = AttendanceLogic.reloadFailureMessage
            return
        }
        guard !Task.isCancelled else { return }
        recordsByStudentId = Dictionary(
            uniqueKeysWithValues: normalizedAttendanceRecords(records).map { ($0.studentId, $0) }
        )
        let range = monthRange(for: selectedDate)
        do {
            history = try await bridge.attendanceHistory(for: selectedClassId, from: range.start, to: range.end)
        } catch {
            bridge.status = AttendanceLogic.reloadFailureMessage
        }
        guard !Task.isCancelled else { return }
        if let selection = historySelection {
            historySelection = AttendanceHistorySelection(
                studentId: selection.studentId,
                date: selection.date,
                record: historyRecord(for: selection.studentId, date: selection.date)
            )
        }
        let loadedIncidents = try? await bridge.incidents(for: selectedClassId)
        let loadedSessions = try? await bridge.attendanceSessions(for: selectedClassId, on: selectedDate)
        if loadedIncidents == nil || loadedSessions == nil {
            bridge.status = AttendanceLogic.sideReloadFailureMessage
        }
        incidents = AttendanceLogic.listAfterFailedReload(loadedIncidents, previous: incidents)
        sessions = AttendanceLogic.listAfterFailedReload(loadedSessions, previous: sessions)
        guard !Task.isCancelled else { return }
        reconcileSelectedAttendanceSession()
        noteDraft = selectedInspectionAttendance?.note ?? ""
        syncAttendanceToolbar()
    }

    @MainActor
    func reloadClassOverviews() async {
        await bridge.ensureClassesLoaded()
        guard !Task.isCancelled else { return }
        let range = monthRange(for: selectedDate)
        let loadedOverviews = try? await bridge.attendanceOverview(
            for: attendanceStore.classes.map(\.id),
            from: range.start,
            to: range.end
        )
        guard !Task.isCancelled else { return }
        if loadedOverviews == nil {
            bridge.status = AttendanceLogic.sideReloadFailureMessage
        }
        classOverviews = AttendanceLogic.listAfterFailedReload(loadedOverviews, previous: classOverviews)
    }

    func normalizedAttendanceRecords(
        _ records: [KmpBridge.AttendanceRecordSnapshot]
    ) -> [KmpBridge.AttendanceRecordSnapshot] {
        Dictionary(grouping: records, by: \.studentId)
            .values
            .compactMap { duplicates in
                duplicates.max { lhs, rhs in
                    attendanceRecordPriority(lhs) < attendanceRecordPriority(rhs)
                }
            }
    }

    func attendanceRecordPriority(_ record: KmpBridge.AttendanceRecordSnapshot) -> (Int, Int64) {
        let sessionPriority = record.sessionId == nil ? 0 : 1
        return (sessionPriority, record.id)
    }

    func monthRange(for date: Date) -> (start: Date, end: Date) {
        let calendar = Calendar.current
        guard let interval = calendar.dateInterval(of: .month, for: date) else {
            let day = calendar.startOfDay(for: date)
            return (day, day)
        }
        let end = calendar.date(byAdding: .second, value: -1, to: interval.end) ?? interval.end
        return (interval.start, end)
    }

    func reconcileSelectedAttendanceSession() {
        if let selectedAttendanceSessionId, sessions.contains(where: { $0.session.id == selectedAttendanceSessionId }) {
            return
        }
        selectedAttendanceSessionId = sessions.count == 1 ? sessions.first?.session.id : nil
    }

    func attendanceSessionId(for date: Date, existingRecord: KmpBridge.AttendanceRecordSnapshot?) -> Int64? {
        if let existingSessionId = existingRecord?.sessionId {
            return existingSessionId
        }
        guard Calendar.current.isDate(date, inSameDayAs: selectedDate) else {
            return nil
        }
        return selectedAttendanceSessionId
    }

    var toolbarStateKey: String {
        [
            searchText,
            selectedStatusFilter,
            boardMode.rawValue,
            String(Int(selectedDate.timeIntervalSince1970)),
            selectedStudentId.map(String.init) ?? "none",
            selectedAttendanceSessionId.map(String.init) ?? "none",
            String(sessions.count)
        ].joined(separator: "|")
    }

    func syncAttendanceToolbar() {
        if layoutState.attendanceToolbarAvailable {
            layoutState.updateAttendanceToolbar(
                searchText: searchText,
                selectedDate: selectedDate,
                boardMode: boardMode.rawValue,
                selectedStatusFilter: selectedStatusFilter,
                hasSelection: selectedStudentId != nil,
                sessions: sessions,
                selectedSessionId: selectedAttendanceSessionId
            )
        } else {
            layoutState.configureAttendanceToolbar(
                searchText: searchText,
                selectedDate: selectedDate,
                boardMode: boardMode.rawValue,
                selectedStatusFilter: selectedStatusFilter,
                hasSelection: selectedStudentId != nil,
                sessions: sessions,
                selectedSessionId: selectedAttendanceSessionId,
                onSearchTextChange: { searchText = $0 },
                onDateChange: { selectedDate = $0 },
                onBoardModeChange: { rawValue in
                    if let mode = AttendanceBoardMode(rawValue: rawValue) {
                        boardMode = mode
                    }
                },
                onStatusFilterChange: { selectedStatusFilter = $0 },
                onMarkAllPresent: {
                    Task { await markAllPresent() }
                },
                onRepeatPattern: {
                    Task { await repeatPattern() }
                },
                onClearSelection: {
                    selectedStudentId = nil
                    historySelection = nil
                },
                onSessionChange: { selectedAttendanceSessionId = $0 }
            )
        }
    }

    func updateAttendance(for student: Student, status: String) async {
        guard let selectedClassId else { return }
        let previousRecord = recordsByStudentId[student.id]
        let revision = (saveRevisionByStudentId[student.id] ?? 0) + 1
        saveRevisionByStudentId[student.id] = revision
        savingStudentIds.insert(student.id)
        applyLocalAttendanceStatus(status, for: student, classId: selectedClassId)

        do {
            try await bridge.saveAttendance(
                studentId: student.id,
                classId: selectedClassId,
                on: selectedDate,
                status: status,
                sessionId: attendanceSessionId(for: selectedDate, existingRecord: previousRecord)
            )
            if saveRevisionByStudentId[student.id] == revision {
                savingStudentIds.remove(student.id)
                bridge.status = "Asistencia actualizada."
                AppleInteractionFeedback.play(.success)
            }
        } catch {
            if saveRevisionByStudentId[student.id] == revision {
                recordsByStudentId[student.id] = previousRecord
                savingStudentIds.remove(student.id)
            }
            bridge.status = "No se pudo guardar la asistencia: \(error.localizedDescription)"
            AppleInteractionFeedback.play(.error)
        }
    }

    @MainActor
    func toggleStudentInjury(_ student: Student) async {
        guard let selectedClassId else { return }
        let current = localInjuryStatuses[student.id] ?? student.isInjured
        let target = !current

        localInjuryStatuses[student.id] = target
        savingInjuryStudentIds.insert(student.id)
        selectedStudentId = student.id
        defer { savingInjuryStudentIds.remove(student.id) }

        do {
            try await bridge.updateStudentInjuryStatus(
                studentId: student.id,
                isInjured: target,
                classId: selectedClassId
            )
            bridge.status = target ? "Lesión activa para \(student.fullName)." : "Lesión desactivada para \(student.fullName)."
            // La marca real ya está guardada: la local no debe tapar cambios posteriores
            // («Ha vuelto», fin de la lesión al cambiar de día).
            localInjuryStatuses[student.id] = nil
            AppleInteractionFeedback.play(.success)
        } catch {
            localInjuryStatuses[student.id] = current
            bridge.status = "No se pudo actualizar la lesión: \(error.localizedDescription)"
            AppleInteractionFeedback.play(.error)
        }
    }

    @MainActor
    func markStudentInjured(_ student: Student) async {
        await toggleStudentInjury(student)
    }

    func applyLocalAttendanceStatus(_ status: String, for student: Student, classId: Int64) {
        let baseRecord = recordsByStudentId[student.id]
        let updated = KmpBridge.AttendanceRecordSnapshot(
            id: baseRecord?.id ?? -student.id,
            studentId: student.id,
            classId: classId,
            date: selectedDate,
            status: status,
            note: baseRecord?.note ?? "",
            hasIncident: baseRecord?.hasIncident ?? false,
            followUpRequired: baseRecord?.followUpRequired ?? false,
            sessionId: attendanceSessionId(for: selectedDate, existingRecord: baseRecord)
        )
        recordsByStudentId[student.id] = updated
        upsertHistoryRecord(updated)
        if selectedStudentId == student.id {
            noteDraft = recordsByStudentId[student.id]?.note ?? ""
        }
    }

    func upsertHistoryRecord(_ record: KmpBridge.AttendanceRecordSnapshot) {
        if let index = history.firstIndex(where: { $0.studentId == record.studentId && Calendar.current.isDate($0.date, inSameDayAs: record.date) }) {
            history[index] = record
        } else {
            history.append(record)
        }
    }

    func markAllPresent() async {
        guard let selectedClassId else { return }
        let students = filteredRows.map(\.student)
        guard !students.isEmpty else { return }
        var saved = 0
        var failed = 0
        var undoEntries: [AttendanceBulkUndo.Entry] = []
        let date = selectedDate
        for student in students {
            let previous = recordsByStudentId[student.id]
            applyLocalAttendanceStatus("PRESENTE", for: student, classId: selectedClassId)
            do {
                try await bridge.saveAttendance(
                    studentId: student.id,
                    classId: selectedClassId,
                    on: selectedDate,
                    status: "PRESENTE",
                    sessionId: recordsByStudentId[student.id]?.sessionId
                )
                saved += 1
                if previous?.status != "PRESENTE" {
                    undoEntries.append(.init(studentId: student.id, previousStatus: previous?.status ?? "", sessionId: previous?.sessionId))
                }
            } catch {
                recordsByStudentId[student.id] = previous
                failed += 1
            }
        }
        savingStudentIds.removeAll()
        await reloadAttendance()
        await reloadClassOverviews()
        bridge.status = failed == 0
            ? "Todos los alumnos filtrados marcados como presentes."
            : "Guardadas \(saved) / fallidas \(failed). Vuelve a marcar las que faltan."
        if !undoEntries.isEmpty {
            offerBulkUndo(AttendanceBulkUndo(classId: selectedClassId, date: date, entries: undoEntries))
        }
    }

    func offerBulkUndo(_ undo: AttendanceBulkUndo) {
        bulkUndo = undo
        undoManager?.registerUndo(withTarget: bridge) { _ in
            Task { @MainActor in await undoBulkMarkPresent() }
        }
        undoManager?.setActionName("Todos presentes")
        bulkUndoDismissTask?.cancel()
        bulkUndoDismissTask = Task {
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled else { return }
            if bulkUndo?.id == undo.id { bulkUndo = nil }
        }
    }

    func undoBulkMarkPresent() async {
        guard let undo = bulkUndo else { return }
        bulkUndo = nil
        bulkUndoDismissTask?.cancel()
        var failed = 0
        for entry in undo.entries {
            do {
                try await bridge.saveAttendance(
                    studentId: entry.studentId,
                    classId: undo.classId,
                    on: undo.date,
                    status: entry.previousStatus,
                    sessionId: entry.sessionId
                )
            } catch {
                failed += 1
            }
        }
        await reloadAttendance()
        await reloadClassOverviews()
        bridge.status = failed == 0
            ? "Asistencia restaurada."
            : "No se pudieron restaurar \(failed) de \(undo.entries.count) alumnos. Revísalos a mano."
        AppleInteractionFeedback.play(failed == 0 ? .success : .error)
    }

    /// Pasar lista con teclado: ↑↓ mueven la fila activa; P/A/R/M marcan y avanzan;
    /// retroceso desmarca; espacio o intro abren la ficha.
    func handleRollCallKey(_ key: RollCallKey) -> Bool {
        let rows = displayRows
        guard !rows.isEmpty else { return false }
        let currentIndex = rows.firstIndex { $0.student.id == keyboardRowStudentId }
        func move(_ delta: Int) {
            let base = currentIndex ?? (delta > 0 ? -1 : rows.count)
            let next = min(max(base + delta, 0), rows.count - 1)
            keyboardRowStudentId = rows[next].student.id
        }
        switch key {
        case .up: move(-1)
        case .down: move(1)
        case .status(let statusId):
            guard let index = currentIndex else { move(1); return true }
            let student = rows[index].student
            AppleInteractionFeedback.play(.selection)
            Task { await updateAttendance(for: student, status: statusId) }
            move(1)
        case .clear:
            guard let index = currentIndex else { return true }
            let student = rows[index].student
            Task { await updateAttendance(for: student, status: "") }
        case .open:
            guard let index = currentIndex else { return true }
            historySelection = nil
            selectedStudentId = rows[index].student.id
        }
        return true
    }

    func setHistoryStatus(studentId: Int64, date: Date, record: KmpBridge.AttendanceRecordSnapshot?, status: String) async {
        guard let selectedClassId else { return }
        do {
            try await bridge.saveAttendance(
                studentId: studentId,
                classId: selectedClassId,
                on: date,
                status: status,
                sessionId: record?.sessionId
            )
            AppleInteractionFeedback.play(.success)
            await reloadAttendance()
        } catch {
            bridge.status = "No se pudo guardar la asistencia: \(error.localizedDescription)"
            AppleInteractionFeedback.play(.error)
        }
    }

    /// Guarda la nota en edición si cambió. Usa el contexto capturado al empezar a
    /// escribir para no guardarla en otro alumno si la selección cambia antes.
    func commitPendingNote() {
        guard let context = noteEditContext else { return }
        noteEditContext = nil
        let draft = noteDraft
        guard draft != context.originalNote, let record = context.record else { return }
        Task { await saveAttendanceNote(context: context, record: record, note: draft) }
    }

    func repeatPattern() async {
        guard let selectedClassId else { return }
        do {
            let applied = try await bridge.repeatLatestAttendancePattern(classId: selectedClassId, targetDate: selectedDate)
            bridge.status = applied > 0 ? "Patrón anterior aplicado a \(applied) registros" : "No había patrón anterior reutilizable"
            await reloadAttendance()
        } catch {
            bridge.status = "No se pudo copiar el patrón de asistencia. Las marcas de hoy no han cambiado."
        }
    }

    func weekStatus(for studentId: Int64, date: Date) -> AttendanceStatusOption {
        let dayEpoch = Int64(Calendar.current.startOfDay(for: date).timeIntervalSince1970)
        let record = history.first {
            $0.studentId == studentId &&
            Int64($0.date.stripTime.timeIntervalSince1970) == dayEpoch
        }
        return AttendanceStatusOption.all.first(where: { $0.id == record?.status }) ?? .init(id: "--", label: "Sin dato", shortLabel: "-", color: .clear)
    }

    func attendanceWeekStatusCell(_ status: AttendanceStatusOption) -> some View {
        let borderColor = Color.primary.opacity(0.08)
        return Text(status.shortLabel)
            .font(.caption.bold())
            .frame(width: 120, height: 54)
            .background(status.color.opacity(0.18))
            .overlay(Rectangle().stroke(borderColor, lineWidth: 0.5))
            .accessibilityLabel(status.label)
    }

    func historyStatusCell(record: KmpBridge.AttendanceRecordSnapshot?, studentId: Int64, date: Date) -> some View {
        let option = AttendanceStatusOption.all.first(where: { $0.id == record?.status })
        let isSelected = historySelection?.studentId == studentId && Calendar.current.isDate(historySelection?.date ?? .distantPast, inSameDayAs: date)
        return Button {
            selectedStudentId = studentId
            historySelection = AttendanceHistorySelection(studentId: studentId, date: date, record: record)
            noteDraft = record?.note ?? ""
        } label: {
            Text(option?.shortLabel ?? "–")
                .font(.caption.weight(.black))
                .foregroundStyle(option?.color ?? .secondary)
                .frame(width: 48, height: 48)
                .background((option?.color ?? Color.secondary).opacity(record == nil ? 0.04 : 0.16))
                .overlay(
                    Rectangle()
                        .stroke(isSelected ? Color.accentColor.opacity(0.8) : Color.clear, lineWidth: isSelected ? 1.5 : 0.5)
                )
        }
        .buttonStyle(.plain)
        .contextMenu {
            ForEach(AttendanceStatusOption.all) { status in
                Button {
                    Task { await setHistoryStatus(studentId: studentId, date: date, record: record, status: status.id) }
                } label: {
                    if status.id == record?.status {
                        Label(status.label, systemImage: "checkmark")
                    } else {
                        Text(status.label)
                    }
                }
            }
            if record != nil {
                Divider()
                Button("Desmarcar", systemImage: "arrow.counterclockwise") {
                    Task { await setHistoryStatus(studentId: studentId, date: date, record: record, status: "") }
                }
            }
        }
        .accessibilityLabel(historyCellAccessibilityLabel(studentId: studentId, date: date))
        .accessibilityValue(option?.label ?? "Sin registrar")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    func historyCellAccessibilityLabel(studentId: Int64, date: Date) -> String {
        let name = filteredRows.first(where: { $0.student.id == studentId })?.student.fullName ?? ""
        let day = date.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(Locale(identifier: "es_ES")))
        return name.isEmpty ? day : "\(name), \(day)"
    }

    func weekCellHeader(_ title: String, width: CGFloat) -> some View {
        Text(title)
            .font(.caption.bold())
            .frame(width: width, height: 44)
            .background(appMutedCardBackground(for: colorScheme))
            .accessibilityAddTraits(.isHeader)
    }

    func overviewMiniStat(_ title: String, _ value: Int, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption2.weight(.bold))
                .foregroundStyle(.secondary)
            Text("\(value)")
                .font(.headline.weight(.black))
                .foregroundStyle(tint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    func historyRecord(for studentId: Int64, date: Date) -> KmpBridge.AttendanceRecordSnapshot? {
        history.first {
            $0.studentId == studentId && Calendar.current.isDate($0.date, inSameDayAs: date)
        }
    }

    func dateLabel(from date: Date) -> String {
        date.formatted(date: .abbreviated, time: .omitted)
    }

    private static func dayHeaderString(_ date: Date) -> String {
        date.formatted(.dateTime.day())
    }

    func createAttendanceIncident(for studentId: Int64, classId: Int64, latestStatus: String?) async {
        let statusText = latestStatus ?? "sin registro previo"
        let detail = "Incidencia creada desde asistencia el \(inspectorDate.formatted(date: .abbreviated, time: .omitted)). Estado observado: \(statusText)."
        do {
            _ = try await bridge.createIncident(
                classId: classId,
                studentId: studentId,
                title: "Seguimiento de asistencia",
                detail: detail,
                severity: "medium"
            )
            try await bridge.saveAttendance(
                studentId: studentId,
                classId: classId,
                on: inspectorDate,
                status: selectedInspectionAttendance?.status ?? "OBSERVACION",
                note: selectedInspectionAttendance?.note ?? noteDraft,
                hasIncident: true,
                followUpRequired: true
            )
            incidents = (try? await bridge.incidents(for: classId)) ?? incidents
            await reloadAttendance()
            bridge.status = "Incidencia registrada desde asistencia."
        } catch {
            bridge.status = "No se pudo crear la incidencia: \(error.localizedDescription)"
        }
    }

    func saveAttendanceNote(context: AttendanceNoteEditContext, record: KmpBridge.AttendanceRecordSnapshot, note: String) async {
        guard let selectedClassId else { return }
        do {
            try await bridge.saveAttendance(
                studentId: context.studentId,
                classId: selectedClassId,
                on: context.date,
                status: record.status,
                note: note,
                hasIncident: record.hasIncident,
                followUpRequired: record.followUpRequired
            )
            bridge.status = "Nota guardada."
            await reloadAttendance()
        } catch {
            bridge.status = "No se pudo guardar la nota: \(error.localizedDescription)"
        }
    }
}

struct AttendanceNoteEditContext {
    let studentId: Int64
    let date: Date
    let record: KmpBridge.AttendanceRecordSnapshot?
    let originalNote: String
}

struct AttendanceBulkUndo {
    struct Entry {
        let studentId: Int64
        let previousStatus: String
        let sessionId: Int64?
    }
    let id = UUID()
    let classId: Int64
    let date: Date
    let entries: [Entry]
}

enum RollCallKey {
    case up, down, clear, open
    case status(String)
}

/// Activa el teclado en la lista del día (iOS 17 / macOS 14 en adelante).
/// Las letras solo actúan cuando la lista tiene el foco, nunca al escribir en un campo.
struct RollCallKeyboardModifier: ViewModifier {
    var isFocused: FocusState<Bool>.Binding
    let onKey: (RollCallKey) -> Bool

    func body(content: Content) -> some View {
        if #available(iOS 17.0, macOS 14.0, *) {
            content
                .focusable()
                .focused(isFocused)
                .focusEffectDisabled()
                .onKeyPress(.upArrow) { onKey(.up) ? .handled : .ignored }
                .onKeyPress(.downArrow) { onKey(.down) ? .handled : .ignored }
                .onKeyPress(.delete) { onKey(.clear) ? .handled : .ignored }
                .onKeyPress(.space) { onKey(.open) ? .handled : .ignored }
                .onKeyPress(.return) { onKey(.open) ? .handled : .ignored }
                .onKeyPress(characters: CharacterSet(charactersIn: "parmPARM")) { press in
                    let map = ["p": "PRESENTE", "a": "AUSENTE", "r": "TARDE", "m": "SIN_MATERIAL"]
                    guard let status = map[press.characters.lowercased()] else { return .ignored }
                    return onKey(.status(status)) ? .handled : .ignored
                }
        } else {
            content
        }
    }
}
