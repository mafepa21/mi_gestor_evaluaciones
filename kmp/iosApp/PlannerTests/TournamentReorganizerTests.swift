import XCTest
@testable import MiGestorKMPMac

/// Pruebas de cambio de formato tras la creación (`TournamentFormatSwitcher`)
/// y reorganización rápida por ausencias el día del torneo (`TournamentAbsenceReorganizer`).
final class TournamentReorganizerTests: XCTestCase {

    private func makePairedPilotaPlan(teamCount: Int = 15, venues: Int = 5, rounds: Int = 6) throws -> TournamentPlan {
        let teams = (1...teamCount).map { idx in
            TournamentPlanTeam(
                id: "team-\(idx)",
                name: "Equipo \(idx)",
                studentIDs: ["s\(idx)a", "s\(idx)b"]
            )
        }
        var config = PilotaTournamentConfig.defaultConfig(for: teamCount)
        config.schedulingMode = .byRounds(rounds)
        var plan = TournamentPlan(
            name: "Pilota Clase",
            format: .pilotaRotation,
            teams: teams,
            venueCount: venues,
            matchDurationMinutes: 8,
            transitionMinutes: 2
        )
        plan.pilotaConfig = config
        plan.persistSchedule(try plan.generatedRounds())
        return plan
    }

    // MARK: - Cambio de formato tras crear

    func testSwitchFormatFromRoundRobinToPilotaBeforeStart() throws {
        var plan = TournamentPlan(
            name: "Torneo 15",
            format: .roundRobin,
            teams: (1...15).map { TournamentPlanTeam(name: "Equipo \($0)") },
            venueCount: 2
        )
        plan.persistSchedule(try plan.generatedRounds())

        var pilotaCfg = PilotaTournamentConfig.defaultConfig(for: 15)
        pilotaCfg.schedulingMode = .byRounds(3)
        let input = TournamentFormatSwitchInput(
            name: "Torneo 15 Pilota",
            format: .pilotaRotation,
            venueCount: 5,
            matchDurationMinutes: 8,
            transitionMinutes: 2,
            pilotaConfig: pilotaCfg
        )
        XCTAssertFalse(TournamentFormatSwitcher.requiresReset(plan: plan, to: .pilotaRotation, newPilotaConfig: pilotaCfg))

        let result = try TournamentFormatSwitcher.apply(to: &plan, input: input, preservePlayedRounds: true)
        XCTAssertTrue(result.formatChanged)
        XCTAssertEqual(plan.format, .pilotaRotation)
        XCTAssertEqual(plan.savedSchedule.count, 3)
        XCTAssertEqual(plan.savedSchedule[0].matches.compactMap(\.officialTeam).count, 5)
    }

    func testSwitchFromRoundRobinToPilotaPreservesPlayedRounds() throws {
        var plan = TournamentPlan(
            name: "Liga a Pilota",
            format: .roundRobin,
            teams: (1...6).map { TournamentPlanTeam(name: "Equipo \($0)") },
            venueCount: 2
        )
        plan.persistSchedule(try plan.generatedRounds())

        // Jugamos la ronda 1 en formato Liga.
        for slot in plan.slots where slot.roundNumber == 1 {
            plan.setScore(for: slot, home: 15, away: 10)
        }
        let round1MatchIDs = plan.savedSchedule[0].matches.map(\.id)

        var pilotaCfg = PilotaTournamentConfig.defaultConfig(for: 6)
        pilotaCfg.schedulingMode = .byRounds(4)
        XCTAssertFalse(TournamentFormatSwitcher.requiresReset(plan: plan, to: .pilotaRotation, newPilotaConfig: pilotaCfg))

        let result = try TournamentFormatSwitcher.apply(
            to: &plan,
            input: TournamentFormatSwitchInput(
                name: plan.name,
                format: .pilotaRotation,
                venueCount: 2,
                matchDurationMinutes: 8,
                transitionMinutes: 2,
                pilotaConfig: pilotaCfg
            ),
            preservePlayedRounds: true
        )

        XCTAssertTrue(result.formatChanged)
        XCTAssertEqual(result.preservedRounds, 1)
        XCTAssertEqual(result.regeneratedRounds, 3)
        XCTAssertFalse(result.clearedResults)
        XCTAssertEqual(plan.savedSchedule[0].matches.map(\.id), round1MatchIDs)
        // Las rondas pendientes ya llevan «homes bons».
        XCTAssertEqual(plan.savedSchedule[1].matches.compactMap(\.officialTeam).count, 2)
    }

    func testSwitchToKnockoutWithResultsRequiresReset() throws {
        var plan = try makePairedPilotaPlan(teamCount: 6, venues: 2, rounds: 3)
        let firstSlot = try XCTUnwrap(plan.slots.first)
        plan.setScore(for: firstSlot, home: 25, away: 15)

        XCTAssertTrue(TournamentFormatSwitcher.requiresReset(plan: plan, to: .knockout, newPilotaConfig: .defaultConfig()))

        let result = try TournamentFormatSwitcher.apply(
            to: &plan,
            input: TournamentFormatSwitchInput(
                name: plan.name,
                format: .knockout,
                venueCount: 2,
                matchDurationMinutes: 8,
                transitionMinutes: 2
            ),
            preservePlayedRounds: false
        )
        XCTAssertTrue(result.clearedResults)
        XCTAssertEqual(plan.format, .knockout)
        XCTAssertTrue(plan.savedResults.isEmpty)
        XCTAssertFalse(plan.savedSchedule.isEmpty)
    }

    // MARK: - Ausencias el día del torneo (evitar 2 vs 1)

    func testTwoSickStudentsInDifferentPairsAutoPairIntoFullPair() throws {
        var plan = try makePairedPilotaPlan(teamCount: 15, venues: 5, rounds: 6)
        // Faltan s1b (Equipo 1) y s2b (Equipo 2) -> quedan solos s1a y s2a.
        let absents: Set<String> = ["s1b", "s2b"]
        let alerts = TournamentAbsenceReorganizer.analyze(plan: plan, absentStudentIDs: absents, minimumTeamSize: 2)
        XCTAssertEqual(alerts.count, 2)
        XCTAssertTrue(alerts.allSatisfy(\.isSolo))

        let summary = try TournamentAbsenceReorganizer.apply(
            to: &plan,
            absentStudentIDs: absents,
            actions: [.autoPairAllSolos]
        )

        // Equipo 1 ahora tiene a s1a y s2a (pareja completa); Equipo 2 queda eliminado del plan al no haber resultados.
        let team1 = try XCTUnwrap(plan.teams.first { $0.id == "team-1" })
        XCTAssertEqual(Set(team1.studentIDs), Set(["s1a", "s2a"]))
        XCTAssertNil(plan.teams.first { $0.id == "team-2" })
        XCTAssertEqual(plan.teams.count, 14)
        XCTAssertEqual(summary.disabledTeamNames, ["Equipo 2"])

        // Ningún partido del calendario incluye al equipo desactivado.
        for round in plan.savedSchedule {
            let names = round.matches.flatMap { [$0.homeTeam, $0.awayTeam] } + round.matches.compactMap(\.officialTeam)
            XCTAssertFalse(names.contains("Equipo 2"))
        }
    }

    func testOneSickStudentMovesSoloToRotatingTrioAndPreservesPlayedRounds() throws {
        var plan = try makePairedPilotaPlan(teamCount: 15, venues: 5, rounds: 6)
        // Jugamos la ronda 1 antes de que un alumno se lesione o falte.
        for slot in plan.slots where slot.roundNumber == 1 {
            plan.setScore(for: slot, home: 25, away: 20)
        }
        let round1IDs = plan.savedSchedule[0].matches.map(\.id)

        // Falta s3b -> queda solo s3a en Equipo 3. Lo movemos a Equipo 4 (trío rotativo).
        let absents: Set<String> = ["s3b"]
        let summary = try TournamentAbsenceReorganizer.apply(
            to: &plan,
            absentStudentIDs: absents,
            actions: [.moveSoloToTeam(studentID: "s3a", fromTeamID: "team-3", intoTeamID: "team-4")]
        )

        let team3 = try XCTUnwrap(plan.teams.first { $0.id == "team-3" })
        let team4 = try XCTUnwrap(plan.teams.first { $0.id == "team-4" })
        XCTAssertTrue(team3.studentIDs.isEmpty)
        XCTAssertEqual(Set(team4.studentIDs), Set(["s4a", "s4b", "s3a"]))
        XCTAssertEqual(summary.preservedRounds, 1)
        XCTAssertEqual(summary.regeneratedRounds, 5)
        XCTAssertEqual(plan.savedSchedule[0].matches.map(\.id), round1IDs)
        XCTAssertEqual(plan.savedResults.count, 5)

        for round in plan.savedSchedule.dropFirst(1) {
            let names = round.matches.flatMap { [$0.homeTeam, $0.awayTeam] } + round.matches.compactMap(\.officialTeam)
            XCTAssertFalse(names.contains("Equipo 3"))
        }
    }

    func testSubstituteWithUnassignedStudentPreservesEntireSchedule() throws {
        var plan = try makePairedPilotaPlan(teamCount: 15, venues: 5, rounds: 3)
        let originalSchedule = plan.savedSchedule

        let summary = try TournamentAbsenceReorganizer.apply(
            to: &plan,
            absentStudentIDs: ["s5b"],
            actions: [.substitute(absentStudentID: "s5b", withStudentID: "reserve1", inTeamID: "team-5")]
        )

        let team5 = try XCTUnwrap(plan.teams.first { $0.id == "team-5" })
        XCTAssertEqual(Set(team5.studentIDs), Set(["s5a", "reserve1"]))
        XCTAssertTrue(summary.disabledTeamNames.isEmpty)
        XCTAssertEqual(summary.regeneratedRounds, 0)
        XCTAssertEqual(plan.savedSchedule, originalSchedule)
    }

    func testAssignSoloAsComodinDisablesIncompleteTeam() throws {
        var plan = try makePairedPilotaPlan(teamCount: 15, venues: 5, rounds: 3)

        let summary = try TournamentAbsenceReorganizer.apply(
            to: &plan,
            absentStudentIDs: ["s7b"],
            actions: [.assignAsComodin(studentID: "s7a", fromTeamID: "team-7")]
        )

        XCTAssertEqual(summary.comodinStudentIDs, ["s7a"])
        XCTAssertEqual(summary.disabledTeamNames, ["Equipo 7"])
        XCTAssertNil(plan.teams.first { $0.id == "team-7" })
        XCTAssertEqual(plan.teams.count, 14)
    }
}
