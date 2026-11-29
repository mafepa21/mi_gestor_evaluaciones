import Foundation

/// Lo que `AppleDriver.kt` deja escrito cuando tiene que renombrar la base de datos
/// activa porque no se pudo abrir tras reintentarlo (ver `rescueUnreadableDatabase`).
struct AppleDatabaseRescueMarker: Equatable {
    let backupPath: String
    let timestampEpochSeconds: Int64
    var reason: String

    var displayMessage: String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        let dateText = formatter.string(from: Date(timeIntervalSince1970: TimeInterval(timestampEpochSeconds)))
        return """
        MiGestor no pudo abrir tu base de datos al iniciar (\(dateText)) y arrancó con una \
        base vacía para no bloquear la app. Tu base anterior no se ha borrado: se guardó en

        \(backupPath)

        Motivo: \(reason)
        """
    }
}

/// Detecta el marcador de rescate que deja `AppleDriver.kt` en disco y ofrece a la
/// docente reintentar abrir la base renombrada o restaurar una copia de seguridad,
/// en vez de dejarla arrancar en silencio con una base vacía (docs/QUALITY_NORTH_STAR.md, I3).
@MainActor
final class AppleDatabaseRescueService: ObservableObject {
    @Published private(set) var pendingRescue: AppleDatabaseRescueMarker?
    @Published var isAlertPresented = false
    @Published private(set) var isWorking = false

    static let shared = AppleDatabaseRescueService(
        databaseURL: URL(fileURLWithPath: AppleBridgeBootstrap.databasePath)
    )

    private let fileManager: FileManager
    private let defaults: UserDefaults
    private let databaseURL: URL
    private let markerURL: URL
    private let onRestored: @MainActor () -> Void

    /// `databaseURL`, `defaults` y `onRestored` se inyectan solo en los tests, para
    /// ensayar el rescate en una carpeta temporal sin tocar la base ni las
    /// preferencias reales de la docente.
    init(
        databaseURL: URL,
        fileManager: FileManager = .default,
        defaults: UserDefaults = .standard,
        onRestored: @escaping @MainActor () -> Void = AppleDatabaseRescueService.requireRestart
    ) {
        self.fileManager = fileManager
        self.defaults = defaults
        self.databaseURL = databaseURL
        self.markerURL = URL(fileURLWithPath: databaseURL.path + ".rescue_marker")
        self.onRestored = onRestored
        checkForPendingRescue()
    }

    func checkForPendingRescue() {
        guard let marker = Self.readMarker(at: markerURL) else {
            pendingRescue = nil
            isAlertPresented = false
            return
        }
        pendingRescue = marker
        isAlertPresented = true
    }

    private static func readMarker(at url: URL) -> AppleDatabaseRescueMarker? {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let backupPath = object["backupPath"] as? String,
              let reason = object["reason"] as? String else {
            return nil
        }
        let timestamp = (object["timestampEpochSeconds"] as? NSNumber)?.int64Value ?? 0
        return AppleDatabaseRescueMarker(
            backupPath: backupPath,
            timestampEpochSeconds: timestamp,
            reason: reason
        )
    }

    /// Intenta reabrir la base renombrada: si abre sin problemas, la vuelve a poner
    /// como base activa (sustituyendo la vacía) y exige reiniciar la app para usarla,
    /// igual que hace `AppleBackupService.restoreBackup`.
    ///
    /// `presented` es el marcador que enseña la alerta. Se prefiere al estado publicado
    /// porque la alerta conserva sus datos aunque `pendingRescue` cambie después de
    /// mostrarse; antes, si `pendingRescue` llegaba a nil, el botón salía sin hacer nada
    /// y sin avisar. Ningún camino de esta función termina ya sin restaurar la base o
    /// sin decir por qué no lo hizo.
    func retryRescuedDatabase(_ presented: AppleDatabaseRescueMarker? = nil) {
        guard let marker = presented ?? pendingRescue ?? Self.readMarker(at: markerURL) else {
            Self.log("Reintentar apertura sin marcador de rescate en \(markerURL.path)")
            updateReasonAndRepresent(
                "No se encontró el aviso de rescate en disco. Abre Copias de seguridad para restaurar una copia."
            )
            return
        }
        if pendingRescue == nil {
            pendingRescue = marker
        }
        isWorking = true
        defer { isWorking = false }

        do {
            try Self.reinstateRescuedDatabase(
                from: URL(fileURLWithPath: marker.backupPath),
                over: databaseURL,
                fileManager: fileManager
            )
        } catch {
            Self.log("No se pudo restaurar \(marker.backupPath): \(error.localizedDescription)")
            updateReasonAndRepresent(
                "No se pudo restaurar la base rescatada (\(marker.backupPath)): \(error.localizedDescription) Restaura una copia de seguridad desde Copias de seguridad."
            )
            return
        }

        Self.log("Base rescatada restaurada desde \(marker.backupPath)")
        clearMarker()
        // La copia ya vuelve a ser la base activa: no hay datos apartados de los que avisar.
        Self.acknowledgeQuarantine(
            upTo: Date(timeIntervalSince1970: TimeInterval(marker.timestampEpochSeconds)),
            defaults: defaults
        )
        onRestored()
    }

    /// Pone la base rescatada como base activa.
    ///
    /// Se instala una instantánea hecha con la API de backup de SQLite (la misma que usa
    /// `AppleBackupService.restoreBackup`) y no una copia del fichero tal cual:
    /// - la instantánea integra el WAL de la copia, así que no hay que llevar sus
    ///   `-wal`/`-shm` junto a la base activa (antes se copiaban, y un `-shm` ajeno al
    ///   lado de una base es justo lo que SQLite no espera encontrar);
    /// - la lectura en solo lectura de una base WAL sin `-wal` al lado falla con
    ///   «unable to open database file» aunque la base esté intacta;
    ///   `materializeSnapshot` reintenta sobre un duplicado temporal en ese caso, donde
    ///   la comprobación anterior (`canOpenAsSQLiteDatabase`) solo devolvía `false`;
    /// - la instantánea pasa `PRAGMA integrity_check` antes de tocar la base activa, y
    ///   si algo falla el error dice qué, en vez de un «sigue sin poder abrirse» genérico.
    ///
    /// El reemplazo es atómico: `removeItem` + `copyItem` dejaba la ruta de la base activa
    /// sin fichero durante la copia, con el driver de SQLDelight abierto sobre ella (ver
    /// `vnode unlinked while in use` en el borrado total).
    nonisolated static func reinstateRescuedDatabase(
        from backupURL: URL,
        over databaseURL: URL,
        fileManager: FileManager = .default
    ) throws {
        guard fileManager.fileExists(atPath: backupURL.path) else {
            throw NSError(
                domain: "AppleDatabaseRescueService",
                code: 404,
                userInfo: [NSLocalizedDescriptionKey: "La base rescatada ya no está en disco."]
            )
        }

        let stagingURL = databaseURL
            .deletingLastPathComponent()
            .appendingPathComponent("rescue-\(UUID().uuidString).sqlite", isDirectory: false)
        defer {
            for suffix in ["", "-wal", "-shm", "-journal"] {
                try? fileManager.removeItem(at: URL(fileURLWithPath: stagingURL.path + suffix))
            }
        }
        try AppleSQLiteBackupValidator.materializeSnapshot(from: backupURL, to: stagingURL)

        for suffix in ["-wal", "-shm"] {
            let active = URL(fileURLWithPath: databaseURL.path + suffix)
            if fileManager.fileExists(atPath: active.path) {
                try fileManager.removeItem(at: active)
            }
        }

        if fileManager.fileExists(atPath: databaseURL.path) {
            _ = try fileManager.replaceItemAt(databaseURL, withItemAt: stagingURL)
        } else {
            try fileManager.moveItem(at: stagingURL, to: databaseURL)
        }
    }

    /// Tras sustituir la base, la app no puede seguir con el driver abierto: sus consultas
    /// fallan con `SQLITE_IOERR_VNODE` (6922) hasta que se reinicia. En Mac la capa
    /// «Reiniciando MiGestor…» prometía un reinicio automático que nadie hacía; ahora se
    /// hace como tras «Restaurar copia», con un momento para que se vea la capa. En iPad
    /// la capa pide cerrar y abrir la app, como al restaurar una copia.
    static func requireRestart() {
        AppleBackupService.shared.needsRestart = true
        #if os(macOS)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            restartMacAppAfterDatabaseSwap()
        }
        #endif
    }

    /// `print` y el `println` de Kotlin no llegan al registro unificado de macOS; sin
    /// esto, el 2026-11-29 no quedó rastro de por qué el botón no restauró la base.
    private nonisolated static func log(_ message: String) {
        NSLog("[AppleDatabaseRescue] %@", message)
    }

    /// Fecha hasta la que la docente ya sabe de las bases apartadas. Una fecha y no un id:
    /// cada fallo deja su propia copia `.backup_<epoch>` y un id solo apagaba una, así
    /// que el aviso «Se encontraron datos apartados» volvía una vez por copia.
    static let quarantineAcknowledgedUntilKey = "diagnostics.quarantine.acknowledgedUntil"

    static func isQuarantineAcknowledged(_ item: AppleQuarantinedDatabase) -> Bool {
        let until = UserDefaults.standard.double(forKey: quarantineAcknowledgedUntilKey)
        return item.quarantinedAt.timeIntervalSince1970 <= until
    }

    static func acknowledgeQuarantine(upTo date: Date, defaults: UserDefaults = .standard) {
        let current = defaults.double(forKey: quarantineAcknowledgedUntilKey)
        defaults.set(max(current, date.timeIntervalSince1970), forKey: quarantineAcknowledgedUntilKey)
    }

    /// Apaga el aviso de todas las copias apartadas que existen ahora mismo.
    static func acknowledgeAllQuarantined(_ items: [AppleQuarantinedDatabase]) {
        guard let newest = items.map(\.quarantinedAt).max() else { return }
        acknowledgeQuarantine(upTo: newest)
    }

    /// La docente decide seguir con la base nueva (vacía) y descarta el aviso.
    func continueWithEmptyDatabase() {
        clearMarker()
    }

    private func updateReasonAndRepresent(_ reason: String) {
        pendingRescue?.reason = reason
        // Un botón de alerta siempre cierra la alerta nativa; forzamos el ciclo
        // false -> true para que SwiftUI la vuelva a mostrar con el mensaje actualizado.
        isAlertPresented = false
        // Con un solo salto de bucle (`async`) la alerta se pedía de nuevo mientras aún
        // se cerraba la del botón pulsado: el aviso con el motivo nuevo dependía del
        // orden en que SwiftUI resolviera las dos cosas. Se espera a que acabe el cierre.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            self?.isAlertPresented = true
        }
    }

    private func clearMarker() {
        do {
            if fileManager.fileExists(atPath: markerURL.path) {
                try fileManager.removeItem(at: markerURL)
            }
        } catch {
            Self.log("No se pudo borrar el marcador \(markerURL.path): \(error.localizedDescription)")
        }
        pendingRescue = nil
        isAlertPresented = false
    }
}
