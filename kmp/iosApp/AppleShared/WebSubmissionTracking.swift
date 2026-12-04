import Foundation

/// Estado de envío y apertura de un alumno dentro de una tarea web.
struct WebStudentDeliveryRecord: Codable, Hashable {
    var sentCount: Int = 0
    var firstSentAtEpochMs: Int64?
    var lastSentAtEpochMs: Int64?
    var firstOpenedAtEpochMs: Int64?
    var lastOpenedAtEpochMs: Int64?
    var openCount: Int = 0
}

/// Programación del recordatorio previo al cierre para una tarea web.
struct WebReminderSchedule: Codable, Hashable {
    var enabled: Bool = false
    /// Antelación en horas respecto a `expiresAtEpochMs` (ej. 24, 48, 72).
    var hoursBeforeExpiry: Int = 24
    /// Si está activo y el Mac está abierto al llegar la ventana, envía por Mail a pendientes.
    var autoSendViaMail: Bool = true
    var lastAutoReminderSentAtEpochMs: Int64?
    var lastAutoReminderTargetCount: Int?
    var lastAutoReminderError: String?

    func triggerDate(expiresAtEpochMs: Int64) -> Date {
        let expiresDate = Date(timeIntervalSince1970: Double(expiresAtEpochMs) / 1000)
        return expiresDate.addingTimeInterval(-Double(max(1, hoursBeforeExpiry)) * 3600)
    }

    func isDue(now: Date = Date(), expiresAtEpochMs: Int64) -> Bool {
        guard enabled, lastAutoReminderSentAtEpochMs == nil else { return false }
        let expiresDate = Date(timeIntervalSince1970: Double(expiresAtEpochMs) / 1000)
        guard now < expiresDate else { return false }
        return now >= triggerDate(expiresAtEpochMs: expiresAtEpochMs)
    }
}

/// Seguimiento privado de una tarea web almacenado en `Documentos/EntregasWeb/<id>/seguimiento.json`.
/// Nunca sale del Mac ni viaja por Sync LAN.
struct WebTaskTrackingState: Codable, Hashable {
    var schemaVersion: Int = 1
    /// Clave String(studentId) para compatibilidad directa con JSON dictionary.
    var students: [String: WebStudentDeliveryRecord] = [:]
    var reminder: WebReminderSchedule?
    var lastInboxCheckAtEpochMs: Int64?

    func record(for studentId: Int64) -> WebStudentDeliveryRecord {
        students[String(studentId)] ?? WebStudentDeliveryRecord()
    }
}

enum WebSubmissionTrackingStore {
    private static let fileName = "seguimiento.json"

    static func fileURL(formInstanceId: String, baseFolder: URL? = nil) -> URL? {
        let folder: URL?
        if let baseFolder {
            folder = baseFolder.appendingPathComponent(formInstanceId, isDirectory: true)
        } else {
            folder = WebSubmissionPrivateLinksStore.folderURL(for: formInstanceId)
        }
        return folder?.appendingPathComponent(fileName)
    }

    static func load(formInstanceId: String, baseFolder: URL? = nil) -> WebTaskTrackingState {
        guard let url = fileURL(formInstanceId: formInstanceId, baseFolder: baseFolder),
              let data = try? Data(contentsOf: url),
              let state = try? JSONDecoder().decode(WebTaskTrackingState.self, from: data) else {
            return WebTaskTrackingState()
        }
        return state
    }

    @discardableResult
    static func save(_ state: WebTaskTrackingState, formInstanceId: String, baseFolder: URL? = nil) -> Bool {
        guard let url = fileURL(formInstanceId: formInstanceId, baseFolder: baseFolder) else { return false }
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(state)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    static func recordEmailsSent(
        formInstanceId: String,
        studentIds: [Int64],
        at date: Date = Date(),
        baseFolder: URL? = nil
    ) -> WebTaskTrackingState {
        var state = load(formInstanceId: formInstanceId, baseFolder: baseFolder)
        guard !studentIds.isEmpty else { return state }
        let nowMs = Int64(date.timeIntervalSince1970 * 1000)
        for studentId in Set(studentIds) {
            let key = String(studentId)
            var record = state.students[key] ?? WebStudentDeliveryRecord()
            record.sentCount += 1
            if record.firstSentAtEpochMs == nil {
                record.firstSentAtEpochMs = nowMs
            }
            record.lastSentAtEpochMs = nowMs
            state.students[key] = record
        }
        save(state, formInstanceId: formInstanceId, baseFolder: baseFolder)
        return state
    }

    @discardableResult
    static func mergeServerOpens(
        formInstanceId: String,
        opensByAlias: [String: WebSubmissionInboxClient.OpenRecord],
        studentIdByAlias: [String: Int64],
        checkedAt: Date = Date(),
        baseFolder: URL? = nil
    ) -> WebTaskTrackingState {
        var state = load(formInstanceId: formInstanceId, baseFolder: baseFolder)
        state.lastInboxCheckAtEpochMs = Int64(checkedAt.timeIntervalSince1970 * 1000)
        for (alias, openInfo) in opensByAlias {
            guard let studentId = studentIdByAlias[alias] else { continue }
            let key = String(studentId)
            var record = state.students[key] ?? WebStudentDeliveryRecord()
            if let existingFirst = record.firstOpenedAtEpochMs {
                record.firstOpenedAtEpochMs = min(existingFirst, openInfo.firstOpenedAtEpochMs)
            } else {
                record.firstOpenedAtEpochMs = openInfo.firstOpenedAtEpochMs
            }
            if let existingLast = record.lastOpenedAtEpochMs {
                record.lastOpenedAtEpochMs = max(existingLast, openInfo.lastOpenedAtEpochMs)
            } else {
                record.lastOpenedAtEpochMs = openInfo.lastOpenedAtEpochMs
            }
            record.openCount = max(record.openCount, openInfo.count)
            state.students[key] = record
        }
        save(state, formInstanceId: formInstanceId, baseFolder: baseFolder)
        return state
    }

    @discardableResult
    static func updateReminder(
        formInstanceId: String,
        schedule: WebReminderSchedule,
        baseFolder: URL? = nil
    ) -> WebTaskTrackingState {
        var state = load(formInstanceId: formInstanceId, baseFolder: baseFolder)
        state.reminder = schedule
        save(state, formInstanceId: formInstanceId, baseFolder: baseFolder)
        return state
    }

    @discardableResult
    static func recordAutoReminderAttempt(
        formInstanceId: String,
        sentCount: Int?,
        error: String?,
        at date: Date = Date(),
        baseFolder: URL? = nil
    ) -> WebTaskTrackingState {
        var state = load(formInstanceId: formInstanceId, baseFolder: baseFolder)
        var schedule = state.reminder ?? WebReminderSchedule()
        if error == nil {
            schedule.lastAutoReminderSentAtEpochMs = Int64(date.timeIntervalSince1970 * 1000)
            schedule.lastAutoReminderTargetCount = sentCount
            schedule.lastAutoReminderError = nil
        } else {
            schedule.lastAutoReminderError = error
        }
        state.reminder = schedule
        save(state, formInstanceId: formInstanceId, baseFolder: baseFolder)
        return state
    }
}

enum WebSubmissionReminderScheduler {
    static func dueTasks(
        tasks: [WebSubmissionTaskInfo],
        trackingByFormId: [String: WebTaskTrackingState],
        now: Date = Date()
    ) -> [WebSubmissionTaskInfo] {
        tasks.filter { task in
            guard task.status == .active, !task.isArchived else { return false }
            if task.totalStudents > 0 && task.submittedStudentCount >= task.totalStudents {
                return false
            }
            guard let reminder = trackingByFormId[task.formInstanceId]?.reminder else { return false }
            return reminder.isDue(now: now, expiresAtEpochMs: task.expiresAtEpochMs)
        }
    }
}
