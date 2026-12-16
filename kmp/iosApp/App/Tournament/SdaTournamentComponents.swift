import SwiftUI
import MiGestorKit

// Piezas pequeñas compartidas por las pantallas de torneos de la SdA.

// MARK: - Estado

extension TournamentPlanStatus {
    var sdaTint: Color {
        switch self {
        case .draft: return .secondary
        case .scheduled: return EvaluationDesign.accent
        case .live: return IOSAppStyle.success
        case .finished: return .secondary
        }
    }
}

struct SdaStatusBadge: View {
    let status: TournamentPlanStatus

    var body: some View {
        // El texto va en color de sistema (contraste suficiente en claro y oscuro); el color
        // del estado solo lo lleva el punto, que además es decorativo.
        HStack(spacing: 6) {
            Circle()
                .fill(status.sdaTint)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
            Text(status.title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(status == .finished || status == .draft ? Color.secondary : Color.primary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(status.sdaTint.opacity(0.14), in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Estado: \(status.title)")
    }
}

// MARK: - Contador con menos y más

/// Fila «título + − valor +» con botones de 44 pt. Para VoiceOver es un único control ajustable.
struct SdaStepperRow: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    var unit: String = ""
    var step: Int = 1
    @ScaledMetric(relativeTo: .body) private var tapSize: CGFloat = 44

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                titleText
                controls
            }
            VStack(alignment: .leading, spacing: 8) {
                titleText
                controls
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(unit.isEmpty ? "\(value)" : "\(value) \(unit)")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: change(by: step)
            case .decrement: change(by: -step)
            @unknown default: break
            }
        }
    }

    private var titleText: some View {
        Text(title)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var controls: some View {
        HStack(spacing: 8) {
            Button { change(by: -step) } label: {
                Image(systemName: "minus")
                    .frame(minWidth: tapSize, minHeight: tapSize)
                    .contentShape(Rectangle())
            }
            .accessibilityHidden(true)
            .disabled(value <= range.lowerBound)
            Text("\(value)")
                .font(.body.weight(.semibold).monospacedDigit())
                .frame(minWidth: 32)
            Button { change(by: step) } label: {
                Image(systemName: "plus")
                    .frame(minWidth: tapSize, minHeight: tapSize)
                    .contentShape(Rectangle())
            }
            .accessibilityHidden(true)
            .disabled(value >= range.upperBound)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
    }

    private func change(by delta: Int) {
        value = min(max(value + delta, range.lowerBound), range.upperBound)
    }
}

// MARK: - Partido

/// Partido en calendario y cuadro: pista, equipos y marcador. Toda la fila es un botón.
struct SdaMatchRow: View {
    let venue: Int
    var courtTitle: String? = nil
    var officialBadge: String? = nil
    let home: String
    let away: String
    let score: ScheduleMatchScore?
    let isEnabled: Bool
    let action: () -> Void
    @ScaledMetric(relativeTo: .body) private var tapSize: CGFloat = 44

    private var resolvedCourtTitle: String {
        courtTitle ?? "Pista \(venue)"
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(resolvedCourtTitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let officialBadge {
                        Spacer(minLength: 8)
                        Text(officialBadge)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.12), in: Capsule())
                            .lineLimit(1)
                    }
                }
                HStack(alignment: .center, spacing: 8) {
                    Text(home)
                        .fontWeight(score?.winningSide == .home ? .bold : .regular)
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    Text(score?.scoreText ?? "vs")
                        .font(.body.weight(.semibold).monospacedDigit())
                        .foregroundStyle(score == nil ? .secondary : .primary)
                        .layoutPriority(1)
                        .frame(minWidth: 56)
                    Text(away)
                        .fontWeight(score?.winningSide == .away ? .bold : .regular)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .foregroundStyle(isEnabled ? Color.primary : Color.secondary)
            .frame(maxWidth: .infinity, minHeight: tapSize, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityHint(isEnabled ? "Toca para registrar o cambiar el resultado." : "Aún no se conocen los dos equipos.")
    }

    private var accessibilityText: String {
        var text = "\(resolvedCourtTitle). \(home) contra \(away)."
        if let officialBadge {
            text += " \(officialBadge)."
        }
        if let score {
            text += " Resultado: \(score.homeScore) a \(score.awayScore)."
        } else {
            text += " Sin resultado."
        }
        return text
    }
}

// MARK: - Clasificación

struct SdaStandingsTable: View {
    let standings: [Standing]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            wideTable
            compactList
        }
    }

    private var wideTable: some View {
        Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 0) {
            GridRow {
                Text("#").gridColumnAlignment(.leading)
                Text("Equipo").gridColumnAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                Text("PJ")
                Text("V")
                Text("E")
                Text("D")
                Text("Pts")
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
            ForEach(Array(standings.enumerated()), id: \.element.id) { index, standing in
                Divider()
                GridRow {
                    Text("\(index + 1)").gridColumnAlignment(.leading)
                    Text(standing.teamName)
                        .fontWeight(index == 0 && standing.played > 0 ? .bold : .regular)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("\(standing.played)")
                    Text("\(standing.wins)")
                    Text("\(standing.draws)")
                    Text("\(standing.losses)")
                    Text("\(standing.points)").fontWeight(.bold)
                }
                .font(.body.monospacedDigit())
                .frame(minHeight: 44)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(spoken(standing, position: index + 1))
            }
        }
    }

    private var compactList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(standings.enumerated()), id: \.element.id) { index, standing in
                if index > 0 { Divider() }
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(index + 1). \(standing.teamName)")
                        .fontWeight(.semibold)
                    Text("\(standing.points) pts · PJ \(standing.played) · V \(standing.wins) · E \(standing.draws) · D \(standing.losses)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(.vertical, 4)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(spoken(standing, position: index + 1))
            }
        }
    }

    private func spoken(_ standing: Standing, position: Int) -> String {
        "Puesto \(position), \(standing.teamName). \(standing.points) puntos. "
            + "\(standing.played) jugados, \(standing.wins) ganados, \(standing.draws) empatados, \(standing.losses) perdidos."
    }
}

// MARK: - Gestionar grupos desde Torneos

/// Abre desde Torneos el mismo tablero de grupos del Cuaderno, para el curso del torneo.
/// Los grupos viven en el Cuaderno: se selecciona ese curso y se espera a que cargue, así
/// crear, renombrar, borrar o mover alumnos aquí es exactamente lo mismo que hacerlo allí.
struct SdaWorkGroupsManagerSheet: View {
    let bridge: KmpBridge
    @StateObject private var bridgeWatch = KmpBridgeWatch()
    let classId: Int64
    /// SdA del torneo: se propone al crear un grupo nuevo.
    let learningSituationId: Int64?

    @Environment(\.dismiss) private var dismiss
    @State private var toast: String?

    private var isReady: Bool {
        (bridge.notebookState as? NotebookUiStateData)?.sheet.classId == classId
    }

    var body: some View {
        let _ = bridgeWatch.bridge(bridge) { [.init(($0.notebookState as? NotebookUiStateData)?.sheet.classId == classId)] }
        Group {
            if isReady {
                NotebookGroupManagementSheet(bridge: bridge, defaultSituationId: learningSituationId) { message, _ in
                    showToast(message)
                }
            } else {
                NavigationStack {
                    ProgressView("Abriendo los grupos del curso…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Cancelar") { dismiss() }
                            }
                        }
                }
            }
        }
        .overlay(alignment: .top) {
            if let toast {
                Text(toast)
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.top, 56)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .accessibilityHidden(true)
            }
        }
        .animation(.snappy(duration: 0.2), value: toast)
        .task {
            if !isReady { bridge.selectClass(id: classId) }
        }
        #if os(macOS)
        .frame(minWidth: 1100, minHeight: 760)
        #else
        .presentationDetents([.large])
        #endif
    }

    private func showToast(_ message: String) {
        toast = message
        AccessibilityNotification.Announcement(message).post()
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            if toast == message { toast = nil }
        }
    }
}


// MARK: - Pilota Valenciana (Clasificación y Equilibrio de roles)

struct SdaPilotaStandingsTable: View {
    let rows: [PilotaStandingRow]
    let roleLabel: String
    let showsBonus: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("#")
                    .frame(width: 24, alignment: .leading)
                Text("Equipo")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("PJ")
                    .frame(width: 28, alignment: .trailing)
                Text("V-E-D")
                    .frame(width: 52, alignment: .trailing)
                Text("Dif")
                    .frame(width: 36, alignment: .trailing)
                if showsBonus {
                    Text("HB")
                        .frame(width: 28, alignment: .trailing)
                }
                Text("Pts")
                    .frame(width: 36, alignment: .trailing)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)

            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                HStack(spacing: 8) {
                    Text("\(index + 1)")
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(index < 3 ? EvaluationDesign.accent : .secondary)
                        .frame(width: 24, alignment: .leading)
                    Text(row.teamName)
                        .font(.subheadline.weight(index == 0 ? .semibold : .regular))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("\(row.played)")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 28, alignment: .trailing)
                    Text("\(row.wins)-\(row.draws)-\(row.losses)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 52, alignment: .trailing)
                    Text(row.pointDifference > 0 ? "+\(row.pointDifference)" : "\(row.pointDifference)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 36, alignment: .trailing)
                    if showsBonus {
                        Text("\(row.officiatedCompleted)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.orange)
                            .frame(width: 28, alignment: .trailing)
                    }
                    Text("\(row.totalPoints)")
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .frame(width: 36, alignment: .trailing)
                }
                .padding(.vertical, 4)
            }
        }
    }
}

struct SdaPilotaRoleBalanceCard: View {
    let report: PilotaRoleBalanceReport
    let roleLabel: String

    var body: some View {
        LearningSituationCard(title: "Equilibrio de roles") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Label(
                        report.isBalanced ? "Reparto equilibrado" : "Reparto ajustado",
                        systemImage: report.isBalanced ? "checkmark.seal.fill" : "info.circle"
                    )
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(report.isBalanced ? IOSAppStyle.success : .orange)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background((report.isBalanced ? IOSAppStyle.success : Color.orange).opacity(0.14), in: Capsule())

                    Spacer(minLength: 8)

                    Text("PJ \(rangeText(report.playedRange)) · \(roleLabel) \(rangeText(report.officiatedRange))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 8) {
                    Text("Equipo")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("PJ")
                        .frame(width: 32, alignment: .trailing)
                    Text(roleLabel)
                        .frame(width: 68, alignment: .trailing)
                        .lineLimit(1)
                    Text("Desc.")
                        .frame(width: 40, alignment: .trailing)
                    Text("Pistas")
                        .frame(width: 44, alignment: .trailing)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

                ForEach(report.rows) { row in
                    HStack(spacing: 8) {
                        Text(row.teamName)
                            .font(.subheadline)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text("\(row.played)")
                            .font(.subheadline.monospacedDigit())
                            .frame(width: 32, alignment: .trailing)
                        Text("\(row.officiated)")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.orange)
                            .frame(width: 68, alignment: .trailing)
                        Text("\(row.rested)")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 40, alignment: .trailing)
                        Text("\(row.courtsUsed)")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 44, alignment: .trailing)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private func rangeText(_ range: ClosedRange<Int>) -> String {
        range.lowerBound == range.upperBound ? "\(range.lowerBound)" : "\(range.lowerBound)–\(range.upperBound)"
    }
}
