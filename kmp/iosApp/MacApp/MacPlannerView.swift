import SwiftUI
import AppKit
import MiGestorKit

/// Acciones/estado que `MacPlannerView` publica hacia `MacRootView` para poder
/// pintar una toolbar nativa de macOS (en vez de la barra estilo iOS) — mismo
/// patrón ya usado por Notebook/Dashboard/Asistencia/Pruebas físicas
/// (`onToolbarActionsChange` + `@State` en el root).
struct PlannerMacToolbarActions {
    var activeSection: Binding<PlannerWorkspaceSection>
    var selectedGroupId: Binding<Int64?>
    var searchText: Binding<String>
    var density: Binding<PlannerDensity>
    let groups: [SchoolClass]
    let canUndoCascadeMove: Bool
    let canClearSchedulelessWeek: Bool
    /// Estado/acciones del modo selección múltiple, espejo de
    /// `PlannerLiquidGlassControls` en iPad (`vm.selectionMode` / `vm.selectedSessionIds`).
    let isSelectionModeActive: Bool
    let canCopySelection: Bool
    let makeShareText: @MainActor () -> String
    let onPreviousMonth: () -> Void
    let onNextMonth: () -> Void
    let onTodayMonth: () -> Void
    let onPreviousWeek: () -> Void
    let onNextWeek: () -> Void
    let onToday: () -> Void
    let onPreviousDay: () -> Void
    let onNextDay: () -> Void
    let onTodayDay: () -> Void
    let onNewSession: () -> Void
    let onUndoCascadeMove: () -> Void
    let onClearSchedulelessWeek: () -> Void
    let onToggleSelectionMode: () -> Void
    let onCopyToNextWeek: () -> Void
    let onMoveOneDay: () -> Void
    /// Usados por el inspector de sesión en `MacRootView` (que no tiene acceso
    /// directo al `PlannerWorkspaceViewModel`, propio de `MacPlannerView`).
    let onOpenDiary: (PlanningSession) -> Void
    let onEditSession: (PlanningSession) -> Void
    let onDeleteSession: (PlanningSession) -> Void
    let onShowCalendarMilestones: () -> Void
}


struct MacPlannerView: View {
    let bridge: KmpBridge
    /// Lo guarda `WorkspaceBridgeStores`: sobrevive al salir del Planner.
    @ObservedObject var vm: PlannerWorkspaceViewModel
    @Environment(\.uiFeatureFlags) private var uiFeatureFlags
    @Binding var selectedSessionIdFromRoot: Int64?
    @Binding var inspectorSession: PlanningSession?
    let onToolbarActionsChange: (PlannerMacToolbarActions?) -> Void
    let onOpenDiaryDirect: (PlanningSession) -> Void
    @State private var showingScheduleSettings = false
    @State private var showingCalendarMilestones = false
    @State private var showingClearSchedulelessWeekConfirmation = false
    @State private var transientMessage: String?
    @State private var groupFilterId: Int64?
    @State private var selectedWeekCell: PlannerCellKey? = nil
    @State private var selectedWeekDay: Int? = nil
    @StateObject private var cascadeCoordinator = PlannerCascadeDropCoordinator()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PlannerToolbar(
                vm: vm,
                weekBoard: vm.weekBoard,
                onUndoCascadeMove: { cascadeCoordinator.undoLastMove(vm: vm) },
                showsNavigationControls: false,
                onShowCalendarMilestones: { showingCalendarMilestones = true }
            )

            if let transientMessage, !transientMessage.isEmpty {
                MacPlannerBanner(message: transientMessage, isError: cascadeCoordinator.transientIsError)
                    .padding(.horizontal, EvaluationDesign.screenPadding)
                    .padding(.bottom, 8)
                    .transition(uiFeatureFlags.bannerTransition)
            }

            plannerCenterContent
                .id(vm.activeSection)
                // Sin fundido al cambiar de pestaña.
                .transition(.identity)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(MacAppStyle.pageBackground)
        .animation(uiFeatureFlags.interactionAnimation, value: transientMessage)
        .appOnChange(of: cascadeCoordinator.transientMessage) { newValue in
            guard let newValue else { return }
            transientMessage = newValue
        }
        .onAppear {
            Task { await vm.refreshOnReappear() }
        }
        .reloadOnLanSync(.planner) { await vm.refreshOnReappear() }

        .task {
            await vm.bind(bridge: bridge)
            await syncInspectorStudents(for: vm.selectedSession)
            if let sessionId = selectedSessionIdFromRoot {
                await applySessionIdFromRoot(sessionId)
            }
        }
        .appOnChange(of: selectedSessionIdFromRoot) { newValue in
            guard let newValue else { return }
            Task {
                await applySessionIdFromRoot(newValue)
            }
        }
        .appOnChange(of: vm.selectedSession?.id) { _ in
            Task {
                await syncInspectorStudents(for: vm.selectedSession)
            }
        }
        .sheet(isPresented: $vm.showingComposer) {
            PlannerSessionComposerSheet(vm: vm)
                .frame(minWidth: 920, minHeight: 720)
        }
        .sheet(isPresented: $showingScheduleSettings, onDismiss: {
            Task { await vm.reloadAll() }
        }) {
            MacPlannerScheduleSettingsSheet(
                bridge: bridge,
                selectedClassId: Binding(
                    get: { groupFilterId },
                    set: { groupFilterId = $0 }
                ),
                onClose: {
                    showingScheduleSettings = false
                }
            )
            .frame(minWidth: 980, minHeight: 760)
        }
        .sheet(isPresented: $showingCalendarMilestones, onDismiss: {
            // También al cerrar deslizando: puede haber creado o borrado hitos.
            vm.cachedCalendarEvents = nil
            Task { await vm.reloadHolidays() }
        }) {
            SchoolCalendarEventsOverviewSheet(
                bridge: bridge,
                onClose: { showingCalendarMilestones = false }
            )
        }
        .alert("Limpiar semana sin franjas", isPresented: $showingClearSchedulelessWeekConfirmation) {

            Button("Cancelar", role: .cancel) {}
            Button("Eliminar sesiones planificadas", role: .destructive) {
                Task { await vm.clearCurrentWeekSessionsWithoutSchedule(groupId: vm.selectedGroupId) }
            }
        } message: {
            Text("No hay franjas en la agenda. Se eliminarán las sesiones planificadas de la semana actual y se conservarán las completadas.")
        }
        .alert(
            "Mover sesiones impartidas",
            isPresented: Binding(
                get: { cascadeCoordinator.pendingConfirmation != nil },
                set: { if !$0 { cascadeCoordinator.pendingConfirmation = nil } }
            )
        ) {
            Button("Cancelar", role: .cancel) {
                cascadeCoordinator.cancelPendingMove()
            }
            Button("Mover") {
                cascadeCoordinator.confirmPendingMove(vm: vm)
            }
        } message: {
            Text("La cascada incluye sesiones ya impartidas o canceladas. Si pulsas Mover, también se recolocan. Si cancelas, se quedan donde están.")
        }
        .alert(
            "La franja ya tiene una sesión",
            isPresented: Binding(
                get: { cascadeCoordinator.pendingCopy != nil },
                set: { if !$0 { cascadeCoordinator.pendingCopy = nil } }
            )
        ) {
            Button("Cancelar", role: .cancel) {
                cascadeCoordinator.cancelPendingCopy()
            }
            Button("Sustituir", role: .destructive) {
                cascadeCoordinator.confirmPendingCopy(vm: vm)
            }
        } message: {
            Text("Si pulsas Sustituir, la sesión que hay ahora se borra y se pone la copia en su lugar.")
        }
        .sheet(
            isPresented: Binding(
                get: { vm.copyDialogSessionId != nil },
                set: { if !$0 { vm.copyDialogSessionId = nil } }
            )
        ) {
            if let sessionId = vm.copyDialogSessionId,
               let session = vm.sessions.first(where: { $0.id == sessionId }) {
                PlannerCopySessionSheet(
                    vm: vm,
                    session: session,
                    onCopy: { groupId, date, period in
                        vm.copyDialogSessionId = nil
                        cascadeCoordinator.copyChosen(sessionId: sessionId, groupId: groupId, date: date, period: period, vm: vm)
                    },
                    onCancel: { vm.copyDialogSessionId = nil }
                )
            }
        }
        .task {
            publishToolbarActions()
        }
        .appOnChange(of: vm.activeSection) { _ in publishToolbarActions() }
        .appOnChange(of: vm.groups.map(\.id)) { _ in publishToolbarActions() }
        .appOnChange(of: vm.lastCascadeMove?.movedCount) { _ in publishToolbarActions() }
        .appOnChange(of: vm.sessions.count) { _ in publishToolbarActions() }
        .appOnChange(of: vm.selectionMode) { _ in publishToolbarActions() }
        .appOnChange(of: vm.selectedSessionIds) { _ in publishToolbarActions() }
        .onDisappear {
            onToolbarActionsChange(nil)
        }
    }

    private func publishToolbarActions() {
        onToolbarActionsChange(
            PlannerMacToolbarActions(
                activeSection: Binding(get: { vm.activeSection }, set: { vm.activeSection = $0 }),
                selectedGroupId: Binding(get: { vm.selectedGroupId }, set: { vm.selectGroup($0) }),
                searchText: Binding(
                    get: { vm.searchText },
                    set: { vm.searchText = $0; vm.scheduleSearch() }
                ),
                density: Binding(get: { vm.density }, set: { vm.density = $0 }),
                groups: vm.groups,
                canUndoCascadeMove: vm.lastCascadeMove != nil,
                canClearSchedulelessWeek: vm.canClearSchedulelessWeekSessions,
                isSelectionModeActive: vm.selectionMode,
                canCopySelection: !vm.selectedSessionIds.isEmpty,
                makeShareText: { vm.exportText() },
                onPreviousMonth: { Task { await vm.previousMonth() } },
                onNextMonth: { Task { await vm.nextMonth() } },
                onTodayMonth: { Task { await vm.goToTodayMonth() } },
                onPreviousWeek: { Task { await vm.previousWeek() } },
                onNextWeek: { Task { await vm.nextWeek() } },
                onToday: { Task { await vm.goToCurrentWeek() } },
                onPreviousDay: { Task { await vm.goToPreviousDayInDayView() } },
                onNextDay: { Task { await vm.goToNextDayInDayView() } },
                onTodayDay: { Task { await vm.goToTodayInDayView() } },
                onNewSession: { openComposerForCurrentFilter() },
                onUndoCascadeMove: { cascadeCoordinator.undoLastMove(vm: vm) },
                onClearSchedulelessWeek: { showingClearSchedulelessWeekConfirmation = true },
                onToggleSelectionMode: {
                    vm.selectionMode.toggle()
                    if !vm.selectionMode { vm.selectedSessionIds.removeAll() }
                },
                onCopyToNextWeek: { Task { await vm.bulkCopyToNextWeek() } },
                onMoveOneDay: { Task { await vm.bulkMoveOneDay() } },
                onOpenDiary: { session in
                    inspectorSession = nil
                    Task { await vm.select(session: session) }
                },
                onEditSession: { session in
                    inspectorSession = nil
                    vm.openComposer(for: session)
                },
                onDeleteSession: { session in
                    inspectorSession = nil
                    Task { await vm.deleteSession(session) }
                },
                onShowCalendarMilestones: { showingCalendarMilestones = true }
            )
        )

    }

    private func openMacSession(_ session: PlanningSession) {
        Task {
            await vm.select(session: session)
        }
        inspectorSession = session
    }

    private func openMacSessionDiary(_ session: PlanningSession) {
        Task {
            await vm.select(session: session)
        }
        onOpenDiaryDirect(session)
    }

    private func applySessionIdFromRoot(_ sessionId: Int64) async {
        do {
            let session = try await bridge.plannerGetSession(id: sessionId)
            await vm.applyExternalContext(
                week: Int(session.weekNumber),
                year: Int(session.year),
                groupId: session.groupId,
                sessionId: session.id
            )
            selectedSessionIdFromRoot = nil

            await vm.select(session: session)
            inspectorSession = session
        } catch {
            print("Error getting session from root: \(error)")
        }
    }

    private func syncInspectorStudents(for session: PlanningSession?) async {
        guard let session else { return }
        await Task.yield()
        bridge.selectClass(id: session.groupId)
        await bridge.selectStudentsClass(classId: session.groupId)
    }

    @ViewBuilder
    private var plannerCenterContent: some View {
        switch vm.activeSection {
        case .month:
            PlannerMonthCalendarView(
                vm: vm,
                onOpenSession: openMacSession,
                onOpenSettings: { showingScheduleSettings = true },
                showsInlineNavigation: false,
                showsInlineGroupFilter: false
            )
        case .week:
            PlannerWeekMiniatureLayout(
                weekBoard: vm.weekBoard,
                vm: vm,
                selectedCell: $selectedWeekCell,
                selectedDay: $selectedWeekDay,
                onOpenSession: openMacSession,
                onOpenDiary: openMacSessionDiary,
                onDropSession: { sessionId, day, period in
                    cascadeCoordinator.handleDrop(sessionId: sessionId, day: day, period: period, vm: vm)
                },
                onOpenSettings: { showingScheduleSettings = true }
            )
        case .day:
            PlannerDayView(
                vm: vm,
                onOpenSession: openMacSession,
                showsInlineNavigation: false,
                showsInlinePrimaryAction: false,
                onOpenScheduleSettings: { showingScheduleSettings = true }
            )
        case .sequence:
            PlannerSequenceGanttView(
                vm: vm,
                onOpenSession: openMacSession,
                showsInlineGroupFilter: false
            )
        case .term:
            PlannerTermBoardView(
                vm: vm,
                onOpenSession: openMacSession
            )
        case .summary:
            PlannerSummaryDashboard(
                vm: vm,
                onOpenSettings: { showingScheduleSettings = true },
                onOpenSession: openMacSession
            )
        }
    }

    private func openComposerForCurrentFilter() {
        if vm.activeSection == .day {
            vm.openComposer(
                day: vm.selectedDayForDayView,
                period: vm.visibleSlots.first?.period ?? 1
            )
        } else {
            vm.openComposer()
        }
        if let groupFilterId {
            vm.composerDraft.groupId = groupFilterId
        }
    }
}

private struct MacPlannerBanner: View {
    let message: String
    var isError = false

    private var tint: Color { isError ? .orange : MacAppStyle.successTint }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(tint)
            Text(message)
                .font(.callout.weight(.medium))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: MacAppStyle.cardRadius, style: .continuous))
    }
}

private struct MacPlannerScheduleSettingsSheet: View {
    let bridge: KmpBridge
    @Binding var selectedClassId: Int64?
    let onClose: () -> Void

    var body: some View {
        TeacherScheduleWizard(
            bridge: bridge,
            selectedClassId: $selectedClassId,
            onClose: onClose
        )
        .background(MacAppStyle.pageBackground)
    }
}
