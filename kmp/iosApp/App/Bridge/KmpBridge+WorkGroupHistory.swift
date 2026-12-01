import Foundation
import SwiftUI
import MiGestorKit

/// Etiqueta de dinámica de un alumno dentro de un grupo de trabajo.
/// Espejo en Swift de `WorkGroupFeedbackTag` (Kotlin).
enum WorkGroupFeedbackTagUI: String, CaseIterable, Identifiable {
    case none = "NONE"
    case worksWell = "WORKS_WELL"
    case disrupts = "DISRUPTS"
    case doesNotHelp = "DOES_NOT_HELP"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return "Sin etiqueta"
        case .worksWell: return "Trabaja bien en grupo"
        case .disrupts: return "Molesta"
        case .doesNotHelp: return "No ayuda"
        }
    }

    var shortTitle: String {
        switch self {
        case .none: return "Sin etiqueta"
        case .worksWell: return "Trabaja bien"
        case .disrupts: return "Molesta"
        case .doesNotHelp: return "No ayuda"
        }
    }

    var systemImage: String {
        switch self {
        case .none: return "tag"
        case .worksWell: return "checkmark.circle.fill"
        case .disrupts: return "exclamationmark.bubble.fill"
        case .doesNotHelp: return "minus.circle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .none: return .secondary
        case .worksWell: return .green
        case .disrupts: return .red
        case .doesNotHelp: return .orange
        }
    }

    var kotlin: WorkGroupFeedbackTag {
        WorkGroupFeedbackTag.companion.fromStorage(raw: rawValue)
    }

    init(kotlin: WorkGroupFeedbackTag) {
        self = WorkGroupFeedbackTagUI(rawValue: kotlin.name) ?? .none
    }
}

/// Índice en memoria de comentarios activos del tablero: por grupo y por `(groupId, studentId)`.
struct WorkGroupActiveFeedbackIndex: Equatable {
    struct Entry: Equatable {
        let tag: WorkGroupFeedbackTagUI
        let comment: String

        var isEmpty: Bool { tag == .none && comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    var groupComments: [Int64: String] = [:]
    var memberFeedback: [Int64: [Int64: Entry]] = [:]

    func groupComment(for groupId: Int64) -> String {
        groupComments[groupId] ?? ""
    }

    func feedback(groupId: Int64, studentId: Int64) -> Entry? {
        memberFeedback[groupId]?[studentId]
    }

    var totalCommentCount: Int {
        let groupCount = groupComments.values.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count
        let memberCount = memberFeedback.values.reduce(0) { acc, map in
            acc + map.values.filter { !$0.isEmpty }.count
        }
        return groupCount + memberCount
    }

    init(items: [WorkGroupActiveFeedback] = []) {
        for item in items {
            let trimmed = item.comment.trimmingCharacters(in: .whitespacesAndNewlines)
            let tag = WorkGroupFeedbackTagUI(kotlin: item.behaviorTag)
            if item.isGroupLevel {
                if !trimmed.isEmpty {
                    groupComments[item.groupId] = trimmed
                }
            } else {
                let entry = Entry(tag: tag, comment: trimmed)
                if !entry.isEmpty {
                    memberFeedback[item.groupId, default: [:]][item.studentId] = entry
                }
            }
        }
    }
}

extension Notification.Name {
    static let workGroupHistoryDidChange = Notification.Name("workGroupHistoryDidChange")
}

extension KmpBridge {

    // MARK: - Historial de agrupamientos y comentarios (migración 53)

    func workGroupHistorySnapshots(classId: Int64) async throws -> [WorkGroupHistorySnapshot] {
        try await container.workGroupHistoryRepository.listSnapshotsByClass(classId: classId)
    }

    func workGroupActiveFeedback(classId: Int64) async throws -> WorkGroupActiveFeedbackIndex {
        let items = try await container.workGroupHistoryRepository.listActiveFeedbackByClass(classId: classId)
        return WorkGroupActiveFeedbackIndex(items: items)
    }

    func saveWorkGroupActiveFeedback(
        classId: Int64,
        groupId: Int64,
        studentId: Int64,
        tag: WorkGroupFeedbackTagUI,
        comment: String
    ) async throws {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        _ = try await container.workGroupHistoryRepository.saveActiveFeedback(
            classId: classId,
            groupId: groupId,
            studentId: studentId,
            behaviorTag: tag.kotlin,
            comment: comment,
            updatedAtEpochMs: nowMs
        )
        NotificationCenter.default.post(name: .workGroupHistoryDidChange, object: nil)
    }

    func updateWorkGroupHistoryGroupComment(historyGroupId: Int64, comment: String) async throws {
        try await container.workGroupHistoryRepository.updateHistoryGroupComment(
            historyGroupId: historyGroupId,
            comment: comment
        )
        NotificationCenter.default.post(name: .workGroupHistoryDidChange, object: nil)
    }

    func updateWorkGroupHistoryMemberFeedback(
        historyMemberId: Int64,
        tag: WorkGroupFeedbackTagUI,
        comment: String
    ) async throws {
        try await container.workGroupHistoryRepository.updateHistoryMemberFeedback(
            historyMemberId: historyMemberId,
            behaviorTag: tag.kotlin,
            comment: comment
        )
        NotificationCenter.default.post(name: .workGroupHistoryDidChange, object: nil)
    }

    func deleteWorkGroupHistorySnapshot(snapshotId: Int64) async throws {
        try await container.workGroupHistoryRepository.deleteSnapshot(snapshotId: snapshotId)
        NotificationCenter.default.post(name: .workGroupHistoryDidChange, object: nil)
    }

    /// Archiva los grupos activos actuales del tablero (junto con su SA y comentarios) en el historial.
    /// No crea snapshot si no hay ningún grupo con alumnado asignado.
    @discardableResult
    func archiveCurrentWorkGroupsToHistory(
        classId: Int64,
        tabId: String,
        groups: [NotebookWorkGroup],
        members: [NotebookWorkGroupMember],
        situationTitlesById: [Int64: String],
        strategy: String = "",
        clearActiveFeedback: Bool = true
    ) async throws -> WorkGroupHistorySnapshot? {
        guard !groups.isEmpty else { return nil }
        let feedbackIndex = try await workGroupActiveFeedback(classId: classId)
        let drafts = buildActiveGroupDrafts(
            groups: groups,
            members: members,
            feedbackIndex: feedbackIndex
        )
        guard drafts.contains(where: { !$0.members.isEmpty }) else { return nil }

        let situationIds = groups.compactMap { $0.learningSituationId?.int64Value }
        let dominantSituationId = situationIds.first
        let title: String
        if let sitId = dominantSituationId, let sitTitle = situationTitlesById[sitId], !sitTitle.isEmpty {
            title = sitTitle
        } else {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "es_ES")
            formatter.dateStyle = .medium
            formatter.timeStyle = .none
            title = "Agrupamiento · \(formatter.string(from: Date()))"
        }

        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let saved = try await container.workGroupHistoryRepository.saveSnapshot(
            classId: classId,
            tabId: tabId,
            learningSituationId: dominantSituationId.map { KotlinLong(value: $0) },
            title: title,
            strategy: strategy,
            groups: drafts,
            createdAtEpochMs: nowMs,
            deviceId: localDeviceId
        )

        if clearActiveFeedback {
            for group in groups {
                try? await container.workGroupHistoryRepository.deleteActiveFeedbackByGroup(groupId: group.id)
            }
        }
        NotificationCenter.default.post(name: .workGroupHistoryDidChange, object: nil)
        return saved
    }

    /// Construye las penalizaciones de pareja y señales de comentarios para el generador.
    func buildWorkGroupComposeHistoryInput(
        classId: Int64,
        activeGroups: [NotebookWorkGroup],
        activeMembers: [NotebookWorkGroupMember],
        avoidRepeatedGroups: Bool,
        useFeedbackComments: Bool
    ) async throws -> WorkGroupComposeHistoryInput {
        let snapshots = try await workGroupHistorySnapshots(classId: classId)
        let feedbackIndex = try await workGroupActiveFeedback(classId: classId)
        let activeDrafts = buildActiveGroupDrafts(
            groups: activeGroups,
            members: activeMembers,
            feedbackIndex: feedbackIndex
        )
        return WorkGroupHistoryAnalyzer.shared.buildComposeInput(
            snapshots: snapshots,
            activeGroups: activeDrafts,
            avoidRepeatedGroups: avoidRepeatedGroups,
            useFeedbackComments: useFeedbackComments
        )
    }

    /// Restaura un snapshot del historial en el tablero (archivando antes los grupos activos actuales).
    func restoreWorkGroupHistorySnapshot(
        _ snapshot: WorkGroupHistorySnapshot,
        classId: Int64,
        tabId: String,
        currentGroups: [NotebookWorkGroup],
        currentMembers: [NotebookWorkGroupMember],
        situationTitlesById: [Int64: String]
    ) async throws {
        _ = try? await archiveCurrentWorkGroupsToHistory(
            classId: classId,
            tabId: tabId,
            groups: currentGroups,
            members: currentMembers,
            situationTitlesById: situationTitlesById,
            clearActiveFeedback: true
        )

        let sitId = snapshot.learningSituationId?.int64Value
        let batchGroups: [(name: String, studentIds: [Int64], learningSituationId: Int64?)] = snapshot.groups.map { group in
            (
                name: group.groupName,
                studentIds: group.members.map(\.studentId),
                learningSituationId: sitId
            )
        }
        try await importNotebookWorkGroups(
            classId: classId,
            tabId: tabId,
            groups: batchGroups,
            clearExisting: true
        )
        NotificationCenter.default.post(name: .workGroupHistoryDidChange, object: nil)
    }

    private func buildActiveGroupDrafts(
        groups: [NotebookWorkGroup],
        members: [NotebookWorkGroupMember],
        feedbackIndex: WorkGroupActiveFeedbackIndex
    ) -> [WorkGroupHistoryGroupDraft] {
        var studentIdsByGroup: [Int64: [Int64]] = [:]
        for member in members {
            studentIdsByGroup[member.groupId, default: []].append(member.studentId)
        }
        return groups
            .sorted { $0.order != $1.order ? $0.order < $1.order : $0.id < $1.id }
            .enumerated()
            .map { index, group in
                let memberDrafts = (studentIdsByGroup[group.id] ?? []).map { studentId -> WorkGroupHistoryMemberDraft in
                    let entry = feedbackIndex.feedback(groupId: group.id, studentId: studentId)
                    return WorkGroupHistoryMemberDraft(
                        studentId: studentId,
                        behaviorTag: (entry?.tag ?? .none).kotlin,
                        comment: entry?.comment ?? ""
                    )
                }
                return WorkGroupHistoryGroupDraft(
                    groupName: group.name,
                    order: Int32(index),
                    comment: feedbackIndex.groupComment(for: group.id),
                    members: memberDrafts
                )
            }
    }
}
