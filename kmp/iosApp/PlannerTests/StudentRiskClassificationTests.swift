import XCTest
@testable import MiGestorKMPMac

/// Radar de riesgo: «Atención prioritaria» solo con señales reales.
@MainActor
final class StudentRiskClassificationTests: XCTestCase {
    private func level(attendance: Int = 0, incidents: Int = 0, followUps: Int = 0, evidence: Int = 0) -> RiskLevel {
        StudentRiskEvidenceBuilder.classify(
            attendanceRate: attendance,
            incidentCount: incidents,
            followUpCount: followUps,
            evidenceCount: evidence
        )
    }

    func testGoodStudentWithoutAttachedEvidenceIsNormal() {
        XCTAssertEqual(level(attendance: 100, evidence: 0), .seguimientoNormal)
    }

    func testNoAttendanceRecordsIsNotTreatedAsZeroPercent() {
        XCTAssertEqual(level(attendance: 0, evidence: 0), .seguimientoNormal)
    }

    func testLowAttendanceIsPriority() {
        XCTAssertEqual(level(attendance: 70, evidence: 3), .atencionPrioritaria)
    }

    func testBorderlineAttendanceIsPunctual() {
        XCTAssertEqual(level(attendance: 85, evidence: 3), .atencionPuntual)
    }

    func testRepeatedIncidentsArePriority() {
        XCTAssertEqual(level(attendance: 100, incidents: 3, evidence: 2), .atencionPrioritaria)
    }

    func testSustainedFollowUpIsPriority() {
        XCTAssertEqual(level(attendance: 100, followUps: 3, evidence: 2), .atencionPrioritaria)
    }

    func testOneIncidentWithEvidenceIsPunctual() {
        XCTAssertEqual(level(attendance: 100, incidents: 1, evidence: 1), .atencionPuntual)
    }

    func testIncidentWithoutAnyEvidenceIsPriority() {
        XCTAssertEqual(level(attendance: 100, incidents: 1, evidence: 0), .atencionPrioritaria)
    }
}
