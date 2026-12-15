import SwiftUI

/// Resultados de una auto + coevaluación: separa la autoevaluación de las
/// evaluaciones recibidas de compañeros, muestra la media combinada del Cuaderno
/// y señala qué alumnos están incompletos (solo auto o solo coevaluación) o qué
/// parejas no casan. Desde macOS también permite mandar a cada alumno su media
/// de coevaluación por correo.
///
/// Gemela de `WebPassportProgressSheet`: al abrirse recoge del buzón y después
/// pinta lo que hay guardado en este dispositivo.
struct WebPeerResultsSheet: View {
    @Environment(\.dismiss) private var dismiss

    let task: WebSubmissionTaskInfo
    let load: () async -> WebPeerResults?
    /// Recoge del buzón. Devuelve un mensaje de error si no se pudo.
    let collect: () async -> String?
    /// Separa retroactivamente un formulario Auto + Co ya publicado en dos columnas del Cuaderno.
    var onSplitColumns: (() async throws -> String)? = nil

    private enum FilterMode: String, CaseIterable, Identifiable {
        case all
        case incomplete

        var id: String { rawValue }
        var label: String {
            switch self {
            case .all: return "Todos"
            case .incomplete: return "Incompletos"
            }
        }
    }

    @State private var results: WebPeerResults?
    @State private var loading = true
    @State private var collecting = false
    @State private var collectError: String?
    @State private var filterMode: FilterMode = .all
    @State private var confirmingSplit = false
    @State private var splitting = false
    @State private var splitFeedback: String?
    @State private var splitError: String?
    #if os(macOS)
    @State private var showingMail = false
    #endif

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
        }
        #if os(macOS)
        .frame(minWidth: 780, minHeight: 560)
        .sheet(isPresented: $showingMail) {
            if let results {
                WebPeerResultsMailSheet(results: results)
            }
        }
        #else
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        #endif
        .task { await refresh(collectFirst: true) }
        .confirmationDialog(
            "¿Separar autoevaluación y coevaluación en dos columnas?",
            isPresented: $confirmingSplit,
            titleVisibility: .visible
        ) {
            Button("Separar en 2 columnas") {
                Task { await performSplitColumns() }
            }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Se creará una columna «\(task.title) · Auto» con las autoevaluaciones y la columna actual quedará solo con las evaluaciones de compañeros. Podrás darles pesos distintos en la media del Cuaderno.")
        }
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 16) {
                headerTitle
                Spacer(minLength: 8)
                headerActions
            }
            VStack(alignment: .leading, spacing: 12) {
                headerTitle
                headerActions
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
    }

    private var headerTitle: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(task.title)
                .font(.title2.weight(.bold))
            Text("\(task.groupName) · \(results?.includesSelf == true ? "Auto + Coevaluación" : "Coevaluación")")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var headerActions: some View {
        HStack(spacing: 8) {
            if collecting {
                ProgressView().controlSize(.small)
                    .accessibilityLabel("Recogiendo del buzón")
            }
            Button {
                Task { await refresh(collectFirst: true) }
            } label: {
                Label("Comprobar", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .disabled(collecting)
            if let results, results.includesSelf && !results.isSplitInNotebook && results.hasAnySubmission, onSplitColumns != nil {
                Button {
                    confirmingSplit = true
                } label: {
                    Label("Separar en 2 col.", systemImage: "rectangle.split.2x1")
                }
                .buttonStyle(.bordered)
                .disabled(splitting || collecting)
            } else if results?.isSplitInNotebook == true {
                Label("2 columnas", systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.green)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.green.opacity(0.12), in: Capsule())
            }
            #if os(macOS)
            Button("Enviar resultados…") { showingMail = true }
                .buttonStyle(.borderedProminent)
                .disabled((results?.evaluationCount ?? 0) == 0)
            #endif
            Button("Cerrar") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
    }

    @ViewBuilder
    private var content: some View {
        if loading && results == nil {
            VStack(spacing: 12) {
                ProgressView()
                Text("Recogiendo del buzón…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let results {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if let splitFeedback {
                        Label(splitFeedback, systemImage: "checkmark.circle.fill")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.green)
                            .padding(16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    if let splitError {
                        Label(splitError, systemImage: "exclamationmark.triangle")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.orange)
                            .padding(16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    if let collectError {
                        Label("No se pudo abrir el buzón. Lo que ya tenías sigue aquí. (\(collectError))", systemImage: "exclamationmark.triangle")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.orange)
                            .padding(16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    if !results.hasAnySubmission {
                        emptyState
                    } else {
                        summary(results)
                        if !results.mismatches.isEmpty { mismatchNote(results.mismatches) }
                        tableSection(results)
                    }
                }
                .padding(24)
            }
        } else {
            VStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 28))
                    .foregroundStyle(.secondary)
                Text("No se pudo abrir esta coevaluación")
                    .font(.headline)
                Text("Puede que se publicara desde otro dispositivo o que todavía no se haya sincronizado.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "person.2")
                .font(.system(size: 32))
                .foregroundStyle(.secondary)
            Text("Todavía no ha llegado ninguna evaluación")
                .font(.headline)
            Text("Aparecen aquí solas cada vez que abres esta pantalla.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }

    private func summary(_ results: WebPeerResults) -> some View {
        let tiles = summaryTiles(results)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                ForEach(tiles) { item in
                    tile(item.label, item.value, warning: item.warning)
                }
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(tiles) { item in
                    tile(item.label, item.value, warning: item.warning)
                }
            }
        }
    }

    private struct SummaryTile: Identifiable {
        let id: String
        let label: String
        let value: String
        let warning: Bool
    }

    private func summaryTiles(_ results: WebPeerResults) -> [SummaryTile] {
        var items: [SummaryTile] = [
            SummaryTile(id: "sent", label: "Han enviado algo", value: "\(results.studentsWhoSent) de \(results.rows.count)", warning: false),
        ]
        if results.includesSelf {
            items.append(SummaryTile(id: "complete", label: "Auto + Co completas", value: "\(results.completeCount) de \(results.rows.count)", warning: false))
            items.append(SummaryTile(id: "incomplete", label: "Incompletos (solo una parte)", value: "\(results.incompleteCount)", warning: results.incompleteCount > 0))
        } else {
            items.append(SummaryTile(id: "evals", label: "Evaluaciones recibidas", value: "\(results.evaluationCount)", warning: false))
        }
        if !results.mismatches.isEmpty || !results.includesSelf {
            items.append(SummaryTile(id: "mismatches", label: "Parejas que no coinciden", value: "\(results.mismatches.count)", warning: !results.mismatches.isEmpty))
        }
        return items
    }

    private func tile(_ label: String, _ value: String, warning: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title2.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(warning ? Color.orange : Color.primary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func mismatchNote(_ mismatches: [WebPeerResults.Mismatch]) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Revisa estas parejas.")
                    .font(.callout.weight(.semibold))
                ForEach(mismatches) { m in
                    Text(m.targetHasNotSent
                         ? "\(m.evaluatorName) eligió a \(m.targetName), que todavía no ha enviado nada."
                         : "\(m.evaluatorName) evaluó a \(m.targetName), pero \(m.targetName) nunca evaluó a \(m.evaluatorName).")
                        .font(.callout)
                }
                Text("Cuentan en la media igualmente. Si alguna no te cuadra, habla con esa pareja en clase.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    @ViewBuilder
    private func tableSection(_ results: WebPeerResults) -> some View {
        let filteredRows: [WebPeerResults.Row] = {
            switch filterMode {
            case .all: return results.rows
            case .incomplete: return results.rows.filter { $0.sourceStatus.isIncomplete }
            }
        }()

        VStack(alignment: .leading, spacing: 12) {
            if results.includesSelf && results.incompleteCount > 0 {
                HStack(spacing: 12) {
                    Picker("Filtro", selection: $filterMode) {
                        ForEach(FilterMode.allCases) { mode in
                            Text(mode == .incomplete ? "\(mode.label) (\(results.incompleteCount))" : mode.label)
                                .tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 280)
                    Spacer()
                }
            }

            ScrollView(.horizontal, showsIndicators: true) {
                table(results, rows: filteredRows)
            }
        }
    }

    private func table(_ results: WebPeerResults, rows: [WebPeerResults.Row]) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
            GridRow {
                Text("Alumno")
                if results.includesSelf {
                    Text("Estado")
                    Text("Autoeval.")
                }
                Text("Coeval.")
                if results.includesSelf {
                    Text("Δ")
                        .help("Diferencia Autoevaluación − Coevaluación")
                }
                ForEach(results.criteria) { Text($0.title) }
                if results.includesSelf {
                    Text("Cuaderno")
                        .help("Media combinada (autoevaluación + compañeros) que se guarda en la celda")
                }
                #if os(macOS)
                Text("Correo")
                #endif
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            Divider().gridCellUnsizedAxes(.horizontal)
            ForEach(rows) { fila in
                GridRow {
                    Text(fila.name)
                        .lineLimit(1)
                    if results.includesSelf {
                        statusBadge(for: fila.sourceStatus)
                        Text(fila.selfOverall.map { WebPeerResultsMail.format($0, locale: "es") } ?? (fila.hasSelfEvaluation ? "Sí" : "–"))
                            .monospacedDigit()
                            .foregroundStyle(fila.hasSelfEvaluation ? Color.primary : Color.secondary)
                    }
                    peerSummaryCell(fila)
                    if results.includesSelf {
                        deltaCell(fila.selfPeerDelta)
                    }
                    if !results.criteria.isEmpty {
                        if fila.evaluationCount == 0 {
                            Text(fila.hasSelfEvaluation ? "Solo autoevaluación" : "Sin evaluaciones")
                                .foregroundStyle(.secondary)
                                .gridCellColumns(results.criteria.count)
                        } else {
                            ForEach(Array(fila.averages.enumerated()), id: \.offset) { _, media in
                                Text(media.map { WebPeerResultsMail.format($0, locale: "es") } ?? "–")
                                    .monospacedDigit()
                            }
                        }
                    }
                    if results.includesSelf {
                        Text(fila.combinedOverall.map { WebPeerResultsMail.format($0, locale: "es") } ?? "–")
                            .fontWeight(.semibold)
                            .monospacedDigit()
                    }
                    #if os(macOS)
                    Text(WebSubmissionBulkMailPlanner.isPlausibleAddress(fila.email ?? "") ? "Sí" : "Sin correo")
                        .foregroundStyle(WebSubmissionBulkMailPlanner.isPlausibleAddress(fila.email ?? "") ? Color.primary : Color.orange)
                    #endif
                }
                .font(.callout)
            }
        }
        .padding(16)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityLabel("Resultados por alumno")
    }

    private func statusBadge(for status: WebPeerResults.SourceStatus) -> some View {
        let tint: Color = switch status {
        case .complete: .green
        case .selfOnly, .peerOnly: .orange
        case .pending: .secondary
        }
        return Text(status.shortLabel)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(tint.opacity(0.14), in: Capsule())
    }

    private func peerSummaryCell(_ fila: WebPeerResults.Row) -> some View {
        Group {
            if fila.evaluationCount == 0 {
                Text("–")
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 4) {
                    Text(fila.overall.map { WebPeerResultsMail.format($0, locale: "es") } ?? "–")
                        .fontWeight(.semibold)
                    Text("(\(fila.evaluationCount))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .monospacedDigit()
            }
        }
    }

    private func deltaCell(_ delta: Double?) -> some View {
        Group {
            if let delta {
                let formatted = WebPeerResultsMail.format(abs(delta), locale: "es")
                let prefix = delta > 0.05 ? "+" : (delta < -0.05 ? "−" : "")
                let color: Color = abs(delta) >= 0.75 ? .orange : .secondary
                Text("\(prefix)\(formatted)")
                    .monospacedDigit()
                    .foregroundStyle(color)
            } else {
                Text("–")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func performSplitColumns() async {
        guard let onSplitColumns else { return }
        splitting = true
        splitError = nil
        do {
            splitFeedback = try await onSplitColumns()
            results = await load()
        } catch {
            splitError = error.localizedDescription
        }
        splitting = false
    }

    private func refresh(collectFirst: Bool) async {
        if collectFirst {
            collecting = true
            collectError = await collect()
            collecting = false
        }
        results = await load()
        loading = false
    }
}

#if os(macOS)

/// Manda a cada alumno su media por Mail: en Borradores (de serie) o enviada.
/// Nunca dice quién le evaluó.
struct WebPeerResultsMailSheet: View {
    @Environment(\.dismiss) private var dismiss

    let results: WebPeerResults

    @AppStorage("webPeerResultsSignature") private var signature = ""
    @State private var delivery: WebSubmissionMailDelivery = .drafts
    @State private var selected: Set<Int64> = []
    @State private var previewId: Int64?
    @State private var confirmingSend = false
    @State private var sending = false
    @State private var progress = 0
    @State private var report: WebSubmissionBulkMailReport?

    private var plan: WebSubmissionMailPlan {
        WebPeerResultsMail.plan(results: results, selected: selected, signature: signature)
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Enviar resultados")
                    .font(.title2.weight(.bold))
                Text("Un correo por alumno con su media. Nunca dice quién le evaluó.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
            Divider()

            HStack(alignment: .top, spacing: 0) {
                settings
                    .frame(width: 320)
                Divider()
                preview
            }

            Divider()
            footer
        }
        .frame(minWidth: 860, minHeight: 600)
        .onAppear {
            selected = Set(results.rows
                .filter { $0.evaluationCount > 0 && WebSubmissionBulkMailPlanner.isPlausibleAddress($0.email ?? "") }
                .map(\.studentId))
            previewId = results.rows.first { $0.evaluationCount > 0 }?.studentId
        }
        .confirmationDialog(
            "¿Enviar \(plan.messages.count) correos ahora?",
            isPresented: $confirmingSend,
            titleVisibility: .visible
        ) {
            Button("Enviar \(plan.messages.count) correos") { Task { await deliver() } }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Salen en cuanto Mail los crea. Con «Borradores» puedes revisarlos antes.")
        }
    }

    private var settings: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Cómo sale")
                        .font(.caption.weight(.semibold))
                    Picker("Cómo sale", selection: $delivery) {
                        ForEach(WebSubmissionMailDelivery.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    Text(delivery.explanation)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Firma")
                        .font(.caption.weight(.semibold))
                    TextField("Tu nombre", text: $signature)
                        .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("A quién")
                        .font(.caption.weight(.semibold))
                    Text(countsText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    VStack(spacing: 0) {
                        ForEach(results.rows) { fila in
                            studentRow(fila)
                            Divider()
                        }
                    }
                    .background(.background, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
            .padding(20)
        }
    }

    private var countsText: String {
        let total = results.rows.count
        let sinCorreo = results.rows.filter { !WebSubmissionBulkMailPlanner.isPlausibleAddress($0.email ?? "") }.count
        let sinEvaluar = results.rows.filter { $0.evaluationCount == 0 }.count
        return "\(plan.messages.count) de \(total) · \(sinCorreo) sin correo · \(sinEvaluar) sin evaluaciones"
    }

    private func studentRow(_ fila: WebPeerResults.Row) -> some View {
        let puede = fila.evaluationCount > 0 && WebSubmissionBulkMailPlanner.isPlausibleAddress(fila.email ?? "")
        return HStack(spacing: 8) {
            Toggle(fila.name, isOn: Binding(
                get: { selected.contains(fila.studentId) },
                set: { if $0 { selected.insert(fila.studentId) } else { selected.remove(fila.studentId) } }
            ))
            .toggleStyle(.checkbox)
            .disabled(!puede)
            Spacer(minLength: 4)
            Text(fila.evaluationCount == 0
                 ? "Sin evaluaciones"
                 : (puede ? "\(fila.evaluationCount) \(fila.evaluationCount == 1 ? "evaluación" : "evaluaciones")" : "Sin correo"))
                .font(.caption)
                .foregroundStyle(puede ? Color.secondary : Color.orange)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(previewId == fila.studentId ? Color.accentColor.opacity(0.1) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture { if fila.evaluationCount > 0 { previewId = fila.studentId } }
    }

    @ViewBuilder
    private var preview: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let report {
                Label(report.summary, systemImage: report.permissionDenied || !report.failures.isEmpty ? "exclamationmark.triangle" : "checkmark.circle")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(report.permissionDenied || !report.failures.isEmpty ? Color.orange : Color.green)
            }
            if let fila = results.rows.first(where: { $0.studentId == previewId }) {
                Text("Vista previa · \(fila.name)")
                    .font(.caption.weight(.semibold))
                VStack(alignment: .leading, spacing: 8) {
                    Text("Asunto: \(WebPeerResultsMail.subject(title: results.title, locale: results.locale))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Divider()
                    Text(WebPeerResultsMail.body(row: fila, criteria: results.criteria, locale: results.locale, signature: signature))
                        .font(.callout)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(16)
                .background(.background, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                Text("El texto sale en el idioma del formulario. El punto fuerte y la meta salen del criterio más alto y del más bajo.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("Elige un alumno con evaluaciones para ver su correo.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if sending {
                ProgressView(value: Double(progress), total: Double(max(plan.messages.count, 1)))
                    .frame(width: 160)
                Text("\(progress) de \(plan.messages.count)")
                    .font(.caption)
                    .monospacedDigit()
            }
            Spacer()
            Button(report == nil ? "Cancelar" : "Hecho") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(delivery == .drafts ? "Crear \(plan.messages.count) borradores" : "Enviar \(plan.messages.count) correos") {
                if delivery == .send { confirmingSend = true } else { Task { await deliver() } }
            }
            .buttonStyle(.borderedProminent)
            .disabled(plan.isEmpty || sending)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
    }

    private func deliver() async {
        let plan = plan
        sending = true
        progress = 0
        report = await WebSubmissionBulkMailer.deliver(plan: plan, delivery: delivery) { hechos in
            progress = hechos
        }
        sending = false
    }
}
#endif
