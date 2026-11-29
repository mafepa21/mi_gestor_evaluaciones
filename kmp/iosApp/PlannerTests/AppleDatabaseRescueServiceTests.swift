import Foundation
import SQLite3
import XCTest
@testable import MiGestorKMPMac

/// Botón «Reintentar apertura» del aviso «No se pudo abrir la base de datos».
///
/// Reproduce, con datos inventados en una carpeta temporal, el caso del 2026-11-29: una
/// app antigua (esquema 52) apartó la base buena (esquema 53) a `.backup_<epoch>` y dejó
/// el marcador; la app nueva arrancó con la base vacía abierta y el botón no la devolvió.
@MainActor
final class AppleDatabaseRescueServiceTests: XCTestCase {
    private var workDirectory: URL!
    private var databaseURL: URL!
    private var backupURL: URL!
    private var defaults: UserDefaults!
    private var defaultsSuiteName: String!
    private var restoredCount = 0
    private var liveDriverConnection: OpaquePointer?

    private let epoch: Int64 = 1_795_939_769

    override func setUp() async throws {
        workDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("migestor-rescue-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)
        databaseURL = workDirectory.appendingPathComponent("desktop_mi_gestor_kmp.db")
        backupURL = URL(fileURLWithPath: databaseURL.path + ".backup_\(epoch)")
        defaultsSuiteName = "migestor-rescue-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsSuiteName)
        restoredCount = 0
    }

    override func tearDown() async throws {
        sqlite3_close(liveDriverConnection)
        liveDriverConnection = nil
        defaults.removePersistentDomain(forName: defaultsSuiteName)
        if let workDirectory, FileManager.default.fileExists(atPath: workDirectory.path) {
            try FileManager.default.removeItem(at: workDirectory)
        }
    }

    func testRetryRestoresRescuedDatabaseWhileTheEmptyOneIsStillOpen() throws {
        try createRescuedBackup(studentCount: 250, keepWalSidecar: true)
        try openEmptyActiveDatabaseLikeTheDriver()
        try writeMarker()

        let service = makeService()
        let marker = try XCTUnwrap(service.pendingRescue)
        XCTAssertTrue(service.isAlertPresented)

        service.retryRescuedDatabase(marker)

        XCTAssertEqual(restoredCount, 1)
        XCTAssertNil(service.pendingRescue)
        XCTAssertFalse(FileManager.default.fileExists(atPath: markerURL.path))
        XCTAssertGreaterThanOrEqual(
            defaults.double(forKey: AppleDatabaseRescueService.quarantineAcknowledgedUntilKey),
            TimeInterval(epoch)
        )
        // Hasta reiniciar, la conexión abierta del driver ya no sirve: SQLite responde
        // con `SQLITE_IOERR_VNODE` (6922). Por eso el botón reinicia la app.
        sqlite3_close(liveDriverConnection)
        liveDriverConnection = nil

        // «Reinicio»: la ruta activa abre la base rescatada, entera e intacta.
        XCTAssertEqual(try scalar("PRAGMA user_version;", at: databaseURL), "53")
        XCTAssertEqual(try scalar("SELECT count(*) FROM students;", at: databaseURL), "250")
        XCTAssertEqual(try scalar("PRAGMA integrity_check;", at: databaseURL), "ok")
        // La copia apartada no se toca: sigue sirviendo si algo sale mal.
        XCTAssertEqual(try scalar("SELECT count(*) FROM students;", at: backupURL), "250")
        XCTAssertTrue(try leftoverStagingFiles().isEmpty)
    }

    func testRetryRestoresWalDatabaseThatHasNoWalSidecar() throws {
        // Una base WAL sin `-wal` al lado no se deja leer en solo lectura
        // («unable to open database file»); la comprobación antigua la daba por rota.
        try createRescuedBackup(studentCount: 40, keepWalSidecar: false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: backupURL.path + "-wal"))
        try openEmptyActiveDatabaseLikeTheDriver()
        try writeMarker()

        let service = makeService()
        service.retryRescuedDatabase(service.pendingRescue)
        sqlite3_close(liveDriverConnection)
        liveDriverConnection = nil

        XCTAssertEqual(restoredCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: markerURL.path))
        XCTAssertEqual(try scalar("SELECT count(*) FROM students;", at: databaseURL), "40")
    }

    func testRetryUsesTheMarkerShownByTheAlertWhenPublishedStateWasCleared() throws {
        try createRescuedBackup(studentCount: 12, keepWalSidecar: true)
        try openEmptyActiveDatabaseLikeTheDriver()
        try writeMarker()

        let service = makeService()
        let shownByAlert = try XCTUnwrap(service.pendingRescue)
        // La alerta sigue en pantalla con sus datos, pero el estado publicado se vacía.
        try FileManager.default.removeItem(at: markerURL)
        service.checkForPendingRescue()
        XCTAssertNil(service.pendingRescue)

        service.retryRescuedDatabase(shownByAlert)
        sqlite3_close(liveDriverConnection)
        liveDriverConnection = nil

        XCTAssertEqual(restoredCount, 1)
        XCTAssertEqual(try scalar("SELECT count(*) FROM students;", at: databaseURL), "12")
    }

    func testRetryKeepsMarkerAndExplainsWhyWhenRescuedDatabaseIsUnreadable() throws {
        try Data(repeating: 0x2A, count: 8192).write(to: backupURL)
        try openEmptyActiveDatabaseLikeTheDriver()
        try writeMarker()

        let service = makeService()
        service.retryRescuedDatabase(service.pendingRescue)

        XCTAssertEqual(restoredCount, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: markerURL.path))
        let reason = try XCTUnwrap(service.pendingRescue?.reason)
        XCTAssertTrue(reason.hasPrefix("No se pudo restaurar la base rescatada"), reason)
        XCTAssertEqual(try scalar("SELECT name FROM students LIMIT 1;", at: databaseURL), "base vacía")
        XCTAssertTrue(try leftoverStagingFiles().isEmpty)
    }

    // MARK: - Datos inventados

    private var markerURL: URL { URL(fileURLWithPath: databaseURL.path + ".rescue_marker") }

    private func makeService() -> AppleDatabaseRescueService {
        AppleDatabaseRescueService(
            databaseURL: databaseURL,
            defaults: defaults,
            onRestored: { [weak self] in self?.restoredCount += 1 }
        )
    }

    /// La base buena tal como la deja `rescueUnreadableDatabase`: en modo WAL, renombrada
    /// con su `-shm` (32 KB) y, si `keepWalSidecar`, un `-wal` vacío al lado.
    private func createRescuedBackup(studentCount: Int, keepWalSidecar: Bool) throws {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(backupURL.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        try exec(db, "PRAGMA journal_mode = WAL;")
        try exec(db, "CREATE TABLE students(id INTEGER PRIMARY KEY, name TEXT NOT NULL);")
        try exec(db, "BEGIN;")
        for index in 0..<studentCount {
            try exec(db, "INSERT INTO students(name) VALUES('Alumno inventado \(index)');")
        }
        try exec(db, "COMMIT;")
        try exec(db, "PRAGMA user_version = 53;")
        sqlite3_close(db)
        db = nil

        let wal = URL(fileURLWithPath: backupURL.path + "-wal")
        if keepWalSidecar {
            if !FileManager.default.fileExists(atPath: wal.path) {
                try Data().write(to: wal)
            }
        } else if FileManager.default.fileExists(atPath: wal.path) {
            try FileManager.default.removeItem(at: wal)
        }
        let shm = URL(fileURLWithPath: backupURL.path + "-shm")
        if !FileManager.default.fileExists(atPath: shm.path) {
            try Data(count: 32 * 1024).write(to: shm)
        }
    }

    /// La base vacía que crea la app antigua, abierta y en uso, como la deja el driver.
    private func openEmptyActiveDatabaseLikeTheDriver() throws {
        XCTAssertEqual(sqlite3_open(databaseURL.path, &liveDriverConnection), SQLITE_OK)
        try exec(liveDriverConnection, "PRAGMA journal_mode = WAL;")
        try exec(liveDriverConnection, "CREATE TABLE students(id INTEGER PRIMARY KEY, name TEXT NOT NULL);")
        try exec(liveDriverConnection, "INSERT INTO students(name) VALUES('base vacía');")
        try exec(liveDriverConnection, "PRAGMA user_version = 52;")
    }

    /// El mismo JSON que escribe `writeRescueMarker` en `AppleDriver.kt`.
    private func writeMarker() throws {
        let json = #"{"backupPath":"\#(backupURL.path)","timestampEpochSeconds":\#(epoch),"reason":"Database version 53 newer than config version 52"}"#
        try Data(json.utf8).write(to: markerURL)
    }

    private func leftoverStagingFiles() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: workDirectory.path)
            .filter { $0.hasPrefix("rescue-") }
    }

    private func exec(_ db: OpaquePointer?, _ sql: String) throws {
        var error: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, sql, nil, nil, &error) == SQLITE_OK else {
            let message = error.map { String(cString: $0) } ?? "desconocido"
            sqlite3_free(error)
            throw NSError(domain: "AppleDatabaseRescueServiceTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "\(sql): \(message)"])
        }
    }

    private func scalar(_ sql: String, at url: URL) throws -> String? {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
            throw NSError(domain: "AppleDatabaseRescueServiceTests", code: 2, userInfo: [NSLocalizedDescriptionKey: "No abre \(url.lastPathComponent)"])
        }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw NSError(domain: "AppleDatabaseRescueServiceTests", code: 3, userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))])
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return sqlite3_column_text(statement, 0).map { String(cString: $0) }
    }
}
