import SwiftUI

/// Publicar un formulario para que el alumnado lo rellene desde la web.
///
/// Patrón adaptativo canónico del proyecto: dos zonas con `ViewThatFits`, fallback
/// apilado que conserva todas las acciones, `presentationDetents` en iOS/iPadOS y
/// `frame` de tamaño mínimo solo bajo `#if os(macOS)`. Referencia:
/// `ScheduleImportPreviewSheet` y `WebSubmissionImportSheet`, su gemela de entrada.
///
/// La pantalla tiene dos estados y el segundo es el importante: después de publicar
/// hay que **hacer dos cosas con dos ficheros distintos**, y si eso no queda claro
/// el formulario no llega a funcionar. El manifiesto se sube a la web; la hoja de
/// enlaces no se sube a ninguna parte y se reparte en privado.
struct WebSubmissionPublishSheet: View {
    @Environment(\.dismiss) private var dismiss

    let classId: Int64
    let className: String
    let instruments: [WebPublishableInstrument]
    /// Grupos disponibles para cambiar de grupo sin salir de la hoja.
    var availableGroups: [(id: Int64, name: String)] = []
    var onSelectClass: ((Int64) -> Void)? = nil
    /// URL de la web donde está publicada la PWA.
    @Binding var baseURL: String
    /// Correo al que el alumnado enviará su entrega.
    @Binding var deliveryEmail: String
    let isPublishing: Bool
    let onPublish: (_ columnId: String, _ baseURL: String, _ deliveryEmail: String, _ expiresAt: Date, _ mode: String, _ locale: String, _ visuals: [String: String], _ peer: WebPeerPublishOptions) -> Void
    var onScheduleReminder: ((WebReminderSchedule) -> Void)? = nil
    var onSendLinksNow: ((WebPublishResult) -> Void)? = nil
    var onDetectPeerGroups: ((_ columnId: String) async -> KmpBridge.WebPeerDetectionResult)? = nil
    let result: WebPublishResult?

    @State private var selectedColumnId: String?
    @State private var expiryPreset: ExpiryPreset = .oneWeek
    @State private var expiresAt: Date = WebSubmissionPublishSheet.endOfDay(daysFromNow: 7)
    @State private var reminderSchedule = WebReminderSchedule(enabled: true, hoursBeforeExpiry: 24, autoSendViaMail: true)
    @State private var copiedLinks = false
    @State private var selectedMode: String = "self"
    /// Idioma de lo que ve el alumnado en la web: botones, avisos y portada.
    @State private var selectedLocale: String = "es"
    @State private var peerDetection: KmpBridge.WebPeerDetectionResult?
    @State private var isDetectingPeers: Bool = false
    /// Dibujo elegido para cada apartado de escala (id del apartado → clave).
    @State private var visuals: [String: String] = [:]
    /// Coevaluación: a quién evalúa cada alumno y si hay autoevaluación.
    @State private var peerOptions = WebPeerPublishOptions()

    private enum ExpiryPreset: String, CaseIterable, Identifiable {
        case today, threeDays, oneWeek, twoWeeks, custom
        var id: String { rawValue }
        var label: String {
            switch self {
            case .today: return "Hoy"
            case .threeDays: return "3 días"
            case .oneWeek: return "1 semana"
            case .twoWeeks: return "2 semanas"
            case .custom: return "Otra"
            }
        }
        var days: Int? {
            switch self {
            case .today: return 0
            case .threeDays: return 3
            case .oneWeek: return 7
            case .twoWeeks: return 14
            case .custom: return nil
            }
        }
    }

    private static func endOfDay(daysFromNow days: Int) -> Date {
        let cal = Calendar.current
        let base = cal.date(byAdding: .day, value: days, to: Date()) ?? Date()
        return cal.date(bySettingHour: 23, minute: 59, second: 0, of: base) ?? base
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()

            ScrollView {
                Group {
                    if let result {
                        publishedContent(result)
                    } else {
                        setupContent
                    }
                }
                .padding(24)
            }

            Divider()
            footer
        }
        #if os(macOS)
        .frame(minWidth: 720, minHeight: 620)
        #else
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        #endif
        .onAppear {
            if selectedColumnId == nil {
                selectedColumnId = instruments.first(where: { $0.canPublish && !$0.alreadyPublished })?.columnId
                    ?? instruments.first(where: { $0.canPublish })?.columnId
            }
            if let colId = selectedColumnId, selectedMode == "peer" {
                runPeerDetection(for: colId)
            }
        }
        .onChange(of: selectedColumnId) { _, newColId in
            // Los dibujos van por apartado: con otro instrumento no valen.
            visuals = [:]
            if selectedMode == "peer", let colId = newColId {
                runPeerDetection(for: colId)
            }
        }
        .onChange(of: instruments) { _, newInstruments in
            if let current = selectedColumnId, newInstruments.contains(where: { $0.columnId == current && $0.canPublish }) {
                return
            }
            selectedColumnId = newInstruments.first(where: { $0.canPublish && !$0.alreadyPublished })?.columnId
                ?? newInstruments.first(where: { $0.canPublish })?.columnId
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: "paperplane")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(.indigo)
                .frame(width: 48, height: 48)
                .background(.indigo.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                Text(result == nil ? "Nueva tarea web" : "Formulario publicado")
                    .font(.title2.weight(.bold))
                Text(result == nil ? "Instrumento → configuración → revisión" : className)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .frame(width: 32, height: 32)
                    .background(.secondary.opacity(0.12), in: Circle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("Cerrar")
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 20)
    }

    // MARK: - Antes de publicar

    @ViewBuilder
    private var setupContent: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 16) {
                    modeCard
                    visualsCard
                    settingsCard
                    privacyCard
                }
                .frame(minWidth: 264, idealWidth: 304, maxWidth: 340, alignment: .topLeading)

                instrumentList
                    .frame(minWidth: 360, maxWidth: .infinity, alignment: .topLeading)
            }
            .frame(minWidth: 664, alignment: .topLeading)

            VStack(alignment: .leading, spacing: 18) {
                modeCard
                visualsCard
                settingsCard
                privacyCard
                instrumentList
            }
        }
    }

    private var modeCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Modo de formulario")
                .font(.headline)

            Picker("Modo", selection: $selectedMode) {
                Text("Autoevaluación").tag("self")
                Text("Auto + Coevaluación").tag("peer")
                Text("Pasaporte").tag("passport")
            }
            .pickerStyle(.segmented)
            .onChange(of: selectedMode) { _, newMode in
                if newMode == "peer", let colId = selectedColumnId {
                    runPeerDetection(for: colId)
                }
                // Los pasaportes van en inglés (CLIL); se propone, pero se puede cambiar.
                selectedLocale = newMode == "passport" ? "en" : "es"
            }

            Picker("Idioma del formulario", selection: $selectedLocale) {
                Text("Español").tag("es")
                Text("English").tag("en")
            }
            .help("Idioma de los botones y avisos que ve el alumnado. Las preguntas salen tal cual están en el instrumento.")

            switch selectedMode {
            case "peer":
                peerOptionsView
            case "passport":
                passportDetailsView
            default:
                Text("Cada alumno/a evaluará únicamente su propio trabajo.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    /// Coevaluación: grupo de la SA o pareja que elige el alumnado en cada partido,
    /// y si cada alumno se autoevalúa además.
    private var peerOptionsView: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("¿A quién evalúa cada alumno?")
                .font(.caption.weight(.semibold))
            VStack(alignment: .leading, spacing: 8) {
                peerSourceRow(
                    pick: false,
                    title: "A los compañeros de su grupo de la SA",
                    detail: "Como hasta ahora: los grupos de trabajo del Cuaderno."
                )
                peerSourceRow(
                    pick: true,
                    title: "A la pareja que elija en cada partido",
                    detail: "Elige de la lista de la clase. Puede enviar un partido nuevo cada vez que juegue y la celda hace la media de todos."
                )
            }

            if !peerOptions.peerPick {
                coevaluationDetailsView
            }

            Toggle("Incluir autoevaluación", isOn: $peerOptions.includeSelf)
                .font(.caption)
            Text(peerOptions.includeSelf
                 ? "Cada alumno se evalúa también a sí mismo."
                 : (peerOptions.peerPick ? "Ahora: solo evalúan a su pareja." : "Ahora: solo evalúan a sus compañeros."))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if peerOptions.includeSelf {
                Toggle("Separar Auto y Co en dos columnas", isOn: $peerOptions.splitSelfAndPeerColumns)
                    .font(.caption)
                    .padding(.top, 4)
                Text(peerOptions.splitSelfAndPeerColumns
                     ? "Crea una columna «… · Auto» para la autoevaluación y deja esta solo para los compañeros, con pesos independientes en el Cuaderno."
                     : "Guarda autoevaluación y coevaluación juntas en la misma celda del Cuaderno.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func peerSourceRow(pick: Bool, title: String, detail: String) -> some View {
        let elegido = peerOptions.peerPick == pick
        return Button {
            peerOptions.peerPick = pick
            if !pick, let colId = selectedColumnId { runPeerDetection(for: colId) }
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: elegido ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(elegido ? Color.accentColor : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.caption.weight(elegido ? .semibold : .regular))
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(elegido ? [.isSelected] : [])
    }

    @ViewBuilder
    private var coevaluationDetailsView: some View {
        if isDetectingPeers {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Detectando grupos de la SA...")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        } else if let result = peerDetection {
            if result.loadFailed {
                Text(WebPeerPublishGuard.groupsFailure)
                    .font(.caption2)
                    .foregroundStyle(.orange)
            } else if !result.groups.isEmpty {
                let headerTitle = result.learningSituationTitle ?? "Grupos de trabajo del Cuaderno"
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "person.3.fill")
                            .font(.caption)
                            .foregroundStyle(.indigo)
                        Text(headerTitle)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }

                    Text("\(result.groups.count) grupo(s) · \(result.assignedStudentCount) alumnos")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)

                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(result.groups.prefix(3)) { g in
                            Text("• \(g.groupName) (\(g.studentIds.count) alumnos)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        if result.groups.count > 3 {
                            Text("y \(result.groups.count - 3) grupo(s) más...")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if result.unassignedStudentCount > 0 {
                        HStack(alignment: .top, spacing: 5) {
                            Image(systemName: "info.circle")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                            Text("\(result.unassignedStudentCount) alumno(s) sin grupo asignado recibirán autoevaluación.")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                    }
                }
                .padding(10)
                .background(.indigo.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                        Text("Sin grupos asociados")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.orange)
                    }
                    Text("Esta columna no tiene grupos de trabajo en su pestaña o clase. Para coevaluar, crea los grupos en el Cuaderno o selecciona Autoevaluación.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(10)
                .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        } else {
            Text("Selecciona una columna para detectar automáticamente los grupos de la Situación de Aprendizaje.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    /// Rúbrica visual: cada apartado de escala 1-4 puede llevar un juego de dibujos
    /// de la web. Solo aparece si el instrumento elegido tiene escalas.
    @ViewBuilder
    private var visualsCard: some View {
        if let instrumento = selectedInstrument, !instrumento.scaleItems.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Dibujos para el alumnado")
                    .font(.headline)
                Text("Cada nivel se elige mirando una pista que se mueve. Escribe los niveles del apartado en el idioma del formulario.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                ForEach(instrumento.scaleItems) { apartado in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(apartado.title)
                            .font(.caption.weight(.semibold))
                            .lineLimit(2)
                        Picker(apartado.title, selection: visualBinding(for: apartado.id)) {
                            Text("Sin dibujo").tag("")
                            ForEach(WebRubricVisual.options) { opcion in
                                Text(opcion.title).tag(opcion.key)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .help(WebRubricVisual.options.first { $0.key == visuals[apartado.id] }?.summary ?? "Se verá como una rúbrica normal.")
                    }
                }

                if !visuals.isEmpty && instrumento.countsTowardAverage {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "info.circle")
                            .foregroundStyle(.orange)
                        Text("Esta columna cuenta para la media. Si la coevaluación es solo informativa, desactiva «Cuenta para la media» en la columna del Cuaderno.")
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.caption)
                    .padding(10)
                    .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
            .padding(16)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private var selectedInstrument: WebPublishableInstrument? {
        instruments.first { $0.columnId == selectedColumnId }
    }

    private func visualBinding(for itemId: String) -> Binding<String> {
        Binding(
            get: { visuals[itemId] ?? "" },
            set: { visuals[itemId] = $0.isEmpty ? nil : $0 }
        )
    }

    /// Pasaporte: se rellena por partes. Enseña las paradas que saldrán del
    /// instrumento elegido para que no haya sorpresas al publicar.
    @ViewBuilder
    private var passportDetailsView: some View {
        let paradas = instruments.first(where: { $0.columnId == selectedColumnId })?.passportStops ?? []
        VStack(alignment: .leading, spacing: 8) {
            Text("Se rellena por partes. Todas las paradas abiertas desde el primer día; cada una se envía cuando quieran.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if paradas.count > 1 {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(paradas, id: \.self) { parada in
                        Label(parada, systemImage: "seal")
                            .font(.caption)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.indigo.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else if selectedColumnId != nil {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Saldrá una sola parada", systemImage: "info.circle")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.orange)
                    Text("Para separar paradas, empieza el título de cada apartado con su parada: «Parada 1 · Mi mejor reto».")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }

    private func runPeerDetection(for columnId: String) {
        guard let onDetectPeerGroups else { return }
        isDetectingPeers = true
        Task {
            let res = await onDetectPeerGroups(columnId)
            await MainActor.run {
                self.peerDetection = res
                self.isDetectingPeers = false
            }
        }
    }

    private var settingsCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Ajustes")
                .font(.headline)

            if !availableGroups.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Grupo")
                        .font(.caption.weight(.semibold))
                    Picker("Grupo", selection: Binding(
                        get: { classId },
                        set: { newId in
                            selectedColumnId = nil
                            onSelectClass?(newId)
                        }
                    )) {
                        ForEach(availableGroups, id: \.id) { group in
                            Text(group.name).tag(group.id)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Plazo de entrega")
                    .font(.caption.weight(.semibold))

                HStack(spacing: 6) {
                    ForEach(ExpiryPreset.allCases) { preset in
                        let selected = expiryPreset == preset
                        Button(preset.label) {
                            expiryPreset = preset
                            if let days = preset.days {
                                expiresAt = Self.endOfDay(daysFromNow: days)
                            }
                        }
                        .buttonStyle(.plain)
                        .font(.caption.weight(selected ? .semibold : .regular))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            selected ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.1),
                            in: Capsule()
                        )
                        .foregroundStyle(selected ? Color.accentColor : Color.primary)
                    }
                }

                DatePicker("", selection: $expiresAt, displayedComponents: [.date, .hourAndMinute])
                    .labelsHidden()
                    .onChange(of: expiresAt) { _, newValue in
                        if let days = expiryPreset.days {
                            let expected = Self.endOfDay(daysFromNow: days)
                            if abs(newValue.timeIntervalSince(expected)) > 120 {
                                expiryPreset = .custom
                            }
                        }
                    }
                Text("Pasada esa fecha, el buzón deja de aceptar entregas.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 8) {
                Toggle("Recordar a pendientes antes de cerrar", isOn: $reminderSchedule.enabled)
                    .font(.caption.weight(.semibold))

                if reminderSchedule.enabled {
                    Picker("Cuándo", selection: $reminderSchedule.hoursBeforeExpiry) {
                        Text("24 h antes").tag(24)
                        Text("48 h antes").tag(48)
                        Text("72 h antes").tag(72)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    #if os(macOS)
                    Toggle("Enviar automáticamente por Mail si el Mac está abierto", isOn: $reminderSchedule.autoSendViaMail)
                        .font(.caption)
                    #endif
                }
            }

            DisclosureGroup("Opciones web y correo de respaldo") {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Dirección de la web")
                            .font(.caption.weight(.semibold))
                        TextField("https://…", text: $baseURL)
                            .textFieldStyle(.roundedBorder)
                            .appKeyboardType(.url)
                            .appWritingToolsDisabled()
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Correo de respaldo")
                            .font(.caption.weight(.semibold))
                        TextField("tu.correo@centro.es", text: $deliveryEmail)
                            .textFieldStyle(.roundedBorder)
                            .appKeyboardType(.email)
                            .appWritingToolsDisabled()
                        Text("Solo se usa si falla el buzón directo.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.top, 8)
            }
            .font(.caption.weight(.semibold))
        }
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var privacyCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Qué sale de este Mac")
                .font(.headline)

            label("Las preguntas y una clave pública", "checkmark", .green)
            label("Un código aleatorio por alumno", "checkmark", .green)
            label("Ningún nombre", "xmark", .secondary)
            label("Ningún dato de tu base", "xmark", .secondary)

            Text("La tabla que traduce cada código a una persona se queda aquí. Sin ella, las respuestas no se pueden atribuir a nadie.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
        }
        .padding(16)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func label(_ texto: String, _ icono: String, _ color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: icono)
                .font(.caption2.weight(.bold))
                .foregroundStyle(color)
            Text(texto)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private var instrumentList: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Qué instrumento se publica")
                .font(.headline)

            if instruments.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("No hay ningún instrumento que publicar")
                        .font(.subheadline.weight(.semibold))
                    Text("Solo se pueden publicar columnas con apartados: checklist, observación, formulario o quiz. Importa los instrumentos de una situación de aprendizaje y vuelve.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ForEach(instruments) { instrumento in
                    instrumentRow(instrumento)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func instrumentRow(_ instrumento: WebPublishableInstrument) -> some View {
        let seleccionado = selectedColumnId == instrumento.columnId
        return Button {
            guard instrumento.canPublish else { return }
            selectedColumnId = instrumento.columnId
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: instrumento.canPublish
                      ? (seleccionado ? "largecircle.fill.circle" : "circle")
                      : "exclamationmark.circle")
                    .font(.system(size: 15))
                    .foregroundStyle(
                        !instrumento.canPublish ? Color.red
                            : (seleccionado ? Color.accentColor : .secondary)
                    )

                VStack(alignment: .leading, spacing: 3) {
                    Text(instrumento.templateTitle)
                        .font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Text("\(instrumento.itemCount) apartado(s) · columna «\(instrumento.columnTitle)»")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    // El problema que impide publicar va antes que el aviso de
                    // "ya publicado": si no se puede publicar, lo demás sobra.
                    if let problema = instrumento.blockingIssue {
                        Text(problema)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if instrumento.alreadyPublished {
                        Text("Ya tiene un formulario activo. Publicar otro reparte códigos nuevos y los enlaces antiguos dejarán de funcionar.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!instrumento.canPublish)
        .opacity(instrumento.canPublish ? 1 : 0.65)
    }

    // MARK: - Después de publicar

    @ViewBuilder
    private func publishedContent(_ result: WebPublishResult) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            // Los pasos van primero: sin hacerlos, el formulario no funciona, y es
            // donde más fácil es quedarse a medias. Con el manifiesto dentro de los
            // enlaces solo queda repartirlos, así que no hay lista numerada.
            VStack(alignment: .leading, spacing: 12) {
                Text(result.isSelfContained ? "Te queda una cosa por hacer" : "Te quedan dos cosas por hacer")
                    .font(.headline)

                if !result.isSelfContained {
                    stepCard(
                        number: 1,
                        title: "Sube el manifiesto a la web",
                        detail: "Copia este fichero a la carpeta public/manifiestos/ del repo de la web, SIN cambiarle el nombre, y despliega. Los enlaces buscan ese nombre exacto. Se puede subir a un sitio público: solo lleva preguntas y una clave pública.",
                        path: result.manifestPath,
                        tint: .indigo
                    )
                }

                stepCard(
                    number: result.isSelfContained ? nil : 2,
                    title: "Reparte los enlaces en privado",
                    detail: "Un enlace por alumno. Esta hoja SÍ relaciona nombre y código: no la subas a ningún sitio ni la mandes al grupo entero.",
                    path: result.linksPath,
                    tint: .orange
                )
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Enlaces")
                        .font(.headline)
                        .layoutPriority(1)
                    Spacer(minLength: 8)
                    Button {
                        copyToClipboard(result.linksText)
                        copiedLinks = true
                    } label: {
                        Label(copiedLinks ? "Copiado" : "Copiar todos", systemImage: copiedLinks ? "checkmark" : "doc.on.doc")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                }

                ForEach(result.links) { enlace in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(enlace.studentName)
                            .font(.subheadline.weight(.semibold))
                        Text(enlace.url)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            // Con el manifiesto dentro, la URL mide 1-3 KB: una sola
                            // línea cortada por el medio. "Copiar todos" copia completos.
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private func stepCard(
        number: Int?,
        title: String,
        detail: String,
        path: String,
        tint: Color
    ) -> some View {
        HStack(alignment: .top, spacing: 12) {
            if let number {
                Text("\(number)")
                    .font(.callout.weight(.bold))
                    .frame(width: 26, height: 26)
                    .background(tint.opacity(0.18), in: Circle())
            }

            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Text(path)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .layoutPriority(1)
                    Button("Copiar ruta") { copyToClipboard(path) }
                        .buttonStyle(.borderless)
                        .font(.caption2.weight(.semibold))
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Pie

    private var footer: some View {
        HStack(spacing: 12) {
            if result == nil {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Se creará un código por alumno")
                        .font(.subheadline.weight(.semibold))
                    Text("Los códigos son distintos en cada formulario")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .layoutPriority(1)
            } else {
                Text("Guardado. Puedes volver a abrir esta ventana para consultar los enlaces.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .layoutPriority(1)
            }

            Spacer(minLength: 8)

            if result == nil {
                Button("Cancelar") { dismiss() }
                    .buttonStyle(.bordered)
                    .disabled(isPublishing)

                Button {
                    if let columnId = selectedColumnId {
                        onScheduleReminder?(reminderSchedule)
                        onPublish(columnId, baseURL, deliveryEmail, expiresAt, selectedMode, selectedLocale, visuals, peerOptions)
                    }
                } label: {
                    if isPublishing {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Publicar")
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(isPublishing || selectedColumnId == nil || baseURL.isEmpty || (selectedMode == "peer" && !peerOptions.peerPick && (peerDetection?.groups.isEmpty ?? true)))
            } else if let publishedResult = result {
                if let onSendLinksNow {
                    Button("Cerrar") { dismiss() }
                        .buttonStyle(.bordered)
                    Button {
                        onSendLinksNow(publishedResult)
                    } label: {
                        Label("Enviar enlaces ahora", systemImage: "envelope.badge")
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button("Hecho") { dismiss() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
    }

    private func copyToClipboard(_ texto: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(texto, forType: .string)
        #else
        UIPasteboard.general.string = texto
        #endif
    }
}

#if DEBUG
struct WebSubmissionPublishSheet_Previews: PreviewProvider {
    @State private static var url = "https://projectosef.alwaysdata.net"

    static var previews: some View {
        Group {
            WebSubmissionPublishSheet(
                classId: 7,
                className: "1º Bachillerato A",
                instruments: [
                    WebPublishableInstrument(
                        columnId: "c1",
                        columnTitle: "Portafolio técnico",
                        templateTitle: "Rúbrica de portafolio técnico",
                        itemCount: 53,
                        alreadyPublished: false,
                        blockingIssue: nil
                    ),
                    WebPublishableInstrument(
                        columnId: "c2",
                        columnTitle: "Fair play",
                        templateTitle: "Rejilla de observación de fair play",
                        itemCount: 8,
                        alreadyPublished: true,
                        blockingIssue: nil
                    ),
                    WebPublishableInstrument(
                        columnId: "c3",
                        columnTitle: "Taller de errores",
                        templateTitle: "Checklist del taller de errores",
                        itemCount: 4,
                        alreadyPublished: false,
                        blockingIssue: "«Mi error elegido» es de elección y no tiene opciones. Edita el instrumento y añádelas."
                    ),
                ],
                baseURL: .constant("https://projectosef.alwaysdata.net"),
                deliveryEmail: .constant("mario.fernandez@scorazon.hhdc.net"),
                isPublishing: false,
                onPublish: { _, _, _, _, _, _, _, _ in },
                result: nil
            )
            .previewDisplayName("Antes de publicar")

            WebSubmissionPublishSheet(
                classId: 7,
                className: "1º Bachillerato A",
                instruments: [],
                baseURL: .constant("https://projectosef.alwaysdata.net"),
                deliveryEmail: .constant("mario.fernandez@scorazon.hhdc.net"),
                isPublishing: false,
                onPublish: { _, _, _, _, _, _, _, _ in },
                result: WebPublishResult(
                    formInstanceId: "11111111-1111-4111-8111-111111111111",
                    title: "Rúbrica de portafolio técnico",
                    manifestPath: "/Users/tu/Documents/EntregasWeb/1111…/manifiesto.json",
                    linksPath: "/Users/tu/Documents/EntregasWeb/1111…/enlaces-alumnado.txt",
                    folderPath: "/Users/tu/Documents/EntregasWeb/1111…",
                    links: [
                        WebPublishedLink(studentId: 42, studentName: "Ana Ferrer", url: "https://projectosef.alwaysdata.net/#a=QragffpD_hfwuYPbQ5X1ZQ"),
                        WebPublishedLink(studentId: 43, studentName: "Bruno Gil", url: "https://projectosef.alwaysdata.net/#a=0uX2-1WH-OyGLIiiPQjPfw"),
                    ],
                    linksText: "Ana Ferrer  https://…"
                )
            )
            .previewDisplayName("Ya publicado")

            WebSubmissionPublishSheet(
                classId: 7,
                className: "1º Bachillerato B",
                instruments: [],
                baseURL: .constant("https://projectosef.alwaysdata.net"),
                deliveryEmail: .constant("mario.fernandez@scorazon.hhdc.net"),
                isPublishing: false,
                onPublish: { _, _, _, _, _, _, _, _ in },
                result: nil
            )
            .previewDisplayName("Sin instrumentos")
        }
    }
}
#endif

/// Opciones de una coevaluación al publicar.
struct WebPeerPublishOptions: Equatable {
    /// Cada alumno elige en cada partido a quién evalúa, de toda la clase.
    var peerPick = false
    /// Cada alumno recibe también su autoevaluación.
    var includeSelf = true
    /// Crea una columna gemela para la autoevaluación y deja la columna original
    /// únicamente para la coevaluación de compañeros.
    var splitSelfAndPeerColumns = true
}
