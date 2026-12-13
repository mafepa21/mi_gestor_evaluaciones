import Foundation

// Utilidades puras de reorganización de torneos:
// 1) Cambio de formato tras la creación (`TournamentFormatSwitcher`).
// 2) Ajuste rápido de ausencias el día del torneo (`TournamentAbsenceReorganizer`) para evitar
//    partidos desiguales (p. ej. 2 vs 1 en Pilota Valenciana) reorganizando integrantes y calendario.

// MARK: - Cambio de formato tras crear el torneo

struct TournamentFormatSwitchInput: Equatable, Sendable {
    var name: String
    var format: TournamentFormat
    var venueCount: Int
    var matchDurationMinutes: Int
    var transitionMinutes: Int
    var groupCount: Int = 0
    var qualifiedTeamsPerGroup: Int = 2
    var totalTimeMinutes: Int = 60
    var placementRounds: Int? = nil
    var pilotaConfig: PilotaTournamentConfig = .defaultConfig()
}

struct TournamentFormatSwitchResult: Equatable, Sendable {
    var formatChanged: Bool
    var preservedRounds: Int
    var regeneratedRounds: Int
    var clearedResults: Bool
}

enum TournamentFormatSwitcher {
    /// Formatos de liguilla pura entre los que se pueden conservar rondas ya jugadas al cambiar.
    static func supportsPreservingLeagueRounds(from oldFormat: TournamentFormat, to newFormat: TournamentFormat, newPilotaConfig: PilotaTournamentConfig) -> Bool {
        let oldIsLeague = oldFormat == .roundRobin || oldFormat == .rotation || oldFormat == .pilotaRotation
        let newIsPilota = newFormat == .pilotaRotation
        return oldIsLeague && newIsPilota
    }

    /// Indica si cambiar a `newFormat` exige borrar resultados previos (cuando ya hay resultados).
    static func requiresReset(plan: TournamentPlan, to newFormat: TournamentFormat, newPilotaConfig: PilotaTournamentConfig) -> Bool {
        guard plan.format != newFormat else { return false }
        let hasAnyResults = !plan.savedResults.isEmpty || !plan.savedKnockoutResults.isEmpty
        guard hasAnyResults else { return false }
        // Si pasamos de Liga/Rotaciones a Pilota sin resultados de cuadro, podemos conservar las rondas jugadas.
        if plan.savedKnockoutResults.isEmpty,
           supportsPreservingLeagueRounds(from: plan.format, to: newFormat, newPilotaConfig: newPilotaConfig) {
            return false
        }
        return true
    }

    /// Aplica un cambio de formato (o de parámetros) sobre un `TournamentPlan` existente.
    @discardableResult
    static func apply(
        to plan: inout TournamentPlan,
        input: TournamentFormatSwitchInput,
        preservePlayedRounds: Bool
    ) throws -> TournamentFormatSwitchResult {
        let oldFormat = plan.format
        let formatChanged = oldFormat != input.format
        let trimmedName = input.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty { plan.name = trimmedName }

        // Caso especial: destino es Pilota y podemos conservar rondas de liguilla ya jugadas.
        if input.format == .pilotaRotation,
           preservePlayedRounds,
           !plan.savedResults.isEmpty,
           plan.savedKnockoutResults.isEmpty,
           supportsPreservingLeagueRounds(from: oldFormat, to: .pilotaRotation, newPilotaConfig: input.pilotaConfig) {
            plan.format = .pilotaRotation
            plan.groupCount = 0
            plan.totalTimeMinutes = nil
            plan.placementRounds = nil
            let summary = try PilotaReconfigurator.apply(
                to: &plan,
                name: trimmedName.isEmpty ? nil : trimmedName,
                venueCount: input.venueCount,
                matchDurationMinutes: input.matchDurationMinutes,
                transitionMinutes: input.transitionMinutes,
                config: input.pilotaConfig,
                regenerateSchedule: true,
                preservePlayedRounds: true
            )
            return TournamentFormatSwitchResult(
                formatChanged: formatChanged,
                preservedRounds: summary.preservedRounds,
                regeneratedRounds: summary.regeneratedRounds,
                clearedResults: summary.resetAll
            )
        }

        // Resto de cambios de formato: actualizar configuración y regenerar calendario limpio.
        plan.format = input.format
        plan.venueCount = input.venueCount
        plan.matchDurationMinutes = input.matchDurationMinutes
        plan.transitionMinutes = input.transitionMinutes

        switch input.format {
        case .groupStageKnockout:
            let resolvedGroups = GroupStageConfiguration.option(for: input.groupCount, teamCount: plan.teamCount)?.groupCount
                ?? GroupStageConfiguration.defaultGroupCount(for: plan.teamCount)
            let minQ = GroupStageConfiguration.minimumQualifiedTeamsPerGroup(groupCount: resolvedGroups, teamCount: plan.teamCount)
            let maxQ = GroupStageConfiguration.maximumQualifiedTeamsPerGroup(groupCount: resolvedGroups, teamCount: plan.teamCount)
            plan.groupCount = resolvedGroups
            plan.qualifiedTeamsPerGroup = min(max(input.qualifiedTeamsPerGroup, minQ), max(minQ, maxQ))
            plan.totalTimeMinutes = nil
            plan.placementRounds = nil
            plan.pilotaConfig = nil

        case .leaguePlacement:
            plan.groupCount = 0
            plan.totalTimeMinutes = input.totalTimeMinutes
            plan.placementRounds = input.placementRounds
            plan.pilotaConfig = nil

        case .pilotaRotation:
            plan.groupCount = 0
            plan.totalTimeMinutes = nil
            plan.placementRounds = nil
            plan.pilotaConfig = input.pilotaConfig

        case .roundRobin, .knockout, .rotation:
            plan.groupCount = 0
            plan.totalTimeMinutes = nil
            plan.placementRounds = nil
            plan.pilotaConfig = nil
        }

        let hadResults = !plan.savedResults.isEmpty || !plan.savedKnockoutResults.isEmpty
        if plan.teams.isEmpty {
            plan.savedSchedule = []
            plan.savedResults = []
            plan.savedKnockoutResults = []
            plan.leagueClosedEarly = nil
            plan.status = .draft
            return TournamentFormatSwitchResult(
                formatChanged: formatChanged,
                preservedRounds: 0,
                regeneratedRounds: 0,
                clearedResults: hadResults
            )
        }

        let fresh = try plan.generatedRounds()
        plan.persistSchedule(fresh)
        return TournamentFormatSwitchResult(
            formatChanged: formatChanged,
            preservedRounds: 0,
            regeneratedRounds: fresh.count,
            clearedResults: hadResults
        )
    }
}

// MARK: - Ajuste rápido de ausencias el día del torneo (evita 2 vs 1)

struct IncompleteTeamAlert: Identifiable, Equatable, Sendable {
    var teamID: String
    var teamName: String
    var presentStudentIDs: [String]
    var absentStudentIDs: [String]

    var id: String { teamID }
    var isEmpty: Bool { presentStudentIDs.isEmpty }
    var isSolo: Bool { presentStudentIDs.count == 1 }
}

enum TournamentAbsenceAction: Equatable, Hashable, Sendable {
    /// Empareja automáticamente todos los equipos que se quedaron con 1 solo jugador (de 2 en 2).
    case autoPairAllSolos
    /// Mueve al jugador que quedó solo a otro equipo (formando trío rotativo o completando pareja) y desactiva el equipo vacío.
    case moveSoloToTeam(studentID: String, fromTeamID: String, intoTeamID: String)
    /// Sustituye a un alumno ausente por un alumno sin equipo de la clase (sin tocar el calendario).
    case substitute(absentStudentID: String, withStudentID: String, inTeamID: String)
    /// Desactiva el equipo incompleto y deja al jugador solo como «Home bo» / comodín fijo hoy.
    case assignAsComodin(studentID: String, fromTeamID: String)
    /// Desactiva simplemente un equipo donde faltan todos sus integrantes.
    case disableEmptyTeam(teamID: String)
}

struct TournamentAbsenceReorgSummary: Equatable, Sendable {
    var disabledTeamNames: [String]
    var comodinStudentIDs: [String]
    var preservedRounds: Int
    var regeneratedRounds: Int
}

enum TournamentAbsenceReorganizer {
    /// Detecta qué equipos activos quedan por debajo de `minimumTeamSize` (por defecto 2 para evitar 2 vs 1)
    /// tras marcar `absentStudentIDs` como ausentes hoy.
    static func analyze(
        plan: TournamentPlan,
        absentStudentIDs: Set<String>,
        minimumTeamSize: Int = 2
    ) -> [IncompleteTeamAlert] {
        let alreadyDisabled = plan.format == .pilotaRotation
            ? Set(plan.resolvedPilotaConfig.absentTeamNames)
            : Set<String>()

        return plan.teams.compactMap { team in
            guard !alreadyDisabled.contains(team.name) else { return nil }
            let absentInTeam = team.studentIDs.filter { absentStudentIDs.contains($0) }
            guard !absentInTeam.isEmpty else { return nil }
            let present = team.studentIDs.filter { !absentStudentIDs.contains($0) }
            guard present.count < minimumTeamSize else { return nil }
            return IncompleteTeamAlert(
                teamID: team.id,
                teamName: team.name,
                presentStudentIDs: present,
                absentStudentIDs: absentInTeam
            )
        }
    }

    /// Aplica una lista de acciones de reorganización por ausencias, actualiza los integrantes,
    /// desactiva los equipos vaciados y recalcula las rondas pendientes conservando las ya jugadas.
    @discardableResult
    static func apply(
        to plan: inout TournamentPlan,
        absentStudentIDs: Set<String>,
        actions: [TournamentAbsenceAction]
    ) throws -> TournamentAbsenceReorgSummary {
        var teamsByID = Dictionary(uniqueKeysWithValues: plan.teams.map { ($0.id, $0) })
        var disabledNames = plan.format == .pilotaRotation
            ? Set(plan.resolvedPilotaConfig.absentTeamNames)
            : Set<String>()
        var comodinStudents: [String] = []
        var scheduleNeedsRegen = false

        // Primero quitamos a los ausentes de los equipos donde no haya una sustitución explícita
        // (si hay sustitución, la acción se encarga de reemplazarlo directamente).
        let substitutedPairs: Set<String> = Set(actions.compactMap { action in
            if case .substitute(let absentID, _, let teamID) = action {
                return "\(teamID)::\(absentID)"
            }
            return nil
        })

        for (id, var team) in teamsByID {
            team.studentIDs.removeAll { studentID in
                absentStudentIDs.contains(studentID) && !substitutedPairs.contains("\(id)::\(studentID)")
            }
            teamsByID[id] = team
        }

        for action in actions {
            switch action {
            case .substitute(let absentID, let replacementID, let teamID):
                guard var team = teamsByID[teamID] else { continue }
                team.studentIDs.removeAll { $0 == absentID }
                if !team.studentIDs.contains(replacementID) {
                    team.studentIDs.append(replacementID)
                }
                teamsByID[teamID] = team

            case .autoPairAllSolos:
                let soloIDs = plan.teams.map(\.id).filter { id in
                    guard let t = teamsByID[id], !disabledNames.contains(t.name) else { return false }
                    return t.studentIDs.count == 1
                }
                var idx = 0
                while idx + 1 < soloIDs.count {
                    let targetID = soloIDs[idx]
                    let sourceID = soloIDs[idx + 1]
                    if var target = teamsByID[targetID], var source = teamsByID[sourceID], let moving = source.studentIDs.first {
                        target.studentIDs.append(moving)
                        source.studentIDs.removeAll()
                        teamsByID[targetID] = target
                        teamsByID[sourceID] = source
                        disabledNames.insert(source.name)
                        scheduleNeedsRegen = true
                    }
                    idx += 2
                }

            case .moveSoloToTeam(let studentID, let fromTeamID, let intoTeamID):
                guard fromTeamID != intoTeamID,
                      var source = teamsByID[fromTeamID],
                      var target = teamsByID[intoTeamID]
                else { continue }
                source.studentIDs.removeAll { $0 == studentID }
                if !target.studentIDs.contains(studentID) {
                    target.studentIDs.append(studentID)
                }
                teamsByID[fromTeamID] = source
                teamsByID[intoTeamID] = target
                if source.studentIDs.isEmpty {
                    disabledNames.insert(source.name)
                    scheduleNeedsRegen = true
                }

            case .assignAsComodin(let studentID, let fromTeamID):
                guard var source = teamsByID[fromTeamID] else { continue }
                source.studentIDs.removeAll { $0 == studentID }
                teamsByID[fromTeamID] = source
                if !comodinStudents.contains(studentID) { comodinStudents.append(studentID) }
                if source.studentIDs.isEmpty {
                    disabledNames.insert(source.name)
                    scheduleNeedsRegen = true
                }

            case .disableEmptyTeam(let teamID):
                guard let team = teamsByID[teamID] else { continue }
                disabledNames.insert(team.name)
                scheduleNeedsRegen = true
            }
        }

        // Cualquier equipo que haya quedado vacío se marca como desactivado.
        for team in plan.teams {
            if let updated = teamsByID[team.id], updated.studentIDs.isEmpty {
                disabledNames.insert(updated.name)
                scheduleNeedsRegen = true
            }
        }

        plan.teams = plan.teams.compactMap { teamsByID[$0.id] }
        plan.teamsEditedManually = true

        var preservedRounds = plan.savedSchedule.count
        var regeneratedRounds = 0

        let hasAnyResults = !plan.savedResults.isEmpty || !plan.savedKnockoutResults.isEmpty

        if scheduleNeedsRegen {
            if !hasAnyResults {
                // Antes de empezar el torneo: retiramos los equipos vaciados del plan por completo
                // y regeneramos el calendario limpio con los equipos activos restantes.
                plan.teams.removeAll { disabledNames.contains($0.name) }
                if plan.format == .pilotaRotation {
                    var config = plan.resolvedPilotaConfig
                    config.absentTeamNames.removeAll { disabledNames.contains($0) }
                    plan.pilotaConfig = config
                }
                let minTeams = plan.format == .pilotaRotation
                    ? PilotaPlanner.minimumTeams(requireOfficialPerCourt: plan.resolvedPilotaConfig.requireOfficialPerCourt)
                    : 2
                if plan.teamCount >= minTeams {
                    let fresh = try plan.generatedRounds()
                    plan.persistSchedule(fresh)
                    preservedRounds = 0
                    regeneratedRounds = fresh.count
                }
            } else if plan.format == .pilotaRotation {
                // Con rondas ya jugadas: conservamos los equipos en el historial, marcamos los vacíos
                // como ausentes y recalculamos únicamente las rondas pendientes.
                var config = plan.resolvedPilotaConfig
                config.absentTeamNames = Array(disabledNames).sorted()
                let summary = try PilotaReconfigurator.apply(
                    to: &plan,
                    venueCount: plan.venueCount,
                    matchDurationMinutes: plan.matchDurationMinutes,
                    transitionMinutes: plan.transitionMinutes,
                    config: config,
                    regenerateSchedule: true,
                    preservePlayedRounds: true
                )
                preservedRounds = summary.preservedRounds
                regeneratedRounds = summary.regeneratedRounds
            }
        }

        return TournamentAbsenceReorgSummary(
            disabledTeamNames: Array(disabledNames).sorted(),
            comodinStudentIDs: comodinStudents,
            preservedRounds: preservedRounds,
            regeneratedRounds: regeneratedRounds
        )
    }
}
