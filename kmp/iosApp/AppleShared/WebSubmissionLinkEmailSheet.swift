import SwiftUI
import Foundation

enum WebSubmissionMailComposer {
    static func mailtoURL(recipient: String, subject: String, body: String) -> URL? {
        let cleanRecipient = recipient.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanRecipient.isEmpty else { return nil }

        var components = URLComponents()
        components.scheme = "mailto"
        components.path = cleanRecipient
        components.queryItems = [
            URLQueryItem(name: "subject", value: subject),
            URLQueryItem(name: "body", value: body),
        ]
        return components.url
    }
}

enum WebSubmissionMailComposerMode: String, CaseIterable, Identifiable {
    case initial
    case reminder

    var id: String { rawValue }

    var label: String {
        switch self {
        case .initial: return "Envío inicial"
        case .reminder: return "Recordatorio"
        }
    }
}

/// Reparto de los correos de una tarea web.
///
/// La app mantiene el control del destinatario y del enlace. Hay dos salidas, y
/// las dos componen un mensaje por alumno: abrir el compositor de Mail para uno
/// solo, o dejar todo el grupo hecho de una vez (o solo los alumnos marcados).
/// Nunca se envían varios enlaces en un mismo correo ni se exponen las
/// direcciones entre alumnos.
struct WebSubmissionLinkEmailSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    let task: WebSubmissionTaskInfo
    let links: [WebPublishedStudentLink]
    let snapshot: WebSubmissionSnapshot?
    let tracking: WebTaskTrackingState?
    let onDelivered: (([Int64]) -> Void)?

    @State private var selectedStudentId: Int64?
    @State private var selectedStudentIds: Set<Int64>
    @State private var composerMode: WebSubmissionMailComposerMode
    @State private var subject: String
    @State private var bodyTemplate: String
    @State private var preparedStudentIds: Set<Int64> = []

    @State private var delivery: WebSubmissionMailDelivery = .drafts
    @State private var isDelivering = false
    @State private var deliveredCount = 0
    @State private var confirmingSend = false
    @State private var report: WebSubmissionBulkMailReport?

    init(
        task: WebSubmissionTaskInfo,
        links: [WebPublishedStudentLink],
        snapshot: WebSubmissionSnapshot? = nil,
        tracking: WebTaskTrackingState? = nil,
        initialMode: WebSubmissionMailComposerMode = .initial,
        preselectedStudentIds: Set<Int64>? = nil,
        onDelivered: (([Int64]) -> Void)? = nil
    ) {
        self.task = task
        self.links = links
        self.snapshot = snapshot
        self.tracking = tracking
        self.onDelivered = onDelivered

        let eligibleIds = Set(links.filter(\.hasEmail).map(\.studentId))
        let initialSelection: Set<Int64>
        if let preselectedStudentIds {
            initialSelection = preselectedStudentIds.intersection(eligibleIds)
        } else if initialMode == .reminder {
            let submitted = Set(snapshot?.submissionsByStudentId.keys.map { $0 } ?? [])
            initialSelection = eligibleIds.subtracting(submitted)
        } else {
            initialSelection = eligibleIds
        }

        let firstFocus = links.first(where: { initialSelection.contains($0.studentId) })?.studentId ?? links.first?.studentId
        _selectedStudentId = State(initialValue: firstFocus)
        _selectedStudentIds = State(initialValue: initialSelection)
        _composerMode = State(initialValue: initialMode)
        _subject = State(initialValue: Self.defaultSubject(for: task, mode: initialMode))
        _bodyTemplate = State(initialValue: initialMode == .reminder
            ? WebSubmissionMailTemplate.reminderBody
            : WebSubmissionMailTemplate.defaultBody)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                header

                if links.isEmpty {
                    emptyState
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 20) {
                            recipientsList
                                .frame(minWidth: 280, idealWidth: 320, maxWidth: 350, alignment: .topLeading)
                            editor
                                .frame(minWidth: 380, maxWidth: .infinity, alignment: .topLeading)
                        }
                        .frame(minWidth: 680, alignment: .topLeading)

                        ScrollView {
                            VStack(alignment: .leading, spacing: 16) {
                                recipientsList
                                    .frame(maxHeight: 240)
                                editor
                            }
                        }
                    }
                    bulkBar
                }
            }
            .padding(24)
            .navigationTitle("Enviar enlaces")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cerrar") { dismiss() }
                        .disabled(isDelivering)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 880, minHeight: 640)
        #else
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        #endif
        .alert("Enviar \(deliverableCount) correos", isPresented: $confirmingSend) {
            Button("Enviar ahora", role: .destructive) {
                Task { await deliverAll() }
            }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text(
                "Mail enviará un correo a cada alumno con su enlace personal. "
                + "Una vez enviados no se pueden retirar."
            )
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(task.title)
                    .font(.title2.weight(.semibold))
                Text("Elige destinatarios, ajusta la plantilla una vez y reparte en privado.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            Picker("Tipo de envío", selection: $composerMode) {
                ForEach(WebSubmissionMailComposerMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 230)
            .onChange(of: composerMode) { _, newMode in
                subject = Self.defaultSubject(for: task, mode: newMode)
                bodyTemplate = newMode == .reminder
                    ? WebSubmissionMailTemplate.reminderBody
                    : WebSubmissionMailTemplate.defaultBody
                if newMode == .reminder {
                    selectedStudentIds = pendingEligibleIds
                }
            }
        }
    }

    // MARK: - Alumnado

    private var recipientsList: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Destinatarios")
                    .font(.headline)
                Spacer(minLength: 4)
                Text("\(selectedLinks.count) marcados")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            quickSelectionChips

            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(links) { link in
                        recipientRow(link)
                    }
                }
            }

            Text(rosterSummary)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(minWidth: 300, maxWidth: 350, alignment: .topLeading)
    }

    private var quickSelectionChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                selectionChip("Pendientes (\(pendingEligibleIds.count))") {
                    selectedStudentIds = pendingEligibleIds
                }
                selectionChip("Sin abrir (\(unopenedEligibleIds.count))") {
                    selectedStudentIds = unopenedEligibleIds
                }
                selectionChip("Todos (\(allEligibleIds.count))") {
                    selectedStudentIds = allEligibleIds
                }
                selectionChip("Ninguno") {
                    selectedStudentIds.removeAll()
                }
            }
        }
    }

    private func selectionChip(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(.secondary.opacity(0.12), in: Capsule())
    }

    private var rosterSummary: String {
        let partition = self.partition
        let conCorreo = partition.eligible.count
        let sinCorreo = links.count - allEligibleIds.count
        if sinCorreo == 0 {
            return "\(conCorreo) seleccionados para enviar."
        }
        return "\(conCorreo) seleccionados · \(sinCorreo) sin correo utilizable."
    }

    private func recipientRow(_ link: WebPublishedStudentLink) -> some View {
        let selectedForPreview = selectedStudentId == link.studentId
        let checked = selectedStudentIds.contains(link.studentId)
        let prepared = preparedStudentIds.contains(link.studentId)
        let badge = statusLabel(for: link)

        return HStack(spacing: 8) {
            Button {
                guard link.hasEmail else { return }
                if checked {
                    selectedStudentIds.remove(link.studentId)
                } else {
                    selectedStudentIds.insert(link.studentId)
                }
            } label: {
                Image(systemName: !link.hasEmail ? "minus.circle" : (checked ? "checkmark.square.fill" : "square"))
                    .font(.system(size: 16))
                    .foregroundStyle(!link.hasEmail ? Color.secondary.opacity(0.5) : (checked ? Color.accentColor : Color.secondary))
            }
            .buttonStyle(.plain)
            .disabled(!link.hasEmail)

            Button {
                selectedStudentId = link.studentId
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(link.studentName)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(badge.text)
                            .font(.caption)
                            .foregroundStyle(badge.color)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    if prepared {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .help("Correo enviado o preparado")
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            selectedForPreview ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.04),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(selectedForPreview ? Color.accentColor.opacity(0.45) : .clear, lineWidth: 1)
        }
    }

    private func statusLabel(for link: WebPublishedStudentLink) -> (text: String, color: Color) {
        if !link.hasEmail {
            return ("Sin correo en la ficha", .orange)
        }
        if let submission = snapshot?.submissionsByStudentId[link.studentId] {
            let dateText = Date(timeIntervalSince1970: Double(submission.effectiveSubmittedAtEpochMs) / 1000)
                .formatted(date: .abbreviated, time: .shortened)
            return ("Entregó · \(dateText)", .green)
        }
        if let record = tracking?.record(for: link.studentId) {
            if let opened = record.firstOpenedAtEpochMs {
                let dateText = Date(timeIntervalSince1970: Double(opened) / 1000)
                    .formatted(date: .abbreviated, time: .shortened)
                return ("Abrió enlace · \(dateText)", .blue)
            }
            if record.sentCount > 0 {
                return (record.sentCount == 1 ? "Enviado 1 vez · sin entregar" : "Enviado \(record.sentCount) veces · sin entregar", .secondary)
            }
        }
        return (link.email ?? "Sin enviar", .secondary)
    }

    // MARK: - Mensaje

    @ViewBuilder
    private var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Asunto")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField("Asunto del correo", text: $subject)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("Mensaje")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextEditor(text: $bodyTemplate)
                    .font(.body)
                    .padding(8)
                    .frame(minHeight: 200)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                placeholderLegend
            }

            preview
            individualAction
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .disabled(isDelivering)
    }

    private var placeholderLegend: some View {
        HStack(spacing: 8) {
            ForEach(WebSubmissionMailTemplate.allPlaceholders, id: \.self) { placeholder in
                Text(placeholder)
                    .font(.caption.monospaced())
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(.secondary.opacity(0.12), in: Capsule())
            }
            Text("se rellenan en cada correo")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var preview: some View {
        if let link = selectedLink {
            VStack(alignment: .leading, spacing: 5) {
                Text("Vista previa · \(link.studentName)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                ScrollView {
                    Text(renderedBody(for: link))
                        .font(.callout)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 130)
                .padding(10)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }

    @ViewBuilder
    private var individualAction: some View {
        if let link = selectedLink {
            HStack(spacing: 12) {
                Label("Enlace individual incluido", systemImage: "link")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                #if os(macOS)
                Button {
                    prepareInMail(link)
                } label: {
                    Label("Preparar solo este", systemImage: "envelope.open")
                }
                .disabled(!link.hasEmail || mailtoURL(for: link) == nil)
                #else
                Button {
                    prepareInMail(link)
                } label: {
                    Label("Preparar en Mail", systemImage: "envelope.open")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!link.hasEmail || mailtoURL(for: link) == nil)
                #endif
            }
        }
    }

    // MARK: - Reparto a todo el grupo

    @ViewBuilder
    private var bulkBar: some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: 12) {
            Divider()

            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Picker("Al terminar", selection: $delivery) {
                        ForEach(WebSubmissionMailDelivery.allCases) { modo in
                            Text(modo.label).tag(modo)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 240)

                    Text(delivery.explanation)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                Button {
                    if delivery == .send {
                        confirmingSend = true
                    } else {
                        Task { await deliverAll() }
                    }
                } label: {
                    Label(bulkButtonTitle, systemImage: "envelope.badge")
                }
                .buttonStyle(.borderedProminent)
                .disabled(isDelivering || deliverableCount == 0)
            }

            if isDelivering {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(
                        value: Double(deliveredCount),
                        total: Double(max(deliverableCount, 1))
                    )
                    Text("Preparando \(deliveredCount) de \(deliverableCount) en Mail…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if let report {
                reportSummary(report)
            }
        }
        #else
        HStack(spacing: 8) {
            Image(systemName: "info.circle")
                .foregroundStyle(.secondary)
            Text("En iPad los correos se abren de uno en uno en Mail con «Preparar en Mail». El envío masivo automático está disponible en Mac.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        #endif
    }

    private var bulkButtonTitle: String {
        let total = deliverableCount
        switch delivery {
        case .drafts:
            return total == 1 ? "Preparar 1 borrador" : "Preparar \(total) borradores"
        case .send:
            return total == 1 ? "Enviar 1 correo" : "Enviar \(total) correos"
        }
    }

    @ViewBuilder
    private func reportSummary(_ report: WebSubmissionBulkMailReport) -> some View {
        let ok = !report.permissionDenied && report.failures.isEmpty
        VStack(alignment: .leading, spacing: 6) {
            Label(report.summary, systemImage: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.callout.weight(.semibold))
                .foregroundStyle(ok ? Color.green : Color.orange)

            if report.permissionDenied {
                Text(
                    "Concede el permiso en Ajustes del Sistema › Privacidad y seguridad › "
                    + "Automatización › Mi Gestor › Mail, y vuelve a intentarlo."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            ForEach(report.failures.indices, id: \.self) { index in
                Text("\(report.failures[index].studentName): \(report.failures[index].reason)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !report.skipped.isEmpty {
                Text(
                    "Fuera del reparto: "
                    + report.skipped.map { "\($0.studentName) (\($0.reason.lowercased()))" }
                        .joined(separator: ", ")
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: "link.badge.plus")
                .font(.system(size: 28))
                .foregroundStyle(.secondary)
            Text("No se encontró la hoja privada de enlaces")
                .font(.headline)
            Text("Abre la carpeta de la tarea para comprobar que sigue en Documentos/EntregasWeb/.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(24)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - Datos

    private var selectedLink: WebPublishedStudentLink? {
        guard let selectedStudentId else { return links.first }
        return links.first { $0.studentId == selectedStudentId } ?? links.first
    }

    private var allEligibleIds: Set<Int64> {
        Set(WebSubmissionBulkMailPlanner.split(links: links).eligible.map { $0.link.studentId })
    }

    private var pendingEligibleIds: Set<Int64> {
        let submitted = Set(snapshot?.submissionsByStudentId.keys.map { $0 } ?? [])
        return allEligibleIds.subtracting(submitted)
    }

    private var unopenedEligibleIds: Set<Int64> {
        let submitted = Set(snapshot?.submissionsByStudentId.keys.map { $0 } ?? [])
        return allEligibleIds.filter { id in
            guard !submitted.contains(id) else { return false }
            let opened = tracking?.record(for: id).firstOpenedAtEpochMs != nil
            return !opened
        }
    }

    private var selectedLinks: [WebPublishedStudentLink] {
        links.filter { selectedStudentIds.contains($0.studentId) }
    }

    private var formattedDeadline: String {
        WebSubmissionMailTemplate.formattedDeadline(expiresAtEpochMs: task.expiresAtEpochMs)
    }

    /// Cuentas para la pantalla. No compone ningún texto, así que puede
    /// recalcularse en cada redibujo sin coste apreciable.
    private var partition: (eligible: [(link: WebPublishedStudentLink, address: String)], skipped: [WebSubmissionMailSkip]) {
        WebSubmissionBulkMailPlanner.split(links: selectedLinks)
    }

    private var deliverableCount: Int { partition.eligible.count }

    /// Plan completo con los mensajes ya redactados. Solo se construye al
    /// repartir.
    private func buildPlan() -> WebSubmissionMailPlan {
        WebSubmissionBulkMailPlanner.plan(
            taskTitle: task.title,
            links: selectedLinks,
            subject: subject,
            bodyTemplate: bodyTemplate,
            deadline: formattedDeadline
        )
    }

    private func renderedBody(for link: WebPublishedStudentLink) -> String {
        WebSubmissionMailTemplate.render(
            bodyTemplate,
            studentName: link.studentName,
            taskTitle: task.title,
            link: link.url.absoluteString,
            deadline: formattedDeadline
        )
    }

    // MARK: - Acciones

    private func prepareInMail(_ link: WebPublishedStudentLink) {
        guard let url = mailtoURL(for: link) else { return }
        openURL(url)
        preparedStudentIds.insert(link.studentId)
        onDelivered?([link.studentId])
    }

    private func mailtoURL(for link: WebPublishedStudentLink) -> URL? {
        guard let email = link.email else { return nil }
        return WebSubmissionMailComposer.mailtoURL(
            recipient: email,
            subject: subject,
            body: renderedBody(for: link)
        )
    }

    @MainActor
    private func deliverAll() async {
        #if os(macOS)
        // El plan se congela antes de empezar: si el docente tocase el mensaje a
        // media tanda, la mitad del grupo recibiría un texto distinto.
        let planToDeliver = buildPlan()
        guard !planToDeliver.isEmpty else { return }

        isDelivering = true
        deliveredCount = 0
        report = nil

        let resultado = await WebSubmissionBulkMailer.deliver(
            plan: planToDeliver,
            delivery: delivery
        ) { done in
            deliveredCount = done
        }

        preparedStudentIds.formUnion(resultado.deliveredStudentIds)
        if !resultado.deliveredStudentIds.isEmpty {
            onDelivered?(resultado.deliveredStudentIds)
        }
        report = resultado
        isDelivering = false
        #endif
    }

    private static func defaultSubject(for task: WebSubmissionTaskInfo, mode: WebSubmissionMailComposerMode = .initial) -> String {
        switch mode {
        case .initial:
            return "Enlace de entrega · \(task.title)"
        case .reminder:
            return "Recordatorio · \(task.title)"
        }
    }
}
