import SwiftUI
import UniformTypeIdentifiers
import MiGestorKit

#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

private struct WebEmailSheetRequest: Identifiable {
    let id = UUID()
    let task: WebSubmissionTaskInfo
    let mode: WebSubmissionMailComposerMode
    let preselectedStudentIds: Set<Int64>?
}

/// Bandeja operativa de Entregas web.
///
/// El Mac es el centro de esta función: aquí se publican formularios, se
/// conservan las correspondencias privadas y se importan lotes. La pantalla ya
/// no depende de un único grupo ni del formulario más reciente.
struct WebSubmissionsWorkspaceView: View {
    /// Solo se redibuja cuando cambia lo que lee del bridge (allStudents, classes, selectedStudentsClassId),
    /// no con cada cambio del Cuaderno o de la sincronización.
    @Environment(\.kmpBridgeReference) private var bridgeReference
    @StateObject private var bridgeWatch = KmpBridgeWatch()
    private var bridge: KmpBridge {
        bridgeWatch.bridge(bridgeReference) { [.init($0.allStudents), .init($0.classes), .init($0.selectedStudentsClassId)] }
    }

    @AppStorage("webSubmissions.baseURL") private var baseURL = "https://projectosef.alwaysdata.net"
    @AppStorage("webSubmissions.deliveryEmail") private var deliveryEmail = ""

    @State private var tasks: [WebSubmissionTaskInfo] = []
    @State private var snapshots: [String: WebSubmissionSnapshot] = [:]
    @State private var manifests: [String: WebFormManifest] = [:]
    @State private var manifestJSONByFormInstanceId: [String: Data] = [:]
    @State private var linksByFormInstanceId: [String: [WebPublishedStudentLink]] = [:]
    @State private var loading = false
    /// El detalle de cada tarea (para importar) llega después de pintar la lista.
    @State private var detailsLoading = false
    @State private var reloadGeneration = 0
    @State private var errorMessage: String?
    @State private var importSummary: String?
    @State private var importSummaryHasWarning = false
    @State private var importing = false
    @State private var collecting = false
    @State private var revoking = false
    @State private var reopening = false

    @State private var selectedGroupFilter = "all"
    @State private var statusFilter: WebSubmissionTaskFilter = .active
    @State private var searchText = ""

    @State private var creationClassId: Int64?
    @State private var creationInstruments: [WebPublishableInstrument] = []
    @State private var showingPublish = false
    @State private var showingPortal = false
    @State private var publishing = false
    @State private var publishResult: WebPublishResult?
    @State private var pendingReminderSchedule: WebReminderSchedule?
    @State private var emailRequest: WebEmailSheetRequest?
    @State private var passportTask: WebSubmissionTaskInfo?
    @State private var peerTask: WebSubmissionTaskInfo?
    @State private var taskToRevoke: WebSubmissionTaskInfo?
    @State private var taskToReopen: WebSubmissionTaskInfo?
    @State private var selectedDetailTaskId: String?
    @State private var compactDetailTask: WebSubmissionTaskInfo?
    @State private var loadingLinksTaskId: String?
    @State private var trackingByFormInstanceId: [String: WebTaskTrackingState] = [:]
    @State private var manualReminderTasks: [WebSubmissionTaskInfo] = []
    @State private var reminderNotice: String?
    @State private var showingManualImportPicker = false
    @State private var manualImportPreview: WebSubmissionImportPreview?
    @State private var selectionMode = false
    @State private var selectedTaskIDs: Set<String> = []
    @State private var bulkActionToConfirm: WebSubmissionBulkAction?
    @State private var bulkProcessing = false
    @State private var workspaceWidth: CGFloat = 1000

    private var isWideWorkspace: Bool { workspaceWidth >= 740 }

    private var masterListWidth: CGFloat {
        min(max(workspaceWidth * 0.30, 272), 340)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            #if os(macOS)
            selectionBar
            #endif

            reminderBanner

            if let importSummary {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: importSummaryHasWarning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(importSummaryHasWarning ? .orange : .green)
                    Text(importSummary)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(importSummaryHasWarning ? .orange : .green)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button {
                        self.importSummary = nil
                        self.importSummaryHasWarning = false
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("Ocultar aviso")
                }
            }

            masterDetailContent
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onGeometryChange(for: CGFloat.self) { proxy in
            (proxy.size.width / 16).rounded(.down) * 16
        } action: { newWidth in
            guard newWidth > 0, newWidth != workspaceWidth else { return }
            workspaceWidth = newWidth
        }
        .task {
            if creationClassId == nil {
                creationClassId = bridge.selectedStudentsClassId ?? bridge.classes.first?.id
            }
            await reload()
            await bridge.syncWebSubmissionsParity()
            await reload()
            await collectFromInbox()
            await processDueReminders()
            // Comprueba recordatorios pendientes cada 15 minutos mientras la app esté abierta.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(900))
                guard !Task.isCancelled else { break }
                await collectFromInbox(reportErrors: false)
                await processDueReminders()
            }
        }
        .reloadOnLanSync(.webSubmissions) {
            _ = await bridge.syncWebSubmissionAssetsIfPaired()
            await reload()
        }
        .task(id: selectedDetailTaskId) {
            if let task = selectedDetailTask {
                await loadLinksAndTracking(for: task)
            }
        }
        // Revisar las columnas publicables es una consulta por columna: solo se hace
        // al abrir la hoja de publicar, no al entrar en la pantalla.
        .task(id: showingPublish ? creationClassId : nil) {
            guard showingPublish else { return }
            await reloadCreationInstruments()
        }
        .fileImporter(
            isPresented: $showingManualImportPicker,
            allowedContentTypes: [.mgsub],
            allowsMultipleSelection: true
        ) { result in
            handleManualImportFiles(result)
        }
        .sheet(item: $manualImportPreview) { lote in
            WebSubmissionImportSheet(
                formTitle: "Lote de entregas",
                preview: lote,
                roster: [],
                isImporting: importing,
                onConfirm: { decisions in
                    Task { await confirmImport(decisions) }
                },
                taskInfoByFormInstanceId: Dictionary(uniqueKeysWithValues: tasks.map { ($0.formInstanceId, $0) }),
                rosterByFormInstanceId: snapshots.mapValues(\.roster)
            )
        }
        .sheet(isPresented: $showingPublish) {
            WebSubmissionPublishSheet(
                classId: creationClassId ?? 0,
                className: creationClassName,
                instruments: creationInstruments,
                availableGroups: bridge.classes.map { (id: $0.id, name: $0.name) },
                onSelectClass: { newClassId in
                    creationClassId = newClassId
                },
                baseURL: $baseURL,
                deliveryEmail: $deliveryEmail,
                isPublishing: publishing,
                onPublish: { columnId, url, correo, caducidad, modo, idioma, dibujos, coevaluacion in
                    Task {
                        await publish(
                            columnId: columnId,
                            baseURL: url,
                            deliveryEmail: correo,
                            expiresAt: caducidad,
                            mode: modo,
                            locale: idioma,
                            visuals: dibujos,
                            peer: coevaluacion
                        )
                    }
                },
                onScheduleReminder: { schedule in
                    pendingReminderSchedule = schedule
                },
                onSendLinksNow: { result in
                    showingPublish = false
                    Task {
                        if let task = tasks.first(where: { $0.formInstanceId == result.formInstanceId }) {
                            selectedDetailTaskId = task.formInstanceId
                            await loadLinksAndTracking(for: task)
                            emailRequest = WebEmailSheetRequest(task: task, mode: .initial, preselectedStudentIds: nil)
                        }
                    }
                },
                onDetectPeerGroups: { columnId in
                    await bridge.detectPeerGroupsForColumn(classId: creationClassId ?? 0, columnId: columnId)
                },
                result: publishResult
            )
        }
        .sheet(isPresented: $showingPortal) {
            portalSheet
        }
        .sheet(item: $emailRequest) { request in
            WebSubmissionLinkEmailSheet(
                task: request.task,
                links: linksByFormInstanceId[request.task.formInstanceId] ?? [],
                snapshot: snapshots[request.task.formInstanceId],
                tracking: trackingByFormInstanceId[request.task.formInstanceId],
                initialMode: request.mode,
                preselectedStudentIds: request.preselectedStudentIds,
                onDelivered: { deliveredIds in
                    let updated = WebSubmissionTrackingStore.recordEmailsSent(
                        formInstanceId: request.task.formInstanceId,
                        studentIds: deliveredIds
                    )
                    trackingByFormInstanceId[request.task.formInstanceId] = updated
                    manualReminderTasks.removeAll { $0.formInstanceId == request.task.formInstanceId }
                    Task { _ = await bridge.syncWebSubmissionAssetsIfPaired() }
                }
            )
        }
        .sheet(item: $taskToReopen) { task in
            WebSubmissionReopenSheet(
                task: task,
                isSubmitting: reopening,
                onConfirm: { newExpiry in
                    Task { await reopen(task, newExpiresAt: newExpiry) }
                }
            )
        }
        .sheet(item: $compactDetailTask) { task in
            NavigationStack {
                detailPane(for: task)
                    .padding(16)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cerrar") { compactDetailTask = nil }
                        }
                    }
            }
            #if !os(macOS)
            .presentationDetents([.large])
            #endif
        }
        .sheet(item: $peerTask) { task in
            WebPeerResultsSheet(
                task: task,
                load: { await bridge.loadWebPeerResults(formInstanceId: task.formInstanceId) },
                collect: { await collectFromInbox(reportErrors: false) },
                onSplitColumns: {
                    try await bridge.splitExistingPeerFormIntoTwoColumns(formInstanceId: task.formInstanceId)
                }
            )
        }
        .sheet(item: $passportTask) { task in
            WebPassportProgressSheet(
                task: task,
                load: { await bridge.loadWebPassportProgress(formInstanceId: task.formInstanceId) },
                collect: { await collectFromInbox(reportErrors: false) },
                copyLinks: {
                    #if os(macOS)
                    copyLinks(for: task)
                    #endif
                },
                markSeen: { studentId in
                    bridge.markWebPassportSeen(formInstanceId: task.formInstanceId, studentId: studentId)
                }
            )
        }
        .alert(
            "No se pudo completar la operación",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { visible in if !visible { errorMessage = nil } }
            )
        ) {
            Button("Entendido") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .alert(
            "Revocar tarea web",
            isPresented: Binding(
                get: { taskToRevoke != nil },
                set: { visible in if !visible { taskToRevoke = nil } }
            )
        ) {
            Button("Revocar tarea", role: .destructive) {
                guard let task = taskToRevoke else { return }
                taskToRevoke = nil
                Task { await revoke(task) }
            }
            Button("Cancelar", role: .cancel) {
                taskToRevoke = nil
            }
        } message: {
            Text(
                "\(taskToRevoke?.title ?? "Esta tarea") quedará como Revocada en este Mac. "
                + "No se borrarán el historial ni las entregas ya recibidas. Para bloquear nuevos accesos, retira también el manifiesto público ya desplegado."
            )
        }
        .alert(
            "Gestionar tareas seleccionadas",
            isPresented: Binding(
                get: { bulkActionToConfirm != nil },
                set: { visible in if !visible { bulkActionToConfirm = nil } }
            )
        ) {
            if let action = bulkActionToConfirm {
                switch action {
                case .revoke:
                    Button("Revocar seleccionadas", role: .destructive) {
                        confirmBulkAction(action)
                    }
                case .archive:
                    Button("Archivar seleccionadas") {
                        confirmBulkAction(action)
                    }
                case .restore:
                    Button("Restaurar seleccionadas") {
                        confirmBulkAction(action)
                    }
                }
            }
            Button("Cancelar", role: .cancel) {
                bulkActionToConfirm = nil
            }
        } message: {
            Text(bulkConfirmationMessage)
        }
    }

    @ViewBuilder
    private var header: some View {
        if workspaceWidth >= 820 {
            HStack(alignment: .center, spacing: 16) {
                titleBlock
                Spacer(minLength: 12)
                wideCreationControls(fixedWidth: true)
            }
        } else if workspaceWidth >= 520 {
            VStack(alignment: .leading, spacing: 10) {
                titleBlock
                wideCreationControls(fixedWidth: true)
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                titleBlock
                stackedCreationControls
            }
        }
    }

    /// Hoja del portal del alumnado. La lógica vive en `WebPortal*`; aquí solo se enchufa.
    @ViewBuilder
    private var portalSheet: some View {
        if let storeURL = WebPortalStore.standard()?.fileURL {
            WebPortalSheet(
                groups: bridge.classes.map { .init(id: $0.id, name: $0.name) },
                classId: creationClassId ?? bridge.classes.first?.id ?? 0,
                model: WebPortalViewModel(
                    baseURL: baseURL,
                    storeURL: storeURL,
                    republish: { bridge.schedulePortalRepublish(formInstanceIds: nil) }
                ),
                loadStudents: { classId in
                    let alumnado = (try? await bridge.container.classesRepository.listStudentsInClass(classId: classId)) ?? []
                    return alumnado.map {
                        WebPortalStudent(id: $0.id, firstName: $0.firstName, lastName: $0.lastName, email: $0.email)
                    }
                },
                loadGrades: { classId, tabId in await bridge.portalGradeOverview(classId: classId, tabId: tabId) },
                gradesChanged: { classId, immediately in
                    bridge.schedulePortalGradesRepublish(classId: classId, immediately: immediately)
                },
                loadTournaments: { classId in await bridge.portalTournamentOverview(classId: classId) },
                tournamentsChanged: { classId, immediately in
                    bridge.schedulePortalTournamentsRepublish(classId: classId, immediately: immediately)
                },
                loadPE: { classId in await bridge.portalPEOverview(classId: classId) },
                peChanged: { classId, immediately in
                    bridge.schedulePortalPERepublish(classId: classId, immediately: immediately)
                },
                loadPreview: { classId, student, status in
                    await bridge.portalStudentPreview(classId: classId, student: student, status: status)
                }
            )
        }
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 2) {
            #if os(macOS)
            Text("Entregas web")
                .font(.title2.weight(.bold))
                .lineLimit(1)
            Text("Publica formularios y recoge entregas de todos tus grupos.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            #else
            Text("Publica formularios, envía enlaces y sigue el estado de cada alumno en tiempo real.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            #endif
        }
    }

    private func wideCreationControls(fixedWidth: Bool) -> some View {
        HStack(spacing: 8) {
            checkInboxButton
            portalButton
            newTaskButton
            moreActionsMenu
        }
        .fixedSize(horizontal: fixedWidth, vertical: false)
    }

    private var stackedCreationControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                newTaskButton
                moreActionsMenu
            }
            HStack(spacing: 8) {
                checkInboxButton
                portalButton
            }
        }
    }

    @ViewBuilder
    private var checkInboxButton: some View {
        if hasInboxTasks {
            Button {
                Task {
                    await bridge.syncWebSubmissionsParity()
                    await reload()
                    await collectFromInbox()
                    await processDueReminders()
                }
            } label: {
                Label(collecting ? "Comprobando…" : "Comprobar", systemImage: "arrow.clockwise")
                    .lineLimit(1)
            }
            .buttonStyle(.bordered)
            .disabled(collecting || importing || detailsLoading)
        }
    }

    private var portalButton: some View {
        Button {
            showingPortal = true
        } label: {
            Label("Portal del alumnado", systemImage: "person.crop.rectangle.stack")
                .lineLimit(1)
        }
        .buttonStyle(.bordered)
        .disabled(creationClassId == nil || loading)
    }

    private var newTaskButton: some View {
        Button {
            if let matchedClass = bridge.classes.first(where: { $0.name == selectedGroupFilter }) {
                creationClassId = matchedClass.id
            } else if creationClassId == nil {
                creationClassId = bridge.selectedStudentsClassId ?? bridge.classes.first?.id
            }
            publishResult = nil
            pendingReminderSchedule = nil
            showingPublish = true
        } label: {
            Label("Nueva tarea web", systemImage: "plus.circle.fill")
                .lineLimit(1)
        }
        .buttonStyle(.borderedProminent)
        .disabled(bridge.classes.isEmpty || loading)
    }

    private var moreActionsMenu: some View {
        Menu {
            Button {
                showingManualImportPicker = true
            } label: {
                Label("Importar lote manual (.mgsub)…", systemImage: "tray.and.arrow.down")
            }
            .disabled(importing || detailsLoading || manifests.isEmpty)

            #if os(macOS)
            Divider()
            Button {
                selectionMode.toggle()
                if !selectionMode { selectedTaskIDs.removeAll() }
            } label: {
                Label(selectionMode ? "Salir de selección" : "Seleccionar tareas", systemImage: "checklist")
            }
            .disabled(loading || bulkProcessing)
            #endif
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 16))
        }
        .menuStyle(.borderlessButton)
        .help("Más opciones")
    }

    @ViewBuilder
    private var reminderBanner: some View {
        if let reminderNotice {
            HStack(spacing: 10) {
                Image(systemName: "bell.badge.fill")
                    .foregroundStyle(.indigo)
                Text(reminderNotice)
                    .font(.callout)
                Spacer(minLength: 8)
                Button("Ocultar") { self.reminderNotice = nil }
                    .buttonStyle(.borderless)
                    .font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.indigo.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }

        if let firstDue = manualReminderTasks.first {
            let pendingCount = max(0, firstDue.totalStudents - firstDue.submittedStudentCount)
            HStack(spacing: 12) {
                Image(systemName: "bell.badge.fill")
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Recordatorio listo · \(firstDue.title)")
                        .font(.callout.weight(.semibold))
                    Text(
                        manualReminderTasks.count > 1
                            ? "\(pendingCount) alumnos pendientes (y \(manualReminderTasks.count - 1) tarea más)."
                            : "\(pendingCount) alumnos pendientes antes del cierre."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Button("Enviar recordatorio") {
                    Task {
                        selectedDetailTaskId = firstDue.formInstanceId
                        await loadLinksAndTracking(for: firstDue)
                        let submitted = Set(snapshots[firstDue.formInstanceId]?.submissionsByStudentId.keys.map { $0 } ?? [])
                        let pendingIds = Set((linksByFormInstanceId[firstDue.formInstanceId] ?? []).filter { $0.hasEmail && !submitted.contains($0.studentId) }.map(\.studentId))
                        emailRequest = WebEmailSheetRequest(task: firstDue, mode: .reminder, preselectedStudentIds: pendingIds)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    @ViewBuilder
    private var masterDetailContent: some View {
        if isWideWorkspace {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    compactFilters
                    taskListScrollable(isWide: true)
                }
                .frame(width: masterListWidth, alignment: .topLeading)
                .frame(maxHeight: .infinity, alignment: .topLeading)

                detailArea
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                filters
                taskListScrollable(isWide: false)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var compactFilters: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    statusPicker
                        .labelsHidden()
                        .fixedSize(horizontal: true, vertical: false)
                    groupPicker
                        .labelsHidden()
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 0)
                }

                VStack(alignment: .leading, spacing: 8) {
                    statusPicker
                        .labelsHidden()
                    groupPicker
                        .labelsHidden()
                }
            }
            searchField
        }
    }

    @ViewBuilder
    private var detailArea: some View {
        if let task = selectedDetailTask {
            detailPane(for: task)
        } else if loading && tasks.isEmpty {
            ProgressView("Cargando tareas…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: "checklist")
                    .font(.system(size: 32))
                    .foregroundStyle(.secondary)
                Text("Selecciona una tarea")
                    .font(.headline)
                Text("Aquí verás quién ha recibido el enlace, quién lo abrió y cuándo entregó cada alumno.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(32)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private func detailPane(for task: WebSubmissionTaskInfo) -> some View {
        WebSubmissionTaskDetailPane(
            task: task,
            snapshot: snapshots[task.formInstanceId],
            links: linksByFormInstanceId[task.formInstanceId] ?? [],
            tracking: trackingByFormInstanceId[task.formInstanceId] ?? WebTaskTrackingState(),
            isLoadingLinks: loadingLinksTaskId == task.formInstanceId,
            isCollecting: collecting,
            isBusy: revoking || bulkProcessing || reopening,
            hasInbox: WebSubmissionInbox.readToken(formInstanceId: task.formInstanceId) != nil,
            onCollect: {
                Task { await collectFromInbox() }
            },
            onSendEmails: { mode, preselectedIds in
                Task {
                    await loadLinksAndTracking(for: task)
                    emailRequest = WebEmailSheetRequest(task: task, mode: mode, preselectedStudentIds: preselectedIds)
                }
            },
            onUpdateReminder: { schedule in
                let updated = WebSubmissionTrackingStore.updateReminder(formInstanceId: task.formInstanceId, schedule: schedule)
                trackingByFormInstanceId[task.formInstanceId] = updated
                if !schedule.enabled {
                    manualReminderTasks.removeAll { $0.formInstanceId == task.formInstanceId }
                }
                Task { _ = await bridge.syncWebSubmissionAssetsIfPaired() }
            },
            onOpenPassport: { passportTask = task },
            onOpenPeer: { peerTask = task },
            onRevealFolder: {
                #if os(macOS)
                revealFiles(for: task)
                #endif
            },
            onCopyAllLinks: {
                copyLinks(for: task)
            },
            onArchive: {
                Task { await performDirectArchive(task) }
            },
            onRestore: {
                Task { await restore([task]) }
            },
            onRevoke: {
                taskToRevoke = task
            },
            onReopen: {
                taskToReopen = task
            }
        )
    }

    private var filters: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                statusPicker
                groupPicker
                searchField
                #if os(macOS)
                Spacer(minLength: 8)
                selectionToggle
                #endif
            }

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    statusPicker
                    groupPicker
                }
                HStack(spacing: 12) {
                    searchField
                    #if os(macOS)
                    Spacer(minLength: 8)
                    selectionToggle
                    #endif
                }
            }
        }
    }

    #if os(macOS)
    private var selectionToggle: some View {
        Button {
            selectionMode.toggle()
            if !selectionMode {
                selectedTaskIDs.removeAll()
            }
        } label: {
            Label(
                selectionMode ? "Salir de selección" : "Seleccionar tareas",
                systemImage: selectionMode ? "checkmark.circle.fill" : "checklist"
            )
        }
        .buttonStyle(.bordered)
        .disabled(loading || bulkProcessing)
    }

    @ViewBuilder
    private var selectionBar: some View {
        if selectionMode {
            let statusLabel = Label(
                selectedTaskIDs.isEmpty
                    ? "Selecciona tareas para gestionarlas juntas"
                    : "\(selectedTaskIDs.count) seleccionada\(selectedTaskIDs.count == 1 ? "" : "s")",
                systemImage: "checklist"
            )
            .font(.callout.weight(.semibold))

            let actionButtons = HStack(spacing: 12) {
                Button("Todas las visibles") {
                    selectedTaskIDs = Set(filteredTasks.map(\.id))
                }
                .buttonStyle(.borderless)
                .disabled(filteredTasks.isEmpty || bulkProcessing)

                Button("Limpiar") {
                    selectedTaskIDs.removeAll()
                }
                .buttonStyle(.borderless)
                .disabled(selectedTaskIDs.isEmpty || bulkProcessing)

                Menu {
                    let revocable = selectedTasks.filter { $0.status == .active && !$0.isArchived }
                    let archivable = selectedTasks.filter { !$0.isArchived }
                    let restorable = selectedTasks.filter(\.isArchived)

                    Button("Revocar seleccionadas (\(revocable.count))", role: .destructive) {
                        bulkActionToConfirm = .revoke
                    }
                    .disabled(revocable.isEmpty || bulkProcessing)

                    Button("Archivar seleccionadas (\(archivable.count))") {
                        bulkActionToConfirm = .archive
                    }
                    .disabled(archivable.isEmpty || bulkProcessing)

                    Button("Restaurar seleccionadas (\(restorable.count))") {
                        bulkActionToConfirm = .restore
                    }
                    .disabled(restorable.isEmpty || bulkProcessing)
                } label: {
                    Label("Acciones", systemImage: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .disabled(selectedTaskIDs.isEmpty || bulkProcessing)

                Button("Terminar") {
                    selectionMode = false
                    selectedTaskIDs.removeAll()
                }
                .buttonStyle(.borderless)
                .disabled(bulkProcessing)
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    statusLabel
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 8)
                    actionButtons
                        .fixedSize(horizontal: true, vertical: false)
                }

                VStack(alignment: .leading, spacing: 8) {
                    statusLabel
                    actionButtons
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }
    #endif

    private var statusPicker: some View {
        Picker("Estado", selection: $statusFilter) {
            ForEach(WebSubmissionTaskFilter.allCases) { filter in
                Text(filter.label).tag(filter)
            }
        }
        .pickerStyle(.menu)
    }

    private var groupPicker: some View {
        Picker("Grupo", selection: $selectedGroupFilter) {
            Text("Todos los grupos").tag("all")
            ForEach(groupNames, id: \.self) { name in
                Text(name).tag(name)
            }
        }
        .pickerStyle(.menu)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Buscar grupo o tarea", text: $searchText)
                .textFieldStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .frame(minWidth: 200, maxWidth: .infinity)
    }

    @ViewBuilder
    private func taskListScrollable(isWide: Bool) -> some View {
        let visibleTasks = filteredTasks
        if loading && tasks.isEmpty {
            ProgressView("Cargando tareas…")
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 64)
        } else if visibleTasks.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: tasks.isEmpty ? "paperplane" : "line.3.horizontal.decrease.circle")
                    .font(.system(size: 28))
                    .foregroundStyle(.secondary)
                Text(tasks.isEmpty ? "Todavía no hay tareas web" : "No hay tareas con estos filtros")
                    .font(.headline)
                Text(tasks.isEmpty
                     ? "Crea una tarea para generar un formulario y enlaces personales por alumno."
                     : "Prueba otro estado, grupo o búsqueda.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(visibleTasks) { task in
                        taskRow(task, isWide: isWide)
                    }
                }
            }
        }
    }

    private func taskRow(_ task: WebSubmissionTaskInfo, isWide: Bool) -> some View {
        let selected = selectedDetailTaskId == task.formInstanceId
        let reminderEnabled = trackingByFormInstanceId[task.formInstanceId]?.reminder?.enabled == true
        let total = task.totalStudents
        let submitted = task.submittedStudentCount

        return HStack(alignment: .top, spacing: 10) {
            if selectionMode {
                Button {
                    toggleSelection(for: task)
                } label: {
                    Image(systemName: selectedTaskIDs.contains(task.id) ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(selectedTaskIDs.contains(task.id) ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(selectedTaskIDs.contains(task.id) ? "Quitar selección" : "Seleccionar tarea")
            }

            Button {
                selectedDetailTaskId = task.formInstanceId
                if !isWide {
                    compactDetailTask = task
                }
            } label: {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(task.title)
                                .font(.headline)
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Text("\(task.groupName) · \(task.columnTitle)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        if reminderEnabled && task.status == .active && !task.isArchived {
                            Image(systemName: "bell.fill")
                                .font(.caption2)
                                .foregroundStyle(.indigo)
                                .help("Recordatorio programado")
                        }
                        statusBadge(task)
                    }

                    if total > 0 {
                        VStack(alignment: .leading, spacing: 4) {
                            ProgressView(value: min(1.0, Double(submitted) / Double(total)))
                                .tint(submitted >= total ? .green : .accentColor)
                            HStack(spacing: 8) {
                                Text("\(submitted)/\(total) entregadas")
                                Spacer(minLength: 4)
                                Text(expiryText(task))
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    } else {
                        HStack(spacing: 8) {
                            Label("\(task.importedCount) importadas", systemImage: "tray.full")
                            Spacer(minLength: 4)
                            Label(expiryText(task), systemImage: "calendar")
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            selected && isWide ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.04),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(selected && isWide ? Color.accentColor.opacity(0.45) : .clear, lineWidth: 1.5)
        }
    }

    private func statusBadge(_ task: WebSubmissionTaskInfo) -> some View {
        Text(task.managementLabel)
            .font(.caption.weight(.semibold))
            .foregroundStyle(
                task.isArchived
                    ? Color.secondary
                    : (task.status == .active ? Color.green : (task.status == .expired ? Color.orange : Color.secondary))
            )
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(.secondary.opacity(0.12), in: Capsule())
    }

    private var filteredTasks: [WebSubmissionTaskInfo] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return tasks.filter { task in
            let matchesStatus = statusFilter.matches(task)
            let matchesGroup = selectedGroupFilter == "all" || task.groupName == selectedGroupFilter
            let matchesSearch = query.isEmpty
                || task.groupName.localizedCaseInsensitiveContains(query)
                || task.title.localizedCaseInsensitiveContains(query)
                || task.columnTitle.localizedCaseInsensitiveContains(query)
            return matchesStatus && matchesGroup && matchesSearch
        }
    }

    private var groupNames: [String] {
        Array(Set(tasks.map(\.groupName))).sorted {
            $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }
    }

    private var creationClassName: String {
        bridge.classes.first(where: { $0.id == creationClassId })?.name ?? "Grupo"
    }

    /// Primero la lista (pocas consultas) y se pinta; después, por detrás, el detalle
    /// de cada tarea, que solo hace falta para importar. Si llega otra recarga
    /// mientras tanto, esta se descarta.
    private var selectedDetailTask: WebSubmissionTaskInfo? {
        if let selectedDetailTaskId,
           let match = filteredTasks.first(where: { $0.formInstanceId == selectedDetailTaskId }) {
            return match
        }
        return filteredTasks.first
    }

    private func reload() async {
        reloadGeneration += 1
        let generation = reloadGeneration
        loading = true
        let loadedTasks = await PerfLog.measure("Entregas web: lista") {
            await bridge.listWebSubmissionTasks()
        }
        guard generation == reloadGeneration else { return }
        tasks = loadedTasks
        selectedTaskIDs.formIntersection(Set(tasks.map(\.id)))
        if selectedDetailTaskId == nil || !tasks.contains(where: { $0.formInstanceId == selectedDetailTaskId }) {
            selectedDetailTaskId = filteredTasks.first?.formInstanceId ?? tasks.first?.formInstanceId
        }
        let loadedTracking = await Task.detached(priority: .userInitiated) {
            Dictionary(uniqueKeysWithValues: loadedTasks.map {
                ($0.formInstanceId, WebSubmissionTrackingStore.load(formInstanceId: $0.formInstanceId))
            })
        }.value
        guard generation == reloadGeneration else { return }
        trackingByFormInstanceId = loadedTracking
        loading = false

        detailsLoading = true
        defer { if generation == reloadGeneration { detailsLoading = false } }
        var loadedSnapshots: [String: WebSubmissionSnapshot] = [:]
        var loadedManifests: [String: WebFormManifest] = [:]
        var loadedManifestJSON: [String: Data] = [:]
        await PerfLog.measure("Entregas web: detalle", detail: "\(loadedTasks.count) tareas") {
            for classId in Set(loadedTasks.map(\.classId)) {
                guard let instances = try? await bridge.listWebFormInstances(classId: classId) else { continue }
                for instance in instances {
                    let rawManifest = Data(instance.manifestJson.utf8)
                    guard let snapshot = await bridge.loadWebSubmissionSnapshot(
                        formInstanceId: instance.formInstanceId
                    ),
                    let manifest = try? JSONDecoder().decode(
                        WebFormManifest.self,
                        from: rawManifest
                    ) else { continue }
                    loadedSnapshots[instance.formInstanceId] = snapshot
                    loadedManifests[instance.formInstanceId] = manifest
                    loadedManifestJSON[instance.formInstanceId] = rawManifest
                }
            }
        }
        guard generation == reloadGeneration else { return }
        snapshots = loadedSnapshots
        manifests = loadedManifests
        manifestJSONByFormInstanceId = loadedManifestJSON
        // Los enlaces se vuelven a leer al seleccionar la tarea o abrir el correo.
        linksByFormInstanceId = [:]
        if let active = selectedDetailTask {
            await loadLinksAndTracking(for: active)
        }
    }

    /// Lee los enlaces privados y el seguimiento local de una tarea fuera del hilo de UI.
    private func loadLinksAndTracking(for task: WebSubmissionTaskInfo) async {
        let formInstanceId = task.formInstanceId
        if linksByFormInstanceId[formInstanceId] != nil && trackingByFormInstanceId[formInstanceId] != nil {
            return
        }
        loadingLinksTaskId = formInstanceId
        defer { if loadingLinksTaskId == formInstanceId { loadingLinksTaskId = nil } }

        let snapshot: WebSubmissionSnapshot?
        if let cached = snapshots[formInstanceId] {
            snapshot = cached
        } else {
            snapshot = await bridge.loadWebSubmissionSnapshot(formInstanceId: formInstanceId)
            if let snapshot { snapshots[formInstanceId] = snapshot }
        }
        guard let snapshot else { return }
        let students = bridge.allStudents
        let loaded = await PerfLog.measure("Entregas web: enlaces") {
            await Task.detached(priority: .userInitiated) {
                let links = WebSubmissionPrivateLinksStore.readLinks(
                    formInstanceId: formInstanceId,
                    snapshot: snapshot,
                    students: students
                )
                let tracking = WebSubmissionTrackingStore.load(formInstanceId: formInstanceId)
                return (links, tracking)
            }.value
        }
        linksByFormInstanceId[formInstanceId] = loaded.0
        trackingByFormInstanceId[formInstanceId] = loaded.1
    }

    private func reloadCreationInstruments() async {
        guard let classId = creationClassId else {
            creationInstruments = []
            return
        }
        creationInstruments = await PerfLog.measure("Entregas web: instrumentos publicables") {
            await bridge.listPublishableWebForms(classId: classId)
        }
    }

    private func publish(
        columnId: String,
        baseURL url: String,
        deliveryEmail correo: String,
        expiresAt: Date,
        mode: String = "self",
        locale: String = "es",
        visuals: [String: String] = [:],
        peer: WebPeerPublishOptions = WebPeerPublishOptions()
    ) async {
        guard let classId = creationClassId else { return }
        publishing = true
        defer { publishing = false }
        do {
            let published = try await bridge.publishWebForm(
                classId: classId,
                columnId: columnId,
                baseURL: url,
                deliveryEmail: cleanEmail(correo),
                expiresAt: expiresAt,
                mode: mode,
                locale: locale,
                visuals: visuals,
                peerPick: peer.peerPick,
                includeSelf: peer.includeSelf,
                splitSelfAndPeerColumns: peer.includeSelf && peer.splitSelfAndPeerColumns
            )
            if let schedule = pendingReminderSchedule {
                let updated = WebSubmissionTrackingStore.updateReminder(
                    formInstanceId: published.formInstanceId,
                    schedule: schedule
                )
                trackingByFormInstanceId[published.formInstanceId] = updated
            }
            publishResult = published
            selectedDetailTaskId = published.formInstanceId
            await reload()
            await reloadCreationInstruments()
        } catch {
            errorMessage = error.localizedDescription
            showingPublish = false
        }
    }

    private func confirmImport(_ decisions: [WebSubmissionImportDecision]) async {
        importing = true
        defer { importing = false }
        let result = await bridge.importWebSubmissions(decisions)
        importSummaryHasWarning = !result.isFullySuccessful
        importSummary = result.summary
        await reload()
    }

    /// Tareas elegibles para recoger del buzón en este dispositivo:
    /// activas y caducadas dentro de la ventana de retención del servidor (7 días en `purgar.php`).
    private var inboxTasks: [(task: WebSubmissionTaskInfo, readToken: String)] {
        tasks.compactMap { task in
            guard WebSubmissionInbox.shouldCollectFromInbox(
                status: task.status,
                isArchived: task.isArchived,
                expiresAtEpochMs: task.expiresAtEpochMs
            ),
            let token = WebSubmissionInbox.readToken(formInstanceId: task.formInstanceId) else { return nil }
            return (task, token)
        }
    }

    private var hasInboxTasks: Bool { !inboxTasks.isEmpty }

    /// Recoge del buzón, importa lo que tiene dueño claro y borra del servidor lo importado.
    /// Devuelve el motivo si no se pudo; con `reportErrors` también lo enseña en un aviso.
    @discardableResult
    private func collectFromInbox(reportErrors: Bool = true) async -> String? {
        let pendientes = inboxTasks
        guard !collecting, !pendientes.isEmpty, !baseURL.isEmpty else { return nil }
        collecting = true
        defer { collecting = false }
        let client = WebSubmissionInboxClient(url: WebSubmissionInbox.url(baseURL: baseURL))
        var importadas = 0
        var porRevisar = 0
        var motivos: [String] = []
        var fallo: String?
        for (task, token) in pendientes {
            guard let snapshot = snapshots[task.formInstanceId],
                  manifests[task.formInstanceId] != nil else { continue }
            do {
                let collected = try await client.collectWithOpens(formInstanceId: task.formInstanceId, readToken: token)
                let updatedTracking = WebSubmissionTrackingStore.mergeServerOpens(
                    formInstanceId: task.formInstanceId,
                    opensByAlias: collected.opensByAlias,
                    studentIdByAlias: snapshot.studentIdByAlias
                )
                trackingByFormInstanceId[task.formInstanceId] = updatedTracking

                let recogidas = collected.entries
                guard !recogidas.isEmpty else { continue }
                let vista = WebSubmissionImportService(resolver: WebSubmissionSnapshotResolver(snapshots: snapshots))
                    .preview(
                        files: recogidas.map { (name: "buzón \($0.alias.prefix(6))", data: $0.data) },
                        manifests: manifests,
                        manifestJSONByFormInstanceId: manifestJSONByFormInstanceId
                    )
                let reparto = WebSubmissionInboxTriage.triage(vista)
                if !vista.rejections.isEmpty {
                    let formCorto = String(task.formInstanceId.prefix(8))
                    motivos.append(contentsOf: vista.rejections.map(\.reason))
                    KmpBridge.registroEntregas.error(
                        "Buzón \(formCorto, privacy: .public): \(vista.rejections.count, privacy: .public) entregas rechazadas (\(vista.rejections.first?.reason ?? "", privacy: .public))"
                    )
                }
                if !reparto.decisions.isEmpty {
                    let resultado = await bridge.importWebSubmissions(reparto.decisions)
                    importadas += resultado.imported
                    // Si alguna celda no se pudo guardar, no se borra nada de esta tarea.
                    guard resultado.failures.isEmpty else {
                        porRevisar += recogidas.count
                        motivos.append(contentsOf: resultado.failures.map(\.reason))
                        continue
                    }
                }
                porRevisar += reparto.pending
                try await client.delete(
                    formInstanceId: task.formInstanceId,
                    readToken: token,
                    entries: recogidas.filter { reparto.deletable.contains($0.submissionId) }.map { ($0.alias, $0.submissionId) }
                )
            } catch let inboxError as WebSubmissionInbox.InboxError where inboxError == .unauthorized && task.status == .expired {
                // El servidor purga los formularios caducados a los 7 días (purgar.php) y
                // responde 401 cuando ya no existen: no es un error de clave del dispositivo.
                continue
            } catch {
                fallo = (error as? LocalizedError)?.errorDescription ?? "No se pudo comprobar el buzón."
            }
        }
        if let fallo, importadas == 0 {
            if reportErrors { errorMessage = fallo }
            return fallo
        }
        guard importadas > 0 || porRevisar > 0 else { return nil }
        var partes: [String] = []
        if importadas > 0 { partes.append("\(importadas) \(importadas == 1 ? "entrega recibida" : "entregas recibidas") del buzón") }
        if porRevisar > 0 {
            // Con un motivo concreto (columna sin instrumento, rechazo al validar, fallo al guardar)
            // se enseña ese; si no, lo más habitual es un alumno que ya no está en el grupo.
            let motivo = motivos.first ?? "revisa que el alumno siga en el grupo"
            partes.append("\(porRevisar) sin importar (siguen en el buzón): \(motivo)")
        }
        importSummaryHasWarning = porRevisar > 0
        importSummary = partes.joined(separator: " · ")
        if importadas > 0 || !motivos.isEmpty { await reload() }
        return nil
    }

    private func processDueReminders() async {
        let due = WebSubmissionReminderScheduler.dueTasks(
            tasks: tasks,
            trackingByFormId: trackingByFormInstanceId
        )
        guard !due.isEmpty else {
            manualReminderTasks = []
            return
        }

        var manualQueue: [WebSubmissionTaskInfo] = []
        var sentSummary: [String] = []

        for task in due {
            await loadLinksAndTracking(for: task)
            let links = linksByFormInstanceId[task.formInstanceId] ?? []
            let submittedIds = Set(snapshots[task.formInstanceId]?.submissionsByStudentId.keys.map { $0 } ?? [])
            let pendingLinks = links.filter { !submittedIds.contains($0.studentId) }
            guard !pendingLinks.isEmpty else { continue }

            let schedule = trackingByFormInstanceId[task.formInstanceId]?.reminder
            #if os(macOS)
            if schedule?.autoSendViaMail == true {
                let plan = WebSubmissionBulkMailPlanner.plan(
                    taskTitle: task.title,
                    links: pendingLinks,
                    subject: "Recordatorio · \(task.title)",
                    bodyTemplate: WebSubmissionMailTemplate.reminderBody,
                    deadline: WebSubmissionMailTemplate.formattedDeadline(expiresAtEpochMs: task.expiresAtEpochMs)
                )
                if !plan.isEmpty {
                    let result = await WebSubmissionBulkMailer.deliver(plan: plan, delivery: .send)
                    if !result.deliveredStudentIds.isEmpty {
                        trackingByFormInstanceId[task.formInstanceId] = WebSubmissionTrackingStore.recordEmailsSent(
                            formInstanceId: task.formInstanceId,
                            studentIds: result.deliveredStudentIds
                        )
                    }
                    if result.permissionDenied || !result.failures.isEmpty {
                        let reason = result.permissionDenied ? "Sin permiso de automatización en Mail" : "Algunos correos fallaron"
                        trackingByFormInstanceId[task.formInstanceId] = WebSubmissionTrackingStore.recordAutoReminderAttempt(
                            formInstanceId: task.formInstanceId,
                            sentCount: result.deliveredCount,
                            error: reason
                        )
                        manualQueue.append(task)
                    } else {
                        trackingByFormInstanceId[task.formInstanceId] = WebSubmissionTrackingStore.recordAutoReminderAttempt(
                            formInstanceId: task.formInstanceId,
                            sentCount: result.deliveredCount,
                            error: nil
                        )
                        sentSummary.append("«\(task.title)» (\(result.deliveredCount))")
                    }
                } else {
                    manualQueue.append(task)
                }
            } else {
                manualQueue.append(task)
            }
            #else
            manualQueue.append(task)
            #endif
        }

        manualReminderTasks = manualQueue
        if !sentSummary.isEmpty {
            reminderNotice = "Recordatorios enviados automáticamente: \(sentSummary.joined(separator: ", "))."
        }
    }

    private func handleManualImportFiles(_ resultado: Result<[URL], Error>) {
        switch resultado {
        case .failure(let error):
            errorMessage = error.localizedDescription
        case .success(let urls):
            var ficheros: [(name: String, data: Data)] = []
            for url in urls {
                let accediendo = url.startAccessingSecurityScopedResource()
                defer { if accediendo { url.stopAccessingSecurityScopedResource() } }
                guard let datos = try? Data(contentsOf: url) else { continue }
                ficheros.append((name: url.lastPathComponent, data: datos))
            }
            guard !ficheros.isEmpty else {
                errorMessage = "No se pudo leer ninguno de los ficheros elegidos."
                return
            }
            let service = WebSubmissionImportService(resolver: WebSubmissionSnapshotResolver(snapshots: snapshots))
            manualImportPreview = service.preview(
                files: ficheros,
                manifests: manifests,
                manifestJSONByFormInstanceId: manifestJSONByFormInstanceId
            )
        }
    }

    private func performDirectArchive(_ task: WebSubmissionTaskInfo) async {
        bulkProcessing = true
        defer { bulkProcessing = false }
        do {
            try await bridge.archiveWebForms(formInstanceIds: [task.formInstanceId])
            importSummaryHasWarning = false
            importSummary = "Tarea «\(task.title)» archivada en la bandeja."
            await reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func revoke(_ task: WebSubmissionTaskInfo) async {
        revoking = true
        defer { revoking = false }
        do {
            try await bridge.revokeWebForm(formInstanceId: task.formInstanceId)
            importSummaryHasWarning = false
            importSummary = "Tarea «\(task.title)» revocada en este Mac."
            await reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func reopen(_ task: WebSubmissionTaskInfo, newExpiresAt: Date) async {
        reopening = true
        defer { reopening = false }
        do {
            try await bridge.reopenWebForm(
                formInstanceId: task.formInstanceId,
                newExpiresAt: newExpiresAt,
                baseURL: baseURL
            )
            taskToReopen = nil
            statusFilter = .active
            selectedDetailTaskId = task.formInstanceId
            importSummaryHasWarning = false
            importSummary = "Tarea «\(task.title)» reabierta hasta el \(newExpiresAt.formatted(date: .abbreviated, time: .shortened)). Los enlaces existentes vuelven a funcionar."
            await reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func restore(_ tasks: [WebSubmissionTaskInfo]) async {
        let targets = tasks.filter(\.isArchived)
        guard !targets.isEmpty else { return }
        bulkProcessing = true
        defer { bulkProcessing = false }
        do {
            try await bridge.restoreArchivedWebForms(formInstanceIds: targets.map(\.formInstanceId))
            importSummaryHasWarning = false
            importSummary = "\(targets.count) tareas restauradas en la bandeja."
            await reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private var selectedTasks: [WebSubmissionTaskInfo] {
        tasks.filter { selectedTaskIDs.contains($0.id) }
    }

    private var bulkConfirmationMessage: String {
        guard let action = bulkActionToConfirm else { return "" }
        switch action {
        case .revoke:
            let count = selectedTasks.filter { $0.status == .active && !$0.isArchived }.count
            return "Se revocarán \(count) tareas activas. Se conservarán el historial y las entregas ya recibidas. Para bloquear nuevos accesos, retira también los manifiestos públicos desplegados."
        case .archive:
            let count = selectedTasks.filter { !$0.isArchived }.count
            return "Se archivarán \(count) tareas en la bandeja de este Mac. Archivar no revoca el formulario ni borra sus entregas."
        case .restore:
            let count = selectedTasks.filter(\.isArchived).count
            return "Se devolverán \(count) tareas a la bandeja operativa."
        }
    }

    private func toggleSelection(for task: WebSubmissionTaskInfo) {
        if selectedTaskIDs.contains(task.id) {
            selectedTaskIDs.remove(task.id)
        } else {
            selectedTaskIDs.insert(task.id)
        }
    }

    private func confirmBulkAction(_ action: WebSubmissionBulkAction) {
        bulkActionToConfirm = nil
        Task { await performBulkAction(action) }
    }

    private func performBulkAction(_ action: WebSubmissionBulkAction) async {
        let targetTasks: [WebSubmissionTaskInfo]
        switch action {
        case .revoke:
            targetTasks = selectedTasks.filter { $0.status == .active && !$0.isArchived }
        case .archive:
            targetTasks = selectedTasks.filter { !$0.isArchived }
        case .restore:
            targetTasks = selectedTasks.filter(\.isArchived)
        }
        guard !targetTasks.isEmpty else { return }

        bulkProcessing = true
        defer { bulkProcessing = false }
        do {
            let ids = targetTasks.map(\.formInstanceId)
            switch action {
            case .revoke:
                try await bridge.revokeWebForms(formInstanceIds: ids)
                importSummary = "\(ids.count) tareas revocadas en este Mac."
            case .archive:
                try await bridge.archiveWebForms(formInstanceIds: ids)
                importSummary = "\(ids.count) tareas archivadas en la bandeja."
            case .restore:
                try await bridge.restoreArchivedWebForms(formInstanceIds: ids)
                importSummary = "\(ids.count) tareas restauradas en la bandeja."
            }
            selectedTaskIDs.removeAll()
            await reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func cleanEmail(_ value: String) -> String? {
        let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? nil : clean
    }

    private func expiryText(_ task: WebSubmissionTaskInfo) -> String {
        let date = Date(timeIntervalSince1970: Double(task.expiresAtEpochMs) / 1000)
        return task.status == .expired
            ? "Caducó el \(date.formatted(date: .abbreviated, time: .omitted))"
            : "Hasta \(date.formatted(date: .abbreviated, time: .omitted))"
    }

    private func folderURL(for task: WebSubmissionTaskInfo) -> URL? {
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return nil
        }
        return documents
            .appendingPathComponent("EntregasWeb", isDirectory: true)
            .appendingPathComponent(task.formInstanceId, isDirectory: true)
    }

    private func copyLinks(for task: WebSubmissionTaskInfo) {
        guard let folder = folderURL(for: task),
              let text = try? String(
                  contentsOf: folder.appendingPathComponent("enlaces-alumnado.txt"),
                  encoding: .utf8
              ) else {
            errorMessage = "Todavía no se encuentra la hoja de enlaces de esta tarea."
            return
        }
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #elseif canImport(UIKit)
        UIPasteboard.general.string = text
        #endif
        importSummaryHasWarning = false
        importSummary = "Se han copiado los enlaces de «\(task.title)»."
    }

    #if os(macOS)
    private func revealFiles(for task: WebSubmissionTaskInfo) {
        guard let folder = folderURL(for: task) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }
    #endif
}

private enum WebSubmissionBulkAction {
    case revoke
    case archive
    case restore
}

enum WebSubmissionTaskFilter: String, CaseIterable, Identifiable {
    case active
    case all
    case expired
    case revoked
    case archived

    var id: String { rawValue }

    var label: String {
        switch self {
        case .active: return "Activas"
        case .all: return "Todas"
        case .expired: return "Caducadas"
        case .revoked: return "Revocadas"
        case .archived: return "Archivadas"
        }
    }

    func matches(_ task: WebSubmissionTaskInfo) -> Bool {
        switch self {
        case .active: return !task.isArchived && task.status == .active
        case .all: return true
        case .expired: return !task.isArchived && task.status == .expired
        case .revoked: return !task.isArchived && task.status == .revoked
        case .archived: return task.isArchived
        }
    }
}

/// Destino que se muestra en iPad: las claves y tablas privadas permanecen en el
/// Mac, pero el docente recibe una explicación clara en vez de una pantalla vacía.
struct WebSubmissionsIPadInfoView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Image(systemName: "desktopcomputer.and.arrow.down")
                .font(.system(size: 36, weight: .semibold))
                .foregroundStyle(.teal)

            Text("Entregas web se gestionan en el Mac")
                .font(.title2.weight(.bold))

            Text("Publica los formularios e importa allí los archivos del alumnado. Cuando termines, las respuestas pasan al Cuaderno del iPad mediante SyncLAN.")
                .font(.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Label("Las claves y la relación entre alias y alumnado no salen del Mac.", systemImage: "lock.shield")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: 620, alignment: .leading)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Hoja compacta y adaptativa para reabrir una tarea caducada o revocada ampliando su fecha límite.
private struct WebSubmissionReopenSheet: View {
    let task: WebSubmissionTaskInfo
    let isSubmitting: Bool
    let onConfirm: (Date) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedDate: Date = Calendar.current.date(byAdding: .day, value: 7, to: Date()) ?? Date().addingTimeInterval(7 * 86_400)

    private var minDate: Date {
        Date().addingTimeInterval(300)
    }

    private var maxDate: Date {
        Date().addingTimeInterval(364 * 86_400)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Reabrir y ampliar plazo")
                        .font(.title3.weight(.bold))
                    Text("\(task.groupName) · \(task.title)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("Ampliar rápidamente")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    HStack(spacing: 8) {
                        presetButton("+3 días", days: 3)
                        presetButton("+1 semana", days: 7)
                        presetButton("+2 semanas", days: 14)
                    }
                }

                DatePicker(
                    "Nueva fecha límite",
                    selection: $selectedDate,
                    in: minDate...maxDate,
                    displayedComponents: [.date, .hourAndMinute]
                )

                Label(
                    "Los enlaces ya enviados al alumnado seguirán siendo válidos y el buzón volverá a aceptar entregas hasta la nueva fecha.",
                    systemImage: "info.circle"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 0)

                HStack {
                    Spacer()
                    Button("Cancelar") { dismiss() }
                        .buttonStyle(.bordered)
                        .disabled(isSubmitting)
                    Button {
                        onConfirm(selectedDate)
                    } label: {
                        if isSubmitting {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Text("Reabrir tarea")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isSubmitting || selectedDate <= Date())
                }
            }
            .padding(24)
            #if os(macOS)
            .frame(width: 460, height: 340)
            #else
            .presentationDetents([.medium, .large])
            #endif
        }
    }

    private func presetButton(_ label: String, days: Int) -> some View {
        Button(label) {
            if let next = Calendar.current.date(byAdding: .day, value: days, to: Date()) {
                selectedDate = next
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }
}
