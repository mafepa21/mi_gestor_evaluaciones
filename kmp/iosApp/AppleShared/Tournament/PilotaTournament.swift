import Foundation

// Modalidad «Pilota Valenciana · Homes bons»: partidos simultáneos en varias pistas con
// asignación automática y equilibrada del rol de «home bo» (árbitro) en cada pista.
// Pensada para el formato clásico de 15 equipos en 5 pistas (10 juegan + 5 «homes bons»),
// pero generalizada a cualquier número de equipos, pistas, tiempos, puntuación y fase final.
// Valor puro: sin vistas ni base de datos.

// MARK: - Configuración

enum PilotaSchedulingMode: Equatable, Hashable, Codable, Sendable {
    /// Número fijo de rondas de liguilla.
    case byRounds(Int)
    /// Tiempo total disponible en minutos (calcula cuántas rondas caben).
    case byTotalTime(Int)
}

enum PilotaPairingStrategy: String, CaseIterable, Equatable, Hashable, Codable, Identifiable, Sendable {
    /// Evita repetir rivales mientras sea posible.
    case avoidRepeats
    /// Tipo suizo: empareja equipos con clasificación parecida (en rondas nuevas).
    case swissStandings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .avoidRepeats: "Evitar repetir rivales"
        case .swissStandings: "Por nivel (tipo suizo)"
        }
    }

    var subtitle: String {
        switch self {
        case .avoidRepeats: "Prioriza que cada equipo se enfrente a rivales distintos."
        case .swissStandings: "Empareja equipos con puntuación parecida evitando repetir si es posible."
        }
    }
}

enum PilotaScoringMode: Equatable, Hashable, Codable, Sendable {
    /// Puntos simples (0, 1, 2, 3…) con incremento configurable y límite opcional.
    case simplePoints(step: Int, targetScore: Int?)
    /// Puntuación de Pilota Valenciana por jocs / tantos (p. ej. +5 tantos hasta 25, o +1 joc hasta 5),
    /// con contador opcional de quinzes (Net · 15 · 30 · Val · Joc) en el modo directo.
    case pilotaJocs(pointsPerJoc: Int, targetScore: Int?, trackQuinzes: Bool)

    var step: Int {
        switch self {
        case .simplePoints(let step, _): return max(1, step)
        case .pilotaJocs(let pointsPerJoc, _, _): return max(1, pointsPerJoc)
        }
    }

    var targetScore: Int? {
        switch self {
        case .simplePoints(_, let target), .pilotaJocs(_, let target, _):
            return target.flatMap { $0 > 0 ? $0 : nil }
        }
    }

    var tracksQuinzes: Bool {
        if case .pilotaJocs(_, _, let track) = self { return track }
        return false
    }

    var isPilotaJocs: Bool {
        if case .pilotaJocs = self { return true }
        return false
    }
}

enum PilotaTiebreaker: String, CaseIterable, Equatable, Hashable, Codable, Identifiable, Sendable {
    case points
    case winRate
    case pointDifference
    case pointsFor
    case headToHead

    var id: String { rawValue }

    var title: String {
        switch self {
        case .points: "Puntos"
        case .winRate: "% victorias"
        case .pointDifference: "Diferencia de tantos"
        case .pointsFor: "Tantos a favor"
        case .headToHead: "Enfrentamiento directo"
        }
    }
}

enum PilotaFinalPhase: Equatable, Hashable, Codable, Sendable {
    /// Solo liguilla rotativa: la clasificación decide el podio.
    case none
    /// Fase final para los N mejores (2, 4 u 8); el resto puede actuar de «home bo».
    case topPlayoff(qualifiers: Int)
    /// Cuadro de puestos (reutiliza `PlacementBracket`): nadie queda eliminado.
    case placementBracket(maxRounds: Int?)

    var includesBracket: Bool { self != .none }
}

struct PilotaTournamentConfig: Equatable, Hashable, Codable, Sendable {
    static let defaultRoleLabel = "Home bo"

    var schedulingMode: PilotaSchedulingMode = .byRounds(6)
    /// Etiqueta del rol arbitral. Por defecto «Home bo», editable si se reutiliza en otro deporte.
    var officialRoleLabel: String = PilotaTournamentConfig.defaultRoleLabel
    /// Si es `true`, cada pista activa exige 1 «home bo» (3 equipos por pista: 2 juegan + 1 home bo).
    /// Si es `false`, se usan hasta `N/2` pistas y los equipos sobrantes arbitran las primeras pistas.
    var requireOfficialPerCourt: Bool = true
    /// Evita que un equipo haga de «home bo» dos rondas seguidas siempre que haya margen.
    var avoidConsecutiveOfficial: Bool = true
    /// Rota a los equipos por distintas pistas para no repetir siempre la misma.
    var rotateCourts: Bool = true
    var pairingStrategy: PilotaPairingStrategy = .avoidRepeats
    var scoringMode: PilotaScoringMode = .pilotaJocs(pointsPerJoc: 5, targetScore: 25, trackQuinzes: true)
    var allowDraws: Bool = true
    var pointsWin: Int = 3
    var pointsDraw: Int = 1
    var pointsLoss: Int = 0
    /// Puntos extra en clasificación por cada ronda completada como «home bo» (0 = desactivado).
    var officiatingBonusPoints: Int = 0
    var tiebreakers: [PilotaTiebreaker] = [.points, .winRate, .pointDifference, .pointsFor, .headToHead]
    var finalPhase: PilotaFinalPhase = .none
    /// Nombres personalizados de pista (`1: "Trinquet 1"`, `2: "Carrer 2"`…).
    var courtNames: [Int: String] = [:]
    /// Equipos temporalmente ausentes (excluidos al regenerar rondas pendientes; conservan historial).
    var absentTeamNames: [String] = []

    var cleanRoleLabel: String {
        let trimmed = officialRoleLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? Self.defaultRoleLabel : trimmed
    }

    func courtTitle(for venueNumber: Int) -> String {
        if let custom = courtNames[venueNumber]?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        return "Pista \(venueNumber)"
    }

    static func defaultVenueCount(for teamCount: Int) -> Int {
        guard teamCount >= 3 else { return 1 }
        return max(1, min(12, teamCount / 3))
    }

    static func defaultConfig(for teamCount: Int = 15) -> PilotaTournamentConfig {
        var config = PilotaTournamentConfig()
        let venues = defaultVenueCount(for: teamCount)
        let cycle = PilotaPlanner.cycleLength(teamCount: max(teamCount, 3), venueCount: venues, requireOfficialPerCourt: true)
        config.schedulingMode = .byRounds(max(3, min(12, cycle * 2)))
        return config
    }
}

// MARK: - Planificación y estimación

struct PilotaPlanInput: Equatable, Sendable {
    var teamCount: Int
    var venueCount: Int
    var matchMinutes: Int
    var transitionMinutes: Int
    var config: PilotaTournamentConfig
}

struct PilotaPlanCalculation: Equatable, Sendable {
    var fits: Bool
    var activeCourts: Int
    var playingPerRound: Int
    var officialsPerRound: Int
    var restingPerRound: Int
    /// Rondas necesarias para 1 ciclo completo de roles (p. ej. 3 rondas con 15 equipos y 5 pistas).
    var cycleLength: Int
    var leagueRounds: Int
    var leagueMatches: Int
    var finalBatches: Int
    var finalMatches: Int
    var totalRounds: Int
    var neededMinutes: Int
    var matchesPerTeam: ClosedRange<Int>
    var officialTurnsPerTeam: ClosedRange<Int>
}

enum PilotaPlanChange: Equatable, Sendable {
    case totalMinutes(Int)
    case matchMinutes(Int)
    case venueCount(Int)
    case leagueRounds(Int)
    case finalPhase(PilotaFinalPhase)
}

struct PilotaSuggestion: Equatable, Identifiable, Sendable {
    var title: String
    var detail: String
    var change: PilotaPlanChange

    var id: String { title }
}

enum PilotaPlanner {
    static let minimumMatchMinutes = 4

    static func minimumTeams(requireOfficialPerCourt: Bool) -> Int {
        requireOfficialPerCourt ? 3 : 2
    }

    static func activeCapacity(
        teamCount: Int,
        venueCount: Int,
        requireOfficialPerCourt: Bool
    ) -> (activeCourts: Int, playing: Int, officials: Int, resting: Int) {
        guard venueCount > 0, teamCount >= minimumTeams(requireOfficialPerCourt: requireOfficialPerCourt) else {
            return (0, 0, 0, max(0, teamCount))
        }
        if requireOfficialPerCourt {
            let active = min(venueCount, teamCount / 3)
            let playing = active * 2
            let officials = active
            let resting = max(0, teamCount - playing - officials)
            return (active, playing, officials, resting)
        } else {
            let active = min(venueCount, teamCount / 2)
            let playing = active * 2
            let officials = min(active, max(0, teamCount - playing))
            let resting = max(0, teamCount - playing - officials)
            return (active, playing, officials, resting)
        }
    }

    /// Longitud del ciclo natural de rotación de «homes bons» (p. ej. 15 equipos / 5 homes bons = 3 rondas).
    static func cycleLength(teamCount: Int, venueCount: Int, requireOfficialPerCourt: Bool) -> Int {
        let cap = activeCapacity(teamCount: teamCount, venueCount: venueCount, requireOfficialPerCourt: requireOfficialPerCourt)
        guard cap.officials > 0 else { return max(1, teamCount - 1) }
        return max(1, Int((Double(teamCount) / Double(cap.officials)).rounded(.up)))
    }

    static func finalPhaseStats(
        teamCount: Int,
        venueCount: Int,
        finalPhase: PilotaFinalPhase
    ) -> (batches: Int, matches: Int) {
        guard venueCount > 0 else { return (0, 0) }
        switch finalPhase {
        case .none:
            return (0, 0)
        case .topPlayoff(let qualifiers):
            let clamped = clampedPlayoffQualifiers(qualifiers, teamCount: teamCount)
            guard clamped >= 2 else { return (0, 0) }
            let slots = Array(repeating: "Q", count: clamped)
            let rounds = (try? KnockoutScheduleGenerator.generate(
                teamNames: slots.enumerated().map { "Clasificado \($0.offset + 1)" },
                venueCount: venueCount
            )) ?? []
            return (rounds.count, rounds.flatMap(\.matches).count)
        case .placementBracket(let maxRounds):
            guard teamCount >= PlacementPlanInput.minimumTeams else { return (0, 0) }
            let bracket = PlacementBracket(teamCount: teamCount, maxRounds: maxRounds)
            let batches = bracket.batches(venueCount: venueCount)
            return (batches.count, bracket.matches.count)
        }
    }

    static func clampedPlayoffQualifiers(_ requested: Int, teamCount: Int) -> Int {
        let valid = [2, 4, 8].filter { $0 <= teamCount }
        guard !valid.isEmpty else { return 0 }
        if valid.contains(requested) { return requested }
        return valid.last(where: { $0 <= requested }) ?? valid.first ?? 2
    }

    static func calculate(_ input: PilotaPlanInput) -> PilotaPlanCalculation? {
        let minTeams = minimumTeams(requireOfficialPerCourt: input.config.requireOfficialPerCourt)
        guard input.teamCount >= minTeams,
              input.venueCount > 0,
              input.matchMinutes > 0
        else { return nil }

        let cap = activeCapacity(
            teamCount: input.teamCount,
            venueCount: input.venueCount,
            requireOfficialPerCourt: input.config.requireOfficialPerCourt
        )
        guard cap.activeCourts > 0 else { return nil }

        let roundMinutes = input.matchMinutes + max(0, input.transitionMinutes)
        let cycle = cycleLength(
            teamCount: input.teamCount,
            venueCount: input.venueCount,
            requireOfficialPerCourt: input.config.requireOfficialPerCourt
        )
        let finals = finalPhaseStats(
            teamCount: input.teamCount,
            venueCount: input.venueCount,
            finalPhase: input.config.finalPhase
        )

        let leagueRounds: Int
        let fits: Bool
        switch input.config.schedulingMode {
        case .byRounds(let requested):
            leagueRounds = max(1, requested)
            fits = true
        case .byTotalTime(let totalMinutes):
            let availableRounds = (totalMinutes + max(0, input.transitionMinutes)) / roundMinutes
            let computed = availableRounds - finals.batches
            fits = computed >= 1
            leagueRounds = max(1, computed)
        }

        let totalRounds = leagueRounds + finals.batches
        let neededMinutes = max(0, totalRounds * roundMinutes - max(0, input.transitionMinutes))
        let leagueMatches = leagueRounds * cap.activeCourts
        let appearances = leagueMatches * 2
        let officialAppearances = leagueRounds * cap.officials

        let minPlayed = appearances / input.teamCount
        let maxPlayed = Int((Double(appearances) / Double(input.teamCount)).rounded(.up))
        let minOfficial = officialAppearances / input.teamCount
        let maxOfficial = Int((Double(officialAppearances) / Double(input.teamCount)).rounded(.up))

        return PilotaPlanCalculation(
            fits: fits,
            activeCourts: cap.activeCourts,
            playingPerRound: cap.playing,
            officialsPerRound: cap.officials,
            restingPerRound: cap.resting,
            cycleLength: cycle,
            leagueRounds: leagueRounds,
            leagueMatches: leagueMatches,
            finalBatches: finals.batches,
            finalMatches: finals.matches,
            totalRounds: totalRounds,
            neededMinutes: neededMinutes,
            matchesPerTeam: minPlayed...max(minPlayed, maxPlayed),
            officialTurnsPerTeam: minOfficial...max(minOfficial, maxOfficial)
        )
    }

    static func suggestions(for input: PilotaPlanInput) -> [PilotaSuggestion] {
        guard let calc = calculate(input), !calc.fits else { return [] }
        var result: [PilotaSuggestion] = []

        let rounded = Int((Double(calc.neededMinutes) / 5).rounded(.up)) * 5
        result.append(
            PilotaSuggestion(
                title: "Ampliar a \(PlacementPlanner.durationText(rounded))",
                detail: "Permite jugar la liguilla y la fase final configurada.",
                change: .totalMinutes(rounded)
            )
        )

        if input.matchMinutes > minimumMatchMinutes {
            for minutes in stride(from: input.matchMinutes - 1, through: minimumMatchMinutes, by: -1) {
                var attempt = input
                attempt.matchMinutes = minutes
                if calculate(attempt)?.fits == true {
                    result.append(
                        PilotaSuggestion(
                            title: "Partidos de \(minutes) min",
                            detail: "Mismo tiempo total con partidos más cortos.",
                            change: .matchMinutes(minutes)
                        )
                    )
                    break
                }
            }
        }

        if input.config.finalPhase != .none {
            var attempt = input
            attempt.config.finalPhase = .none
            if calculate(attempt)?.fits == true {
                result.append(
                    PilotaSuggestion(
                        title: "Quitar fase final",
                        detail: "Dedica todo el tiempo a la liguilla rotativa.",
                        change: .finalPhase(.none)
                    )
                )
            }
        }

        return result
    }
}

// MARK: - Generador equilibrado de roles y partidos

enum PilotaRotationScheduler {
    enum TeamRole: Equatable, Sendable {
        case playing
        case official
        case resting
    }

    struct History {
        var teamNames: [String]
        var indexByName: [String: Int]
        var played: [Int]
        var officiated: [Int]
        var rested: [Int]
        var lastRole: [TeamRole?]
        var met: [[Int]]
        var officiatedTeam: [[Int]]
        var courtUsage: [[Int]]

        init(teamNames: [String], venueCount: Int, priorRounds: [ScheduledRound] = []) {
            self.teamNames = teamNames
            var lookup: [String: Int] = [:]
            for (idx, name) in teamNames.enumerated() { lookup[name] = idx }
            self.indexByName = lookup
            let count = teamNames.count
            let venues = max(1, venueCount)
            self.played = Array(repeating: 0, count: count)
            self.officiated = Array(repeating: 0, count: count)
            self.rested = Array(repeating: 0, count: count)
            self.lastRole = Array(repeating: nil, count: count)
            self.met = Array(repeating: Array(repeating: 0, count: count), count: count)
            self.officiatedTeam = Array(repeating: Array(repeating: 0, count: count), count: count)
            self.courtUsage = Array(repeating: Array(repeating: 0, count: venues), count: count)

            for round in priorRounds {
                record(round: round)
            }
        }

        mutating func record(round: ScheduledRound) {
            var roleThisRound: [Int: TeamRole] = [:]
            for match in round.matches {
                let h = indexByName[match.homeTeam]
                let a = indexByName[match.awayTeam]
                let o = match.officialTeam.flatMap { indexByName[$0] }
                let venueIdx = max(0, match.venueNumber - 1)

                if let h {
                    played[h] += 1
                    roleThisRound[h] = .playing
                    if venueIdx < courtUsage[h].count { courtUsage[h][venueIdx] += 1 }
                }
                if let a {
                    played[a] += 1
                    roleThisRound[a] = .playing
                    if venueIdx < courtUsage[a].count { courtUsage[a][venueIdx] += 1 }
                }
                if let h, let a {
                    met[h][a] += 1
                    met[a][h] += 1
                }
                if let o {
                    officiated[o] += 1
                    roleThisRound[o] = .official
                    if let h { officiatedTeam[o][h] += 1 }
                    if let a { officiatedTeam[o][a] += 1 }
                }
            }
            for idx in 0..<teamNames.count {
                if let role = roleThisRound[idx] {
                    lastRole[idx] = role
                } else {
                    rested[idx] += 1
                    lastRole[idx] = .resting
                }
            }
        }
    }

    static func generateLeagueRounds(
        allTeamNames: [String],
        activeTeamNames: [String],
        venueCount: Int,
        roundCount: Int,
        startingRoundNumber: Int = 1,
        stage: ScheduledRoundStage = .league,
        config: PilotaTournamentConfig,
        priorRounds: [ScheduledRound] = [],
        priorResults: [MatchResult] = []
    ) -> [ScheduledRound] {
        let cap = PilotaPlanner.activeCapacity(
            teamCount: activeTeamNames.count,
            venueCount: venueCount,
            requireOfficialPerCourt: config.requireOfficialPerCourt
        )
        guard cap.activeCourts > 0, roundCount > 0 else { return [] }

        let universe = allTeamNames.isEmpty ? activeTeamNames : allTeamNames
        var history = History(teamNames: universe, venueCount: max(venueCount, cap.activeCourts), priorRounds: priorRounds)
        let activeIndices = activeTeamNames.compactMap { history.indexByName[$0] }
        guard activeIndices.count >= PilotaPlanner.minimumTeams(requireOfficialPerCourt: config.requireOfficialPerCourt) else {
            return []
        }

        // Si el emparejamiento es tipo suizo, precalculamos el orden clasificatorio actual.
        let standingsRank: [Int: Int]
        if config.pairingStrategy == .swissStandings, !priorResults.isEmpty {
            let ranked = PilotaStandings.rank(
                teamNames: universe,
                results: priorResults,
                schedule: priorRounds,
                config: config
            )
            var map: [Int: Int] = [:]
            for (pos, row) in ranked.enumerated() {
                if let idx = history.indexByName[row.teamName] { map[idx] = pos }
            }
            standingsRank = map
        } else {
            standingsRank = [:]
        }

        var rounds: [ScheduledRound] = []
        for offset in 0..<roundCount {
            // 1) Elegir descansos (si sobran equipos).
            let restingPool = activeIndices.sorted { a, b in
                if history.rested[a] != history.rested[b] { return history.rested[a] < history.rested[b] }
                let aLastRest = history.lastRole[a] == .resting
                let bLastRest = history.lastRole[b] == .resting
                if aLastRest != bLastRest { return !aLastRest }
                if history.played[a] != history.played[b] { return history.played[a] > history.played[b] }
                return a > b
            }
            let resting = Array(restingPool.prefix(cap.resting))
            let restingSet = Set(resting)
            let available = activeIndices.filter { !restingSet.contains($0) }

            // 2) Elegir «homes bons» (árbitros) minimizando turnos y evitando repetir rol seguido.
            let officialPool = available.sorted { a, b in
                if config.avoidConsecutiveOfficial {
                    let aWasOff = history.lastRole[a] == .official
                    let bWasOff = history.lastRole[b] == .official
                    if aWasOff != bWasOff { return !aWasOff }
                }
                if history.officiated[a] != history.officiated[b] {
                    return history.officiated[a] < history.officiated[b]
                }
                if history.played[a] != history.played[b] {
                    return history.played[a] > history.played[b]
                }
                return a < b
            }
            let officials = Array(officialPool.prefix(cap.officials))
            let officialSet = Set(officials)

            // 3) Emparejar a los jugadores.
            var playing = available.filter { !officialSet.contains($0) }
            if config.pairingStrategy == .swissStandings, !standingsRank.isEmpty {
                playing.sort { (standingsRank[$0] ?? $0) < (standingsRank[$1] ?? $1) }
            } else {
                // Rotamos el orden de entrada por ronda para variar emparejamientos en caso de empate de costes.
                let shift = offset % max(1, playing.count)
                playing.sort()
                if shift > 0 {
                    playing = Array(playing[shift...]) + Array(playing[..<shift])
                }
            }
            let pairs = bestPairing(
                playing,
                met: history.met,
                preferAdjacent: config.pairingStrategy == .swissStandings && !standingsRank.isEmpty
            )

            // 4) Asignar pistas (rotando pistas si está activado).
            let courtOrder = assignCourts(
                pairs: pairs,
                venueCount: cap.activeCourts,
                courtUsage: history.courtUsage,
                rotateCourts: config.rotateCourts
            )

            // 5) Asignar cada «home bo» a una pista minimizando arbitrar siempre a los mismos equipos.
            let assignedOfficials = assignOfficials(
                officials: officials,
                courtPairs: courtOrder,
                officiatedTeam: history.officiatedTeam
            )

            let matches: [ScheduledMatch] = courtOrder.enumerated().map { idx, entry in
                let officialName = idx < assignedOfficials.count
                    ? assignedOfficials[idx].map { universe[$0] }
                    : nil
                return ScheduledMatch(
                    homeTeam: universe[entry.pair[0]],
                    awayTeam: universe[entry.pair[1]],
                    venueNumber: entry.venue,
                    officialTeam: officialName
                )
            }
            let round = ScheduledRound(
                number: startingRoundNumber + offset,
                matches: matches,
                stage: stage
            )
            history.record(round: round)
            rounds.append(round)
        }

        return rounds
    }

    /// Asigna «homes bons» a rondas de fase final usando equipos que no juegan en esa tanda.
    static func assignOfficialsToFinalRounds(
        finalRounds: [ScheduledRound],
        allTeamNames: [String],
        absentTeamNames: Set<String>,
        priorRounds: [ScheduledRound],
        config: PilotaTournamentConfig
    ) -> [ScheduledRound] {
        var history = History(teamNames: allTeamNames, venueCount: 12, priorRounds: priorRounds)
        let eligibleIndices = allTeamNames.enumerated()
            .filter { !absentTeamNames.contains($0.element) }
            .map(\.offset)

        return finalRounds.map { round in
            let playingNames = Set(round.matches.flatMap { [$0.homeTeam, $0.awayTeam] })
            let candidates = eligibleIndices.filter { !playingNames.contains(allTeamNames[$0]) }
            let sortedCandidates = candidates.sorted { a, b in
                if config.avoidConsecutiveOfficial {
                    let aWas = history.lastRole[a] == .official
                    let bWas = history.lastRole[b] == .official
                    if aWas != bWas { return !aWas }
                }
                if history.officiated[a] != history.officiated[b] {
                    return history.officiated[a] < history.officiated[b]
                }
                return a < b
            }

            let updatedMatches: [ScheduledMatch] = round.matches.enumerated().map { idx, match in
                let officialName = idx < sortedCandidates.count ? allTeamNames[sortedCandidates[idx]] : nil
                return ScheduledMatch(
                    id: match.id,
                    homeTeam: match.homeTeam,
                    awayTeam: match.awayTeam,
                    venueNumber: match.venueNumber,
                    officialTeam: officialName
                )
            }
            let updatedRound = ScheduledRound(
                id: round.id,
                number: round.number,
                matches: updatedMatches,
                stage: round.stage
            )
            history.record(round: updatedRound)
            return updatedRound
        }
    }

    // MARK: Backtracking de emparejamientos

    private static func bestPairing(_ playing: [Int], met: [[Int]], preferAdjacent: Bool) -> [[Int]] {
        guard playing.count >= 2 else { return [] }
        let lowest = playing.flatMap { a in playing.filter { $0 != a }.map { met[a][$0] } }.min() ?? 0
        let highest = playing.flatMap { a in playing.filter { $0 != a }.map { met[a][$0] } }.max() ?? 0
        for cap in lowest...highest {
            var steps = 0
            if let found = search(playing, cap: cap, met: met, preferAdjacent: preferAdjacent, steps: &steps) {
                return found
            }
        }
        return stride(from: 0, to: playing.count - 1, by: 2).map { [playing[$0], playing[$0 + 1]] }
    }

    private static func search(
        _ left: [Int],
        cap: Int,
        met: [[Int]],
        preferAdjacent: Bool,
        steps: inout Int
    ) -> [[Int]]? {
        guard let first = left.first else { return [] }
        steps += 1
        if steps > 20_000 { return nil }
        let others = Array(left.dropFirst())
        let candidates: [Int]
        if preferAdjacent {
            candidates = others.filter { met[first][$0] <= cap }
        } else {
            candidates = others
                .filter { met[first][$0] <= cap }
                .sorted { met[first][$0] < met[first][$1] }
        }
        for candidate in candidates {
            let remaining = others.filter { $0 != candidate }
            if let rest = search(remaining, cap: cap, met: met, preferAdjacent: preferAdjacent, steps: &steps) {
                return [[first, candidate]] + rest
            }
        }
        return nil
    }

    private static func assignCourts(
        pairs: [[Int]],
        venueCount: Int,
        courtUsage: [[Int]],
        rotateCourts: Bool
    ) -> [(venue: Int, pair: [Int])] {
        guard rotateCourts else {
            return pairs.enumerated().map { ($0.offset + 1, $0.element) }
        }
        var availableVenues = Array(1...max(1, venueCount))
        var result: [(venue: Int, pair: [Int])] = []
        for pair in pairs {
            guard !availableVenues.isEmpty else { break }
            let bestIdx = availableVenues.indices.min { i, j in
                let vi = availableVenues[i] - 1
                let vj = availableVenues[j] - 1
                let ci = (vi < courtUsage[pair[0]].count ? courtUsage[pair[0]][vi] : 0)
                    + (vi < courtUsage[pair[1]].count ? courtUsage[pair[1]][vi] : 0)
                let cj = (vj < courtUsage[pair[0]].count ? courtUsage[pair[0]][vj] : 0)
                    + (vj < courtUsage[pair[1]].count ? courtUsage[pair[1]][vj] : 0)
                if ci != cj { return ci < cj }
                return availableVenues[i] < availableVenues[j]
            } ?? 0
            let chosen = availableVenues.remove(at: bestIdx)
            result.append((chosen, pair))
        }
        return result.sorted { $0.venue < $1.venue }
    }

    private static func assignOfficials(
        officials: [Int],
        courtPairs: [(venue: Int, pair: [Int])],
        officiatedTeam: [[Int]]
    ) -> [Int?] {
        var remaining = officials
        var assigned: [Int?] = []
        for entry in courtPairs {
            let h = entry.pair[0]
            let a = entry.pair[1]
            guard let bestIdx = remaining.indices.min(by: { i, j in
                let oi = remaining[i]
                let oj = remaining[j]
                let ci = officiatedTeam[oi][h] + officiatedTeam[oi][a]
                let cj = officiatedTeam[oj][h] + officiatedTeam[oj][a]
                if ci != cj { return ci < cj }
                return oi < oj
            }) else {
                assigned.append(nil)
                continue
            }
            assigned.append(remaining.remove(at: bestIdx))
        }
        return assigned
    }
}

// MARK: - Generador de calendario completo

enum PilotaScheduleGenerator {
    static func generate(
        teamNames: [String],
        venueCount: Int,
        matchMinutes: Int,
        transitionMinutes: Int,
        config: PilotaTournamentConfig
    ) throws -> [ScheduledRound] {
        let absent = Set(config.absentTeamNames)
        let activeTeams = teamNames.filter { !absent.contains($0) }
        let minTeams = PilotaPlanner.minimumTeams(requireOfficialPerCourt: config.requireOfficialPerCourt)
        guard activeTeams.count >= minTeams else {
            throw ScheduleGenerationError.notEnoughTeams
        }
        guard venueCount > 0 else {
            throw ScheduleGenerationError.noVenues
        }
        let input = PilotaPlanInput(
            teamCount: activeTeams.count,
            venueCount: venueCount,
            matchMinutes: matchMinutes,
            transitionMinutes: transitionMinutes,
            config: config
        )
        guard let calc = PilotaPlanner.calculate(input), calc.fits else {
            throw ScheduleGenerationError.notEnoughTime
        }

        let leagueStage: ScheduledRoundStage = config.finalPhase.includesBracket ? .groupStage : .league
        var rounds = PilotaRotationScheduler.generateLeagueRounds(
            allTeamNames: teamNames,
            activeTeamNames: activeTeams,
            venueCount: venueCount,
            roundCount: calc.leagueRounds,
            startingRoundNumber: 1,
            stage: leagueStage,
            config: config
        )

        let finalRounds = buildFinalRounds(
            activeTeamCount: activeTeams.count,
            venueCount: venueCount,
            startingRoundNumber: rounds.count + 1,
            finalPhase: config.finalPhase
        )
        if !finalRounds.isEmpty {
            let withOfficials = PilotaRotationScheduler.assignOfficialsToFinalRounds(
                finalRounds: finalRounds,
                allTeamNames: teamNames,
                absentTeamNames: absent,
                priorRounds: rounds,
                config: config
            )
            rounds.append(contentsOf: withOfficials)
        }
        return rounds
    }

    static func buildFinalRounds(
        activeTeamCount: Int,
        venueCount: Int,
        startingRoundNumber: Int,
        finalPhase: PilotaFinalPhase
    ) -> [ScheduledRound] {
        switch finalPhase {
        case .none:
            return []
        case .topPlayoff(let qualifiers):
            let count = PilotaPlanner.clampedPlayoffQualifiers(qualifiers, teamCount: activeTeamCount)
            guard count >= 2 else { return [] }
            let seeds = (1...count).map { "Clasificado \($0)" }
            guard let raw = try? KnockoutScheduleGenerator.generate(teamNames: seeds, venueCount: venueCount) else {
                return []
            }
            return raw.enumerated().map { offset, round in
                ScheduledRound(
                    id: round.id,
                    number: startingRoundNumber + offset,
                    matches: round.matches,
                    stage: .knockout
                )
            }
        case .placementBracket(let maxRounds):
            guard activeTeamCount >= PlacementPlanInput.minimumTeams else { return [] }
            let bracket = PlacementBracket(teamCount: activeTeamCount, maxRounds: maxRounds)
            let batches = bracket.batches(venueCount: venueCount)
            let numbers = PlacementResolver.matchNumbers(batches)
            return batches.enumerated().map { offset, batch in
                ScheduledRound(
                    number: startingRoundNumber + offset,
                    matches: batch.enumerated().map { venue, spec in
                        ScheduledMatch(
                            homeTeam: PlacementResolver.placeholder(spec.home, numbers: numbers),
                            awayTeam: PlacementResolver.placeholder(spec.away, numbers: numbers),
                            venueNumber: venue + 1
                        )
                    },
                    stage: .knockout
                )
            }
        }
    }
}

// MARK: - Reconfiguración no destructiva y ajustes en vivo

struct PilotaReconfigureSummary: Equatable, Sendable {
    var preservedRounds: Int
    var regeneratedRounds: Int
    var resetAll: Bool
}

enum PilotaReconfigurator {
    /// Cuántas rondas de liguilla ya tienen resultados (y se bloquearán al reconfigurar).
    static func lockedLeagueRoundCount(in plan: TournamentPlan) -> Int {
        let playedIDs = Set(plan.savedResults.compactMap(\.matchID))
        let leagueRounds = plan.savedSchedule.filter { $0.stage != .knockout }
        guard let lastPlayedIdx = leagueRounds.lastIndex(where: { round in
            round.matches.contains { playedIDs.contains($0.id) }
        }) else {
            return 0
        }
        return lastPlayedIdx + 1
    }

    /// Aplica una nueva configuración tras crear el torneo.
    /// - Si `preservePlayedRounds == true`, conserva intactas todas las rondas ya jugadas y regenera
    ///   solo las rondas pendientes desde el historial acumulado.
    /// - Si no hay cambios estructurales (`regenerateSchedule == false`), actualiza tiempos,
    ///   puntuación, nombres de pista y etiquetas al instante sin tocar el calendario.
    @discardableResult
    static func apply(
        to plan: inout TournamentPlan,
        name: String? = nil,
        venueCount: Int,
        matchDurationMinutes: Int,
        transitionMinutes: Int,
        config: PilotaTournamentConfig,
        regenerateSchedule: Bool,
        preservePlayedRounds: Bool
    ) throws -> PilotaReconfigureSummary {
        if let name {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { plan.name = trimmed }
        }
        plan.venueCount = venueCount
        plan.matchDurationMinutes = matchDurationMinutes
        plan.transitionMinutes = transitionMinutes
        plan.pilotaConfig = config

        guard regenerateSchedule else {
            return PilotaReconfigureSummary(
                preservedRounds: plan.savedSchedule.count,
                regeneratedRounds: 0,
                resetAll: false
            )
        }

        if !preservePlayedRounds || plan.savedResults.isEmpty {
            let fresh = try PilotaScheduleGenerator.generate(
                teamNames: plan.teamNames,
                venueCount: venueCount,
                matchMinutes: matchDurationMinutes,
                transitionMinutes: transitionMinutes,
                config: config
            )
            plan.persistSchedule(fresh)
            return PilotaReconfigureSummary(
                preservedRounds: 0,
                regeneratedRounds: fresh.count,
                resetAll: true
            )
        }

        // Conservar rondas de liguilla ya jugadas y recalcular solo las pendientes.
        let absent = Set(config.absentTeamNames)
        let activeTeams = plan.teamNames.filter { !absent.contains($0) }
        let minTeams = PilotaPlanner.minimumTeams(requireOfficialPerCourt: config.requireOfficialPerCourt)
        guard activeTeams.count >= minTeams else {
            throw ScheduleGenerationError.notEnoughTeams
        }
        guard venueCount > 0 else {
            throw ScheduleGenerationError.noVenues
        }

        let input = PilotaPlanInput(
            teamCount: activeTeams.count,
            venueCount: venueCount,
            matchMinutes: matchDurationMinutes,
            transitionMinutes: transitionMinutes,
            config: config
        )
        guard let calc = PilotaPlanner.calculate(input), calc.fits else {
            throw ScheduleGenerationError.notEnoughTime
        }

        let leagueRounds = plan.savedSchedule.filter { $0.stage != .knockout }
        let lockedCount = lockedLeagueRoundCount(in: plan)
        let leagueStage: ScheduledRoundStage = config.finalPhase.includesBracket ? .groupStage : .league
        let lockedRounds: [ScheduledRound] = leagueRounds.prefix(lockedCount).enumerated().map { idx, round in
            ScheduledRound(id: round.id, number: idx + 1, matches: round.matches, stage: leagueStage)
        }

        let remainingLeagueCount = max(0, calc.leagueRounds - lockedRounds.count)
        let newLeagueRounds = PilotaRotationScheduler.generateLeagueRounds(
            allTeamNames: plan.teamNames,
            activeTeamNames: activeTeams,
            venueCount: venueCount,
            roundCount: remainingLeagueCount,
            startingRoundNumber: lockedRounds.count + 1,
            stage: leagueStage,
            config: config,
            priorRounds: lockedRounds,
            priorResults: plan.savedResults
        )

        var combined = lockedRounds + newLeagueRounds

        // Fase final: si ya había resultados de cuadro y la fase final no cambió, se conserva; si no, se reconstruye.
        let existingFinalRounds = plan.savedSchedule.filter { $0.stage == .knockout }
        if !plan.savedKnockoutResults.isEmpty, config.finalPhase.includesBracket, !existingFinalRounds.isEmpty {
            let renumberedFinals = existingFinalRounds.enumerated().map { offset, round in
                ScheduledRound(
                    id: round.id,
                    number: combined.count + offset + 1,
                    matches: round.matches,
                    stage: .knockout
                )
            }
            combined.append(contentsOf: renumberedFinals)
        } else {
            plan.savedKnockoutResults = []
            plan.leagueClosedEarly = nil
            let finals = PilotaScheduleGenerator.buildFinalRounds(
                activeTeamCount: activeTeams.count,
                venueCount: venueCount,
                startingRoundNumber: combined.count + 1,
                finalPhase: config.finalPhase
            )
            if !finals.isEmpty {
                let withOfficials = PilotaRotationScheduler.assignOfficialsToFinalRounds(
                    finalRounds: finals,
                    allTeamNames: plan.teamNames,
                    absentTeamNames: absent,
                    priorRounds: combined,
                    config: config
                )
                combined.append(contentsOf: withOfficials)
            }
        }

        // Conservar solo resultados cuyo matchID siga existiendo en el calendario resultante.
        let validIDs = Set(combined.flatMap(\.matches).map(\.id))
        plan.savedResults = plan.savedResults.filter { result in
            guard let id = result.matchID else { return true }
            return validIDs.contains(id)
        }
        plan.savedSchedule = combined
        if plan.status == .draft { plan.status = .scheduled }

        return PilotaReconfigureSummary(
            preservedRounds: lockedRounds.count,
            regeneratedRounds: combined.count - lockedRounds.count,
            resetAll: false
        )
    }

    /// Cambia el «home bo» de un partido concreto. Si el nuevo equipo ya era «home bo» en otra pista
    /// de la misma ronda, se intercambian automáticamente para no duplicar roles.
    @discardableResult
    static func swapOfficial(
        in plan: inout TournamentPlan,
        matchID: UUID,
        newOfficial: String?
    ) -> Bool {
        guard let roundIndex = plan.savedSchedule.firstIndex(where: { $0.matches.contains { $0.id == matchID } }),
              let matchIndex = plan.savedSchedule[roundIndex].matches.firstIndex(where: { $0.id == matchID })
        else { return false }

        let round = plan.savedSchedule[roundIndex]
        let target = round.matches[matchIndex]

        if let newOfficial {
            // Un equipo no puede arbitrar su propio partido.
            guard newOfficial != target.homeTeam, newOfficial != target.awayTeam else { return false }
            // Tampoco puede arbitrar si está jugando otro partido en la misma ronda.
            let playingInRound = Set(round.matches.flatMap { [$0.homeTeam, $0.awayTeam] })
            guard !playingInRound.contains(newOfficial) else { return false }
        }

        let previousOfficial = target.officialTeam
        var matches = round.matches

        // Si el nuevo «home bo» ya arbitraba otra pista de esta ronda, intercambiamos.
        if let newOfficial,
           let otherIdx = matches.firstIndex(where: { $0.id != matchID && $0.officialTeam == newOfficial }) {
            let other = matches[otherIdx]
            matches[otherIdx] = ScheduledMatch(
                id: other.id,
                homeTeam: other.homeTeam,
                awayTeam: other.awayTeam,
                venueNumber: other.venueNumber,
                officialTeam: previousOfficial
            )
        }

        matches[matchIndex] = ScheduledMatch(
            id: target.id,
            homeTeam: target.homeTeam,
            awayTeam: target.awayTeam,
            venueNumber: target.venueNumber,
            officialTeam: newOfficial
        )

        plan.savedSchedule[roundIndex] = ScheduledRound(
            id: round.id,
            number: round.number,
            matches: matches,
            stage: round.stage
        )
        return true
    }

    /// Intercambia la pista de un partido con la pista destino dentro de la misma ronda.
    @discardableResult
    static func swapMatchCourt(
        in plan: inout TournamentPlan,
        matchID: UUID,
        targetVenue: Int
    ) -> Bool {
        guard targetVenue >= 1,
              let roundIndex = plan.savedSchedule.firstIndex(where: { $0.matches.contains { $0.id == matchID } }),
              let matchIndex = plan.savedSchedule[roundIndex].matches.firstIndex(where: { $0.id == matchID })
        else { return false }

        let round = plan.savedSchedule[roundIndex]
        var matches = round.matches
        let current = matches[matchIndex]
        guard current.venueNumber != targetVenue else { return false }

        if let otherIdx = matches.firstIndex(where: { $0.venueNumber == targetVenue }) {
            let other = matches[otherIdx]
            matches[otherIdx] = ScheduledMatch(
                id: other.id,
                homeTeam: other.homeTeam,
                awayTeam: other.awayTeam,
                venueNumber: current.venueNumber,
                officialTeam: other.officialTeam
            )
        }
        matches[matchIndex] = ScheduledMatch(
            id: current.id,
            homeTeam: current.homeTeam,
            awayTeam: current.awayTeam,
            venueNumber: targetVenue,
            officialTeam: current.officialTeam
        )
        matches.sort { $0.venueNumber < $1.venueNumber }

        plan.savedSchedule[roundIndex] = ScheduledRound(
            id: round.id,
            number: round.number,
            matches: matches,
            stage: round.stage
        )
        return true
    }

    /// Candidatos válidos para hacer de «home bo» en un partido concreto (otros «homes bons» de la
    /// ronda o equipos que descansan en esa ronda).
    static func eligibleOfficials(in plan: TournamentPlan, matchID: UUID) -> [String] {
        guard let round = plan.savedSchedule.first(where: { $0.matches.contains { $0.id == matchID } }) else {
            return []
        }
        let playing = Set(round.matches.flatMap { [$0.homeTeam, $0.awayTeam] })
        let absent = Set(plan.pilotaConfig?.absentTeamNames ?? [])
        return plan.teamNames.filter { !playing.contains($0) && !absent.contains($0) }
    }
}

// MARK: - Equilibrio de roles

struct PilotaTeamRoleStats: Identifiable, Equatable, Sendable {
    var teamName: String
    var played: Int = 0
    var officiated: Int = 0
    var rested: Int = 0
    var distinctOpponents: Int = 0
    var courtsUsed: Int = 0
    var consecutiveOfficialCount: Int = 0

    var id: String { teamName }
}

struct PilotaRoleBalanceReport: Equatable, Sendable {
    var rows: [PilotaTeamRoleStats]
    var playedRange: ClosedRange<Int>
    var officiatedRange: ClosedRange<Int>
    var restedRange: ClosedRange<Int>
    var totalConsecutiveOfficialViolations: Int

    var isBalanced: Bool {
        (playedRange.upperBound - playedRange.lowerBound) <= 1
            && (officiatedRange.upperBound - officiatedRange.lowerBound) <= 1
            && totalConsecutiveOfficialViolations == 0
    }
}

enum PilotaRoleBalance {
    static func analyze(teamNames: [String], rounds: [ScheduledRound]) -> PilotaRoleBalanceReport {
        guard !teamNames.isEmpty else {
            return PilotaRoleBalanceReport(
                rows: [],
                playedRange: 0...0,
                officiatedRange: 0...0,
                restedRange: 0...0,
                totalConsecutiveOfficialViolations: 0
            )
        }
        var stats = Dictionary(uniqueKeysWithValues: teamNames.map { ($0, PilotaTeamRoleStats(teamName: $0)) })
        var opponents: [String: Set<String>] = [:]
        var courts: [String: Set<Int>] = [:]
        var lastWasOfficial: [String: Bool] = [:]

        for round in rounds where round.stage != .knockout {
            var activeInRound = Set<String>()
            var officialsInRound = Set<String>()
            for match in round.matches {
                if stats[match.homeTeam] != nil {
                    stats[match.homeTeam]!.played += 1
                    opponents[match.homeTeam, default: []].insert(match.awayTeam)
                    courts[match.homeTeam, default: []].insert(match.venueNumber)
                    activeInRound.insert(match.homeTeam)
                }
                if stats[match.awayTeam] != nil {
                    stats[match.awayTeam]!.played += 1
                    opponents[match.awayTeam, default: []].insert(match.homeTeam)
                    courts[match.awayTeam, default: []].insert(match.venueNumber)
                    activeInRound.insert(match.awayTeam)
                }
                if let official = match.officialTeam, stats[official] != nil {
                    stats[official]!.officiated += 1
                    activeInRound.insert(official)
                    officialsInRound.insert(official)
                    if lastWasOfficial[official] == true {
                        stats[official]!.consecutiveOfficialCount += 1
                    }
                }
            }
            for name in teamNames {
                if !activeInRound.contains(name) {
                    stats[name]?.rested += 1
                }
                lastWasOfficial[name] = officialsInRound.contains(name)
            }
        }

        let rows: [PilotaTeamRoleStats] = teamNames.map { name in
            var row = stats[name] ?? PilotaTeamRoleStats(teamName: name)
            row.distinctOpponents = opponents[name]?.count ?? 0
            row.courtsUsed = courts[name]?.count ?? 0
            return row
        }

        let pMin = rows.map(\.played).min() ?? 0
        let pMax = rows.map(\.played).max() ?? 0
        let oMin = rows.map(\.officiated).min() ?? 0
        let oMax = rows.map(\.officiated).max() ?? 0
        let rMin = rows.map(\.rested).min() ?? 0
        let rMax = rows.map(\.rested).max() ?? 0
        let violations = rows.reduce(0) { $0 + $1.consecutiveOfficialCount }

        return PilotaRoleBalanceReport(
            rows: rows,
            playedRange: pMin...pMax,
            officiatedRange: oMin...oMax,
            restedRange: rMin...rMax,
            totalConsecutiveOfficialViolations: violations
        )
    }
}

// MARK: - Clasificación Pilota Valenciana

struct PilotaStandingRow: Identifiable, Equatable, Sendable {
    var teamName: String
    var played: Int = 0
    var wins: Int = 0
    var draws: Int = 0
    var losses: Int = 0
    var pointsFor: Int = 0
    var pointsAgainst: Int = 0
    var matchPoints: Int = 0
    var officiatedCompleted: Int = 0
    var officiatingBonus: Int = 0

    var id: String { teamName }
    var totalPoints: Int { matchPoints + officiatingBonus }
    var pointDifference: Int { pointsFor - pointsAgainst }
    var winRate: Double {
        played == 0 ? 0 : (Double(wins) + Double(draws) / 2.0) / Double(played)
    }
}

enum PilotaStandings {
    static func rank(
        teamNames: [String],
        results: [MatchResult],
        schedule: [ScheduledRound],
        config: PilotaTournamentConfig
    ) -> [PilotaStandingRow] {
        var rows = Dictionary(uniqueKeysWithValues: teamNames.map { ($0, PilotaStandingRow(teamName: $0)) })
        var headToHeadDelta: [String: [String: Int]] = [:]

        // Mapa matchID -> officialTeam para acreditar turnos completados de «home bo».
        var officialByMatchID: [UUID: String] = [:]
        for round in schedule where round.stage != .knockout {
            for match in round.matches {
                if let official = match.officialTeam {
                    officialByMatchID[match.id] = official
                }
            }
        }

        for result in results {
            guard var home = rows[result.homeTeam], var away = rows[result.awayTeam] else { continue }
            home.played += 1
            away.played += 1
            home.pointsFor += result.homeScore
            home.pointsAgainst += result.awayScore
            away.pointsFor += result.awayScore
            away.pointsAgainst += result.homeScore

            if result.homeScore > result.awayScore {
                home.wins += 1
                home.matchPoints += config.pointsWin
                away.losses += 1
                away.matchPoints += config.pointsLoss
                headToHeadDelta[result.homeTeam, default: [:]][result.awayTeam, default: 0] += 1
                headToHeadDelta[result.awayTeam, default: [:]][result.homeTeam, default: 0] -= 1
            } else if result.homeScore < result.awayScore {
                away.wins += 1
                away.matchPoints += config.pointsWin
                home.losses += 1
                home.matchPoints += config.pointsLoss
                headToHeadDelta[result.awayTeam, default: [:]][result.homeTeam, default: 0] += 1
                headToHeadDelta[result.homeTeam, default: [:]][result.awayTeam, default: 0] -= 1
            } else {
                home.draws += 1
                away.draws += 1
                home.matchPoints += config.pointsDraw
                away.matchPoints += config.pointsDraw
            }
            rows[result.homeTeam] = home
            rows[result.awayTeam] = away

            if let matchID = result.matchID,
               let official = officialByMatchID[matchID],
               var officialRow = rows[official] {
                officialRow.officiatedCompleted += 1
                officialRow.officiatingBonus += config.officiatingBonusPoints
                rows[official] = officialRow
            }
        }

        let criteria = config.tiebreakers.isEmpty
            ? [.points, .winRate, .pointDifference, .pointsFor, .headToHead]
            : config.tiebreakers

        return rows.values.sorted { a, b in
            for criterion in criteria {
                switch criterion {
                case .points:
                    if a.totalPoints != b.totalPoints { return a.totalPoints > b.totalPoints }
                case .winRate:
                    if a.winRate != b.winRate { return a.winRate > b.winRate }
                case .pointDifference:
                    if a.pointDifference != b.pointDifference { return a.pointDifference > b.pointDifference }
                case .pointsFor:
                    if a.pointsFor != b.pointsFor { return a.pointsFor > b.pointsFor }
                case .headToHead:
                    let h2h = headToHeadDelta[a.teamName]?[b.teamName] ?? 0
                    if h2h != 0 { return h2h > 0 }
                }
            }
            return a.teamName.localizedStandardCompare(b.teamName) == .orderedAscending
        }
    }
}

// MARK: - Integración con TournamentPlan

extension TournamentPlan {
    var resolvedPilotaConfig: PilotaTournamentConfig {
        pilotaConfig ?? PilotaTournamentConfig.defaultConfig(for: max(teamCount, 3))
    }

    var officialRoleLabel: String {
        resolvedPilotaConfig.cleanRoleLabel
    }

    func courtTitle(for venueNumber: Int) -> String {
        if format == .pilotaRotation {
            return resolvedPilotaConfig.courtTitle(for: venueNumber)
        }
        return "Pista \(venueNumber)"
    }

    var pilotaCalculation: PilotaPlanCalculation? {
        guard format == .pilotaRotation else { return nil }
        let absent = Set(resolvedPilotaConfig.absentTeamNames)
        let activeCount = teams.filter { !absent.contains($0.name) }.count
        return PilotaPlanner.calculate(
            PilotaPlanInput(
                teamCount: activeCount,
                venueCount: venueCount,
                matchMinutes: matchDurationMinutes,
                transitionMinutes: transitionMinutes,
                config: resolvedPilotaConfig
            )
        )
    }

    var pilotaStandings: [PilotaStandingRow] {
        PilotaStandings.rank(
            teamNames: teamNames,
            results: savedResults,
            schedule: savedSchedule,
            config: resolvedPilotaConfig
        )
    }

    var pilotaRoleBalance: PilotaRoleBalanceReport {
        PilotaRoleBalance.analyze(teamNames: teamNames, rounds: savedSchedule)
    }

    /// `true` si la liguilla de Pilota está cerrada (terminada o cerrada a mano) para abrir la fase final.
    var pilotaLeagueIsClosed: Bool {
        leagueClosedEarly == true || pendingLeagueMatchCount == 0
    }
}
