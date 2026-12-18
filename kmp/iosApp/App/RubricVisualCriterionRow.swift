import SwiftUI
import MiGestorKit

/// Grupo de trabajo del alumno abierto, para «Aplicar al equipo» del cronómetro.
struct RubricTeam: Equatable {
    let name: String
    let teammates: [RubricTeammate]
}

struct RubricTeammate: Equatable, Identifiable {
    let id: Int64
    let name: String
}

/// Lo que necesita el cronómetro para pasar su tiempo al resto del equipo.
struct RubricTeamTiming {
    let team: RubricTeam
    /// Tiempos que ya tenían los compañeros en este criterio.
    let previousTimes: () async -> [Int64: Double]
    /// Guarda el tiempo a los compañeros; devuelve los ids que fallaron.
    let apply: (Double) async -> [Int64]
}

/// Criterio de rúbrica con dibujos por nivel (`visual_key`) y/o cronómetro
/// (`timing_config`). Los criterios sin nada de eso siguen en `RubricCriterionRow`.
///
/// El número de nivel y sus puntos ●●● se ven siempre, también con los textos
/// ocultos, para que el nivel no dependa solo del dibujo ni del color.
struct RubricVisualCriterionRow: View {
    @Environment(\.uiFeatureFlags) private var uiFeatureFlags
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let item: RubricCriterionWithLevels
    var totalWeight: Double = 0
    let selectedLevelId: Int64?
    let measuredSeconds: Double?
    var hidesDescriptions: Bool = false
    var isActive: Bool = false
    var onActivate: () -> Void = {}
    let onSelectLevel: (Int64) -> Void
    /// Tiempo del cronómetro: el ViewModel pone el nivel según los cortes.
    var onMeasure: (Double) -> Void = { _ in }
    var onClearMeasure: () -> Void = {}
    /// Solo en criterios con cronómetro y si el alumno está en un grupo de trabajo.
    var teamTiming: RubricTeamTiming? = nil
    /// Permite ajustar los cortes de tiempo desde la propia evaluación.
    var onEditTiming: ((String) async -> Bool)? = nil

    @State private var selectionTick = 0
    @State private var isEditingTiming = false

    /// Niveles de menos a más puntos: el puesto elige el dibujo.
    private var rankedLevels: [RubricLevel] {
        item.levels.sorted { ($0.points, $0.order) < ($1.points, $1.order) }
    }

    private var timing: RubricTiming? {
        RubricTiming.companion.parse(raw: item.criterion.timingConfig)
    }

    private var weightPercent: Int? {
        guard item.criterion.weight > 0, totalWeight > 0 else { return nil }
        let value = Int((item.criterion.weight / totalWeight * 100).rounded())
        return value > 0 ? value : nil
    }

    private var columns: [GridItem] {
        let count = dynamicTypeSize.isAccessibilitySize ? 1 : 2
        return Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top), count: count)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if let timing, timing.cuts.count + 1 != rankedLevels.count {
                // Sin esto el cronómetro mediría y no pondría nivel, sin decir por qué.
                Label("Los cortes del cronómetro no cuadran con los \(rankedLevels.count) niveles. Revísalos en el editor de la rúbrica.",
                      systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            } else if let timing {
                RubricStopwatchPanel(
                    timing: timing,
                    levels: rankedLevels,
                    selectedLevelId: selectedLevelId,
                    measuredSeconds: measuredSeconds,
                    onMeasure: onMeasure,
                    onClear: onClearMeasure,
                    teamTiming: teamTiming
                )
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 8) {
                    ForEach(Array(rankedLevels.enumerated()), id: \.element.id) { rank, level in
                        levelCard(level, rank: rank).frame(minWidth: 150)
                    }
                }
                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(Array(rankedLevels.enumerated()), id: \.element.id) { rank, level in
                        levelCard(level, rank: rank)
                    }
                }
            }
        }
        .padding(16)
        .overlay {
            RoundedRectangle(cornerRadius: RubricsStyle.cardRadius, style: .continuous)
                .stroke(isActive ? EvaluationDesign.accent : Color.clear, lineWidth: 2)
        }
        .contentShape(RoundedRectangle(cornerRadius: RubricsStyle.cardRadius, style: .continuous))
        .onTapGesture(perform: onActivate)
        .accessibilityElement(children: .contain)
        .animation(uiFeatureFlags.interactionAnimation, value: selectedLevelId)
        .animation(uiFeatureFlags.interactionAnimation, value: isActive)
        .sensoryFeedback(.selection, trigger: selectionTick)
        .sheet(isPresented: $isEditingTiming) {
            if let timing, let onEditTiming {
                RubricTimingCutsEditorSheet(
                    criterionTitle: item.criterion.description_,
                    timing: timing,
                    levels: rankedLevels,
                    currentMeasuredSeconds: measuredSeconds,
                    onSave: onEditTiming
                )
                .presentationDetents([.medium, .large])
            }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if timing != nil {
                Image(systemName: "stopwatch")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            Text(item.criterion.description_)
                .font(.system(.body, design: .rounded).weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let weightPercent {
                Text("\(weightPercent)%")
                    .font(.caption.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.secondary.opacity(0.12)))
            }
            if let timing, timing.progressive,
               let measuredSeconds,
               let fraction = timing.scoreFractionFor(value: measuredSeconds, levels: rankedLevels)?.doubleValue {
                let score = (fraction * 10.0).formatted(.number.precision(.fractionLength(2)).locale(Locale(identifier: "es_ES")))
                Text("\(score) / 10")
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(EvaluationDesign.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(EvaluationDesign.accent.opacity(0.12)))
                    .accessibilityLabel("Nota progresiva \(score) sobre 10")
            }
            Spacer(minLength: 8)
            if timing != nil, onEditTiming != nil {
                Button {
                    isEditingTiming = true
                } label: {
                    Label("Ajustar tiempos", systemImage: "slider.horizontal.3")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Cambiar los tiempos de corte de cada nivel")
            }
        }
    }

    private func levelCard(_ level: RubricLevel, rank: Int) -> some View {
        let isSelected = selectedLevelId == level.id
        let description = level.description_?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return Button {
            selectionTick += 1
            onSelectLevel(level.id)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                if let scene = RubricVisuals.scene(key: item.criterion.visualKey, rank: rank) {
                    RubricVisualSceneView(scene: scene)
                }
                HStack(spacing: 6) {
                    Text(RubricsStyle.cleanLevelTitle(level.name))
                        .font(.subheadline.weight(.bold))
                    Text(String(repeating: "●", count: rank + 1))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(EvaluationDesign.success)
                    }
                }
                if !hidesDescriptions, !description.isEmpty {
                    Text(description)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: RubricsStyle.rowRadius, style: .continuous)
                    .fill(isSelected ? EvaluationDesign.success.opacity(0.12) : Color.secondary.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: RubricsStyle.rowRadius, style: .continuous)
                    .stroke(isSelected ? EvaluationDesign.success : Color.secondary.opacity(0.2), lineWidth: isSelected ? 2 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: RubricsStyle.rowRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(description.isEmpty ? level.name : "\(level.name): \(description)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Cronómetro de un criterio con cortes: al parar pone el nivel. Si ya había
/// un tiempo, pregunta antes de cambiarlo.
private struct RubricStopwatchPanel: View {
    let timing: RubricTiming
    let levels: [RubricLevel]
    let selectedLevelId: Int64?
    let measuredSeconds: Double?
    let onMeasure: (Double) -> Void
    let onClear: () -> Void
    let teamTiming: RubricTeamTiming?

    @ScaledMetric(relativeTo: .largeTitle) private var clockSize: CGFloat = 40
    @State private var startedAt: Date?
    @State private var baseSeconds: Double = 0
    @State private var isRepeating = false
    @State private var penaltyCount = 0
    @State private var lastRecordedSeconds: Double?
    @State private var pendingSeconds: Double?
    @State private var confirmingClear = false
    @State private var teamPrompt: TeamPrompt?
    @State private var isApplyingToTeam = false
    @State private var teamResult: TeamResult?
    @State private var isEditingManualTime = false
    @State private var manualTimeText = ""

    private static let penaltyStepSeconds: Double = 10

    private var penaltySeconds: Double { Double(penaltyCount) * Self.penaltyStepSeconds }
    private var supportsPenalties: Bool { timing.lowerIsBetter }

    private struct TeamPrompt {
        let seconds: Double
        let replaced: [(name: String, seconds: Double)]
    }

    private struct TeamResult: Equatable {
        let seconds: Double
        let applied: Int
        let failedNames: [String]
    }

    private var isRunning: Bool { startedAt != nil }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 16) { clock; scale }
            VStack(alignment: .leading, spacing: 12) { clock; scale }
        }
        .confirmationDialog(
            "¿Cambiar el tiempo?",
            isPresented: Binding(get: { pendingSeconds != nil }, set: { if !$0 { pendingSeconds = nil } }),
            titleVisibility: .visible
        ) {
            if let pendingSeconds {
                Button("Usar \(Self.format(pendingSeconds))") { record(pendingSeconds) }
            }
            if let measuredSeconds {
                Button("Mantener \(Self.format(measuredSeconds))", role: .cancel) {
                    pendingSeconds = nil
                    penaltyCount = 0
                }
            }
        } message: {
            if let measuredSeconds {
                Text("Ya había \(Self.format(measuredSeconds)).")
            }
        }
        .confirmationDialog("¿Borrar el tiempo?", isPresented: $confirmingClear, titleVisibility: .visible) {
            Button("Borrar tiempo", role: .destructive) {
                penaltyCount = 0
                lastRecordedSeconds = nil
                onClear()
            }
        } message: {
            Text("El nivel elegido se queda; puedes cambiarlo a mano.")
        }
        .confirmationDialog(
            "¿Aplicar el tiempo al equipo?",
            isPresented: Binding(get: { teamPrompt != nil }, set: { if !$0 { teamPrompt = nil } }),
            titleVisibility: .visible
        ) {
            if let teamPrompt, let teamTiming {
                Button("Aplicar \(Self.format(teamPrompt.seconds)) a \(Self.mates(teamTiming.team.teammates.count))") {
                    applyToTeam(teamPrompt.seconds)
                }
            }
            Button("Cancelar", role: .cancel) { teamPrompt = nil }
        } message: {
            if let teamPrompt {
                Text(teamPromptMessage(teamPrompt))
            }
        }
        .appOnChange(of: measuredSeconds) { newValue in
            teamResult = nil
            if newValue != lastRecordedSeconds {
                penaltyCount = 0
                lastRecordedSeconds = newValue
            }
        }
        .onDisappear {
            if isRunning {
                stop(autoPause: true)
            }
        }
        .alert("Editar tiempo", isPresented: $isEditingManualTime) {
            TextField("7:30 o 450", text: $manualTimeText)
                #if os(iOS)
                .keyboardType(.numbersAndPunctuation)
                #endif
            Button("Guardar") {
                if let parsed = RubricTimingFormat.parse(manualTimeText) {
                    penaltyCount = 0
                    record(parsed)
                }
            }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Escribe el tiempo en formato m:ss (por ejemplo 7:38) o en segundos (458).")
        }
    }

    private var selectedLevelName: String? {
        levels.first { $0.id == selectedLevelId }.map { RubricsStyle.cleanLevelTitle($0.name) }
    }

    private func teamPromptMessage(_ prompt: TeamPrompt) -> String {
        guard let teamTiming else { return "" }
        let mates = teamTiming.team.teammates
        // Con muchos nombres el diálogo se corta (sobre todo en iPhone y macOS): se resume.
        let who = mates.count <= 4
            ? ListFormatter.localizedString(byJoining: mates.map(\.name))
            : "los \(mates.count) compañeros de \(teamTiming.team.name)"
        let level = selectedLevelName.map { " (\($0))" } ?? ""
        var text = "Poner \(Self.format(prompt.seconds))\(level) a \(who). Se guarda ya; sus otros criterios no cambian."
        if prompt.replaced.count > 2 {
            text += "\n\(prompt.replaced.count) ya tenían otro tiempo: se sustituye."
        } else {
            for item in prompt.replaced {
                text += "\n\(item.name) tenía \(Self.format(item.seconds)): se sustituye."
            }
        }
        return text
    }

    @ViewBuilder
    private var teamControl: some View {
        if let teamTiming, let measuredSeconds, !isRunning {
            VStack(spacing: 8) {
                Button {
                    prepareTeamPrompt(measuredSeconds, teamTiming: teamTiming)
                } label: {
                    HStack(spacing: 8) {
                        if isApplyingToTeam {
                            ProgressView().controlSize(.small)
                            Text("Guardando…")
                        } else {
                            Label("Aplicar al equipo (\(teamTiming.team.teammates.count))", systemImage: "person.3.fill")
                        }
                    }
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(isApplyingToTeam)
                .accessibilityLabel(isApplyingToTeam
                    ? "Guardando el tiempo del equipo"
                    : "Aplicar al equipo, \(Self.mates(teamTiming.team.teammates.count))")
                .help("Pone este tiempo a \(teamTiming.team.name)")

                if let teamResult, teamResult.seconds == measuredSeconds {
                    Group {
                        if teamResult.failedNames.isEmpty {
                            Label("Aplicado a \(Self.mates(teamResult.applied))", systemImage: "checkmark.circle.fill")
                                .font(.footnote)
                                .foregroundStyle(EvaluationDesign.success)
                        } else {
                            // Texto en color primario: es lo que hay que leer; el icono avisa.
                            Label {
                                Text("No se guardó en \(ListFormatter.localizedString(byJoining: teamResult.failedNames))")
                                    .foregroundStyle(.primary)
                            } icon: {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            }
                            .font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func prepareTeamPrompt(_ seconds: Double, teamTiming: RubricTeamTiming) {
        Task { @MainActor in
            let previous = await teamTiming.previousTimes()
            let replaced = teamTiming.team.teammates.compactMap { mate -> (name: String, seconds: Double)? in
                guard let old = previous[mate.id], old != seconds else { return nil }
                return (mate.name, old)
            }
            teamPrompt = TeamPrompt(seconds: seconds, replaced: replaced)
        }
    }

    private func applyToTeam(_ seconds: Double) {
        guard let teamTiming else { return }
        teamPrompt = nil
        isApplyingToTeam = true
        Task { @MainActor in
            let failed = Set(await teamTiming.apply(seconds))
            let mates = teamTiming.team.teammates
            let result = TeamResult(
                seconds: seconds,
                applied: mates.count - mates.filter { failed.contains($0.id) }.count,
                failedNames: mates.filter { failed.contains($0.id) }.map(\.name)
            )
            isApplyingToTeam = false
            teamResult = result
            AppleInteractionFeedback.play(result.failedNames.isEmpty ? .success : .warning)
            let announcement = result.failedNames.isEmpty
                ? "Aplicado a \(Self.mates(result.applied))"
                : "No se guardó en \(ListFormatter.localizedString(byJoining: result.failedNames))"
            AccessibilityNotification.Announcement(announcement).post()
        }
    }

    private var clock: some View {
        VStack(spacing: 12) {
            TimelineView(.periodic(from: .now, by: 0.1)) { context in
                HStack(spacing: 6) {
                    Text(Self.format(displayedSeconds(at: context.date), compact: false))
                        .font(.system(size: clockSize, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                    if !isRunning {
                        Image(systemName: "pencil")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    guard !isRunning else { return }
                    manualTimeText = measuredSeconds.map { RubricTimingFormat.inputText($0) } ?? ""
                    isEditingManualTime = true
                }
                .help(isRunning ? "" : "Pulsa para escribir el tiempo a mano")
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Cronómetro")
            .accessibilityValue(measuredSeconds.map { Self.format($0) } ?? "sin tiempo")

            HStack(spacing: 8) {
                if isRunning {
                    Button("Pausar", systemImage: "pause.fill") { stop() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.space, modifiers: [])

                    if supportsPenalties {
                        Button("+10 s", systemImage: "flag.fill", action: addPenalty)
                            .buttonStyle(.bordered)
                            .tint(.orange)
                            .accessibilityLabel("Añadir penalización de 10 segundos")
                    }
                } else if let measuredSeconds {
                    Button("Reanudar", systemImage: "play.fill") {
                        resume(from: measuredSeconds)
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.space, modifiers: [])

                    Button("Repetir", systemImage: "arrow.counterclockwise") {
                        start(repeating: true)
                    }
                    .buttonStyle(.bordered)

                    Button {
                        confirmingClear = true
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Borrar tiempo")
                } else {
                    Button("Empezar", systemImage: "play.fill") {
                        start(repeating: false)
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.space, modifiers: [])
                }
            }
            .controlSize(.large)

            penaltyControl

            teamControl
        }
        .padding(16)
        .frame(minWidth: 220)
        .background(
            RoundedRectangle(cornerRadius: RubricsStyle.rowRadius, style: .continuous)
                .fill(Color.secondary.opacity(0.08))
        )
    }

    @ViewBuilder
    private var penaltyControl: some View {
        if supportsPenalties {
            if isRunning, penaltyCount > 0 {
                HStack(spacing: 8) {
                    Label("+\(Int(penaltySeconds)) s (\(penaltyCount))", systemImage: "flag.fill")
                        .font(.footnote.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.orange)
                    Button("−10 s", action: undoPenalty)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityLabel("Quitar última penalización de 10 segundos")
                }
            } else if !isRunning, let measuredSeconds {
                HStack(spacing: 8) {
                    Button("+10 s", systemImage: "flag.fill", action: addPenalty)
                        .buttonStyle(.bordered)
                        .tint(.orange)
                        .controlSize(.small)
                        .accessibilityLabel("Añadir penalización de 10 segundos al tiempo")

                    if measuredSeconds >= Self.penaltyStepSeconds {
                        Button("−10 s", action: undoPenalty)
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .accessibilityLabel("Quitar 10 segundos de penalización")
                    }

                    if penaltyCount > 0 {
                        Text("+\(Int(penaltySeconds)) s (\(penaltyCount))")
                            .font(.footnote.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(.orange)
                    }
                }
            }
        }
    }

    /// Los cortes en lenguaje llano, de más a menos nivel; el que toca va marcado.
    private var scale: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(levels.enumerated().reversed()), id: \.element.id) { rank, level in
                HStack(spacing: 8) {
                    Text(RubricsStyle.cleanLevelTitle(level.name))
                        .font(.footnote.weight(.semibold))
                    Text(rangeText(rank: rank))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Spacer(minLength: 0)
                    if level.id == selectedLevelId, measuredSeconds != nil {
                        Image(systemName: "checkmark")
                            .font(.footnote.weight(.bold))
                            .foregroundStyle(EvaluationDesign.success)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            if measuredSeconds == nil, !isRunning {
                Text("Pulsa Empezar cuando salga el alumno.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func rangeText(rank: Int) -> String {
        RubricTimingFormat.rangeText(rank: rank, timing: timing)
    }

    private func displayedSeconds(at date: Date) -> Double {
        if let startedAt { return baseSeconds + date.timeIntervalSince(startedAt) + penaltySeconds }
        return measuredSeconds ?? 0
    }

    private func start(repeating: Bool) {
        baseSeconds = 0
        isRepeating = repeating
        penaltyCount = 0
        startedAt = Date()
    }

    private func resume(from seconds: Double) {
        baseSeconds = seconds
        isRepeating = false
        penaltyCount = 0
        startedAt = Date()
    }

    private func addPenalty() {
        penaltyCount += 1
        AppleInteractionFeedback.play(.warning)
        if !isRunning, let measuredSeconds {
            let updated = ((measuredSeconds + Self.penaltyStepSeconds) * 10).rounded() / 10
            record(updated)
        } else {
            AccessibilityNotification.Announcement("Penalización añadida: más \(Int(penaltySeconds)) segundos").post()
        }
    }

    private func undoPenalty() {
        if isRunning {
            guard penaltyCount > 0 else { return }
            penaltyCount -= 1
            AppleInteractionFeedback.play(.selection)
            AccessibilityNotification.Announcement("Penalización retirada").post()
        } else if let measuredSeconds, measuredSeconds >= Self.penaltyStepSeconds {
            penaltyCount = max(0, penaltyCount - 1)
            AppleInteractionFeedback.play(.selection)
            let updated = max(0, ((measuredSeconds - Self.penaltyStepSeconds) * 10).rounded() / 10)
            record(updated)
        }
    }

    private func stop(autoPause: Bool = false) {
        guard let startedAt else { return }
        let seconds = ((baseSeconds + Date().timeIntervalSince(startedAt) + penaltySeconds) * 10).rounded() / 10
        let shouldConfirmReplace = isRepeating && measuredSeconds != nil && measuredSeconds != seconds
        self.startedAt = nil
        baseSeconds = 0
        isRepeating = false
        if shouldConfirmReplace {
            if !autoPause {
                pendingSeconds = seconds
            }
        } else {
            record(seconds)
        }
    }

    private func record(_ seconds: Double) {
        pendingSeconds = nil
        lastRecordedSeconds = seconds
        onMeasure(seconds)
        AccessibilityNotification.Announcement("\(Self.format(seconds))").post()
    }

    static func mates(_ count: Int) -> String {
        count == 1 ? "1 compañero" : "\(count) compañeros"
    }

    static func number(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...1)).locale(Locale(identifier: "es_ES")))
    }

    static func format(_ seconds: Double, compact: Bool = true) -> String {
        if compact { return "\(number(seconds)) s" }
        let tenths = Int((seconds * 10).rounded(.down))
        return String(format: "%02d:%02d,%d", tenths / 600, (tenths / 10) % 60, tenths % 10)
    }
}
