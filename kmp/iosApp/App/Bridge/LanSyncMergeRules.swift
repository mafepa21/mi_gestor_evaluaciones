import Foundation
import MiGestorKit

enum PlanningSessionSyncMerge {
    static func placement(previous: Int32, incoming: Int64?, keyPresent: Bool) -> Int32 {
        guard keyPresent, let incoming else { return previous }
        return Int32(incoming)
    }
}

enum SituationVersionSyncMerge {
    static func keptId(incoming: Int64, matched: Int64?) -> Int64 {
        if let matched, matched > 0 { return matched }
        return incoming
    }

    static func number(previous: Int32, incoming: Int32?, keyPresent: Bool) -> Int32 {
        if keyPresent, let incoming, incoming > 0 { return incoming }
        return previous
    }
}

enum LearningSituationSyncMerge {
    static func staysDraft(previousIsDraft: Bool, incoming: String?, keyPresent: Bool) -> Bool {
        guard keyPresent else { return previousIsDraft }
        return incoming == "DRAFT"
    }
}

enum TeachingUnitSyncMerge {
    static func text(previous: String, incoming: String?, keyPresent: Bool) -> String {
        keyPresent ? (incoming ?? "") : previous
    }
}

enum TeacherScheduleSyncMerge {
    static func text(previous: String, incoming: String?, keyPresent: Bool) -> String {
        guard keyPresent else { return previous }
        return incoming ?? previous
    }

    static func dates(previous: String, incoming: String?, keyPresent: Bool) -> String {
        keyPresent ? (incoming ?? "") : previous
    }

    static func longId(previous: Int64, incoming: Int64?, keyPresent: Bool) -> Int64 {
        guard keyPresent else { return previous }
        return incoming ?? previous
    }
}

enum PlannerEvaluationPeriodSyncMerge {
    static func text(previous: String, incoming: String?, keyPresent: Bool) -> String {
        keyPresent ? (incoming ?? "") : previous
    }

    static func dates(previous: String, incoming: String?, keyPresent: Bool) -> String {
        keyPresent ? (incoming ?? "") : previous
    }

    static func sortOrder(previous: Int32, incoming: Int64?, keyPresent: Bool) -> Int32 {
        guard keyPresent else { return previous }
        return Int32(incoming ?? Int64(previous))
    }
}

enum LearningSituationLinkSyncMerge {
    static func label(previous: String, incoming: String?, keyPresent: Bool) -> String {
        keyPresent ? (incoming ?? "") : previous
    }

    static func keptId(incoming: Int64, matched: Int64?) -> Int64 {
        if let matched, matched > 0 { return matched }
        return incoming
    }
}

enum WeeklySlotSyncMerge {
    struct ExistingSlot: Equatable {
        let id: Int64
        let dayOfWeek: Int
        let startTime: String
        let endTime: String
    }

    static func matchedId(
        incomingId: Int64,
        dayOfWeek: Int,
        startTime: String,
        endTime: String,
        existing: [ExistingSlot]
    ) -> Int64? {
        if incomingId > 0, let byId = existing.first(where: { $0.id == incomingId }) {
            return byId.id
        }
        return existing.first(where: {
            $0.dayOfWeek == dayOfWeek
                && $0.startTime == startTime
                && $0.endTime == endTime
        })?.id
    }

    static func keptId(incoming: Int64, matched: Int64?) -> Int64 {
        if let matched, matched > 0 { return matched }
        return incoming
    }
}

enum TeacherScheduleSlotSyncMerge {
    static func text(previous: String, incoming: String?, keyPresent: Bool) -> String {
        keyPresent ? (incoming ?? "") : previous
    }

    static func optionalText(previous: String?, incoming: String?, keyPresent: Bool) -> String? {
        keyPresent ? incoming?.nilIfEmpty : previous
    }

    static func dayOfWeek(previous: Int32, incoming: Int64?, keyPresent: Bool) -> Int32 {
        guard keyPresent else { return previous }
        return Int32(incoming ?? Int64(previous))
    }

    static func longId(previous: Int64, incoming: Int64?, keyPresent: Bool) -> Int64 {
        guard keyPresent else { return previous }
        return incoming ?? previous
    }

    static func optionalLongId(previous: Int64?, incoming: Int64?, keyPresent: Bool) -> Int64? {
        guard keyPresent else { return previous }
        return incoming.flatMap { $0 > 0 ? $0 : nil }
    }
}

enum InstrumentItemMerge {
    static func options(previous: [String], incoming: [String]?) -> [String] {
        incoming ?? previous
    }

    static func flag(previous: Bool, incoming: Bool?) -> Bool {
        incoming ?? previous
    }

    static func order(previous: Int, incoming: Int?) -> Int {
        incoming ?? previous
    }
}

enum InstrumentResponseMerge {
    static func replacing<T>(existing: [T]?, removeWhere: (T) -> Bool, incoming: T) -> [T]? {
        guard var kept = existing else { return nil }
        kept.removeAll(where: removeWhere)
        kept.append(incoming)
        return kept
    }

    static func removing<T>(existing: [T]?, removeWhere: (T) -> Bool) -> [T]? {
        guard var kept = existing else { return nil }
        kept.removeAll(where: removeWhere)
        return kept
    }
}

enum GradeSyncMerge {
    static func optionalDouble(previous: Double?, incoming: Double?, keyPresent: Bool) -> Double? {
        keyPresent ? incoming : previous
    }

    static func optionalText(previous: String?, incoming: String?, keyPresent: Bool) -> String? {
        keyPresent ? incoming : previous
    }
}

enum AttendanceSyncMerge {
    static func text(previous: String, incoming: String?, keyPresent: Bool) -> String {
        keyPresent ? (incoming ?? "") : previous
    }

    static func flag(previous: Bool, incoming: Bool?, keyPresent: Bool) -> Bool {
        keyPresent ? (incoming ?? false) : previous
    }
}

enum IncidentSyncMerge {
    static func optionalText(previous: String?, incoming: String?, keyPresent: Bool) -> String? {
        keyPresent ? incoming : previous
    }

    static func severity(previous: String?, incoming: String?, keyPresent: Bool) -> String {
        if keyPresent {
            return incoming ?? previous ?? "low"
        }
        return previous ?? "low"
    }
}

enum StudentSyncMerge {
    static func optionalText(previous: String?, incoming: String?, keyPresent: Bool) -> String? {
        keyPresent ? incoming : previous
    }

    static func flag(previous: Bool, incoming: Bool?, keyPresent: Bool) -> Bool {
        keyPresent ? (incoming ?? false) : previous
    }

    static func value<T>(previous: T, incoming: T, keyPresent: Bool) -> T {
        keyPresent ? incoming : previous
    }

    static func optionalValue<T>(previous: T?, incoming: T?, keyPresent: Bool) -> T? {
        keyPresent ? incoming : previous
    }
}

enum NotebookCellSyncMerge {
    static func optionalText(previous: String?, incoming: String?, keyPresent: Bool) -> String? {
        keyPresent ? incoming : previous
    }

    static func optionalBool(previous: Bool?, incoming: Bool?, keyPresent: Bool) -> Bool? {
        keyPresent ? incoming : previous
    }

    static func attachmentUris(previous: [String], incoming: [String]?, keyPresent: Bool) -> [String] {
        keyPresent ? (incoming ?? []) : previous
    }
}

enum CalendarEventSyncMerge {
    static func optionalText(previous: String?, incoming: String?, keyPresent: Bool) -> String? {
        keyPresent ? incoming : previous
    }

    static func optionalClassId(previous: Int64?, incoming: Int64?, keyPresent: Bool) -> Int64? {
        guard keyPresent else { return previous }
        return incoming.flatMap { $0 > 0 ? $0 : nil }
    }
}

enum NotebookColumnSyncMerge {
    static func flag(previous: Bool, incoming: Bool?, keyPresent: Bool) -> Bool {
        guard keyPresent else { return previous }
        return incoming ?? previous
    }

    static func optionalText(previous: String?, incoming: String?, keyPresent: Bool) -> String? {
        keyPresent ? incoming : previous
    }

    static func optionalLong(previous: Int64?, incoming: Int64?, keyPresent: Bool) -> Int64? {
        keyPresent ? incoming : previous
    }

    static func weight(previous: Double, incoming: Double?, keyPresent: Bool) -> Double {
        guard keyPresent else { return previous }
        return incoming ?? previous
    }

    static func order(previous: Int32, incoming: Int?, keyPresent: Bool) -> Int32 {
        guard keyPresent else { return previous }
        return incoming.map { Int32($0) } ?? previous
    }

    static func typeValue<T>(previous: T, incoming: T?, keyPresent: Bool) -> T {
        guard keyPresent else { return previous }
        return incoming ?? previous
    }
}

enum NotebookTabSyncMerge {
    static func order(previous: Int32, incoming: Int?, keyPresent: Bool) -> Int32 {
        guard keyPresent else { return previous }
        return incoming.map { Int32($0) } ?? previous
    }

    static func optionalText(previous: String?, incoming: String?, keyPresent: Bool) -> String? {
        keyPresent ? incoming : previous
    }

    /** Peso de bloque recibido: un número, o nulo («mismo peso que los demás»). */
    static func weight(_ value: Any?) -> KotlinDouble? {
        if let number = value as? NSNumber, !(value is NSNull) { return KotlinDouble(value: number.doubleValue) }
        if let text = value as? String, let parsed = Double(text) { return KotlinDouble(value: parsed) }
        return nil
    }
}

enum NotebookGroupSyncMerge {
    static func order(previous: Int32, incoming: Int?, keyPresent: Bool) -> Int32 {
        guard keyPresent else { return previous }
        return incoming.map { Int32($0) } ?? previous
    }

    static func optionalLong(previous: Int64?, incoming: Int64?, keyPresent: Bool) -> Int64? {
        keyPresent ? incoming : previous
    }
}

enum EvaluationSyncMerge {
    static func weight(previous: Double, incoming: Double?, keyPresent: Bool) -> Double {
        guard keyPresent else { return previous }
        return incoming ?? previous
    }

    static func optionalText(previous: String?, incoming: String?, keyPresent: Bool) -> String? {
        keyPresent ? incoming : previous
    }

    static func optionalLong(previous: Int64?, incoming: Int64?, keyPresent: Bool) -> Int64? {
        keyPresent ? incoming : previous
    }
}

enum RubricBundleSyncMerge {
    static func shouldSkipBundle(existingFound: Bool, criteriaNeedPrevious: Bool) -> Bool {
        criteriaNeedPrevious && !existingFound
    }

    static func optionalText(previous: String?, incoming: String?, keyPresent: Bool) -> String? {
        keyPresent ? incoming : previous
    }

    static func optionalLong(previous: Int64?, incoming: Int64?, keyPresent: Bool) -> Int64? {
        keyPresent ? incoming : previous
    }

    static func text(previous: String, incoming: String?, keyPresent: Bool) -> String {
        keyPresent ? (incoming ?? "") : previous
    }

    static func weight(previous: Double, incoming: Double?, keyPresent: Bool) -> Double {
        guard keyPresent else { return previous }
        return incoming ?? previous
    }

    static func order(previous: Int32, incoming: Int?, keyPresent: Bool) -> Int32 {
        guard keyPresent else { return previous }
        return incoming.map { Int32($0) } ?? previous
    }

    /// Puntos del nivel: clave ausente conserva; presente con nil no inventa 0.
    static func points(previous: Int32, incoming: Int?, keyPresent: Bool) -> Int32 {
        guard keyPresent else { return previous }
        return incoming.map { Int32($0) } ?? previous
    }
}

/// Contrato del diario de sesión: clave ausente conserva texto/puntuación local.
/// El apply usa `SessionJournalSyncCodec.forLocalUpsert(..., existing:)` (decodeKeepingAbsent).
enum SessionJournalSyncMerge {
    static func text(previous: String, incoming: String?, keyPresent: Bool) -> String {
        keyPresent ? (incoming ?? "") : previous
    }

    static func score(previous: Int32, incoming: Int?, keyPresent: Bool) -> Int32 {
        guard keyPresent else { return previous }
        return incoming.map { Int32($0) } ?? previous
    }
}

enum AcademicYearSyncMerge {
    static func flag(previous: Bool, incoming: Bool?, keyPresent: Bool) -> Bool {
        keyPresent ? (incoming ?? false) : previous
    }

    static func status(previous: String, incoming: String?, keyPresent: Bool) -> String {
        keyPresent ? (incoming ?? previous) : previous
    }

    static func centerId(previous: Int64, incoming: Int64?, keyPresent: Bool) -> Int64 {
        guard keyPresent else { return previous }
        return incoming ?? previous
    }

    static func epochMs(previous: Int64, incoming: Int64?, keyPresent: Bool) -> Int64 {
        guard keyPresent else { return previous }
        return incoming ?? previous
    }

    static func optionalEpochMs(previous: Int64?, incoming: Int64?, keyPresent: Bool) -> Int64? {
        keyPresent ? incoming : previous
    }
}

enum ClassSyncMerge {
    static func optionalText(previous: String?, incoming: String?, keyPresent: Bool) -> String? {
        keyPresent ? incoming : previous
    }

    static func optionalLong(previous: Int64?, incoming: Int64?, keyPresent: Bool) -> Int64? {
        keyPresent ? incoming : previous
    }
}
