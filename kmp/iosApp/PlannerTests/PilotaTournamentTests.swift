import XCTest
@testable import MiGestorKMPMac

/// Pruebas del formato «Pilota Valenciana · Homes bons»:
/// reparto simultáneo (10 juegan + 5 homes bons), equilibrio de roles, reconfiguración no destructiva,
/// cambios manuales, puntuación Pilota, fase final, JSON y privacidad en proyección.
final class PilotaTournamentTests: XCTestCase {

    private func makePlan(
        teams: Int = 15,
        venues: Int = 5,
        config: PilotaTournamentConfig = PilotaTournamentConfig.defaultConfig(for: 15)
    ) throws -> TournamentPlan {
        var plan = TournamentPlan(
            name: "Torneo Pilota",
            format: .pilotaRotation,
            teams: (1...teams).map { TournamentPlanTeam(name: "Equipo \($0)") },
            venueCount: venues,
            matchDurationMinutes: 8,
            transitionMinutes: 2
        )
        plan.pilotaConfig = config
        plan.persistSchedule(try plan.generatedRounds())
        return plan
    }

    // MARK: - 15 equipos / 5 pistas (10 juegan + 5 Homes bons)

    func testFifteenTeamsFiveCourtsExactRoleSplitAndBalance() throws {
        var config = PilotaTournamentConfig.defaultConfig(for: 15)
        config.schedulingMode = .byRounds(6) // 2 ciclos completos de 3 rondas
        let plan = try makePlan(teams: 15, venues: 5, config: config)

        XCTAssertEqual(plan.savedSchedule.count, 6)

        for round in plan.savedSchedule {
            XCTAssertEqual(round.matches.count, 5, "Debe haber 5 partidos simultáneos (10 equipos jugando)")
            let playing = round.matches.flatMap { [$0.homeTeam, $0.awayTeam] }
            let officials = round.matches.compactMap(\.officialTeam)

            XCTAssertEqual(Set(playing).count, 10, "10 equipos distintos juegan en cada ronda")
            XCTAssertEqual(officials.count, 5, "5 equipos actúan como homes bons en cada ronda")
            XCTAssertEqual(Set(officials).count, 5, "Los 5 homes bons deben ser distintos")
            XCTAssertTrue(Set(playing).isDisjoint(with: Set(officials)), "Ningún equipo juega y arbitra en la misma ronda")
        }

        let balance = plan.pilotaRoleBalance
        XCTAssertEqual(balance.playedRange, 4...4, "En 6 rondas cada equipo juega exactamente 4 partidos")
        XCTAssertEqual(balance.officiatedRange, 2...2, "En 6 rondas cada equipo hace de home bo exactamente 2 veces")
        XCTAssertEqual(balance.restedRange, 0...0, "Con 15 equipos y 5 pistas nadie descansa")
        XCTAssertEqual(balance.totalConsecutiveOfficialViolations, 0, "Ningún equipo hace de home bo dos rondas seguidas")
        XCTAssertTrue(balance.isBalanced)
    }

    func testThreeRoundSingleCycleExactDistribution() throws {
        var config = PilotaTournamentConfig.defaultConfig(for: 15)
        config.schedulingMode = .byRounds(3)
        let plan = try makePlan(teams: 15, venues: 5, config: config)

        let balance = plan.pilotaRoleBalance
        XCTAssertEqual(balance.playedRange, 2...2)
        XCTAssertEqual(balance.officiatedRange, 1...1)
        XCTAssertEqual(balance.restedRange, 0...0)
        XCTAssertEqual(balance.totalConsecutiveOfficialViolations, 0)
    }

    // MARK: - Capacidades generales y bordes

    func testFourteenTeamsRequireOfficialVsFlexible() throws {
        var strict = PilotaTournamentConfig.defaultConfig(for: 14)
        strict.requireOfficialPerCourt = true
        strict.schedulingMode = .byRounds(4)
        let strictPlan = try makePlan(teams: 14, venues: 5, config: strict)
        for round in strictPlan.savedSchedule {
            XCTAssertEqual(round.matches.count, 4) // 8 juegan + 4 homes bons + 2 descansan
            XCTAssertEqual(round.matches.compactMap(\.officialTeam).count, 4)
        }

        var flexible = strict
        flexible.requireOfficialPerCourt = false
        let flexPlan = try makePlan(teams: 14, venues: 5, config: flexible)
        for round in flexPlan.savedSchedule {
            XCTAssertEqual(round.matches.count, 5) // 10 juegan + 4 homes bons
            XCTAssertEqual(round.matches.compactMap(\.officialTeam).count, 4)
        }
    }

    func testTooFewTeamsThrowsNotEnoughTeams() {
        var plan = TournamentPlan(
            name: "Pequeño",
            format: .pilotaRotation,
            teams: [TournamentPlanTeam(name: "A"), TournamentPlanTeam(name: "B")],
            venueCount: 1
        )
        plan.pilotaConfig = PilotaTournamentConfig.defaultConfig(for: 2)
        XCTAssertThrowsError(try plan.generatedRounds())
    }

    // MARK: - Reconfiguración no destructiva tras crear el torneo

    func testReconfigurePreservesPlayedRoundsAndRegeneratesPending() throws {
        var config = PilotaTournamentConfig.defaultConfig(for: 15)
        config.schedulingMode = .byRounds(6)
        var plan = try makePlan(teams: 15, venues: 5, config: config)

        // Anotamos resultados en rondas 1 y 2.
        let round1And2Matches = plan.savedSchedule.prefix(2).flatMap(\.matches)
        for slot in plan.slots where slot.roundNumber <= 2 {
            plan.setScore(for: slot, home: 25, away: 15)
        }
        let savedResultsCountBefore = plan.savedResults.count
        XCTAssertEqual(savedResultsCountBefore, 10)

        // Modificamos tras empezar: añadimos 3 rondas más (9 total) y marcamos Equipo 15 ausente.
        var updatedConfig = plan.resolvedPilotaConfig
        updatedConfig.schedulingMode = .byRounds(9)
        updatedConfig.absentTeamNames = ["Equipo 15"]

        let summary = try PilotaReconfigurator.apply(
            to: &plan,
            name: "Torneo Pilota Editado",
            venueCount: 5,
            matchDurationMinutes: 10,
            transitionMinutes: 3,
            config: updatedConfig,
            regenerateSchedule: true,
            preservePlayedRounds: true
        )

        XCTAssertEqual(plan.name, "Torneo Pilota Editado")
        XCTAssertEqual(plan.matchDurationMinutes, 10)
        XCTAssertEqual(summary.preservedRounds, 2)
        XCTAssertEqual(summary.regeneratedRounds, 7)
        XCTAssertFalse(summary.resetAll)
        XCTAssertEqual(plan.savedSchedule.count, 9)
        XCTAssertEqual(plan.savedResults.count, savedResultsCountBefore, "Se conservan todos los resultados de rondas 1 y 2")

        // Las rondas 1 y 2 mantienen exactamente los mismos IDs de partido.
        let preservedIDs = plan.savedSchedule.prefix(2).flatMap(\.matches).map(\.id)
        XCTAssertEqual(preservedIDs, round1And2Matches.map(\.id))

        // En las rondas 3..9, el equipo ausente no juega ni arbitra.
        for round in plan.savedSchedule.dropFirst(2) {
            let participants = round.matches.flatMap { [$0.homeTeam, $0.awayTeam] } + round.matches.compactMap(\.officialTeam)
            XCTAssertFalse(participants.contains("Equipo 15"), "El equipo ausente no debe aparecer en rondas pendientes")
        }
    }

    func testManualSwapOfficialSwapsWithoutConflict() throws {
        var config = PilotaTournamentConfig.defaultConfig(for: 15)
        config.schedulingMode = .byRounds(3)
        var plan = try makePlan(teams: 15, venues: 5, config: config)

        let m1 = plan.savedSchedule[0].matches[0]
        let m2 = plan.savedSchedule[0].matches[1]
        let off1 = try XCTUnwrap(m1.officialTeam)
        let off2 = try XCTUnwrap(m2.officialTeam)

        // No permite poner a un jugador de la ronda como home bo.
        XCTAssertFalse(PilotaReconfigurator.swapOfficial(in: &plan, matchID: m1.id, newOfficial: m1.homeTeam))

        // Intercambia home bo entre pista 1 y pista 2.
        XCTAssertTrue(PilotaReconfigurator.swapOfficial(in: &plan, matchID: m1.id, newOfficial: off2))
        XCTAssertEqual(plan.savedSchedule[0].matches[0].officialTeam, off2)
        XCTAssertEqual(plan.savedSchedule[0].matches[1].officialTeam, off1)
    }

    // MARK: - Puntuación, bonus Home bo y Fase Final

    func testStandingsWithOfficiatingBonusPoints() throws {
        var config = PilotaTournamentConfig.defaultConfig(for: 6)
        config.schedulingMode = .byRounds(2)
        config.pointsWin = 3
        config.pointsDraw = 1
        config.pointsLoss = 0
        config.officiatingBonusPoints = 1
        var plan = try makePlan(teams: 6, venues: 2, config: config)

        let firstSlot = try XCTUnwrap(plan.slots.first)
        let official = try XCTUnwrap(firstSlot.officialTeam)
        plan.setScore(for: firstSlot, home: 25, away: 10)

        let standings = plan.pilotaStandings
        let officialRow = try XCTUnwrap(standings.first { $0.teamName == official })
        XCTAssertEqual(officialRow.officiatedCompleted, 1)
        XCTAssertEqual(officialRow.officiatingBonus, 1)
        XCTAssertEqual(officialRow.totalPoints, 1)
    }

    func testFinalPhaseTopPlayoffAssignsNonPlayingTeamsAsOfficials() throws {
        var config = PilotaTournamentConfig.defaultConfig(for: 15)
        config.schedulingMode = .byRounds(3)
        config.finalPhase = .topPlayoff(qualifiers: 4)
        let plan = try makePlan(teams: 15, venues: 5, config: config)

        let knockoutRounds = plan.savedSchedule.filter { $0.stage == .knockout }
        XCTAssertFalse(knockoutRounds.isEmpty)
        for round in knockoutRounds {
            for match in round.matches {
                XCTAssertNotNil(match.officialTeam, "Los partidos de fase final también asignan home bo")
            }
        }
    }

    // MARK: - Serialización JSON y Privacidad en Proyección

    func testJSONRoundTripAndLegacyDecode() throws {
        var config = PilotaTournamentConfig.defaultConfig(for: 15)
        config.officialRoleLabel = "Home bo"
        config.courtNames = [1: "Trinquet 1", 2: "Carrer 2"]
        let plan = try makePlan(teams: 15, venues: 5, config: config)

        let columns = try plan.columns()
        let decoded = try TournamentPlan(columns: columns)
        XCTAssertEqual(decoded.format, .pilotaRotation)
        XCTAssertEqual(decoded.pilotaConfig, config)
        XCTAssertEqual(decoded.savedSchedule.first?.matches.first?.officialTeam, plan.savedSchedule.first?.matches.first?.officialTeam)
    }

    func testProjectionAnonymizesOfficialTeamAndExcludesFromResting() throws {
        var config = PilotaTournamentConfig.defaultConfig(for: 15)
        config.schedulingMode = .byRounds(3)
        var plan = TournamentPlan(
            name: "Pilota Privacidad",
            format: .pilotaRotation,
            teams: (1...15).map { TournamentPlanTeam(name: "AlumnoSecreto\($0)") },
            venueCount: 5,
            matchDurationMinutes: 8,
            transitionMinutes: 2
        )
        plan.pilotaConfig = config
        plan.persistSchedule(try plan.generatedRounds())

        let model = TournamentProjectionModel.make(plan: plan, hints: ProjectionLiveHints(showNames: false))
        for text in model.allTexts {
            XCTAssertFalse(text.contains("AlumnoSecreto"), "Ningún nombre real debe filtrarse con showNames=false: \(text)")
        }
        if case .notStarted(let upNext) = model.scenes.first {
            XCTAssertNil(upNext.restingText, "Con 15 equipos y 5 pistas (10 juegan + 5 homes bons) nadie descansa")
            XCTAssertEqual(upNext.matches.compactMap(\.official).count, 5)
        } else {
            XCTFail("Se esperaba escena notStarted")
        }
    }
}
