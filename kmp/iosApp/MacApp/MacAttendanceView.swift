import SwiftUI
import AppKit
import MiGestorKit

/// Estado/acciones que `MacAttendanceView` publica hacia `MacRootView` para pintar
/// una toolbar nativa de macOS con los controles que antes vivían en el strip
/// bajo la cabecera (mismo patrón que Planner/Notebook/Dashboard).
struct MacAttendanceToolbarActions {
    var mode: Binding<AttendanceBoardMode>
    var selectedDate: Binding<Date>
    let classes: [SchoolClass]
    let selectedClassId: Int64?
    let selectClass: (Int64) -> Void
    let sessions: [KmpBridge.AttendanceSessionSnapshot]
    let selectedSessionId: Int64?
    let sessionLabel: (KmpBridge.AttendanceSessionSnapshot) -> String
    let selectSession: (Int64) -> Void
    var searchText: Binding<String>
    var selectedStatusFilter: Binding<String>
    let filterLabel: String
    let filterIcon: String
    let clearFilters: () -> Void
    let canCloseSelection: Bool
    let canMarkAllPresent: Bool
    let canRepeatPattern: Bool
    let markAllPresent: () -> Void
    let repeatPattern: () -> Void
    let refresh: () -> Void
    let clearSelection: () -> Void
}


struct MacAttendanceView: View {
    let bridge: KmpBridge
    @ObservedObject var attendanceStore: AttendanceBridgeStore
    /// Lesiones activas hoy, para la etiqueta «hasta el 12 dic · Árbitro».
    @ObservedObject private var injuryStore = StudentInjuryStore.shared
    @Binding var selectedClassId: Int64?
    @Binding var selectedStudentId: Int64?
    let onOpenModule: (AppWorkspaceModule, Int64?, Int64?) -> Void
    let onToolbarActionsChange: (MacAttendanceToolbarActions?) -> Void

    @Environment(\.uiFeatureFlags) private var uiFeatureFlags
    @State private var selectedDate = Date()
    @State private var mode: AttendanceBoardMode = .day
    @State private var searchText = ""
    @State private var selectedStatusFilter = AttendanceStatusOption.allFilterId
    @State private var recordsByStudentId: [Int64: KmpBridge.AttendanceRecordSnapshot] = [:]
    @State private var history: [KmpBridge.AttendanceRecordSnapshot] = []
    @State private var classOverviews: [KmpBridge.AttendanceClassOverview] = []
    @State private var incidents: [Incident] = []
    @State private var sessions: [KmpBridge.AttendanceSessionSnapshot] = []
    @State private var selectedAttendanceSessionId: Int64?
    @State private var savingStudentIds: Set<Int64> = []
    @State private var savingInjuryStudentIds: Set<Int64> = []
    @State private var localInjuryStatuses: [Int64: Bool] = [:]
    @State private var saveRevisionByStudentId: [Int64: Int] = [:]
    @State private var overviewRefreshTask: Task<Void, Never>?
    @State private var historySelection: AttendanceHistorySelection?
    @State private var isAttendanceInspectorVisible = false
    @State private var noteDraft = ""
    @State private var isLoading = false
    @State private var showOnlyExceptions = false
    @State private var incidentHeatmapFacts: KmpBridge.ChartFacts?
    @State private var isLoadingIncidentHeatmap = false

    private var selectedClass: SchoolClass? {
        selectedClassId.flatMap { id in attendanceStore.classes.first(where: { $0.id == id }) }
    }

    private var selectedStudent: Student? {
        guard let selectedStudentId else { return nil }
        return attendanceStore.studentsInClass.first(where: { $0.id == selectedStudentId })
    }

    private var selectedAttendance: KmpBridge.AttendanceRecordSnapshot? {
        guard let selectedStudentId else { return nil }
        return recordsByStudentId[selectedStudentId]
    }

    private var selectedInspectionAttendance: KmpBridge.AttendanceRecordSnapshot? {
        historySelection?.record ?? selectedAttendance
    }

    private var inspectorDate: Date {
        historySelection?.date ?? selectedDate
    }

    private var filteredRows: [AttendanceEntryRow] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let isAllStatus = selectedStatusFilter == AttendanceStatusOption.allFilterId
        return attendanceStore.studentsInClass.compactMap { student in
            let record = recordsByStudentId[student.id]
            if !isAllStatus && record?.status != selectedStatusFilter {
                return nil
            }
            if !query.isEmpty && !student.fullName.localizedCaseInsensitiveContains(query) {
                return nil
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

    private var exceptionRows: [AttendanceEntryRow] {
        filteredRows.filter(AttendanceLogic.isRowUnresolved)
            .sorted { AttendanceLogic.exceptionPriority($0) < AttendanceLogic.exceptionPriority($1) }
    }

    private var displayRows: [AttendanceEntryRow] {
        showOnlyExceptions ? exceptionRows : filteredRows
    }

    private var visibleHistoryStudents: [Student] {
        attendanceStore.studentsInClass.filter { student in
            let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            let matchesSearch = query.isEmpty || student.fullName.localizedCaseInsensitiveContains(query)
            let matchesStatus = selectedStatusFilter == AttendanceStatusOption.allFilterId || history.contains {
                $0.studentId == student.id && $0.status == selectedStatusFilter
            }
            return matchesSearch && matchesStatus
        }
    }

    private var monthDates: [Date] {
        let calendar = Calendar.current
        guard let interval = calendar.dateInterval(of: .month, for: selectedDate) else {
            return [calendar.startOfDay(for: selectedDate)]
        }
        let days = calendar.dateComponents([.day], from: interval.start, to: interval.end).day ?? 0
        return (0..<days).compactMap { calendar.date(byAdding: .day, value: $0, to: interval.start) }
    }

    private var boardSummary: (present: Int, absent: Int, late: Int, pending: Int) {
        var present = 0
        var absent = 0
        var late = 0
        var pending = 0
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
                pending += 1
            }
        }
        return (present, absent, late, pending)
    }

    private func isStudentInjured(_ student: Student) -> Bool {
        localInjuryStatuses[student.id] ?? student.isInjured
    }

    private var averageOverviewRate: Int {
        guard !classOverviews.isEmpty else { return 0 }
        return classOverviews.map(\.attendanceRate).reduce(0, +) / classOverviews.count
    }

    private var criticalAlerts: [AttendanceAlert] {
        guard mode == .day else { return [] }
        let today = Calendar.current.startOfDay(for: selectedDate)
        guard let windowStart = Calendar.current.date(byAdding: .day, value: -6, to: today) else { return [] }
        var alerts: [AttendanceAlert] = []
        for student in attendanceStore.studentsInClass {
            let recentAbsences = history.filter {
                $0.studentId == student.id
                    && Calendar.current.startOfDay(for: $0.date) >= windowStart
                    && Calendar.current.startOfDay(for: $0.date) <= today
                    && AttendanceLogic.isAbsentStatus($0.status)
            }.count
            if recentAbsences >= 3 {
                alerts.append(AttendanceAlert(
                    id: "\(student.id)-absences",
                    student: student,
                    message: "\(recentAbsences) ausencias en 7 días",
                    systemImage: "exclamationmark.triangle.fill",
                    tint: MacAppStyle.dangerTint
                ))
            }
            if isStudentInjured(student) {
                alerts.append(AttendanceAlert(
                    id: "\(student.id)-injury",
                    student: student,
                    message: "Lesión activa",
                    systemImage: "cross.case.fill",
                    tint: MacAppStyle.warningTint
                ))
            }
        }
        return alerts
    }

    private var toolbarStateKey: String {
        // La anotación explícita de tipo es necesaria: sin ella el type-checker de
        // Swift agota el tiempo al inferir este literal heterogéneo.
        let components: [String] = [
            selectedClassId.map(String.init) ?? "all",
            selectedStudentId.map(String.init) ?? "none",
            selectedStatusFilter,
            searchText,
            mode.rawValue,
            String(Int(selectedDate.timeIntervalSince1970)),
            selectedAttendanceSessionId.map(String.init) ?? "none",
            String(sessions.count)
        ]
        return components.joined(separator: "|")
    }

    @State private var attendanceWidth: CGFloat = 1000

    private var responsiveInspectorWidth: CGFloat {
        min(360, max(300, attendanceWidth * 0.30))
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: mode == .matrix ? 8 : MacAppStyle.sectionSpacing) {
                header
                metricsStrip
                mainContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(mode == .matrix ? 12 : MacAppStyle.pagePadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if isAttendanceInspectorVisible {
                Divider()
                inspector
                    .frame(width: responsiveInspectorWidth)
                    .background(MacAppStyle.cardBackground)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .background(MacAppStyle.pageBackground)
        .onGeometryChange(for: CGFloat.self) { proxy in
            (proxy.size.width / 16).rounded(.down) * 16
        } action: { newWidth in
            guard newWidth > 0, newWidth != attendanceWidth else { return }
            attendanceWidth = newWidth
        }
        .background(
            Button("") { Task { await markAllPresent() } }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .hidden()
        )
        .task {
            await bootstrap()
        }
        .task(id: selectedClassId) {
            await syncClassSelection()
        }
        .task(id: selectedDate) {
            await reloadClassOverviews()
            await reloadAttendance()
        }
        .reloadOnLanSync(.attendance) {
            await reloadClassOverviews()
            await reloadAttendance()
        }
        .task(id: incidentHeatmapKey) {
            await reloadIncidentHeatmap()
        }
        .appOnChange(of: selectedStudentId) { _, newValue in
            noteDraft = selectedInspectionAttendance?.note ?? ""
            withAnimation(uiFeatureFlags.animation(.easeInOut(duration: 0.2))) {
                isAttendanceInspectorVisible = (newValue != nil)
            }
            publishToolbarActions()
        }
        .appOnChange(of: mode) { _, newValue in
            if newValue == .courses {
                selectedStudentId = nil
                historySelection = nil
            }
            publishToolbarActions()
        }
        .appOnChange(of: toolbarStateKey) { _, _ in
            publishToolbarActions()
        }
        .onDisappear {
            overviewRefreshTask?.cancel()
            onToolbarActionsChange(nil)
        }
    }

    @ViewBuilder
    private var header: some View {
        // En la sábana (matrix), la toolbar ya muestra modo/curso/filtros y la sábana
        // tiene su propia barra de rango y leyenda: evitamos duplicar cabecera grande.
        if mode != .matrix {
            VStack(alignment: .leading, spacing: 10) {
                MacPremiumModuleHeader(
                    title: "Asistencia",
                    subtitle: selectedClass?.name ?? "Todos los cursos",
                    state: attendanceOperationState
                )

                if !criticalAlerts.isEmpty {
                    criticalAlertsRow
                }
            }
        } else if !criticalAlerts.isEmpty {
            criticalAlertsRow
        }
    }

    private var criticalAlertsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(criticalAlerts) { alert in
                    Button {
                        historySelection = nil
                        selectedStudentId = alert.student.id
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: alert.systemImage)
                            Text(alert.student.fullName)
                                .fontWeight(.semibold)
                            Text(alert.message)
                                .foregroundStyle(.secondary)
                        }
                        .font(.caption)
                        .foregroundStyle(alert.tint)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(alert.tint.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var attendanceOperationState: MacPremiumOperationStateKind? {
        if !savingStudentIds.isEmpty || !savingInjuryStudentIds.isEmpty {
            return .saving("Guardando...")
        }
        if isLoading {
            return .loading("Actualizando...")
        }
        return nil
    }

    private func selectClass(_ classId: Int64) {
        selectedClassId = classId
        if mode == .courses {
            mode = .day
        }
    }

    private func selectSession(_ sessionId: Int64) {
        selectedAttendanceSessionId = sessionId
    }

    private func clearAttendanceFilters() {
        searchText = ""
        selectedStatusFilter = AttendanceStatusOption.allFilterId
    }

    private var attendanceFilterLabel: String {
        var active = 0
        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            active += 1
        }
        if selectedStatusFilter != AttendanceStatusOption.allFilterId {
            active += 1
        }
        return active == 0 ? "Filtrar" : "Filtros \(active)"
    }

    private var attendanceFilterIcon: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && selectedStatusFilter == AttendanceStatusOption.allFilterId
            ? "line.3.horizontal.decrease.circle"
            : "line.3.horizontal.decrease.circle.fill"
    }

    @ViewBuilder
    private var metricsStrip: some View {
        if mode == .courses {
            let cards = (
                courses: MacMetricCard(label: "Cursos", value: "\(classOverviews.count)", tint: .blue, systemImage: "rectangle.3.group"),
                students: MacMetricCard(label: "Alumnado", value: "\(classOverviews.map(\.studentCount).reduce(0, +))", tint: .green, systemImage: "person.3"),
                pending: MacMetricCard(label: "Pendientes hoy", value: "\(classOverviews.map(\.pendingTodayCount).reduce(0, +))", tint: .orange, systemImage: "clock"),
                rate: MacMetricCard(label: "Media periodo", value: "\(averageOverviewRate)%", tint: .indigo, systemImage: "chart.line.uptrend.xyaxis")
            )
            ViewThatFits(in: .horizontal) {
                HStack(spacing: MacAppStyle.cardSpacing) {
                    cards.courses
                    cards.students
                    cards.pending
                    cards.rate
                }

                VStack(spacing: MacAppStyle.cardSpacing) {
                    HStack(spacing: MacAppStyle.cardSpacing) {
                        cards.courses
                        cards.students
                    }
                    HStack(spacing: MacAppStyle.cardSpacing) {
                        cards.pending
                        cards.rate
                    }
                }
            }
        }
    }

    private var attendanceMetricsSubbar: some View {
        let rows = filteredRows
        let exceptionCount = rows.filter(AttendanceLogic.isRowUnresolved).count
        let summary = boardSummary

        let filterPills = HStack(spacing: 8) {
            Button {
                withAnimation(uiFeatureFlags.animation(.easeInOut(duration: 0.15))) {
                    showOnlyExceptions = false
                }
            } label: {
                Text("Todos (\(rows.count))")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .lineLimit(1)
                    .foregroundStyle(!showOnlyExceptions ? Color.primary : Color.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        !showOnlyExceptions ? MacAppStyle.cardBackground : Color.clear,
                        in: Capsule()
                    )
                    .overlay(
                        Capsule()
                            .stroke(MacAppStyle.cardBorder, lineWidth: !showOnlyExceptions ? 0.5 : 0)
                    )
            }
            .buttonStyle(.plain)

            Button {
                withAnimation(uiFeatureFlags.animation(.easeInOut(duration: 0.15))) {
                    showOnlyExceptions = true
                }
            } label: {
                HStack(spacing: 4) {
                    Text("Excepciones (\(exceptionCount))")
                        .lineLimit(1)
                    if exceptionCount > 0 {
                        Circle()
                            .fill(MacAppStyle.dangerTint)
                            .frame(width: 6, height: 6)
                    }
                }
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundStyle(showOnlyExceptions ? Color.primary : Color.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    showOnlyExceptions ? MacAppStyle.cardBackground : Color.clear,
                    in: Capsule()
                )
                .overlay(
                    Capsule()
                        .stroke(MacAppStyle.cardBorder, lineWidth: showOnlyExceptions ? 0.5 : 0)
                )
            }
            .buttonStyle(.plain)
        }

        let summaryStats = HStack(spacing: 12) {
            Label("\(summary.present)", systemImage: "checkmark.circle.fill")
                .foregroundStyle(MacAppStyle.successTint)
            Label("\(summary.absent)", systemImage: "xmark.circle.fill")
                .foregroundStyle(MacAppStyle.dangerTint)
            Label("\(summary.late)", systemImage: "clock.fill")
                .foregroundStyle(MacAppStyle.warningTint)
            if summary.pending > 0 {
                Label("\(summary.pending)", systemImage: "clock")
                    .foregroundStyle(Color.secondary)
            }
        }
        .font(.system(size: 12, weight: .bold, design: .rounded))

        let markAllButton = Button {
            Task { await markAllPresent() }
        } label: {
            Label("Marcar todos (P)", systemImage: "checkmark.circle")
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .lineLimit(1)
                .foregroundStyle(MacAppStyle.successTint)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(MacAppStyle.successTint.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain)
        .help("Marcar todos los alumnos como presentes")

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                filterPills.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 8)
                summaryStats.fixedSize(horizontal: true, vertical: false)
                    .padding(.trailing, 8)
                markAllButton.fixedSize(horizontal: true, vertical: false)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    filterPills
                    Spacer(minLength: 8)
                    markAllButton
                }
                summaryStats
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var mainContent: some View {
        switch mode {
        case .courses:
            coursesContent
        case .day:
            dayContent
        case .matrix:
            if let classId = selectedClassId {
                AttendanceMatrixGridView(
                    bridge: bridge,
                    attendanceStore: attendanceStore,
                    selectedClassId: classId,
                    onSelectStudent: { student in
                        historySelection = nil
                        selectedStudentId = student.id
                    }
                )
            } else {
                coursesContent
            }
        case .history:
            historyContent
        }
    }

    private var coursesContent: some View {
        Group {
            if attendanceStore.classes.isEmpty {
                ContentUnavailableView {
                    Label("Sin cursos", systemImage: "rectangle.stack.badge.plus")
                } description: {
                    Text("Crea o importa un curso para empezar a registrar asistencia.")
                } actions: {
                    Button("Gestionar cursos") {
                        onOpenModule(.courses, nil, nil)
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: 16)], spacing: 16) {
                        ForEach(classOverviews) { overview in
                            Button {
                                selectedClassId = overview.id
                                mode = .day
                            } label: {
                                VStack(alignment: .leading, spacing: 16) {
                                    HStack(alignment: .firstTextBaseline) {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(overview.schoolClass.name)
                                                .font(.headline)
                                                .foregroundStyle(.primary)
                                            Text("\(overview.studentCount) alumnos")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Text("\(overview.attendanceRate)%")
                                            .font(.system(size: 26, weight: .semibold, design: .rounded))
                                            .foregroundStyle(MacAppStyle.successTint)
                                    }

                                    HStack(spacing: 8) {
                                        overviewChip("P", overview.presentCount, MacAppStyle.successTint)
                                        overviewChip("A", overview.absentCount, MacAppStyle.dangerTint)
                                        overviewChip("R", overview.lateCount, MacAppStyle.warningTint)
                                        overviewChip("Pend.", overview.pendingTodayCount, .gray)
                                    }
                                }
                                .padding(MacAppStyle.innerPadding)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(MacAppStyle.cardBackground)
                                .overlay {
                                    RoundedRectangle(cornerRadius: MacAppStyle.cardRadius, style: .continuous)
                                        .stroke(MacAppStyle.cardBorder, lineWidth: 0.5)
                                }
                            }
                            .buttonStyle(MacHoverableButtonStyle(cornerRadius: MacAppStyle.cardRadius))
                        }
                    }
                    .padding(.vertical, 8)
                }
            }
        }
    }

    private var dayContent: some View {
        Group {
            if selectedClassId == nil {
                ContentUnavailableView {
                    Label("Selecciona un curso", systemImage: "rectangle.stack")
                } description: {
                    Text("Elige el grupo cuya asistencia quieres registrar.")
                } actions: {
                    Button("Ver cursos") { mode = .courses }
                        .buttonStyle(.borderedProminent)
                }
            } else if attendanceStore.studentsInClass.isEmpty {
                ContentUnavailableView {
                    Label("Curso sin alumnado", systemImage: "person.3.sequence")
                } description: {
                    Text("Añade alumnado al curso antes de pasar lista.")
                } actions: {
                    Button("Gestionar alumnado") {
                        onOpenModule(.students, selectedClassId, nil)
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else if filteredRows.isEmpty {
                ContentUnavailableView {
                    Label("Sin resultados", systemImage: "line.3.horizontal.decrease.circle")
                } description: {
                    Text("La búsqueda o el filtro de estado no muestran ningún alumno.")
                } actions: {
                    Button("Limpiar filtros", action: clearAttendanceFilters)
                        .buttonStyle(.bordered)
                }
            } else {
                VStack(spacing: 8) {
                    attendanceMetricsSubbar

                    if displayRows.isEmpty {
                        ContentUnavailableView {
                            Label(showOnlyExceptions ? "Sin excepciones" : "Sin resultados",
                                  systemImage: showOnlyExceptions ? "checkmark.circle" : "line.3.horizontal.decrease.circle")
                        } description: {
                            Text(showOnlyExceptions ? "Todos los alumnos están marcados como presentes." : "Ajusta la búsqueda o el filtro de estado.")
                        } actions: {
                            if showOnlyExceptions {
                                Button("Ver todos") { showOnlyExceptions = false }
                                    .buttonStyle(.bordered)
                            } else {
                                Button("Limpiar filtros", action: clearAttendanceFilters)
                                    .buttonStyle(.bordered)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 6) {
                                ForEach(Array(displayRows.enumerated()), id: \.element.id) { index, row in
                                    dayRow(for: row, index: index + 1)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                        .focusable()
                        .focusEffectDisabled()
                        .onKeyPress { press in
                            switch press.key {
                            case .upArrow:
                                moveRosterSelection(by: -1)
                                return .handled
                            case .downArrow:
                                moveRosterSelection(by: 1)
                                return .handled
                            case .delete, .deleteForward:
                                applyStatusShortcut("")
                                return .handled
                            default:
                                guard let char = press.characters.first,
                                      let status = Self.statusShortcut(for: char) else { return .ignored }
                                applyStatusShortcut(status)
                                return .handled
                            }
                        }
                    }
                }
            }
        }
    }

    private func dayRow(for row: AttendanceEntryRow, index: Int) -> some View {
        AttendanceCompactRow(
            row: row,
            index: index,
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
                    isAttendanceInspectorVisible = false
                } else {
                    historySelection = nil
                    selectedStudentId = row.student.id
                    isAttendanceInspectorVisible = true
                }
            },
            onToggleInjury: {
                Task { await toggleInjuryStatus(for: row.student) }
            },
            onQuickNote: {
                historySelection = nil
                selectedStudentId = row.student.id
                isAttendanceInspectorVisible = true
            }
        )
        .contextMenu {
            Button {
                Task { await toggleInjuryStatus(for: row.student) }
            } label: {
                Label(
                    row.isInjured ? "Quitar lesión" : "Marcar lesión",
                    systemImage: row.isInjured ? "heart.slash" : "bandage"
                )
            }
        }
    }

    private var historyContent: some View {
        // Scroll vertical externo + scroll horizontal solo para la rejilla: así
        // la tarjeta de patrones no se desplaza lateralmente al recorrer el mes.
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: MacAppStyle.sectionSpacing) {
                incidentPatternsCard

                ScrollView(.horizontal) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 0) {
                            historyHeaderCell("Alumno", width: 220)
                            ForEach(monthDates, id: \.self) { date in
                                historyHeaderCell(Self.dayHeaderString(date), width: 44)
                            }
                        }

                        ForEach(visibleHistoryStudents, id: \.id) { student in
                            LazyHStack(spacing: 0) {
                                Button {
                                    historySelection = nil
                                    selectedStudentId = student.id
                                } label: {
                                    Text(student.fullName)
                                        .font(.callout.weight(.medium))
                                        .lineLimit(1)
                                        .frame(width: 220, height: 42, alignment: .leading)
                                        .padding(.horizontal, 10)
                                }
                                .buttonStyle(MacHoverableButtonStyle(cornerRadius: 0))
                                .background(MacAppStyle.cardBackground)
                                .overlay(Rectangle().stroke(MacAppStyle.cardBorder, lineWidth: 0.5))

                                ForEach(monthDates, id: \.self) { date in
                                    historyCell(record: historyRecord(for: student.id, date: date), studentId: student.id, date: date)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// Heatmap de incidencias por semana y día lectivo. Reutiliza el mismo
    /// cálculo (`ChartKind.incidentHeatmap`) y el mismo render
    /// (`AnalyticsHeatmapView`) que Informes: aquí solo se trae al sitio donde
    /// el docente revisa el histórico del grupo.
    @ViewBuilder
    private var incidentPatternsCard: some View {
        VStack(alignment: .leading, spacing: MacAppStyle.innerPadding) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Patrones de incidencias")
                    .font(MacAppStyle.sectionTitle)
                Text(incidentHeatmapFacts?.subtitle ?? "Concentración de incidencias por semana y día lectivo.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if isLoadingIncidentHeatmap {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 16)
            } else if let facts = incidentHeatmapFacts, Self.hasIncidentData(facts) {
                HStack(spacing: MacAppStyle.cardSpacing) {
                    ForEach(facts.metrics) { metric in
                        MacMetricCard(
                            label: metric.title,
                            value: metric.value,
                            tint: MacAppStyle.warningTint,
                            systemImage: metric.systemImage
                        )
                    }
                }

                AnalyticsHeatmapView(cells: facts.heatmapCells)
                    .frame(minHeight: 200)

                ForEach(facts.factLines, id: \.self) { line in
                    Text(line)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("Sin incidencias registradas en las últimas semanas de este grupo.")
                    .font(MacAppStyle.bodyText)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
            }
        }
        .padding(MacAppStyle.innerPadding)
        .frame(maxWidth: 680, alignment: .leading)
        .background(MacAppStyle.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: MacAppStyle.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: MacAppStyle.cardRadius, style: .continuous)
                .stroke(MacAppStyle.cardBorder, lineWidth: 0.5)
        )
    }

    /// `ChartFacts.hasEnoughData` vale `!cells.isEmpty`, y las celdas se generan
    /// siempre (una por semana y día, aunque valgan 0), así que nunca es falso.
    /// Para decidir si hay algo que enseñar hace falta mirar los valores: un
    /// grupo sin incidencias merece un empty state, no una rejilla de ceros con
    /// un "mayor concentración: S-3 · L con 0 incidencias".
    private static func hasIncidentData(_ facts: KmpBridge.ChartFacts) -> Bool {
        facts.hasEnoughData && facts.heatmapCells.contains { $0.value > 0 }
    }

    /// Clave de recarga del heatmap: modo + grupo. `.task(id:)` cancela la
    /// carga anterior sola, así que no se queda en pantalla el grupo previo.
    private var incidentHeatmapKey: String {
        "\(mode.rawValue)|\(selectedClassId ?? -1)"
    }

    @MainActor
    private func reloadIncidentHeatmap() async {
        guard mode == .history, let classId = selectedClassId else {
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
    private var inspector: some View {
        if let student = selectedStudent {
            let recentRecords = history
                .filter { $0.studentId == student.id }
                .sorted { $0.date > $1.date }
            let studentIncidents = incidents.filter { $0.studentId?.int64Value == student.id }

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    MacPremiumInspectorHeader(
                        title: student.fullName,
                        subtitle: inspectorDate.formatted(date: .abbreviated, time: .omitted),
                        onClose: {
                            selectedStudentId = nil
                            historySelection = nil
                        }
                    ) {
                        inspectorStatusContent(record: selectedInspectionAttendance ?? recentRecords.first)
                    }

                    inspectorSection("Condición física") {
                        // Lesión con fechas y papel en clase (migración 51).
                        StudentInjuryCard(bridge: bridge, studentId: student.id, studentName: student.fullName)
                            .id(student.id)
                    }

                    inspectorSection("Histórico reciente") {
                        if recentRecords.isEmpty {
                            Text("Sin registros en el mes.")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(Array(recentRecords.prefix(8)), id: \.id) { record in
                                HStack {
                                    Text(record.date.formatted(date: .abbreviated, time: .omitted))
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    MacStatusPill(
                                        label: statusLabel(record.status),
                                        isActive: true,
                                        tint: AttendanceStatusOption.option(for: record.status)?.color ?? .secondary
                                    )
                                }
                            }
                        }
                    }

                    inspectorSection("Nota") {
                        TextEditor(text: $noteDraft)
                            .font(.callout)
                            .frame(minHeight: 70)
                            .padding(6)
                            .background(MacAppStyle.subtleFill)
                            .clipShape(RoundedRectangle(cornerRadius: MacAppStyle.chipRadius, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: MacAppStyle.chipRadius, style: .continuous)
                                    .stroke(MacAppStyle.cardBorder, lineWidth: 0.5)
                            }

                        Button {
                            Task { await saveAttendanceNote(for: student.id) }
                        } label: {
                            Label("Guardar nota", systemImage: "square.and.arrow.down")
                        }
                        .buttonStyle(.bordered)
                    }

                    inspectorSection("Sesiones vinculadas") {
                        if sessions.isEmpty {
                            Text("No hay sesiones planificadas para este día.")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(sessions) { entry in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(entry.session.teachingUnitName)
                                        .font(.callout.weight(.semibold))
                                        .lineLimit(1)
                                    Text("Periodo \(entry.session.period)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(MacAppStyle.subtleFill)
                                .clipShape(RoundedRectangle(cornerRadius: MacAppStyle.chipRadius, style: .continuous))
                            }
                        }
                    }

                    inspectorSection("Incidencias") {
                        if studentIncidents.isEmpty {
                            Text("Sin incidencias asociadas.")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(Array(studentIncidents.prefix(4)), id: \.id) { incident in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(incident.title)
                                        .font(.callout.weight(.semibold))
                                    Text(incident.detail ?? "Sin detalle")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                            }
                        }
                    }

                    inspectorSection("Accesos") {
                        MacPremiumInspectorActionGroup {
                            Button {
                                onOpenModule(.students, selectedClassId, student.id)
                            } label: {
                                Label("Abrir ficha", systemImage: "person.text.rectangle")
                            }
                            Button {
                                onOpenModule(.diary, selectedClassId, student.id)
                            } label: {
                                Label("Abrir diario", systemImage: "book.closed")
                            }
                            Button {
                                onOpenModule(.notebook, selectedClassId, student.id)
                            } label: {
                                Label("Abrir cuaderno", systemImage: "tablecells")
                            }
                            if let selectedClassId {
                                Button {
                                    Task { await createAttendanceIncident(for: student.id, classId: selectedClassId) }
                                } label: {
                                    Label("Registrar incidencia", systemImage: "exclamationmark.bubble")
                                }
                            }
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(MacAppStyle.pagePadding)
            }
            .background(MacAppStyle.cardBackground)
        } else {
            VStack(spacing: 12) {
                Image(systemName: "person.crop.circle.badge.checkmark")
                    .font(.system(size: 38))
                    .foregroundStyle(.secondary)
                Text("Selecciona un alumno")
                    .font(.headline)
                Text("Aquí aparecerán notas, histórico, sesiones e incidencias.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(MacAppStyle.pagePadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(MacAppStyle.cardBackground)
        }
    }

    private func inspectorSection<Content: View>(_ title: String, @ViewBuilder content: @escaping () -> Content) -> some View {
        MacPremiumInspectorSection(title: title) {
            VStack(alignment: .leading, spacing: 10) {
                content()
            }
        }
    }

    private func inspectorStatusContent(record: KmpBridge.AttendanceRecordSnapshot?) -> some View {
        let status = record?.status ?? ""
        let pills = HStack(spacing: 8) {
            MacStatusPill(
                label: status.isEmpty ? "Sin registro" : statusLabel(status),
                isActive: !status.isEmpty,
                tint: AttendanceStatusOption.option(for: record?.status)?.color ?? .secondary
            )
            if record?.followUpRequired == true {
                MacStatusPill(label: "Seguimiento", isActive: true, tint: MacAppStyle.warningTint)
            }
        }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                pills.fixedSize(horizontal: true, vertical: false)
                if !status.isEmpty, let student = selectedStudent {
                    Button {
                        Task { await updateAttendance(for: student, status: "") }
                    } label: {
                        Label("Desmarcar", systemImage: "arrow.counterclockwise")
                            .lineLimit(1)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                pills
                if !status.isEmpty, let student = selectedStudent {
                    Button {
                        Task { await updateAttendance(for: student, status: "") }
                    } label: {
                        Label("Desmarcar", systemImage: "arrow.counterclockwise")
                            .lineLimit(1)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
    }

    @MainActor
    private func bootstrap() async {
        isLoading = true
        await bridge.ensureClassesLoaded()
        if selectedClassId == nil {
            selectedClassId = attendanceStore.selectedStudentsClassId ?? attendanceStore.classes.first?.id
        }
        await reloadClassOverviews()
        await syncClassSelection()
        isLoading = false
        publishToolbarActions()
    }

    @MainActor
    private func syncClassSelection() async {
        guard selectedClassId != nil else {
            recordsByStudentId = [:]
            history = []
            return
        }
        await bridge.selectStudentsClass(classId: selectedClassId)
        await reloadAttendance()
    }

    @MainActor
    private func reloadAttendance() async {
        guard let selectedClassId else { return }
        isLoading = true
        let records: [KmpBridge.AttendanceRecordSnapshot]
        do {
            records = try await bridge.attendanceRecords(for: selectedClassId, on: selectedDate)
        } catch {
            bridge.status = AttendanceLogic.reloadFailureMessage
            isLoading = false
            return
        }
        recordsByStudentId = Dictionary(
            uniqueKeysWithValues: normalizedAttendanceRecords(records).map { ($0.studentId, $0) }
        )
        let range = monthRange(for: selectedDate)
        do {
            history = try await bridge.attendanceHistory(for: selectedClassId, from: range.start, to: range.end)
        } catch {
            bridge.status = AttendanceLogic.reloadFailureMessage
        }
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
        reconcileSelectedAttendanceSession()
        noteDraft = selectedInspectionAttendance?.note ?? ""
        isLoading = false
        publishToolbarActions()
    }

    @MainActor
    private func reloadClassOverviews() async {
        await bridge.ensureClassesLoaded()
        let range = monthRange(for: selectedDate)
        let loadedOverviews = try? await bridge.attendanceOverview(
            for: attendanceStore.classes.map(\.id),
            from: range.start,
            to: range.end
        )
        if loadedOverviews == nil {
            bridge.status = AttendanceLogic.sideReloadFailureMessage
        }
        classOverviews = AttendanceLogic.listAfterFailedReload(loadedOverviews, previous: classOverviews)
    }

    @MainActor
    private func updateAttendance(for student: Student, status: String) async {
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
                note: previousRecord?.note ?? "",
                hasIncident: previousRecord?.hasIncident ?? false,
                followUpRequired: previousRecord?.followUpRequired,
                sessionId: attendanceSessionId(for: selectedDate, existingRecord: previousRecord)
            )
            if saveRevisionByStudentId[student.id] == revision {
                savingStudentIds.remove(student.id)
                bridge.status = "Asistencia actualizada."
            }
            scheduleClassOverviewRefresh()
        } catch {
            if saveRevisionByStudentId[student.id] == revision {
                recordsByStudentId[student.id] = previousRecord
                savingStudentIds.remove(student.id)
            }
            bridge.status = "No se pudo guardar la asistencia: \(error.localizedDescription)"
        }
    }

    @MainActor
    private func toggleInjuryStatus(for student: Student) async {
        guard let selectedClassId else { return }
        let previousValue = isStudentInjured(student)
        let newValue = !previousValue
        localInjuryStatuses[student.id] = newValue
        selectedStudentId = student.id
        savingInjuryStudentIds.insert(student.id)
        defer { savingInjuryStudentIds.remove(student.id) }

        do {
            try await bridge.updateStudentInjuryStatus(
                studentId: student.id,
                isInjured: newValue,
                classId: selectedClassId
            )
            bridge.status = newValue ? "Alumno marcado con lesión." : "Lesión retirada."
            // La marca real ya está guardada: la local no debe tapar cambios posteriores
            // («Ha vuelto», fin de la lesión al cambiar de día).
            localInjuryStatuses[student.id] = nil
        } catch {
            localInjuryStatuses[student.id] = previousValue
            bridge.status = "No se pudo actualizar la lesión: \(error.localizedDescription)"
        }
    }

    @MainActor
    private func markAllPresent() async {
        guard let selectedClassId else { return }
        let students = filteredRows.map(\.student)
        guard !students.isEmpty else { return }
        let previousRecords = recordsByStudentId
        savingStudentIds.formUnion(students.map(\.id))
        let drafts = students.map { student in
            let previousRecord = previousRecords[student.id]
            applyLocalAttendanceStatus("PRESENTE", for: student, classId: selectedClassId)
            return KmpBridge.AttendanceDraft(
                studentId: student.id,
                classId: selectedClassId,
                date: selectedDate,
                status: "PRESENTE",
                note: previousRecord?.note ?? "",
                hasIncident: previousRecord?.hasIncident ?? false,
                followUpRequired: previousRecord?.followUpRequired,
                sessionId: attendanceSessionId(for: selectedDate, existingRecord: previousRecord)
            )
        }

        do {
            try await bridge.saveAttendanceBatch(records: drafts)
            savingStudentIds.subtract(students.map(\.id))
            scheduleClassOverviewRefresh()
            bridge.status = "Todos los alumnos filtrados marcados como presentes."
        } catch {
            recordsByStudentId = previousRecords
            savingStudentIds.subtract(students.map(\.id))
            bridge.status = "No se pudo marcar el grupo: \(error.localizedDescription)"
        }
    }

    private static func statusShortcut(for char: Character) -> String? {
        let mapping: [Character: String] = [
            "p": "PRESENTE",
            "a": "AUSENTE",
            "r": "TARDE",
            "j": "JUSTIFICADO",
            "m": "SIN_MATERIAL",
            "e": "EXENTO"
        ]
        return mapping[Character(char.lowercased())]
    }

    private func moveRosterSelection(by delta: Int) {
        guard !displayRows.isEmpty else { return }
        historySelection = nil
        guard let currentId = selectedStudentId,
              let index = displayRows.firstIndex(where: { $0.student.id == currentId }) else {
            selectedStudentId = displayRows.first?.student.id
            return
        }
        let newIndex = min(max(index + delta, 0), displayRows.count - 1)
        selectedStudentId = displayRows[newIndex].student.id
    }

    private func applyStatusShortcut(_ status: String) {
        guard let studentId = selectedStudentId ?? displayRows.first?.student.id,
              let student = displayRows.first(where: { $0.student.id == studentId })?.student else { return }
        historySelection = nil
        selectedStudentId = studentId
        let currentStatus = recordsByStudentId[studentId]?.status ?? ""
        let targetStatus = (currentStatus == status) ? "" : status
        Task { await updateAttendance(for: student, status: targetStatus) }
        moveRosterSelection(by: 1)
    }

    @MainActor
    private func repeatPattern() async {
        guard let selectedClassId else { return }
        do {
            let applied = try await bridge.repeatLatestAttendancePattern(classId: selectedClassId, targetDate: selectedDate)
            bridge.status = applied > 0 ? "Patrón anterior aplicado a \(applied) registros." : "No había patrón anterior reutilizable."
            await reloadAttendance()
            await reloadClassOverviews()
        } catch {
            bridge.status = "No se pudo copiar el patrón de asistencia. Las marcas de hoy no han cambiado."
        }
    }

    @MainActor
    private func saveAttendanceNote(for studentId: Int64) async {
        guard let selectedClassId else { return }
        let current = selectedInspectionAttendance
        do {
            try await bridge.saveAttendance(
                studentId: studentId,
                classId: selectedClassId,
                on: inspectorDate,
                status: current?.status ?? "PRESENTE",
                note: noteDraft,
                hasIncident: current?.hasIncident ?? false,
                followUpRequired: current?.followUpRequired,
                sessionId: attendanceSessionId(for: inspectorDate, existingRecord: current)
            )
            bridge.status = "Nota de asistencia guardada."
            applyLocalAttendanceNote(studentId: studentId, classId: selectedClassId, record: current)
        } catch {
            bridge.status = "No se pudo guardar la nota: \(error.localizedDescription)"
        }
    }

    @MainActor
    private func createAttendanceIncident(for studentId: Int64, classId: Int64) async {
        let statusText = selectedInspectionAttendance?.status ?? "sin registro previo"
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
                followUpRequired: true,
                sessionId: attendanceSessionId(for: inspectorDate, existingRecord: selectedInspectionAttendance)
            )
            bridge.status = "Incidencia registrada desde asistencia."
            applyLocalAttendanceIncident(studentId: studentId, classId: classId, record: selectedInspectionAttendance)
            scheduleClassOverviewRefresh()
        } catch {
            bridge.status = "No se pudo crear la incidencia: \(error.localizedDescription)"
        }
    }

    private func applyLocalAttendanceStatus(_ status: String, for student: Student, classId: Int64) {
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
            noteDraft = updated.note
        }
    }

    private func upsertHistoryRecord(_ record: KmpBridge.AttendanceRecordSnapshot) {
        if let index = history.firstIndex(where: { $0.studentId == record.studentId && Calendar.current.isDate($0.date, inSameDayAs: record.date) }) {
            history[index] = record
        } else {
            history.append(record)
        }
    }

    private func applyLocalAttendanceNote(
        studentId: Int64,
        classId: Int64,
        record: KmpBridge.AttendanceRecordSnapshot?
    ) {
        let updated = KmpBridge.AttendanceRecordSnapshot(
            id: record?.id ?? -studentId,
            studentId: studentId,
            classId: classId,
            date: inspectorDate,
            status: record?.status ?? "PRESENTE",
            note: noteDraft,
            hasIncident: record?.hasIncident ?? false,
            followUpRequired: record?.followUpRequired ?? false,
            sessionId: attendanceSessionId(for: inspectorDate, existingRecord: record)
        )
        if Calendar.current.isDate(inspectorDate, inSameDayAs: selectedDate) {
            recordsByStudentId[studentId] = updated
        }
        upsertHistoryRecord(updated)
        if let selection = historySelection, selection.studentId == studentId {
            historySelection = AttendanceHistorySelection(
                studentId: selection.studentId,
                date: selection.date,
                record: updated
            )
        }
    }

    private func applyLocalAttendanceIncident(
        studentId: Int64,
        classId: Int64,
        record: KmpBridge.AttendanceRecordSnapshot?
    ) {
        let updated = KmpBridge.AttendanceRecordSnapshot(
            id: record?.id ?? -studentId,
            studentId: studentId,
            classId: classId,
            date: inspectorDate,
            status: record?.status ?? "OBSERVACION",
            note: record?.note ?? noteDraft,
            hasIncident: true,
            followUpRequired: true,
            sessionId: attendanceSessionId(for: inspectorDate, existingRecord: record)
        )
        if Calendar.current.isDate(inspectorDate, inSameDayAs: selectedDate) {
            recordsByStudentId[studentId] = updated
        }
        upsertHistoryRecord(updated)
        if let selection = historySelection, selection.studentId == studentId {
            historySelection = AttendanceHistorySelection(
                studentId: selection.studentId,
                date: selection.date,
                record: updated
            )
        }
    }

    private func scheduleClassOverviewRefresh() {
        overviewRefreshTask?.cancel()
        overviewRefreshTask = Task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            await reloadClassOverviews()
        }
    }

    private func normalizedAttendanceRecords(_ records: [KmpBridge.AttendanceRecordSnapshot]) -> [KmpBridge.AttendanceRecordSnapshot] {
        Dictionary(grouping: records, by: \.studentId)
            .values
            .compactMap { duplicates in
                duplicates.max { lhs, rhs in
                    attendanceRecordPriority(lhs) < attendanceRecordPriority(rhs)
                }
            }
    }

    private func attendanceRecordPriority(_ record: KmpBridge.AttendanceRecordSnapshot) -> (Int, Int64) {
        (record.sessionId == nil ? 0 : 1, record.id)
    }

    private func reconcileSelectedAttendanceSession() {
        if let selectedAttendanceSessionId, sessions.contains(where: { $0.session.id == selectedAttendanceSessionId }) {
            return
        }
        selectedAttendanceSessionId = sessions.count == 1 ? sessions.first?.session.id : nil
    }

    private func attendanceSessionId(for date: Date, existingRecord: KmpBridge.AttendanceRecordSnapshot?) -> Int64? {
        if let existingSessionId = existingRecord?.sessionId {
            return existingSessionId
        }
        guard Calendar.current.isDate(date, inSameDayAs: selectedDate) else {
            return nil
        }
        return selectedAttendanceSessionId
    }


    private func historyRecord(for studentId: Int64, date: Date) -> KmpBridge.AttendanceRecordSnapshot? {
        history.first {
            $0.studentId == studentId && Calendar.current.isDate($0.date, inSameDayAs: date)
        }
    }

    private func monthRange(for date: Date) -> (start: Date, end: Date) {
        let calendar = Calendar.current
        guard let interval = calendar.dateInterval(of: .month, for: date) else {
            let day = calendar.startOfDay(for: date)
            return (day, day)
        }
        let end = calendar.date(byAdding: .second, value: -1, to: interval.end) ?? interval.end
        return (interval.start, end)
    }

    private func publishToolbarActions() {
        onToolbarActionsChange(
            MacAttendanceToolbarActions(
                mode: $mode,
                selectedDate: $selectedDate,
                classes: attendanceStore.classes,
                selectedClassId: selectedClassId,
                selectClass: { classId in selectClass(classId) },
                sessions: sessions,
                selectedSessionId: selectedAttendanceSessionId,
                sessionLabel: { entry in AttendanceLogic.sessionLabel(for: entry) },
                selectSession: { sessionId in selectSession(sessionId) },
                searchText: $searchText,
                selectedStatusFilter: $selectedStatusFilter,
                filterLabel: attendanceFilterLabel,
                filterIcon: attendanceFilterIcon,
                clearFilters: { clearAttendanceFilters() },
                canCloseSelection: selectedStudentId != nil || historySelection != nil,
                canMarkAllPresent: mode == .day && selectedClassId != nil && !filteredRows.isEmpty,
                canRepeatPattern: mode == .day && selectedClassId != nil,
                markAllPresent: { Task { await markAllPresent() } },
                repeatPattern: { Task { await repeatPattern() } },
                refresh: {
                    Task {
                        await reloadClassOverviews()
                        await reloadAttendance()
                    }
                },
                clearSelection: {
                    selectedStudentId = nil
                    historySelection = nil
                }
            )
        )
    }

    private func historyCell(record: KmpBridge.AttendanceRecordSnapshot?, studentId: Int64, date: Date) -> some View {
        let option = AttendanceStatusOption.option(for: record?.status)
        let isSelected = historySelection?.studentId == studentId && Calendar.current.isDate(historySelection?.date ?? .distantPast, inSameDayAs: date)
        return Button {
            selectedStudentId = studentId
            historySelection = AttendanceHistorySelection(studentId: studentId, date: date, record: record)
            noteDraft = record?.note ?? ""
        } label: {
            Text(option?.shortLabel ?? "·")
                .font(.caption.weight(.bold))
                .foregroundStyle(option?.color ?? .secondary)
                .frame(width: 44, height: 42)
                .background((option?.color ?? Color.secondary).opacity(record == nil ? 0.04 : 0.16))
                .overlay {
                    Rectangle()
                        .stroke(isSelected ? Color.accentColor : MacAppStyle.cardBorder, lineWidth: isSelected ? 1.4 : 0.5)
                }
        }
        .buttonStyle(.plain)
    }

    private func historyHeaderCell(_ title: String, width: CGFloat) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(width: width, height: 36)
            .background(MacAppStyle.subtleFill)
            .overlay(Rectangle().stroke(MacAppStyle.cardBorder, lineWidth: 0.5))
    }

    private func overviewChip(_ label: String, _ value: Int, _ tint: Color) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .foregroundStyle(.secondary)
            Text("\(value)")
                .fontWeight(.semibold)
                .foregroundStyle(tint)
        }
        .font(.caption)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(tint.opacity(0.10))
        .clipShape(RoundedRectangle(cornerRadius: MacAppStyle.chipRadius, style: .continuous))
    }

    private func statusLabel(_ status: String) -> String {
        AttendanceStatusOption.option(for: status)?.label ?? status
    }

    private static func dayHeaderString(_ date: Date) -> String {
        date.formatted(.dateTime.day())
    }

}
