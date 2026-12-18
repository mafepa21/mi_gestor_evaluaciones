import SwiftUI
import MiGestorKit

/// Formato y lectura de tiempos para cortes de cronómetro de rúbrica.
/// Acepta tanto `m:ss` (p. ej. `7:30`, `10:30,5`) como segundos sueltos (`450`, `12,5`).
enum RubricTimingFormat {
    static func parse(_ raw: String) -> Double? {
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: " s", with: "")
            .replacingOccurrences(of: "s", with: "")
            .replacingOccurrences(of: ",", with: ".")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        if cleaned.contains(":") {
            let parts = cleaned.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2,
                  let minutes = Int(parts[0]), minutes >= 0,
                  let seconds = Double(parts[1]), seconds >= 0, seconds < 60 else {
                return nil
            }
            return ((Double(minutes) * 60 + seconds) * 10).rounded() / 10
        }
        guard let seconds = Double(cleaned), seconds >= 0 else { return nil }
        return (seconds * 10).rounded() / 10
    }

    /// Texto editable en campos de corte: `7:30` si es ≥ 60 s, `12` si es < 60 s.
    static func inputText(_ seconds: Double) -> String {
        let rounded = max(0, (seconds * 10).rounded() / 10)
        if rounded >= 60 {
            let totalTenths = Int((rounded * 10).rounded())
            let mins = totalTenths / 600
            let secs = (totalTenths / 10) % 60
            let tenths = totalTenths % 10
            return tenths == 0
                ? String(format: "%d:%02d", mins, secs)
                : String(format: "%d:%02d,%d", mins, secs, tenths)
        }
        return rounded.formatted(.number.precision(.fractionLength(0...1)).locale(Locale(identifier: "es_ES")))
    }

    /// Texto legible en etiquetas y vista previa: `7:30` si es ≥ 60 s, `12 s` si es < 60 s.
    static func display(_ seconds: Double) -> String {
        let text = inputText(seconds)
        return seconds >= 60 ? text : "\(text) s"
    }

    /// Rango en lenguaje llano para un nivel ordenado de menos (0) a más puntos.
    static func rangeText(rank: Int, timing: RubricTiming) -> String {
        let cuts = timing.cuts.map { $0.doubleValue }
        let index = timing.lowerIsBetter ? cuts.count - rank : rank
        let low = index > 0 ? cuts[index - 1] : nil
        let high = index < cuts.count ? cuts[index] : nil
        switch (low, high) {
        case let (nil, high?): return "menos de \(display(high))"
        case let (low?, nil): return "\(display(low)) o más"
        case let (low?, high?): return "de \(display(low)) a \(display(high))"
        default: return ""
        }
    }

    /// Paso recomendado para los botones + / − según la escala de los cortes.
    static func step(for cuts: [Double]) -> Double {
        let maxCut = cuts.max() ?? 0
        if maxCut >= 120 { return 15 }
        if maxCut >= 30 { return 5 }
        return 1
    }
}

/// Botón del editor de rúbricas para dar a un criterio dibujos por nivel
/// y/o cronómetro. Abre un popover con el selector de dibujos y los cortes.
struct RubricCriterionPresentationButton: View {
    let visualKey: String?
    let timingConfig: String?
    let levelCount: Int
    let onChange: (_ visualKey: String?, _ timingConfig: String?) -> Void

    @State private var isEditing = false

    private var summary: String {
        var parts: [String] = []
        if RubricVisuals.isKnown(visualKey) { parts.append("Dibujos") }
        if timingConfig != nil { parts.append("Cronómetro") }
        return parts.isEmpty ? "Dibujos o cronómetro" : parts.joined(separator: " · ")
    }

    var body: some View {
        Button {
            isEditing = true
        } label: {
            Label(summary, systemImage: timingConfig != nil ? "stopwatch" : "photo.on.rectangle")
                .font(.caption.weight(.semibold))
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .popover(isPresented: $isEditing) {
            RubricCriterionPresentationEditor(
                visualKey: visualKey,
                timingConfig: timingConfig,
                levelCount: levelCount,
                onChange: onChange
            )
            .frame(minWidth: 320, idealWidth: 360)
            .presentationCompactAdaptation(.sheet)
        }
    }
}

private struct RubricCriterionPresentationEditor: View {
    let levelCount: Int
    let onChange: (_ visualKey: String?, _ timingConfig: String?) -> Void

    @State private var visualKey: String
    @State private var usesTimer: Bool
    @State private var lowerIsBetter: Bool
    @State private var progressive: Bool
    @State private var cutTexts: [String]
    /// Los cortes guardados eran para otro número de niveles: hay que revisarlos y guardar.
    private let storedCutsMismatch: Bool

    init(visualKey: String?, timingConfig: String?, levelCount: Int, onChange: @escaping (String?, String?) -> Void) {
        self.levelCount = levelCount
        self.onChange = onChange
        let timing = RubricTiming.companion.parse(raw: timingConfig)
        let cutCount = max(levelCount - 1, 1)
        let cuts = timing?.cuts.map { RubricTimingFormat.inputText($0.doubleValue) } ?? []
        _visualKey = State(initialValue: RubricVisuals.isKnown(visualKey) ? visualKey ?? "" : "")
        _usesTimer = State(initialValue: timing != nil)
        _lowerIsBetter = State(initialValue: timing?.lowerIsBetter ?? true)
        _progressive = State(initialValue: timing?.progressive ?? false)
        _cutTexts = State(initialValue: Array((cuts + Array(repeating: "", count: cutCount)).prefix(cutCount)))
        storedCutsMismatch = timing != nil && cuts.count != cutCount
    }

    /// Cortes válidos (números y de menor a mayor) en el formato de `RubricTiming`.
    private var timingConfig: String? {
        guard usesTimer else { return nil }
        let values = cutTexts.compactMap { RubricTimingFormat.parse($0) }
        guard values.count == cutTexts.count, !values.isEmpty, zip(values, values.dropFirst()).allSatisfy({ $0 < $1 }) else { return nil }
        return RubricTiming(
            lowerIsBetter: lowerIsBetter,
            cuts: values.map { KotlinDouble(value: $0) },
            progressive: progressive
        ).serialize()
    }

    private var cutsAreInvalid: Bool { usesTimer && timingConfig == nil }

    var body: some View {
        Form {
            Section("Dibujos por nivel") {
                Picker("Dibujos", selection: $visualKey) {
                    Text("Sin dibujos").tag("")
                    ForEach(RubricVisuals.options) { option in
                        Text(option.title).tag(option.key)
                    }
                }
                if let option = RubricVisuals.option(for: visualKey) {
                    Text(option.summary)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if !visualKey.isEmpty, levelCount != 4 {
                    Label("Los dibujos son para 4 niveles. Esta rúbrica tiene \(levelCount).", systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }

            Section {
                Toggle("Cronómetro", isOn: $usesTimer)
                if usesTimer {
                    Picker("Mejor", selection: $lowerIsBetter) {
                        Text("Menos tiempo").tag(true)
                        Text("Más tiempo").tag(false)
                    }
                    .pickerStyle(.segmented)
                    Toggle("Escala progresiva", isOn: $progressive)
                    ForEach(cutTexts.indices, id: \.self) { index in
                        LabeledContent("Corte \(index + 1)") {
                            TextField("7:30 o 12", text: $cutTexts[index])
                                .multilineTextAlignment(.trailing)
                                .monospacedDigit()
                                #if os(iOS)
                                .keyboardType(.numbersAndPunctuation)
                                #endif
                        }
                    }
                }
            } header: {
                Text("Tiempo")
            } footer: {
                if storedCutsMismatch {
                    Text("Los cortes guardados eran para otro número de niveles. Revísalos: hacen falta \(cutTexts.count).")
                        .foregroundStyle(.orange)
                } else if cutsAreInvalid {
                    Text("Escribe los cortes de menor a mayor, en m:ss (7:30) o segundos (450).")
                        .foregroundStyle(.orange)
                } else if usesTimer {
                    Text(
                        progressive
                            ? "Interpola la nota de forma lineal entre el primer y el último corte (sin saltos bruscos)."
                            : "Acepta m:ss (7:30) o segundos (450). Al parar el cronómetro, la app pone el nivel."
                    )
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: visualKey) { save() }
        .onChange(of: usesTimer) { save() }
        .onChange(of: lowerIsBetter) { save() }
        .onChange(of: progressive) { save() }
        .onChange(of: cutTexts) { save() }
    }

    private func save() {
        if cutsAreInvalid { return }
        onChange(visualKey.isEmpty ? nil : visualKey, timingConfig)
    }
}

/// Editor rápido de cortes de tiempo desde la propia evaluación de la rúbrica.
/// Permite ajustar cada corte en `m:ss` o segundos con vista previa en vivo por nivel.
struct RubricTimingCutsEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    let criterionTitle: String
    /// Niveles ordenados de menos (0) a más puntos.
    let levels: [RubricLevel]
    let currentMeasuredSeconds: Double?
    let onSave: (String) async -> Bool

    @State private var lowerIsBetter: Bool
    @State private var progressive: Bool
    @State private var cutTexts: [String]
    @State private var isSaving = false
    @State private var saveError = false

    init(
        criterionTitle: String,
        timing: RubricTiming,
        levels: [RubricLevel],
        currentMeasuredSeconds: Double?,
        onSave: @escaping (String) async -> Bool
    ) {
        self.criterionTitle = criterionTitle
        self.levels = levels
        self.currentMeasuredSeconds = currentMeasuredSeconds
        self.onSave = onSave
        let cutCount = max(levels.count - 1, 1)
        let existing = timing.cuts.map { RubricTimingFormat.inputText($0.doubleValue) }
        _lowerIsBetter = State(initialValue: timing.lowerIsBetter)
        _progressive = State(initialValue: timing.progressive)
        _cutTexts = State(initialValue: Array((existing + Array(repeating: "", count: cutCount)).prefix(cutCount)))
    }

    private var parsedValues: [Double] {
        cutTexts.compactMap { RubricTimingFormat.parse($0) }
    }

    private var previewTiming: RubricTiming? {
        guard parsedValues.count == cutTexts.count,
              !parsedValues.isEmpty,
              zip(parsedValues, parsedValues.dropFirst()).allSatisfy({ $0 < $1 }) else {
            return nil
        }
        return RubricTiming(
            lowerIsBetter: lowerIsBetter,
            cuts: parsedValues.map { KotlinDouble(value: $0) },
            progressive: progressive
        )
    }

    private var stepSeconds: Double {
        RubricTimingFormat.step(for: parsedValues)
    }

    private var stepLabel: String {
        stepSeconds == floor(stepSeconds) ? "\(Int(stepSeconds)) s" : "\(RubricTimingFormat.inputText(stepSeconds)) s"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Mejor nota", selection: $lowerIsBetter) {
                        Text("Menos tiempo").tag(true)
                        Text("Más tiempo").tag(false)
                    }
                    .pickerStyle(.segmented)
                    Toggle("Escala progresiva", isOn: $progressive)
                } header: {
                    Text(criterionTitle)
                }

                Section {
                    ForEach(cutTexts.indices, id: \.self) { index in
                        HStack(spacing: 8) {
                            Text("Corte \(index + 1)")
                                .font(.subheadline.weight(.medium))
                            Spacer(minLength: 8)
                            Button {
                                nudge(index: index, delta: -stepSeconds)
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Restar \(stepLabel) al corte \(index + 1)")

                            TextField("7:30", text: $cutTexts[index])
                                .multilineTextAlignment(.center)
                                .monospacedDigit()
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 88)
                                #if os(iOS)
                                .keyboardType(.numbersAndPunctuation)
                                #endif

                            Button {
                                nudge(index: index, delta: stepSeconds)
                            } label: {
                                Image(systemName: "plus.circle")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Sumar \(stepLabel) al corte \(index + 1)")
                        }
                    }
                } header: {
                    Text("Tiempos de corte (m:ss o s)")
                } footer: {
                    if previewTiming == nil {
                        Text("Escribe todos los cortes de menor a mayor (por ejemplo 7:30, 10:30 y 13:00).")
                            .foregroundStyle(.orange)
                    } else {
                        Text("Los botones − / + ajustan en pasos de \(stepLabel). También puedes escribir directamente.")
                    }
                }

                if let previewTiming {
                    Section {
                        let matchedRank = currentMeasuredSeconds.map { Int(previewTiming.rankFor(value: $0)) }
                        ForEach(Array(levels.enumerated().reversed()), id: \.element.id) { rank, level in
                            HStack(spacing: 8) {
                                Text(RubricsStyle.cleanLevelTitle(level.name))
                                    .font(.subheadline.weight(.semibold))
                                Spacer(minLength: 8)
                                Text(RubricTimingFormat.rangeText(rank: rank, timing: previewTiming))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                                if matchedRank == rank {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(EvaluationDesign.success)
                                        .accessibilityLabel("Nivel actual con estos cortes")
                                }
                            }
                        }
                    } header: {
                        Text("Así quedan los niveles")
                    } footer: {
                        if previewTiming.progressive {
                            progressiveFooter(for: previewTiming)
                        }
                    }
                }

                if saveError {
                    Section {
                        Label("No se pudieron guardar los tiempos. Inténtalo de nuevo.", systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Ajustar tiempos")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "Guardando…" : "Guardar") {
                        guard let config = previewTiming?.serialize() else { return }
                        save(config)
                    }
                    .disabled(previewTiming == nil || isSaving)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 380, idealWidth: 420, minHeight: 420)
        #endif
    }

    private func progressiveFooter(for timing: RubricTiming) -> some View {
        let cuts = timing.cuts.map { $0.doubleValue }
        let first = cuts.first.map { RubricTimingFormat.display($0) } ?? ""
        let last = cuts.last.map { RubricTimingFormat.display($0) } ?? ""
        let base = timing.lowerIsBetter
            ? "Nota proporcional entre \(first) (máxima) y \(last) (mínima). Al guardar se recalculan los alumnos ya cronometrados."
            : "Nota proporcional entre \(first) (mínima) y \(last) (máxima). Al guardar se recalculan los alumnos ya cronometrados."
        if let current = currentMeasuredSeconds,
           let fraction = timing.scoreFractionFor(value: current, levels: levels)?.doubleValue {
            let timeText = RubricTimingFormat.display(current)
            let scoreText = (fraction * 10.0).formatted(.number.precision(.fractionLength(2)).locale(Locale(identifier: "es_ES")))
            return Text("Con \(timeText) → \(scoreText) / 10. \(base)")
        }
        return Text(base)
    }

    private func nudge(index: Int, delta: Double) {
        let current = RubricTimingFormat.parse(cutTexts[index]) ?? 0
        let updated = max(0, ((current + delta) * 10).rounded() / 10)
        cutTexts[index] = RubricTimingFormat.inputText(updated)
    }

    private func save(_ config: String) {
        saveError = false
        isSaving = true
        Task { @MainActor in
            let ok = await onSave(config)
            isSaving = false
            if ok {
                AppleInteractionFeedback.play(.success)
                dismiss()
            } else {
                AppleInteractionFeedback.play(.warning)
                saveError = true
            }
        }
    }
}
