import SwiftUI

/// Hoja «¿Falta alguien hoy?»: ajuste rápido de ausencias el día del torneo.
/// Evita partidos desiguales (2 vs 1 en Pilota Valenciana) reorganizando integrantes,
/// desactivando equipos vaciados y recalculando solo las rondas pendientes en un toque.
struct SdaTournamentAbsenceSheet: View {
    @ObservedObject var store: SdaTournamentStore
    /// Alumnos del curso `(id, nombre)` ya cargados por la vista padre.
    let students: [(id: String, name: String)]
    /// Nombres de pila para actualizar automáticamente nombres de equipo tipo «Ana y Luis».
    var firstNames: [String: String] = [:]

    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""
    @State private var absentStudentIDs = Set<String>()
    @State private var autoPairSolos = true
    /// Resolución elegida por cada equipo incompleto que siga necesitando decisión manual.
    @State private var soloChoiceByTeamID: [String: SoloResolution] = [:]
    @State private var errorMessage: String?

    private enum SoloResolution: Hashable {
        case moveToTeam(String)
        case substitute(String)
        case comodin
    }

    private var plan: TournamentPlan { store.plan }

    private var activeTeams: [TournamentPlanTeam] {
        let disabled = plan.format == .pilotaRotation
            ? Set(plan.resolvedPilotaConfig.absentTeamNames)
            : Set<String>()
        return plan.teams.filter { !disabled.contains($0.name) && !$0.studentIDs.isEmpty }
    }

    private var unassignedStudents: [(id: String, name: String)] {
        let used = Set(plan.teams.flatMap(\.studentIDs))
        return students
            .filter { !used.contains($0.id) && !absentStudentIDs.contains($0.id) }
            .map { (id: $0.id, name: SdaTournamentMembersSheet.displayName($0.name)) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func displayName(for studentID: String) -> String {
        students.first(where: { $0.id == studentID })
            .map { SdaTournamentMembersSheet.displayName($0.name) }
            ?? SdaResolvedTeam.missingStudentName
    }

    private var filteredTeams: [TournamentPlanTeam] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return activeTeams }
        return activeTeams.filter { team in
            if team.name.lowercased().contains(query) { return true }
            return team.studentIDs.contains { displayName(for: $0).lowercased().contains(query) }
        }
    }

    private var incompleteAlerts: [IncompleteTeamAlert] {
        TournamentAbsenceReorganizer.analyze(
            plan: plan,
            absentStudentIDs: absentStudentIDs,
            minimumTeamSize: 2
        )
    }

    private var soloAlerts: [IncompleteTeamAlert] {
        incompleteAlerts.filter(\.isSolo)
    }

    /// Equipos con 1 jugador que NO se emparejan solos automáticamente (p. ej. el impar sobrante o si auto-emparejar está apagado).
    private var unresolvedSoloAlerts: [IncompleteTeamAlert] {
        if autoPairSolos, soloAlerts.count >= 2 {
            // Si hay un número impar de solos, solo el último queda pendiente de asignar.
            return soloAlerts.count.isMultiple(of: 2) ? [] : [soloAlerts.last!]
        }
        return soloAlerts
    }

    /// Equipos válidos a los que se puede mover un jugador que quedó solo (trío rotativo).
    private func targetTeams(excluding teamID: String) -> [TournamentPlanTeam] {
        let incompleteIDs = Set(incompleteAlerts.map(\.teamID))
        return activeTeams.filter { $0.id != teamID && !incompleteIDs.contains($0.id) }
    }

    private func defaultResolution(for alert: IncompleteTeamAlert) -> SoloResolution {
        if let existing = soloChoiceByTeamID[alert.teamID] { return existing }
        if let target = targetTeams(excluding: alert.teamID).first {
            return .moveToTeam(target.id)
        }
        if let sub = unassignedStudents.first {
            return .substitute(sub.id)
        }
        return .comodin
    }

    /// Cuántos equipos activos quedarán tras aplicar las resoluciones actuales.
    private var projectedActiveTeamCount: Int {
        var removed = incompleteAlerts.filter(\.isEmpty).count
        if autoPairSolos, soloAlerts.count >= 2 {
            removed += soloAlerts.count / 2
        }
        for alert in unresolvedSoloAlerts {
            switch defaultResolution(for: alert) {
            case .moveToTeam, .comodin: removed += 1
            case .substitute: break
            }
        }
        return max(0, activeTeams.count - removed)
    }

    private var canApply: Bool {
        !absentStudentIDs.isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                introSection
                if !incompleteAlerts.isEmpty {
                    resolutionsSection
                }
                studentsChecklistSection
                if let errorMessage {
                    Section {
                        LearningSituationInlineNotice(kind: .error, message: errorMessage)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("¿Falta alguien hoy?")
            .appInlineNavigationBarTitleDisplayMode()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Aplicar") { applyReorganization() }
                        .disabled(!canApply)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 620)
        #else
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        #endif
    }

    // MARK: - Secciones

    private var introSection: some View {
        Section {
            Label(
                "Toca a quien falte hoy. Si un equipo queda con 1 solo jugador (evitando un 2 vs 1), podrás emparejarlo, sumarlo a otro equipo como trío rotativo o dejarlo de \(plan.officialRoleLabel) fijo.",
                systemImage: "person.fill.questionmark"
            )
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
    }

    private var resolutionsSection: some View {
        Section {
            if soloAlerts.count >= 2 {
                let pairsCount = soloAlerts.count / 2
                Toggle(isOn: $autoPairSolos) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Emparejar solos automáticamente")
                            .font(.body.weight(.semibold))
                        Text("Forma \(sdaPlural(pairsCount, "pareja nueva", "parejas nuevas")) con los jugadores que quedaron solos y desactiva \(sdaPlural(pairsCount, "equipo vacío", "equipos vacíos")).")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            ForEach(unresolvedSoloAlerts) { alert in
                soloResolutionRow(alert)
            }

            let emptyAlerts = incompleteAlerts.filter(\.isEmpty)
            if !emptyAlerts.isEmpty {
                LearningSituationInlineNotice(
                    kind: .info,
                    message: "Sin integrantes hoy (se desactivan en rondas pendientes): \(emptyAlerts.map(\.teamName).joined(separator: ", "))."
                )
            }

            let locked = PilotaReconfigurator.lockedLeagueRoundCount(in: plan)
            if plan.format == .pilotaRotation,
               let calc = PilotaPlanner.calculate(
                   PilotaPlanInput(
                       teamCount: projectedActiveTeamCount,
                       venueCount: plan.venueCount,
                       matchMinutes: plan.matchDurationMinutes,
                       transitionMinutes: plan.transitionMinutes,
                       config: plan.resolvedPilotaConfig
                   )
               ) {
                let scheduleNote = locked > 0
                    ? "Se conservan \(sdaPlural(locked, "ronda ya jugada", "rondas ya jugadas")) y se recalculan las pendientes."
                    : "El calendario y los equipos se reorganizan automáticamente."
                LearningSituationInlineNotice(
                    kind: .info,
                    message: "Quedarán \(projectedActiveTeamCount) equipos activos (\(calc.activeCourts) pistas · \(calc.playingPerRound) juegan · \(calc.officialsPerRound) \(plan.officialRoleLabel) · \(calc.restingPerRound) descansan). \(scheduleNote)"
                )
            } else if plan.format == .pilotaRotation, locked > 0 {
                Text("Se conservan las \(sdaPlural(locked, "ronda ya jugada", "rondas ya jugadas")) y se recalculan las pendientes.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Reorganización automática (\(incompleteAlerts.count))")
        }
    }

    private func soloResolutionRow(_ alert: IncompleteTeamAlert) -> some View {
        let soloID = alert.presentStudentIDs.first ?? ""
        let soloName = displayName(for: soloID)
        let current = defaultResolution(for: alert)
        let targets = targetTeams(excluding: alert.teamID)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(alert.teamName)
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 8)
                Text("Queda solo: \(soloName)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.orange)
            }

            Picker("Qué hacer con \(soloName)", selection: Binding(
                get: { current },
                set: { soloChoiceByTeamID[alert.teamID] = $0 }
            )) {
                if !targets.isEmpty {
                    ForEach(targets) { target in
                        Text("Sumar a \(target.name) (trío rotativo)")
                            .tag(SoloResolution.moveToTeam(target.id))
                    }
                }
                ForEach(unassignedStudents, id: \.id) { sub in
                    Text("Sustituir ausente por \(sub.name)")
                        .tag(SoloResolution.substitute(sub.id))
                }
                Text("Dejar de \(plan.officialRoleLabel) / comodín hoy")
                    .tag(SoloResolution.comodin)
            }
            .labelsHidden()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 4)
    }

    private var studentsChecklistSection: some View {
        Section {
            TextField("Buscar alumno o equipo…", text: $searchText)
                .frame(minHeight: 40)

            ForEach(filteredTeams) { team in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(team.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        let remaining = team.studentIDs.filter { !absentStudentIDs.contains($0) }.count
                        if remaining < team.studentIDs.count {
                            Text(remaining < 2 ? "\(remaining) presente · Incompleto" : "\(remaining) presentes")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(remaining < 2 ? .orange : .secondary)
                        }
                    }

                    ForEach(team.studentIDs, id: \.self) { studentID in
                        let isAbsent = absentStudentIDs.contains(studentID)
                        Button {
                            if isAbsent {
                                absentStudentIDs.remove(studentID)
                            } else {
                                absentStudentIDs.insert(studentID)
                            }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: isAbsent ? "person.fill.xmark" : "checkmark.circle")
                                    .foregroundStyle(isAbsent ? .red : .secondary)
                                    .frame(width: 24)
                                Text(displayName(for: studentID))
                                    .foregroundStyle(isAbsent ? .secondary : .primary)
                                    .strikethrough(isAbsent)
                                Spacer(minLength: 8)
                                if isAbsent {
                                    Text("Falta")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.red)
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
            }
        } header: {
            Text("Marca ausencias de hoy (\(absentStudentIDs.count))")
        }
    }

    // MARK: - Aplicar

    private func applyReorganization() {
        errorMessage = nil
        var actions: [TournamentAbsenceAction] = []

        if autoPairSolos, soloAlerts.count >= 2 {
            actions.append(.autoPairAllSolos)
        }

        for alert in unresolvedSoloAlerts {
            let soloID = alert.presentStudentIDs.first ?? ""
            let resolution = defaultResolution(for: alert)
            switch resolution {
            case .moveToTeam(let targetTeamID):
                actions.append(.moveSoloToTeam(studentID: soloID, fromTeamID: alert.teamID, intoTeamID: targetTeamID))
            case .substitute(let subID):
                if let absentID = alert.absentStudentIDs.first {
                    actions.append(.substitute(absentStudentID: absentID, withStudentID: subID, inTeamID: alert.teamID))
                }
            case .comodin:
                actions.append(.assignAsComodin(studentID: soloID, fromTeamID: alert.teamID))
            }
        }

        for empty in incompleteAlerts where empty.isEmpty {
            actions.append(.disableEmptyTeam(teamID: empty.teamID))
        }

        do {
            try store.mutateThrowing { current in
                let beforeTeams = current.teams
                let summary = try TournamentAbsenceReorganizer.apply(
                    to: &current,
                    absentStudentIDs: absentStudentIDs,
                    actions: actions
                )
                if !firstNames.isEmpty {
                    current.renameAutoNamedTeams(previous: beforeTeams, firstNames: firstNames)
                }
                // Si alguien quedó como comodín / Home bo fijo, lo apuntamos en las notas del torneo para tenerlo a mano.
                if !summary.comodinStudentIDs.isEmpty {
                    var existing = current.notes ?? []
                    for sid in summary.comodinStudentIDs {
                        let studentName = displayName(for: sid)
                        let note = TournamentNote(
                            kind: .student,
                            text: "\(current.officialRoleLabel) / comodín fijo hoy por ausencia de su pareja.",
                            studentID: sid,
                            studentName: studentName
                        )
                        existing.append(note)
                    }
                    current.notes = existing
                }
            }
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
