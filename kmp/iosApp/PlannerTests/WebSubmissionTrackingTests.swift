import XCTest
@testable import MiGestorKMPMac

final class WebSubmissionTrackingTests: XCTestCase {
    private var tempFolder: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempFolder = FileManager.default.temporaryDirectory
            .appendingPathComponent("WebSubmissionTrackingTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempFolder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempFolder {
            try? FileManager.default.removeItem(at: tempFolder)
        }
        try super.tearDownWithError()
    }

    func testRecordEmailsSentAccumulatesCountAndPreservesFirstTimestamp() {
        let t1 = Date(timeIntervalSince1970: 1_800_000_000)
        let t2 = Date(timeIntervalSince1970: 1_800_086_400)

        let afterFirst = WebSubmissionTrackingStore.recordEmailsSent(
            formInstanceId: "F1",
            studentIds: [10, 11],
            at: t1,
            baseFolder: tempFolder
        )
        XCTAssertEqual(afterFirst.record(for: 10).sentCount, 1)
        XCTAssertEqual(afterFirst.record(for: 10).firstSentAtEpochMs, 1_800_000_000_000)
        XCTAssertEqual(afterFirst.record(for: 11).sentCount, 1)

        let afterSecond = WebSubmissionTrackingStore.recordEmailsSent(
            formInstanceId: "F1",
            studentIds: [10],
            at: t2,
            baseFolder: tempFolder
        )
        let rec10 = afterSecond.record(for: 10)
        XCTAssertEqual(rec10.sentCount, 2)
        XCTAssertEqual(rec10.firstSentAtEpochMs, 1_800_000_000_000)
        XCTAssertEqual(rec10.lastSentAtEpochMs, 1_800_086_400_000)
        XCTAssertEqual(afterSecond.record(for: 11).sentCount, 1)
    }

    func testMergeServerOpensPreservesEarliestFirstOpenAndUpdatesCount() {
        let formId = "F2"
        WebSubmissionTrackingStore.mergeServerOpens(
            formInstanceId: formId,
            opensByAlias: [
                "alias-a": .init(firstOpenedAtEpochMs: 1_800_000_000_000, lastOpenedAtEpochMs: 1_800_000_100_000, count: 1)
            ],
            studentIdByAlias: ["alias-a": 42],
            baseFolder: tempFolder
        )

        let updated = WebSubmissionTrackingStore.mergeServerOpens(
            formInstanceId: formId,
            opensByAlias: [
                "alias-a": .init(firstOpenedAtEpochMs: 1_800_000_500_000, lastOpenedAtEpochMs: 1_800_000_900_000, count: 3)
            ],
            studentIdByAlias: ["alias-a": 42],
            baseFolder: tempFolder
        )

        let rec = updated.record(for: 42)
        XCTAssertEqual(rec.firstOpenedAtEpochMs, 1_800_000_000_000)
        XCTAssertEqual(rec.lastOpenedAtEpochMs, 1_800_000_900_000)
        XCTAssertEqual(rec.openCount, 3)
    }

    func testReminderSchedulerFiltersOnlyDueTasksWithPendingStudents() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let in12h = Int64(now.addingTimeInterval(12 * 3600).timeIntervalSince1970 * 1000)
        let in72h = Int64(now.addingTimeInterval(72 * 3600).timeIntervalSince1970 * 1000)
        let past = Int64(now.addingTimeInterval(-3600).timeIntervalSince1970 * 1000)

        func task(id: String, expires: Int64, status: WebSubmissionTaskStatus = .active, archived: Bool = false, total: Int = 20, submitted: Int = 10) -> WebSubmissionTaskInfo {
            WebSubmissionTaskInfo(
                formInstanceId: id,
                classId: 1,
                groupName: "1º ESO",
                title: id,
                columnTitle: "Auto",
                status: status,
                isArchived: archived,
                expiresAtEpochMs: expires,
                importedCount: submitted,
                lastImportedAtEpochMs: nil,
                totalStudents: total,
                submittedStudentCount: submitted
            )
        }

        let tasks = [
            task(id: "due", expires: in12h),
            task(id: "too-early", expires: in72h),
            task(id: "expired", expires: past, status: .expired),
            task(id: "already-sent", expires: in12h),
            task(id: "all-done", expires: in12h, total: 20, submitted: 20),
            task(id: "archived", expires: in12h, archived: true),
        ]

        let tracking: [String: WebTaskTrackingState] = [
            "due": WebTaskTrackingState(reminder: WebReminderSchedule(enabled: true, hoursBeforeExpiry: 24)),
            "too-early": WebTaskTrackingState(reminder: WebReminderSchedule(enabled: true, hoursBeforeExpiry: 24)),
            "expired": WebTaskTrackingState(reminder: WebReminderSchedule(enabled: true, hoursBeforeExpiry: 24)),
            "already-sent": WebTaskTrackingState(reminder: WebReminderSchedule(enabled: true, hoursBeforeExpiry: 24, lastAutoReminderSentAtEpochMs: 1_799_990_000_000)),
            "all-done": WebTaskTrackingState(reminder: WebReminderSchedule(enabled: true, hoursBeforeExpiry: 24)),
            "archived": WebTaskTrackingState(reminder: WebReminderSchedule(enabled: true, hoursBeforeExpiry: 24)),
        ]

        let result = WebSubmissionReminderScheduler.dueTasks(tasks: tasks, trackingByFormId: tracking, now: now)
        XCTAssertEqual(result.map(\.formInstanceId), ["due"])
    }

    func testMailTemplateRendersDeadlineInReminderBody() {
        let plan = WebSubmissionBulkMailPlanner.plan(
            taskTitle: "Autoevaluación SA 2",
            links: [
                WebPublishedStudentLink(
                    studentId: 1,
                    studentName: "Lucía",
                    email: "lucia@example.com",
                    url: URL(string: "https://entregas.example/#f=1&a=abc")!
                )
            ],
            subject: "Recordatorio · Autoevaluación SA 2",
            bodyTemplate: WebSubmissionMailTemplate.reminderBody,
            deadline: "10 dic 2026, 23:59"
        )

        XCTAssertEqual(plan.messages.count, 1)
        let body = plan.messages[0].body
        XCTAssertTrue(body.contains("Lucía"))
        XCTAssertTrue(body.contains("Autoevaluación SA 2"))
        XCTAssertTrue(body.contains("10 dic 2026, 23:59"))
        XCTAssertTrue(body.contains("https://entregas.example/#f=1&a=abc"))
        XCTAssertFalse(body.contains("{{caducidad}}"))
    }

    func testCollectWithOpensParsesEntriesAndSecondsTimestamps() async throws {
        final class MockURLProtocol: URLProtocol {
            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() {
                let json = #"{"ok":true,"entregas":[{"participantAlias":"AL1","submissionId":"s1","formInstanceId":"F1"}],"aperturas":{"AL1":{"firstOpenedAt":1800000000,"lastOpenedAt":1800000300,"count":2}}}"#
                let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data(json.utf8))
                client?.urlProtocolDidFinishLoading(self)
            }
            override func stopLoading() {}
        }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: config)
        let client = WebSubmissionInboxClient(url: "https://ejemplo.test/buzon/buzon.php", session: session)

        let collected = try await client.collectWithOpens(formInstanceId: "F1", readToken: "token")
        XCTAssertEqual(collected.entries.map(\.submissionId), ["s1"])
        let open = try XCTUnwrap(collected.opensByAlias["AL1"])
        XCTAssertEqual(open.firstOpenedAtEpochMs, 1_800_000_000_000)
        XCTAssertEqual(open.lastOpenedAtEpochMs, 1_800_000_300_000)
        XCTAssertEqual(open.count, 2)
    }

    func testLanSyncMergeCombinesLinksKeysAndTrackingWithoutDataLoss() {
        let localTracking = WebTaskTrackingState(
            students: [
                "10": WebStudentDeliveryRecord(
                    sentCount: 1,
                    firstSentAtEpochMs: 1_000,
                    lastSentAtEpochMs: 1_000,
                    firstOpenedAtEpochMs: nil,
                    lastOpenedAtEpochMs: nil,
                    openCount: 0
                )
            ],
            reminder: WebReminderSchedule(enabled: true, hoursBeforeExpiry: 24),
            lastInboxCheckAtEpochMs: 2_000
        )
        let remoteTracking = WebTaskTrackingState(
            students: [
                "10": WebStudentDeliveryRecord(
                    sentCount: 2,
                    firstSentAtEpochMs: 900,
                    lastSentAtEpochMs: 1_500,
                    firstOpenedAtEpochMs: 1_600,
                    lastOpenedAtEpochMs: 1_700,
                    openCount: 3
                )
            ],
            reminder: WebReminderSchedule(enabled: true, hoursBeforeExpiry: 24, lastAutoReminderSentAtEpochMs: 3_000),
            lastInboxCheckAtEpochMs: 3_500
        )

        let local = WebSubmissionAssetsBundle(
            updatedAtEpochMs: 2_000,
            accountKey: nil,
            forms: [
                "F1": WebSubmissionFormAsset(
                    enlacesText: "Ana\thttps://entregas.example/#f=F1&a=a1",
                    tracking: localTracking,
                    privateKeyBase64: "bG9jYWxLZXk=",
                    readToken: nil
                )
            ]
        )
        let remote = WebSubmissionAssetsBundle(
            updatedAtEpochMs: 3_500,
            accountKey: "cuenta-maestra",
            forms: [
                "F1": WebSubmissionFormAsset(
                    enlacesText: nil,
                    tracking: remoteTracking,
                    privateKeyBase64: nil,
                    readToken: "lectura-F1"
                ),
                "F2": WebSubmissionFormAsset(
                    enlacesText: "Luis\thttps://entregas.example/#f=F2&a=a2",
                    tracking: nil,
                    privateKeyBase64: "ZjJLZXk=",
                    readToken: "lectura-F2"
                )
            ]
        )

        let outcome = WebSubmissionLanSync.merge(local: local, remote: remote)
        XCTAssertTrue(outcome.changedLocal)
        XCTAssertTrue(outcome.changedRemote)
        XCTAssertEqual(outcome.merged.accountKey, "cuenta-maestra")
        XCTAssertEqual(outcome.merged.forms["F1"]?.enlacesText, "Ana\thttps://entregas.example/#f=F1&a=a1")
        XCTAssertEqual(outcome.merged.forms["F1"]?.privateKeyBase64, "bG9jYWxLZXk=")
        XCTAssertEqual(outcome.merged.forms["F1"]?.readToken, "lectura-F1")
        XCTAssertEqual(outcome.merged.forms["F1"]?.tracking?.record(for: 10).sentCount, 2)
        XCTAssertEqual(outcome.merged.forms["F1"]?.tracking?.record(for: 10).firstSentAtEpochMs, 900)
        XCTAssertEqual(outcome.merged.forms["F1"]?.tracking?.record(for: 10).openCount, 3)
        XCTAssertEqual(outcome.merged.forms["F1"]?.tracking?.reminder?.lastAutoReminderSentAtEpochMs, 3_000)
        XCTAssertEqual(outcome.merged.forms["F2"]?.readToken, "lectura-F2")
    }

    func testLanSyncApplyWritesMissingAssetsToLocalFolder() {
        let bundle = WebSubmissionAssetsBundle(
            updatedAtEpochMs: 5_000,
            accountKey: nil,
            forms: [
                "F99": WebSubmissionFormAsset(
                    enlacesText: "Alumno\thttps://entregas.example/#f=F99&a=aaa",
                    tracking: WebTaskTrackingState(
                        students: ["7": WebStudentDeliveryRecord(sentCount: 1, firstSentAtEpochMs: 1_000, lastSentAtEpochMs: 1_000)]
                    )
                )
            ]
        )

        WebSubmissionLanSync.applyToLocal(bundle, baseFolder: tempFolder)
        let captured = WebSubmissionLanSync.captureLocal(formInstanceIds: ["F99"], baseFolder: tempFolder)
        XCTAssertEqual(captured.forms["F99"]?.enlacesText, "Alumno\thttps://entregas.example/#f=F99&a=aaa")
        XCTAssertEqual(captured.forms["F99"]?.tracking?.record(for: 7).sentCount, 1)
    }
}
