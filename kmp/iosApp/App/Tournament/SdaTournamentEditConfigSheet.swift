import SwiftUI

/// Hoja de edición posterior a la creación del torneo.
/// Permite modificar parámetros Y cambiar el tipo/formato de torneo en cualquier momento:
/// - Cambios no estructurales (nombre, tiempos, puntuación, nombres de pista, etiqueta «Home bo»)
///   se aplican al instante sin tocar el calendario ni los resultados.
/// - Cambios estructurales en Pilota (o al pasar de Liga/Rotaciones a Pilota) conservan intactas
///   las rondas ya jugadas y recalculan únicamente las rondas pendientes.
/// - Otros cambios de formato con resultados existentes piden confirmación antes de regenerar.
struct SdaTournamentEditConfigSheet: View {
    @ObservedObject var store: SdaTournamentStore
    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var format: TournamentFormat
    @State private var venueCount: Int
    @State private var matchMinutes: Int
    @State private var transitionMinutes: Int
    @State private var requestedGroupCount: Int
    @State private var requestedQualified: Int
    @State private var totalMinutes: Int
    @State private var placementRounds: Int?
    @State private var pilotaConfig: PilotaTournamentConfig
    @State private var showAbsences = false
    @State private var isConfirmingFullReset = false
    @State private var isConfirmingFormatReset = false
    @State private var errorMessage: String?

    init(store: SdaTournamentStore) {
        self.store = store
        let plan = store.plan
        _name = State(initialValue: plan.name)
        _format = State(initialValue: plan.format)
        _venueCount = State(initialValue: plan.venueCount)
        _matchMinutes = State(initialValue: plan.matchDurationMinutes)
        _transitionMinutes = State(initialValue: plan.transitionMinutes)
        _requestedGroupCount = State(initialValue: plan.groupCount)
        _requestedQualified = State(initialValue: plan.qualifiedTeamsPerGroup)
        _totalMinutes = State(initialValue: plan.totalTimeMinutes ?? 60)
        _placementRounds = State(initialValue: plan.placementRounds)
        _pilotaConfig = State(initialValue: plan.resolvedPilotaConfig)
    }

    private var plan: TournamentPlan { store.plan }
    private var formatChanged: Bool { format != plan.format }
    private var isPilota: Bool { format == .pilotaRotation }
    private var lockedRounds: Int { PilotaReconfigurator.lockedLeagueRoundCount(in: plan) }

    private var resolvedGroupCount: Int {
        guard plan.teamCount >= 2 else { return 0 }
        return GroupStageConfiguration.option(for: requestedGroupCount, teamCount: plan.teamCount)?.groupCount
            ?? GroupStageConfiguration.defaultGroupCount(for: plan.teamCount)
    }

    private var qualifiedRange: ClosedRange<Int> {
        let minQ = GroupStageConfiguration.minimumQualifiedTeamsPerGroup(groupCount: resolvedGroupCount, teamCount: plan.teamCount)
        let maxQ = GroupStageConfiguration.maximumQualifiedTeamsPerGroup(groupCount: resolvedGroupCount, teamCount: plan.teamCount)
        return minQ...max(minQ, maxQ)
    }

    private var resolvedQualified: Int {
        min(max(requestedQualified, qualifiedRange.lowerBound), qualifiedRange.upperBound)
    }

    private var requiresFormatReset: Bool {
        TournamentFormatSwitcher.requiresReset(plan: plan, to: format, newPilotaConfig: pilotaConfig)
    }

    /// `true` si algún cambio afecta a la estructura del calendario pendiente (sin cambiar de formato).
    private var hasStructuralChanges: Bool {
        if formatChanged { return true }
        guard isPilota else {
            return venueCount != plan.venueCount
                || (format == .groupStageKnockout && (resolvedGroupCount != plan.groupCount || resolvedQualified != plan.qualifiedTeamsPerGroup))
                || (format == .leaguePlacement && (totalMinutes != (plan.totalTimeMinutes ?? 60) || placementRounds != plan.placementRounds))
        }
        let old = plan.resolvedPilotaConfig
        return venueCount != plan.venueCount
            || pilotaConfig.schedulingMode != old.schedulingMode
            || pilotaConfig.requireOfficialPerCourt != old.requireOfficialPerCourt
            || pilotaConfig.avoidConsecutiveOfficial != old.avoidConsecutiveOfficial
            || pilotaConfig.rotateCourts != old.rotateCourts
            || pilotaConfig.pairingStrategy != old.pairingStrategy
            || pilotaConfig.finalPhase != old.finalPhase
            || Set(pilotaConfig.absentTeamNames) != Set(old.absentTeamNames)
            || (isTotalTimeMode && (matchMinutes != plan.matchDurationMinutes || transitionMinutes != plan.transitionMinutes))
    }

    private var isTotalTimeMode: Bool {
        if case .byTotalTime = pilotaConfig.schedulingMode { return true }
        return false
    }

    private var canSave: Bool {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if format == .pilotaRotation {
            let activeCount = plan.teams.filter { !pilotaConfig.absentTeamNames.contains($0.name) }.count
            return PilotaPlanner.calculate(
                PilotaPlanInput(
                    teamCount: activeCount,
                    venueCount: venueCount,
                    matchMinutes: matchMinutes,
                    transitionMinutes: transitionMinutes,
                    config: pilotaConfig
                )
            )?.fits == true
        }
        if format == .leaguePlacement {
            return PlacementPlanner.calculate(
                PlacementPlanInput(
                    teamCount: plan.teamCount,
                    matchMinutes: matchMinutes,
                    transitionMinutes: transitionMinutes,
                    totalMinutes: totalMinutes,
                    venueCount: venueCount,
                    placementRounds: placementRounds
                )
            )?.fits == true
        }
        return venueCount >= 1 && matchMinutes >= 1
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Torneo") {
                    TextField("Nombre del torneo", text: $name)
                        .frame(minHeight: 44)
                }

                formatSection
                impactBannerSection

                if format == .pilotaRotation {
                    SdaPilotaPlanSections(
                        fixedTeamCount: plan.teamCount,
                        venueCount: $venueCount,
                        matchMinutes: $matchMinutes,
                        transitionMinutes: $transitionMinutes,
                        config: $pilotaConfig
                    )
                    teamAvailabilitySection
                } else if format == .leaguePlacement {
                    SdaPlacementPlanSections(
                        fixedTeamCount: plan.teamCount,
                        matchMinutes: $matchMinutes,
                        totalMinutes: $totalMinutes,
                        venueCount: $venueCount,
                        transitionMinutes: $transitionMinutes,
                        placementRounds: $placementRounds
                    )
                } else {
                    if format == .groupStageKnockout, plan.teamCount >= 2 {
                        groupStageSection
                    }
                    Section("Pistas y duración") {
                        SdaStepperRow(title: "Pistas", value: $venueCount, range: 1...12, unit: "pistas")
                        SdaStepperRow(title: "Minutos por partido", value: $matchMinutes, range: 1...90, unit: "minutos")
                        SdaStepperRow(title: "Cambio entre partidos", value: $transitionMinutes, range: 0...15, unit: "minutos")
                    }
                }

                if !plan.savedSchedule.isEmpty {
                    Section {
                        Button(role: .destructive) {
                            isConfirmingFullReset = true
                        } label: {
                            Label("Regenerar calendario completo desde cero", systemImage: "arrow.counterclockwise")
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }
                    } footer: {
                        Text("Borra los resultados actuales y crea un calendario completamente nuevo con estos parámetros.")
                    }
                }

                if let errorMessage {
                    Section {
                        LearningSituationInlineNotice(kind: .error, message: errorMessage)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Configurar torneo")
            .appInlineNavigationBarTitleDisplayMode()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar") {
                        if requiresFormatReset {
                            isConfirmingFormatReset = true
                        } else {
                            save(preservePlayed: true)
                        }
                    }
                    .disabled(!canSave)
                }
            }
            .confirmationDialog(
                "¿Cambiar a «\(format.shortTitle)»?",
                isPresented: $isConfirmingFormatReset,
                titleVisibility: .visible
            ) {
                Button("Cambiar formato y reiniciar resultados", role: .destructive) {
                    save(preservePlayed: false)
                }
                Button("Cancelar", role: .cancel) {}
            } message: {
                Text("Al cambiar a este formato con resultados ya anotados se regenerará el calendario completo y se borrarán los resultados actuales.")
            }
            .confirmationDialog(
                "¿Regenerar todo el calendario?",
                isPresented: $isConfirmingFullReset,
                titleVisibility: .visible
            ) {
                Button("Regenerar y borrar resultados", role: .destructive) {
                    save(preservePlayed: false)
                }
                Button("Cancelar", role: .cancel) {}
            } message: {
                Text("Se perderán los resultados ya anotados y se creará un calendario nuevo desde la ronda 1.")
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 640)
        #else
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        #endif
    }

    // MARK: - Selector de formato

    private var formatSection: some View {
        Section {
            Picker("Tipo de torneo", selection: $format) {
                ForEach(TournamentFormat.allCases) { option in
                    Text(option.shortTitle).tag(option)
                }
            }
            .frame(minHeight: 44)
            .onChange(of: format) { _, newFormat in
                applyFormatDefaults(for: newFormat)
            }
        } header: {
            Text("Formato")
        } footer: {
            Text(format.description)
        }
    }

    private func applyFormatDefaults(for newFormat: TournamentFormat) {
        switch newFormat {
        case .pilotaRotation:
            if plan.format != .pilotaRotation {
                venueCount = PilotaTournamentConfig.defaultVenueCount(for: max(plan.teamCount, 3))
                pilotaConfig = PilotaTournamentConfig.defaultConfig(for: max(plan.teamCount, 3))
            }
        case .leaguePlacement:
            if plan.format != .leaguePlacement, venueCount <= 2 {
                venueCount = min(8, max(2, plan.teamCount / 2))
            }
        case .groupStageKnockout:
            requestedGroupCount = GroupStageConfiguration.defaultGroupCount(for: max(plan.teamCount, 2))
        default:
            break
        }
    }

    private var groupStageSection: some View {
        let options = GroupStageConfiguration.options(for: plan.teamCount)
        return Section("Fase de grupos") {
            if !options.isEmpty {
                Picker("Grupos", selection: Binding(
                    get: { resolvedGroupCount },
                    set: { requestedGroupCount = $0 }
                )) {
                    ForEach(options, id: \.groupCount) { option in
                        Text("\(option.groupCount) grupos").tag(option.groupCount)
                    }
                }
                SdaStepperRow(
                    title: "Clasificados por grupo",
                    value: Binding(
                        get: { resolvedQualified },
                        set: { requestedQualified = $0 }
                    ),
                    range: qualifiedRange
                )
            }
        }
    }

    // MARK: - Aviso de impacto

    @ViewBuilder
    private var impactBannerSection: some View {
        Section {
            if formatChanged {
                if requiresFormatReset {
                    LearningSituationInlineNotice(
                        kind: .warning,
                        message: "Cambiar a «\(format.shortTitle)» generará un calendario nuevo y borrará los resultados actuales."
                    )
                } else if lockedRounds > 0, format == .pilotaRotation {
                    LearningSituationInlineNotice(
                        kind: .info,
                        message: "Se conservan \(sdaPlural(lockedRounds, "ronda ya jugada", "rondas ya jugadas")) y las rondas pendientes pasarán a «Pilota · Homes bons»."
                    )
                } else {
                    LearningSituationInlineNotice(
                        kind: .info,
                        message: "Se cambiará el formato a «\(format.shortTitle)» y se generará el calendario automáticamente."
                    )
                }
            } else if !hasStructuralChanges {
                LearningSituationInlineNotice(
                    kind: .info,
                    message: "Los cambios de nombre, tiempos, puntuación o pistas personalizadas se aplican al instante sin tocar el calendario ni los resultados."
                )
            } else if isPilota, lockedRounds > 0 {
                LearningSituationInlineNotice(
                    kind: .info,
                    message: "Se conservan \(sdaPlural(lockedRounds, "ronda ya jugada", "rondas ya jugadas")) con sus resultados y se recalculan solo las rondas pendientes."
                )
            } else {
                LearningSituationInlineNotice(
                    kind: .info,
                    message: "Se actualizará el calendario con la nueva configuración."
                )
            }
        }
    }

    // MARK: - Disponibilidad de equipos

    private var teamAvailabilitySection: some View {
        Section {
            DisclosureGroup(isExpanded: $showAbsences) {
                ForEach(plan.teams) { team in
                    let isAbsent = pilotaConfig.absentTeamNames.contains(team.name)
                    Toggle(isOn: Binding(
                        get: { !isAbsent },
                        set: { isActive in
                            if isActive {
                                pilotaConfig.absentTeamNames.removeAll { $0 == team.name }
                            } else if !pilotaConfig.absentTeamNames.contains(team.name) {
                                pilotaConfig.absentTeamNames.append(team.name)
                            }
                        }
                    )) {
                        Text(team.name)
                            .foregroundStyle(isAbsent ? .secondary : .primary)
                    }
                }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Disponibilidad de equipos")
                        .font(.body.weight(.medium))
                    Text(
                        pilotaConfig.absentTeamNames.isEmpty
                            ? "Todos los equipos activos (\(plan.teamCount))"
                            : "\(pilotaConfig.absentTeamNames.count) ausente(s) en próximas rondas"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
        } footer: {
            Text("Desactivar un equipo lo excluye de las rondas pendientes sin borrar sus resultados anteriores.")
        }
    }

    // MARK: - Guardado

    private func save(preservePlayed: Bool) {
        errorMessage = nil
        do {
            try store.mutateThrowing { current in
                if formatChanged || !preservePlayed {
                    let input = TournamentFormatSwitchInput(
                        name: name,
                        format: format,
                        venueCount: venueCount,
                        matchDurationMinutes: matchMinutes,
                        transitionMinutes: transitionMinutes,
                        groupCount: resolvedGroupCount,
                        qualifiedTeamsPerGroup: resolvedQualified,
                        totalTimeMinutes: totalMinutes,
                        placementRounds: placementRounds,
                        pilotaConfig: pilotaConfig
                    )
                    try TournamentFormatSwitcher.apply(
                        to: &current,
                        input: input,
                        preservePlayedRounds: preservePlayed
                    )
                } else if current.format == .pilotaRotation {
                    try PilotaReconfigurator.apply(
                        to: &current,
                        name: name,
                        venueCount: venueCount,
                        matchDurationMinutes: matchMinutes,
                        transitionMinutes: transitionMinutes,
                        config: pilotaConfig,
                        regenerateSchedule: hasStructuralChanges || current.savedSchedule.isEmpty,
                        preservePlayedRounds: true
                    )
                } else {
                    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { current.name = trimmed }
                    current.matchDurationMinutes = matchMinutes
                    current.transitionMinutes = transitionMinutes
                    if hasStructuralChanges {
                        current.venueCount = venueCount
                        if current.format == .groupStageKnockout {
                            current.groupCount = resolvedGroupCount
                            current.qualifiedTeamsPerGroup = resolvedQualified
                        } else if current.format == .leaguePlacement {
                            current.totalTimeMinutes = totalMinutes
                            current.placementRounds = placementRounds
                        }
                        if current.savedResults.isEmpty && current.savedKnockoutResults.isEmpty {
                            let rounds = try current.generatedRounds()
                            current.persistSchedule(rounds)
                        }
                    }
                }
            }
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
