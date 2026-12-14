import SwiftUI

#if os(macOS)
import AppKit
#endif

/// Panel de seguimiento alumno a alumno de una tarea web seleccionada.
struct WebSubmissionTaskDetailPane: View {
    let task: WebSubmissionTaskInfo
    let snapshot: WebSubmissionSnapshot?
    let links: [WebPublishedStudentLink]
    let tracking: WebTaskTrackingState
    let isLoadingLinks: Bool
    let isCollecting: Bool
    let isBusy: Bool
    let hasInbox: Bool

    let onCollect: () -> Void
    let onSendEmails: (_ mode: WebSubmissionMailComposerMode, _ preselectedIds: Set<Int64>?) -> Void
    let onUpdateReminder: (WebReminderSchedule) -> Void
    let onOpenPassport: () -> Void
    let onOpenPeer: () -> Void
    let onRevealFolder: () -> Void
    let onCopyAllLinks: () -> Void
    let onArchive: () -> Void
    let onRestore: () -> Void
    let onRevoke: () -> Void
    let onReopen: () -> Void

    @State private var studentFilter: StudentFilter = .all
    @State private var studentSearch = ""
    @State private var copiedStudentId: Int64?
    @State private var qrLink: WebPublishedStudentLink?
    @State private var editingReminder = false
    @State private var draftReminder = WebReminderSchedule()
    @State private var paneWidth: CGFloat = 680

    private var isCompactPane: Bool { paneWidth < 540 }
    private var isNarrowSummary: Bool { paneWidth < 500 }

    enum StudentFilter: String, CaseIterable, Identifiable {
        case all, pending, opened, submitted

        var id: String { rawValue }
        var label: String {
            switch self {
            case .all: return "Todos"
            case .pending: return "Pendientes"
            case .opened: return "Abiertos"
            case .submitted: return "Entregados"
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                summaryRow
                primaryActionsBar
                rosterSection
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onGeometryChange(for: CGFloat.self) { proxy in
            (proxy.size.width / 16).rounded(.down) * 16
        } action: { newWidth in
            guard newWidth > 0, newWidth != paneWidth else { return }
            paneWidth = newWidth
        }
        .onChange(of: task.formInstanceId) { _, _ in
            studentSearch = ""
            studentFilter = .all
            copiedStudentId = nil
        }
    }

    // MARK: - Cabecera

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 16) {
                headerTitleBlock
                Spacer(minLength: 8)
                headerActions(fixedWidth: true)
            }

            VStack(alignment: .leading, spacing: 12) {
                headerTitleBlock
                headerActions(fixedWidth: true)
            }

            VStack(alignment: .leading, spacing: 12) {
                headerTitleBlock
                headerActions(fixedWidth: false)
            }
        }
    }

    private var headerTitleBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(task.title)
                    .font(.title2.weight(.bold))
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
                if task.isPassport {
                    tag("Pasaporte", color: .indigo)
                } else if task.isPeerEvaluation {
                    tag("Coevaluación", color: .teal)
                }
            }
            Text("\(task.groupName) · \(task.columnTitle)")
                .font(.callout)
                .foregroundStyle(.secondary)
            if task.instrumentOutdated {
                Label("Sin instrumento en el Cuaderno: vuelve a publicar", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
                    .padding(.top, 4)
            }
        }
    }

    private func headerActions(fixedWidth: Bool) -> some View {
        HStack(spacing: 8) {
            if task.isPassport {
                Button {
                    onOpenPassport()
                } label: {
                    Label("Pasaporte", systemImage: "book.closed")
                        .lineLimit(1)
                }
                .buttonStyle(.bordered)
                .disabled(isBusy)
            }

            #if os(macOS)
            if task.mode == "peer" {
                Button {
                    onOpenPeer()
                } label: {
                    Label("Coevaluación", systemImage: "person.2")
                        .lineLimit(1)
                }
                .buttonStyle(.bordered)
                .disabled(isBusy)
            }
            #endif

            statusPill

            Menu {
                #if os(macOS)
                Button("Abrir carpeta en Finder") { onRevealFolder() }
                #endif
                Button("Copiar todos los enlaces") { onCopyAllLinks() }
                if task.status != .active && !task.isArchived {
                    Divider()
                    Button("Reabrir y ampliar plazo…") { onReopen() }
                }
                Divider()
                if task.isArchived {
                    Button("Restaurar en la bandeja") { onRestore() }
                } else {
                    Button("Archivar en la bandeja") { onArchive() }
                }
                if task.status == .active && !task.isArchived {
                    Divider()
                    Button("Revocar tarea", role: .destructive) { onRevoke() }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 16))
            }
            .menuStyle(.borderlessButton)
            .help("Más acciones")
            .disabled(isBusy)
        }
        .fixedSize(horizontal: fixedWidth, vertical: false)
    }

    private func tag(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.12), in: Capsule())
    }

    private var statusPill: some View {
        let color: Color = task.isArchived
            ? .secondary
            : (task.status == .active ? .green : (task.status == .expired ? .orange : .secondary))
        return Text(task.managementLabel)
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(color.opacity(0.12), in: Capsule())
    }

    // MARK: - Resumen (3 bloques)

    @ViewBuilder
    private var summaryRow: some View {
        if isNarrowSummary {
            VStack(spacing: 8) {
                progressCard
                deadlineCard
                reminderCard
            }
        } else {
            HStack(spacing: 12) {
                progressCard
                deadlineCard
                reminderCard
            }
        }
    }

    private var progressCard: some View {
        let total = effectiveTotalStudents
        let submitted = effectiveSubmittedCount
        let ratio = total > 0 ? min(1.0, Double(submitted) / Double(total)) : 0
        return VStack(alignment: .leading, spacing: 6) {
            Text("Entregas")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(submitted)")
                    .font(.title3.weight(.bold))
                Text("de \(total)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: ratio)
                .tint(submitted == total && total > 0 ? .green : .accentColor)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var deadlineCard: some View {
        let expiryDate = Date(timeIntervalSince1970: Double(task.expiresAtEpochMs) / 1000)
        let urgency = Self.deadlineUrgency(expiresAtEpochMs: task.expiresAtEpochMs, status: task.status)
        return VStack(alignment: .leading, spacing: 6) {
            Text("Plazo")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(urgency.title)
                .font(.headline.weight(.semibold))
                .foregroundStyle(urgency.color)
                .lineLimit(1)
            Text(expiryDate.formatted(date: .abbreviated, time: .shortened))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var reminderCard: some View {
        let schedule = tracking.reminder ?? WebReminderSchedule()
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Recordatorio")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                if task.status == .active && !task.isArchived {
                    Button(schedule.enabled ? "Editar" : "Activar") {
                        draftReminder = schedule
                        editingReminder = true
                    }
                    .buttonStyle(.borderless)
                    .font(.caption.weight(.semibold))
                    .popover(isPresented: $editingReminder) {
                        reminderEditorPopover
                    }
                }
            }

            if schedule.enabled {
                if let sentAt = schedule.lastAutoReminderSentAtEpochMs {
                    let count = schedule.lastAutoReminderTargetCount ?? 0
                    Text("Enviado (\(count))")
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(.green)
                        .lineLimit(1)
                    Text(Date(timeIntervalSince1970: Double(sentAt) / 1000).formatted(date: .abbreviated, time: .shortened))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text("\(schedule.hoursBeforeExpiry) h antes")
                        .font(.headline.weight(.semibold))
                        .lineLimit(1)
                    Text(schedule.autoSendViaMail ? "Automático por Mail" : "Aviso en bandeja")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            } else {
                Text("Desactivado")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text("Sin aviso antes del cierre")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var reminderEditorPopover: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Recordatorio antes del cierre")
                .font(.headline)

            Toggle("Activar recordatorio a pendientes", isOn: $draftReminder.enabled)

            if draftReminder.enabled {
                Picker("Antelación", selection: $draftReminder.hoursBeforeExpiry) {
                    Text("24 h antes").tag(24)
                    Text("48 h antes").tag(48)
                    Text("72 h antes").tag(72)
                }
                .pickerStyle(.segmented)

                #if os(macOS)
                Toggle("Enviar automáticamente por Mail si el Mac está abierto", isOn: $draftReminder.autoSendViaMail)
                    .font(.callout)
                #endif

                if let error = draftReminder.lastAutoReminderError {
                    Text("Último intento: \(error)")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            HStack {
                Spacer()
                Button("Cancelar") { editingReminder = false }
                    .buttonStyle(.bordered)
                Button("Guardar") {
                    onUpdateReminder(draftReminder)
                    editingReminder = false
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
        #if os(macOS)
        .frame(width: 340)
        #else
        .frame(minWidth: 280, maxWidth: 360)
        #endif
    }

    // MARK: - Acciones principales

    private var canCollectInbox: Bool {
        hasInbox && WebSubmissionInbox.shouldCollectFromInbox(
            status: task.status,
            isArchived: task.isArchived,
            expiresAtEpochMs: task.expiresAtEpochMs
        )
    }

    private var showsReopenPrimaryAction: Bool {
        task.status == .expired && !task.isArchived
    }

    private var showsReminderPrimaryAction: Bool {
        task.status == .active && !task.isArchived && !pendingStudentIds.isEmpty && anyEmailSent
    }

    private var showsInitialEmailPrimaryAction: Bool {
        task.status == .active && !task.isArchived && !showsReminderPrimaryAction
    }

    @ViewBuilder
    private var primaryActionsBar: some View {
        let hasAnyAction = showsReopenPrimaryAction || showsReminderPrimaryAction || showsInitialEmailPrimaryAction || canCollectInbox
        if hasAnyAction || tracking.lastInboxCheckAtEpochMs != nil {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    primaryActionButton(fixedWidth: true)
                    secondaryEmailButton(fixedWidth: true)
                    collectInboxButton(fixedWidth: true)
                    Spacer(minLength: 8)
                    lastInboxCheckLabel(fixedWidth: true)
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        primaryActionButton(fixedWidth: true)
                        secondaryEmailButton(fixedWidth: true)
                        collectInboxButton(fixedWidth: true)
                    }
                    lastInboxCheckLabel(fixedWidth: false)
                }

                VStack(alignment: .leading, spacing: 8) {
                    primaryActionButton(fixedWidth: true)
                    HStack(spacing: 8) {
                        secondaryEmailButton(fixedWidth: true)
                        collectInboxButton(fixedWidth: true)
                    }
                    lastInboxCheckLabel(fixedWidth: false)
                }

                VStack(alignment: .leading, spacing: 8) {
                    primaryActionButton(fixedWidth: false)
                    secondaryEmailButton(fixedWidth: false)
                    collectInboxButton(fixedWidth: false)
                    lastInboxCheckLabel(fixedWidth: false)
                }
            }
        }
    }

    @ViewBuilder
    private func primaryActionButton(fixedWidth: Bool) -> some View {
        if showsReopenPrimaryAction {
            Button {
                onReopen()
            } label: {
                Label("Reabrir y ampliar plazo…", systemImage: "calendar.badge.plus")
                    .lineLimit(1)
            }
            .buttonStyle(.borderedProminent)
            .fixedSize(horizontal: fixedWidth, vertical: false)
            .disabled(isBusy)
        } else if showsReminderPrimaryAction {
            Button {
                onSendEmails(.reminder, pendingEligibleIds)
            } label: {
                Label("Recordar a pendientes (\(pendingStudentIds.count))", systemImage: "bell.badge")
                    .lineLimit(1)
            }
            .buttonStyle(.borderedProminent)
            .fixedSize(horizontal: fixedWidth, vertical: false)
            .disabled(isBusy || isLoadingLinks || links.isEmpty)
        } else if showsInitialEmailPrimaryAction {
            Button {
                onSendEmails(.initial, nil)
            } label: {
                Label("Enviar enlaces (\(links.filter(\.hasEmail).count))", systemImage: "envelope.badge")
                    .lineLimit(1)
            }
            .buttonStyle(.borderedProminent)
            .fixedSize(horizontal: fixedWidth, vertical: false)
            .disabled(isBusy || isLoadingLinks || links.isEmpty)
        }
    }

    @ViewBuilder
    private func secondaryEmailButton(fixedWidth: Bool) -> some View {
        if showsReminderPrimaryAction {
            Button {
                onSendEmails(.initial, nil)
            } label: {
                Label("Enviar enlaces", systemImage: "envelope")
                    .lineLimit(1)
            }
            .buttonStyle(.bordered)
            .fixedSize(horizontal: fixedWidth, vertical: false)
            .disabled(isBusy || isLoadingLinks || links.isEmpty)
        }
    }

    @ViewBuilder
    private func collectInboxButton(fixedWidth: Bool) -> some View {
        if canCollectInbox {
            Button {
                onCollect()
            } label: {
                Label(
                    isCollecting ? "Comprobando…" : (task.status == .expired ? "Recoger pendientes" : "Comprobar ahora"),
                    systemImage: "arrow.clockwise"
                )
                .lineLimit(1)
            }
            .buttonStyle(.bordered)
            .fixedSize(horizontal: fixedWidth, vertical: false)
            .disabled(isCollecting || isBusy)
        }
    }

    @ViewBuilder
    private func lastInboxCheckLabel(fixedWidth: Bool) -> some View {
        if let lastCheck = tracking.lastInboxCheckAtEpochMs {
            Text("Comprobado: \(Date(timeIntervalSince1970: Double(lastCheck) / 1000).formatted(date: .omitted, time: .shortened))")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize(horizontal: fixedWidth, vertical: false)
        }
    }

    // MARK: - Lista alumno a alumno

    private var rosterSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 12) {
                    Text("Seguimiento del alumnado")
                        .font(.headline)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)

                    Spacer(minLength: 8)

                    studentFilterPicker
                        .fixedSize(horizontal: true, vertical: false)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Seguimiento del alumnado")
                        .font(.headline)

                    studentFilterPicker
                }
            }

            if rows.count > 10 {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Buscar alumno", text: $studentSearch)
                        .textFieldStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .frame(maxWidth: 320)
            }

            if isLoadingLinks && links.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Cargando enlaces y seguimiento…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 24)
            } else if filteredRows.isEmpty {
                Text(rows.isEmpty
                     ? "No se encontraron alumnos para esta tarea."
                     : "Ningún alumno coincide con este filtro.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 16)
            } else {
                LazyVStack(spacing: 8) {
                    ForEach(filteredRows) { row in
                        studentRow(row)
                    }
                }
            }
        }
    }

    private var studentFilterPicker: some View {
        Picker("Filtrar alumnado", selection: $studentFilter) {
            ForEach(StudentFilter.allCases) { filter in
                Text(filter.label).tag(filter)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    private func studentRow(_ row: StudentRow) -> some View {
        Group {
            if isCompactPane {
                VStack(alignment: .leading, spacing: 6) {
                    studentIdentity(row)
                    HStack(spacing: 8) {
                        studentStatus(row, alignment: .leading)
                        Spacer(minLength: 8)
                        studentActions(row)
                    }
                }
            } else {
                HStack(spacing: 12) {
                    studentIdentity(row)
                        .layoutPriority(1)
                    Spacer(minLength: 8)
                    studentStatus(row, alignment: .trailing)
                        .fixedSize(horizontal: true, vertical: false)
                    studentActions(row)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func studentIdentity(_ row: StudentRow) -> some View {
        HStack(spacing: 12) {
            Image(systemName: row.iconName)
                .font(.system(size: 16))
                .foregroundStyle(row.statusColor)
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 2) {
                Text(row.name)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                Text(row.email ?? "Sin correo en la ficha")
                    .font(.caption)
                    .foregroundStyle(row.hasEmail ? Color.secondary : Color.orange)
                    .lineLimit(1)
            }
        }
    }

    private func studentStatus(_ row: StudentRow, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 2) {
            Text(row.statusTitle)
                .font(.caption.weight(.semibold))
                .foregroundStyle(row.statusColor)
                .lineLimit(1)
            if let detail = row.statusDetail {
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private func studentActions(_ row: StudentRow) -> some View {
        if let link = row.link {
            HStack(spacing: 6) {
                if task.status == .active && !task.isArchived && row.hasEmail {
                    Button {
                        onSendEmails(row.sentCount > 0 ? .reminder : .initial, [row.studentId])
                    } label: {
                        Image(systemName: row.sentCount > 0 ? "bell" : "envelope")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help(row.sentCount > 0 ? "Enviar recordatorio por correo" : "Enviar enlace por correo")
                }

                Button {
                    copyStudentLink(link)
                } label: {
                    Image(systemName: copiedStudentId == row.studentId ? "checkmark" : "link")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Copiar enlace individual")

                Button {
                    qrLink = link
                } label: {
                    Image(systemName: "qrcode")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Mostrar QR para escanear en clase")
                .popover(isPresented: Binding(
                    get: { qrLink?.studentId == row.studentId },
                    set: { visible in if !visible { qrLink = nil } }
                )) {
                    VStack(spacing: 12) {
                        Text(row.name)
                            .font(.headline)
                        QRCodeView(payload: link.url.absoluteString, size: 220, padding: 14)
                        Text("Escanea con la cámara para abrir su enlace")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(20)
                }
            }
        }
    }

    // MARK: - Datos derivados

    private struct StudentRow: Identifiable {
        let studentId: Int64
        let name: String
        let email: String?
        let hasEmail: Bool
        let link: WebPublishedStudentLink?
        let submission: WebStudentSubmissionRecord?
        let delivery: WebStudentDeliveryRecord

        var id: Int64 { studentId }
        var isSubmitted: Bool { submission != nil }
        var isOpened: Bool { delivery.firstOpenedAtEpochMs != nil }
        var sentCount: Int { delivery.sentCount }

        var iconName: String {
            if isSubmitted { return "checkmark.circle.fill" }
            if isOpened { return "eye.circle.fill" }
            if sentCount > 0 { return "envelope.circle" }
            return "circle.dashed"
        }

        var statusColor: Color {
            if isSubmitted { return .green }
            if isOpened { return .blue }
            return .secondary
        }

        var statusTitle: String {
            if let submission {
                let when = Date(timeIntervalSince1970: Double(submission.effectiveSubmittedAtEpochMs) / 1000)
                    .formatted(date: .abbreviated, time: .shortened)
                return "Entregó · \(when)"
            }
            if let opened = delivery.firstOpenedAtEpochMs {
                let when = Date(timeIntervalSince1970: Double(opened) / 1000)
                    .formatted(date: .abbreviated, time: .shortened)
                return "Abrió enlace · \(when)"
            }
            if let lastSent = delivery.lastSentAtEpochMs {
                let when = Date(timeIntervalSince1970: Double(lastSent) / 1000)
                    .formatted(date: .abbreviated, time: .shortened)
                return "Enviado · \(when)"
            }
            return "Sin enviar"
        }

        var statusDetail: String? {
            var parts: [String] = []
            if let submission, submission.submissionCount > 1 {
                parts.append("\(submission.submissionCount) envíos")
            }
            if delivery.openCount > 0 && submission == nil {
                parts.append(delivery.openCount == 1 ? "1 apertura" : "\(delivery.openCount) aperturas")
            }
            if delivery.sentCount > 0 {
                parts.append(delivery.sentCount == 1 ? "1 correo" : "\(delivery.sentCount) correos")
            }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }
    }

    private var rows: [StudentRow] {
        if !links.isEmpty {
            return links.map { link in
                StudentRow(
                    studentId: link.studentId,
                    name: link.studentName,
                    email: link.email,
                    hasEmail: link.hasEmail,
                    link: link,
                    submission: snapshot?.submissionsByStudentId[link.studentId],
                    delivery: tracking.record(for: link.studentId)
                )
            }
        }
        guard let snapshot else { return [] }
        return snapshot.roster.map { entry in
            StudentRow(
                studentId: entry.id,
                name: entry.name,
                email: nil,
                hasEmail: false,
                link: nil,
                submission: snapshot.submissionsByStudentId[entry.id],
                delivery: tracking.record(for: entry.id)
            )
        }
    }

    private var filteredRows: [StudentRow] {
        let query = studentSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        return rows.filter { row in
            let matchesFilter: Bool
            switch studentFilter {
            case .all: matchesFilter = true
            case .pending: matchesFilter = !row.isSubmitted
            case .opened: matchesFilter = row.isOpened && !row.isSubmitted
            case .submitted: matchesFilter = row.isSubmitted
            }
            let matchesQuery = query.isEmpty || row.name.localizedCaseInsensitiveContains(query)
            return matchesFilter && matchesQuery
        }
    }

    private var effectiveTotalStudents: Int {
        if task.totalStudents > 0 { return task.totalStudents }
        if !links.isEmpty { return links.count }
        return snapshot?.roster.count ?? 0
    }

    private var effectiveSubmittedCount: Int {
        if let snapshot, !snapshot.submissionsByStudentId.isEmpty {
            return snapshot.submissionsByStudentId.count
        }
        return task.submittedStudentCount
    }

    private var pendingStudentIds: Set<Int64> {
        Set(rows.filter { !$0.isSubmitted }.map(\.studentId))
    }

    private var pendingEligibleIds: Set<Int64> {
        Set(rows.filter { !$0.isSubmitted && $0.hasEmail }.map(\.studentId))
    }

    private var anyEmailSent: Bool {
        rows.contains { $0.sentCount > 0 }
    }

    private func copyStudentLink(_ link: WebPublishedStudentLink) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(link.url.absoluteString, forType: .string)
        #else
        UIPasteboard.general.string = link.url.absoluteString
        #endif
        copiedStudentId = link.studentId
    }

    private static func deadlineUrgency(expiresAtEpochMs: Int64, status: WebSubmissionTaskStatus) -> (title: String, color: Color) {
        if status == .revoked { return ("Revocada", .secondary) }
        let now = Date()
        let expires = Date(timeIntervalSince1970: Double(expiresAtEpochMs) / 1000)
        if expires <= now || status == .expired {
            return ("Plazo cerrado", .orange)
        }
        let hours = expires.timeIntervalSince(now) / 3600
        if hours < 24 {
            return ("Cierra en \(max(1, Int(hours.rounded()))) h", .orange)
        }
        let days = Int(ceil(hours / 24))
        if days <= 2 {
            return (days == 1 ? "Cierra mañana" : "Quedan \(days) días", .orange)
        }
        return ("Quedan \(days) días", .primary)
    }
}
