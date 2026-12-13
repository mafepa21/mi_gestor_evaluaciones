import SwiftUI

/// Secciones de configuración de «Pilota Valenciana · Homes bons».
/// Compartidas por `SdaNewTournamentSheet`, `SdaNewRegistrationTournamentSheet` y `SdaTournamentEditConfigSheet`.
struct SdaPilotaPlanSections: View {
    private let fixedTeamCount: Int?
    private let editableTeamCount: Binding<Int>?

    @Binding var venueCount: Int
    @Binding var matchMinutes: Int
    @Binding var transitionMinutes: Int
    @Binding var config: PilotaTournamentConfig

    @State private var showRoleOptions = false
    @State private var showScoringOptions = false
    @State private var showFinalPhaseOptions = false
    @State private var showCourtNames = false

    init(
        fixedTeamCount: Int,
        venueCount: Binding<Int>,
        matchMinutes: Binding<Int>,
        transitionMinutes: Binding<Int>,
        config: Binding<PilotaTournamentConfig>
    ) {
        self.fixedTeamCount = fixedTeamCount
        self.editableTeamCount = nil
        self._venueCount = venueCount
        self._matchMinutes = matchMinutes
        self._transitionMinutes = transitionMinutes
        self._config = config
    }

    init(
        editableTeamCount: Binding<Int>,
        venueCount: Binding<Int>,
        matchMinutes: Binding<Int>,
        transitionMinutes: Binding<Int>,
        config: Binding<PilotaTournamentConfig>
    ) {
        self.fixedTeamCount = nil
        self.editableTeamCount = editableTeamCount
        self._venueCount = venueCount
        self._matchMinutes = matchMinutes
        self._transitionMinutes = transitionMinutes
        self._config = config
    }

    private var teamCount: Int {
        fixedTeamCount ?? editableTeamCount?.wrappedValue ?? 15
    }

    private var activeTeamCount: Int {
        max(0, teamCount - config.absentTeamNames.count)
    }

    private var input: PilotaPlanInput {
        PilotaPlanInput(
            teamCount: activeTeamCount,
            venueCount: venueCount,
            matchMinutes: matchMinutes,
            transitionMinutes: transitionMinutes,
            config: config
        )
    }

    private var calculation: PilotaPlanCalculation? {
        PilotaPlanner.calculate(input)
    }

    private var suggestions: [PilotaSuggestion] {
        PilotaPlanner.suggestions(for: input)
    }

    private var isByTotalTime: Bool {
        if case .byTotalTime = config.schedulingMode { return true }
        return false
    }

    private var leagueRoundsBinding: Binding<Int> {
        Binding(
            get: {
                if case .byRounds(let rounds) = config.schedulingMode { return rounds }
                return calculation?.leagueRounds ?? 6
            },
            set: { newValue in
                config.schedulingMode = .byRounds(max(1, min(30, newValue)))
            }
        )
    }

    private var totalMinutesBinding: Binding<Int> {
        Binding(
            get: {
                if case .byTotalTime(let minutes) = config.schedulingMode { return minutes }
                return max(20, calculation?.neededMinutes ?? 60)
            },
            set: { newValue in
                config.schedulingMode = .byTotalTime(max(10, min(480, newValue)))
            }
        )
    }

    var body: some View {
        liveSummarySection
        basicSetupSection
        rolesSection
        scoringSection
        finalPhaseSection
        courtNamesSection
    }

    // MARK: - Resumen en vivo

    private var liveSummarySection: some View {
        Section {
            if let calc = calculation {
                VStack(alignment: .leading, spacing: 12) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) {
                            metricPill(title: "Juegan", value: "\(calc.playingPerRound)", tint: EvaluationDesign.accent)
                            metricPill(title: config.cleanRoleLabel, value: "\(calc.officialsPerRound)", tint: .orange)
                            metricPill(title: "Descansan", value: "\(calc.restingPerRound)", tint: .secondary)
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 12) {
                                metricPill(title: "Juegan", value: "\(calc.playingPerRound)", tint: EvaluationDesign.accent)
                                metricPill(title: config.cleanRoleLabel, value: "\(calc.officialsPerRound)", tint: .orange)
                            }
                            metricPill(title: "Descansan", value: "\(calc.restingPerRound)", tint: .secondary)
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(summaryHeadline(calc))
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                        Text(summaryDetail(calc))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)

                if !calc.fits {
                    LearningSituationInlineNotice(
                        kind: .warning,
                        message: "No cabe en el tiempo elegido: harían falta al menos \(PlacementPlanner.durationText(calc.neededMinutes))."
                    )
                    ForEach(suggestions) { suggestion in
                        Button {
                            applySuggestion(suggestion.change)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(suggestion.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(EvaluationDesign.accent)
                                Text(suggestion.detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else {
                let minTeams = PilotaPlanner.minimumTeams(requireOfficialPerCourt: config.requireOfficialPerCourt)
                LearningSituationInlineNotice(
                    kind: .info,
                    message: "Necesitas al menos \(minTeams) equipos activos para repartir pistas y \(config.cleanRoleLabel)."
                )
            }
        } header: {
            Text("Reparto por ronda")
        }
    }

    private func metricPill(title: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.title3.weight(.bold).monospacedDigit())
                .foregroundStyle(tint)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
    }

    private func summaryHeadline(_ calc: PilotaPlanCalculation) -> String {
        let courtsText = sdaPlural(calc.activeCourts, "pista activa", "pistas activas")
        let roundsText = sdaPlural(calc.totalRounds, "ronda", "rondas")
        return "\(courtsText) · \(roundsText) · \(PlacementPlanner.durationText(calc.neededMinutes))"
    }

    private func summaryDetail(_ calc: PilotaPlanCalculation) -> String {
        let playedText = calc.matchesPerTeam.lowerBound == calc.matchesPerTeam.upperBound
            ? "\(calc.matchesPerTeam.lowerBound) partidos"
            : "\(calc.matchesPerTeam.lowerBound)–\(calc.matchesPerTeam.upperBound) partidos"
        let offText = calc.officialTurnsPerTeam.lowerBound == calc.officialTurnsPerTeam.upperBound
            ? "\(calc.officialTurnsPerTeam.lowerBound) de \(config.cleanRoleLabel)"
            : "\(calc.officialTurnsPerTeam.lowerBound)–\(calc.officialTurnsPerTeam.upperBound) de \(config.cleanRoleLabel)"
        return "Cada equipo juega \(playedText) y hace \(offText) (1 ciclo completo = \(calc.cycleLength) rondas)."
    }

    private func applySuggestion(_ change: PilotaPlanChange) {
        switch change {
        case .totalMinutes(let value): config.schedulingMode = .byTotalTime(value)
        case .matchMinutes(let value): matchMinutes = value
        case .venueCount(let value): venueCount = value
        case .leagueRounds(let value): config.schedulingMode = .byRounds(value)
        case .finalPhase(let value): config.finalPhase = value
        }
    }

    // MARK: - Pistas y duración

    private var basicSetupSection: some View {
        Section("Pistas y duración") {
            if let editableTeamCount {
                SdaStepperRow(title: "Equipos previstos", value: editableTeamCount, range: 3...36, unit: "equipos")
            }

            SdaStepperRow(title: "Pistas disponibles", value: $venueCount, range: 1...12, unit: "pistas")

            Picker("Planificación", selection: Binding(
                get: { isByTotalTime ? 1 : 0 },
                set: { newValue in
                    if newValue == 0 {
                        config.schedulingMode = .byRounds(calculation?.leagueRounds ?? 6)
                    } else {
                        config.schedulingMode = .byTotalTime(max(30, calculation?.neededMinutes ?? 60))
                    }
                }
            )) {
                Text("Por rondas").tag(0)
                Text("Por tiempo total").tag(1)
            }
            .pickerStyle(.segmented)

            if isByTotalTime {
                SdaStepperRow(
                    title: "Tiempo total (min)",
                    value: totalMinutesBinding,
                    range: 15...360,
                    unit: "minutos",
                    step: 5
                )
            } else {
                SdaStepperRow(title: "Rondas de liguilla", value: leagueRoundsBinding, range: 1...24, unit: "rondas")
                if let calc = calculation, calc.cycleLength >= 2 {
                    HStack(spacing: 8) {
                        Text("Ciclos rápidos:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ForEach([1, 2, 3], id: \.self) { cycles in
                            let rounds = calc.cycleLength * cycles
                            if rounds <= 24 {
                                Button("\(cycles)× (\(rounds)R)") {
                                    config.schedulingMode = .byRounds(rounds)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    }
                }
            }

            SdaStepperRow(title: "Minutos por partido", value: $matchMinutes, range: 1...90, unit: "minutos")
            SdaStepperRow(title: "Cambio entre rondas", value: $transitionMinutes, range: 0...15, unit: "minutos")
        }
    }

    // MARK: - Roles (Home bo)

    private var rolesSection: some View {
        Section {
            DisclosureGroup(isExpanded: $showRoleOptions) {
                TextField("Nombre del rol arbitral", text: $config.officialRoleLabel)
                    .frame(minHeight: 44)

                Toggle("Exigir 1 \(config.cleanRoleLabel) por pista activa", isOn: $config.requireOfficialPerCourt)
                Toggle("Evitar hacer de \(config.cleanRoleLabel) 2 rondas seguidas", isOn: $config.avoidConsecutiveOfficial)
                Toggle("Rotar pistas entre rondas", isOn: $config.rotateCourts)

                Picker("Emparejamiento", selection: $config.pairingStrategy) {
                    ForEach(PilotaPairingStrategy.allCases) { strategy in
                        Text(strategy.title).tag(strategy)
                    }
                }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Roles y rotación (\(config.cleanRoleLabel))")
                        .font(.body.weight(.medium))
                    Text(config.requireOfficialPerCourt ? "1 por pista · sin repetir turno seguido" : "Pistas al máximo · sobrantes arbitran")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Puntuación y clasificación

    private var scoringSection: some View {
        Section {
            DisclosureGroup(isExpanded: $showScoringOptions) {
                Picker("Sistema de tanteo", selection: Binding(
                    get: { config.scoringMode.isPilotaJocs ? 1 : 0 },
                    set: { newValue in
                        if newValue == 1 {
                            config.scoringMode = .pilotaJocs(pointsPerJoc: 5, targetScore: 25, trackQuinzes: true)
                        } else {
                            config.scoringMode = .simplePoints(step: 1, targetScore: nil)
                        }
                    }
                )) {
                    Text("Puntos simples").tag(0)
                    Text("Pilota (jocs / tantos)").tag(1)
                }
                .pickerStyle(.segmented)

                if case .pilotaJocs(let pointsPerJoc, let target, let trackQuinzes) = config.scoringMode {
                    Picker("Valor de cada joc", selection: Binding(
                        get: { pointsPerJoc },
                        set: { config.scoringMode = .pilotaJocs(pointsPerJoc: $0, targetScore: target, trackQuinzes: trackQuinzes) }
                    )) {
                        Text("+5 tantos (tradicional)").tag(5)
                        Text("+1 joc").tag(1)
                    }

                    Toggle("Contador de quinzes (Net · 15 · 30 · Val)", isOn: Binding(
                        get: { trackQuinzes },
                        set: { config.scoringMode = .pilotaJocs(pointsPerJoc: pointsPerJoc, targetScore: target, trackQuinzes: $0) }
                    ))

                    SdaStepperRow(
                        title: "Tope de partido (0 = por tiempo)",
                        value: Binding(
                            get: { target ?? 0 },
                            set: { config.scoringMode = .pilotaJocs(pointsPerJoc: pointsPerJoc, targetScore: $0 > 0 ? $0 : nil, trackQuinzes: trackQuinzes) }
                        ),
                        range: 0...100,
                        step: pointsPerJoc
                    )
                } else if case .simplePoints(let step, let target) = config.scoringMode {
                    SdaStepperRow(
                        title: "Incremento por toque",
                        value: Binding(
                            get: { step },
                            set: { config.scoringMode = .simplePoints(step: $0, targetScore: target) }
                        ),
                        range: 1...10
                    )
                    SdaStepperRow(
                        title: "Tope de puntos (0 = por tiempo)",
                        value: Binding(
                            get: { target ?? 0 },
                            set: { config.scoringMode = .simplePoints(step: step, targetScore: $0 > 0 ? $0 : nil) }
                        ),
                        range: 0...100
                    )
                }

                Toggle("Permitir empates en liguilla", isOn: $config.allowDraws)
                SdaStepperRow(title: "Puntos por victoria", value: $config.pointsWin, range: 1...10, unit: "pts")
                if config.allowDraws {
                    SdaStepperRow(title: "Puntos por empate", value: $config.pointsDraw, range: 0...5, unit: "pts")
                }
                SdaStepperRow(title: "Puntos por derrota", value: $config.pointsLoss, range: 0...3, unit: "pts")
                SdaStepperRow(
                    title: "Bonus por turno de \(config.cleanRoleLabel)",
                    value: $config.officiatingBonusPoints,
                    range: 0...3,
                    unit: "pts"
                )
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Puntuación y reglas")
                        .font(.body.weight(.medium))
                    Text(scoringSummaryText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var scoringSummaryText: String {
        switch config.scoringMode {
        case .simplePoints(let step, let target):
            let targetText = target.map { " · a \($0) pts" } ?? " · por tiempo"
            return "Puntos simples (+\(step))\(targetText)"
        case .pilotaJocs(let pointsPerJoc, let target, let trackQuinzes):
            let jocText = pointsPerJoc == 5 ? "Tantos (+5)" : "Jocs (+1)"
            let targetText = target.map { " a \($0)" } ?? " por tiempo"
            let qText = trackQuinzes ? " · con quinzes" : ""
            return "\(jocText)\(targetText)\(qText)"
        }
    }

    // MARK: - Fase final opcional

    private var finalPhaseSection: some View {
        Section {
            DisclosureGroup(isExpanded: $showFinalPhaseOptions) {
                Picker("Al acabar la liguilla", selection: Binding(
                    get: { finalPhaseKind },
                    set: { newKind in
                        switch newKind {
                        case 0: config.finalPhase = .none
                        case 1: config.finalPhase = .topPlayoff(qualifiers: PilotaPlanner.clampedPlayoffQualifiers(4, teamCount: max(activeTeamCount, 2)))
                        default: config.finalPhase = .placementBracket(maxRounds: 2)
                        }
                    }
                )) {
                    Text("Solo clasificación").tag(0)
                    Text("Playoff mejores").tag(1)
                    Text("Cuadro de puestos").tag(2)
                }
                .pickerStyle(.segmented)

                if case .topPlayoff(let qualifiers) = config.finalPhase {
                    let options = [2, 4, 8].filter { $0 <= max(activeTeamCount, 2) }
                    if !options.isEmpty {
                        Picker("Equipos clasificados", selection: Binding(
                            get: { PilotaPlanner.clampedPlayoffQualifiers(qualifiers, teamCount: max(activeTeamCount, 2)) },
                            set: { config.finalPhase = .topPlayoff(qualifiers: $0) }
                        )) {
                            ForEach(options, id: \.self) { count in
                                Text("Top \(count)").tag(count)
                            }
                        }
                    }
                    Text("Los equipos que no jueguen en cada tanda de fase final actúan automáticamente de \(config.cleanRoleLabel).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if case .placementBracket(let maxRounds) = config.finalPhase {
                    Picker("Rondas del cuadro", selection: Binding(
                        get: { maxRounds ?? 0 },
                        set: { config.finalPhase = .placementBracket(maxRounds: $0 == 0 ? nil : $0) }
                    )) {
                        Text("Todas").tag(0)
                        Text("1 ronda").tag(1)
                        Text("2 rondas").tag(2)
                        Text("3 rondas").tag(3)
                    }
                }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Fase final opcional")
                        .font(.body.weight(.medium))
                    Text(finalPhaseSummaryText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var finalPhaseKind: Int {
        switch config.finalPhase {
        case .none: return 0
        case .topPlayoff: return 1
        case .placementBracket: return 2
        }
    }

    private var finalPhaseSummaryText: String {
        switch config.finalPhase {
        case .none: return "Sin fase final (decide la clasificación)"
        case .topPlayoff(let q): return "Playoff Top \(q) con \(config.cleanRoleLabel)"
        case .placementBracket(let r): return r.map { "Cuadro de puestos (\($0) rondas)" } ?? "Cuadro completo de puestos"
        }
    }

    // MARK: - Nombres de pistas

    private var courtNamesSection: some View {
        Section {
            DisclosureGroup(isExpanded: $showCourtNames) {
                ForEach(1...max(1, venueCount), id: \.self) { court in
                    TextField(
                        "Pista \(court) (p. ej. Trinquet \(court))",
                        text: Binding(
                            get: { config.courtNames[court] ?? "" },
                            set: { value in
                                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                                if trimmed.isEmpty {
                                    config.courtNames.removeValue(forKey: court)
                                } else {
                                    config.courtNames[court] = value
                                }
                            }
                        )
                    )
                    .frame(minHeight: 40)
                }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Nombres de pistas")
                        .font(.body.weight(.medium))
                    Text(config.courtNames.isEmpty ? "Pista 1…\(venueCount)" : "\(config.courtNames.count) personalizadas")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}
