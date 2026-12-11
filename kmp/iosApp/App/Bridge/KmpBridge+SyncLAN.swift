import Foundation
import MiGestorKit
import Security
import CryptoKit
#if os(iOS)
import UIKit
#endif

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

extension KmpBridge {
    func pairLanSync(
        host: String,
        pin: String,
        expectedServerId: String? = nil,
        expectedFingerprint: String? = nil
    ) async throws {
        guard !isPairingInFlight else {
            throw NSError(
                domain: "Sync",
                code: -207,
                userInfo: [NSLocalizedDescriptionKey: "Ya hay un emparejamiento LAN en curso."]
            )
        }

        let normalizedHost = LanSyncClient.normalizeHost(host)
        guard !normalizedHost.isEmpty else {
            throw NSError(
                domain: "Sync",
                code: -204,
                userInfo: [NSLocalizedDescriptionKey: "Introduce un host LAN válido para el desktop."]
            )
        }

        let previousHost = pairedSyncHost
        let previousServerId = pairedServerId

        isPairingInFlight = true
        autoSyncLoopTask?.cancel()
        autoSyncLoopTask = nil
        autoSyncDebounceTask?.cancel()
        autoSyncDebounceTask = nil
        defer {
            isPairingInFlight = false
        }

        let result: LanHandshakeResult
        do {
            result = try await runSyncOperationWithTimeout(seconds: 12) {
                try await self.lanSyncClient.handshake(
                    host: normalizedHost,
                    pin: pin,
                    deviceId: self.localDeviceId,
                    pinnedFingerprint: expectedFingerprint
                )
            }
        } catch {
            restartAutoSyncLoopIfPaired()
            throw error
        }
        if let expectedServerId, expectedServerId != result.serverId {
            restartAutoSyncLoopIfPaired()
            throw NSError(domain: "Sync", code: -203, userInfo: [NSLocalizedDescriptionKey: "Server ID no coincide con el esperado"])
        }

        syncToken = result.token
        pairedSyncHost = normalizedHost
        pairedServerId = result.serverId
        pairedServerFingerprint = result.certificateFingerprint
        if previousServerId != result.serverId || (previousHost?.isEmpty ?? true) {
            lastSyncCursorEpochMs = 0
            UserDefaults.standard.removeObject(forKey: "sync.last.cursor")
        }
        // El handshake en el Mac ya rotó el PIN de un solo uso y guardó el nuevo token:
        // persistimos el vínculo de inmediato para no perderlo aunque el primer full-pull
        // en una base grande tarde más o sufra un corte puntual de Wi-Fi.
        persistSyncSecrets()
        publishSyncState {
            $0.syncStatusMessage = "Enlazado con \(normalizedHost). Sincronizando datos iniciales…"
        }

        do {
            // Smart Merge al emparejar: primero recogemos y enviamos los cambios
            // pendientes de este dispositivo para que el Mac los evalúe por fecha
            // (Last-Write-Wins) y después descargamos el dataset remoto aplicando
            // solo los registros más recientes en cada apartado.
            try await runSyncOperationWithTimeout(seconds: 300) {
                #if os(iOS)
                await self.enqueueModuleRecordChanges(force: true)
                #endif
                let hasPendingBeforePull = await MainActor.run { !self.pendingOutboundChanges.isEmpty }
                if hasPendingBeforePull {
                    try? await self.performPushSync(silent: true)
                }
                try await self.performPullSync(
                    silent: true,
                    sinceEpochMsOverride: 0,
                    refreshAfterApply: false
                )
                let hasPendingAfterPull = await MainActor.run { !self.pendingOutboundChanges.isEmpty }
                if hasPendingAfterPull {
                    try? await self.performPushSync(silent: true)
                }
            }
            let now = Date()
            lastSuccessfulSyncAt = now
            persistedLastFullPullAt = now
            publishSyncState {
                $0.syncStatusMessage = "Emparejado con \(normalizedHost)"
            }
            isPairingInFlight = false
            startAutoSyncLoop()
            startSyncEventListenerIfPaired()
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.syncNow(reason: "pairing_refresh", forceFullPull: false, silent: true)
            }
        } catch {
            // Conservamos el vínculo ya validado para que la auto-sincronización y
            // «Igualar dispositivos» puedan completar la transferencia sin pedir otro PIN.
            isPairingInFlight = false
            startAutoSyncLoop()
            startSyncEventListenerIfPaired()
            publishSyncState {
                $0.syncStatusMessage = "Enlazado con \(normalizedHost). Sincronización inicial en segundo plano (\(error.localizedDescription))."
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.syncNow(reason: "pairing_retry", forceFullPull: true, silent: true)
            }
        }
    }

    func unpairLanSync() async {
        if let host = pairedSyncHost, let token = syncToken {
            _ = try? await lanSyncClient.unpair(host: host, token: token, pinnedFingerprint: pairedServerFingerprint)
        }
        clearPersistedPairing()
        publishSyncState {
            $0.syncStatusMessage = "Desvinculado. Empareja de nuevo para reactivar la sync."
        }
    }

    func discoveredPeer(forHost host: String) -> LanDiscoveredPeer? {
        discoveredPeersByHost[host]
    }

    func runLanPullSync() async throws {
        try await performPullSync(silent: false)
    }

    func pullMissingSyncChanges() async {
        manualSyncTask?.cancel()
        let task = Task { @MainActor in
            publishSyncState {
                $0.syncStatusMessage = "Sincronizando…"
            }
            do {
                try await performPullSync(silent: false)
            } catch is CancellationError {
                publishSyncState {
                    $0.syncStatusMessage = SyncLanCancelAffordances.cancelledStatusMessage
                }
            } catch {
                publishSyncState {
                    $0.syncStatusMessage = "Pull manual fallido: \(error.localizedDescription)"
                }
            }
        }
        manualSyncTask = task
        await task.value
    }

    func pushPendingSyncChanges() async {
        manualSyncTask?.cancel()
        let task = Task { @MainActor in
            publishSyncState {
                $0.syncStatusMessage = "Sincronizando…"
            }
            do {
                try await performPushSync(silent: false)
            } catch is CancellationError {
                publishSyncState {
                    $0.syncStatusMessage = SyncLanCancelAffordances.cancelledStatusMessage
                }
            } catch {
                publishSyncState {
                    $0.syncStatusMessage = "Push manual fallido: \(error.localizedDescription)"
                }
            }
        }
        manualSyncTask = task
        await task.value
    }

    func cancelLanSync() {
        manualSyncTask?.cancel()
        publishSyncState {
            $0.syncStatusMessage = SyncLanCancelAffordances.cancelledStatusMessage
        }
    }

    func runLanPushSync() async throws {
        try await performPushSync(silent: false)
    }

    public enum SyncAdoptionSource: Equatable {
        case smartMerge
        case thisDevice
        case pairedMac
    }

    public enum SyncAdoptionOutcome {
        case mergedInPlace
        case needsRestart(backupHint: String?)
        case stagedOnMac
    }

    func fetchDatasetFingerprints() async throws -> (local: LanDatasetFingerprint, remote: LanDatasetFingerprint) {
        guard let host = pairedSyncHost, let token = syncToken else {
            throw NSError(domain: "Sync", code: -401, userInfo: [NSLocalizedDescriptionKey: "Dispositivo no emparejado."])
        }
        let remote = try await lanSyncClient.fingerprint(
            host: host,
            token: token,
            pinnedFingerprint: pairedServerFingerprint
        )
        let kmpLocal = try await container.computeDatasetFingerprint()
        let local = try JSONDecoder().decode(LanDatasetFingerprint.self, from: Data(kmpLocal.toJson().utf8))
        return (local, remote)
    }

    static let divergenceCheckInterval: TimeInterval = 15 * 60
    /// Al volver a la app la huella se adelanta, pero no más de una vez cada 5 min:
    /// en el Mac la app «vuelve» cada vez que la ventana recupera el foco.
    static let foregroundDivergenceCheckInterval: TimeInterval = 5 * 60

    func checkSyncDivergence(force: Bool = false) async {
        guard pairedSyncHost != nil, syncToken != nil else { return }
        let now = Date()
        // La huella recorre toda la base local (todas las notas de todos los
        // grupos) y obliga al Mac a hacer lo mismo: antes cada minuto, con un
        // tirón periódico en ambos dispositivos. Es solo un aviso de
        // divergencia, así que basta con cada 15 minutos.
        if !force && now.timeIntervalSince(lastDivergenceCheckAt) < Self.divergenceCheckInterval {
            return
        }
        lastDivergenceCheckAt = now

        do {
            let (localFp, remoteFp) = try await fetchDatasetFingerprints()

            if localFp.schemaVersion != remoteFp.schemaVersion {
                let divergence = SyncDivergenceReport(
                    kind: .schemaMismatch(localVersion: localFp.schemaVersion, remoteVersion: remoteFp.schemaVersion),
                    localFingerprint: localFp,
                    remoteFingerprint: remoteFp,
                    divergentEntities: []
                )
                await MainActor.run {
                    self.syncDivergence = divergence
                }
                return
            }

            if localFp.digest != remoteFp.digest {
                var divergentEntities: [String] = []
                let allKeys = Set(localFp.countsByEntity.keys).union(remoteFp.countsByEntity.keys)
                for key in allKeys {
                    let localCount = localFp.countsByEntity[key] ?? 0
                    let remoteCount = remoteFp.countsByEntity[key] ?? 0
                    if localCount != remoteCount {
                        divergentEntities.append(key)
                    }
                }
                let divergence = SyncDivergenceReport(
                    kind: .datasetDifference,
                    localFingerprint: localFp,
                    remoteFingerprint: remoteFp,
                    divergentEntities: divergentEntities.sorted()
                )
                await MainActor.run {
                    self.syncDivergence = divergence
                }
            } else {
                await MainActor.run {
                    // Escribir nil sobre nil también redibuja quien observa el bridge.
                    guard self.syncDivergence != nil else { return }
                    self.syncDivergence = nil
                }
            }
        } catch {
            print("[KmpBridge] Error al comprobar divergencia de sincronización: \(error)")
        }
    }

    func adoptDataset(from source: SyncAdoptionSource) async throws -> SyncAdoptionOutcome {
        guard let rawHost = pairedSyncHost?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawHost.isEmpty,
              let token = syncToken,
              !token.isEmpty else {
            throw NSError(domain: "Sync", code: -401, userInfo: [NSLocalizedDescriptionKey: "Dispositivo no emparejado. Enlaza primero el iPad con el Mac en Sync LAN."])
        }
        let host = LanSyncClient.normalizeHost(rawHost)

        guard let dbURL = getDatabaseURL() else {
            throw NSError(domain: "Sync", code: -500, userInfo: [NSLocalizedDescriptionKey: "No se pudo determinar el directorio de base de datos."])
        }
        let appSupportDir = dbURL.deletingLastPathComponent()

        switch source {
        case .smartMerge:
            // La fusión cambia datos sin vuelta atrás: sin copia no se empieza.
            do {
                _ = try await AppleBackupService.shared.createBackup(note: "Antes de fusionar dispositivos")
            } catch {
                throw NSError(domain: "Sync", code: -510, userInfo: [
                    NSLocalizedDescriptionKey: LanSyncBatchedPushCopy.mergeBackupFailedMessage(error.localizedDescription)
                ])
            }
            #if os(iOS)
            await enqueueModuleRecordChanges(force: true)
            #endif
            let localAdapter = SqlDelightSyncAdapter(container: container, localDeviceId: localDeviceId)
            let localKmpChanges = try await localAdapter.collectLocalChanges(sinceEpochMs: 0)
            var mergedByKey: [String: LanSyncChange] = [:]
            for kmpChange in localKmpChanges {
                let lanChange = LanSyncChange(
                    entity: kmpChange.entity,
                    id: kmpChange.id,
                    updatedAtEpochMs: kmpChange.updatedAtEpochMs,
                    deviceId: kmpChange.deviceId,
                    payload: kmpChange.payload,
                    op: kmpChange.op,
                    schemaVersion: Int(kmpChange.schemaVersion)
                )
                mergedByKey["\(lanChange.entity)|\(lanChange.id)"] = lanChange
            }
            for pending in pendingOutboundChanges {
                let key = "\(pending.entity)|\(pending.id)"
                if let existing = mergedByKey[key] {
                    if pending.updatedAtEpochMs >= existing.updatedAtEpochMs {
                        mergedByKey[key] = pending
                    }
                } else {
                    mergedByKey[key] = pending
                }
            }
            let outbound = Array(mergedByKey.values).sorted {
                if $0.updatedAtEpochMs != $1.updatedAtEpochMs {
                    return $0.updatedAtEpochMs < $1.updatedAtEpochMs
                }
                return $0.id < $1.id
            }
            let pushResult = try await pushInBatches(
                changes: outbound,
                retryFailedBatches: true
            )
            guard pushResult.oversized.isEmpty else {
                throw NSError(domain: "Sync", code: -511, userInfo: [
                    NSLocalizedDescriptionKey: LanSyncBatchedPushCopy.oversizedMessage(pushResult.oversized)
                ])
            }
            guard pushResult.failed == 0 else {
                throw NSError(domain: "Sync", code: -512, userInfo: [
                    NSLocalizedDescriptionKey: LanSyncBatchedPushCopy.mergeFailedMessage(
                        failed: pushResult.failed,
                        total: pushResult.sentTotal
                    )
                ])
            }
            try await performPullSync(
                silent: true,
                sinceEpochMsOverride: 0,
                refreshAfterApply: true
            )
            await MainActor.run {
                self.syncDivergence = nil
            }
            return .mergedInPlace

        case .pairedMac:
            let pendingDbURL = appSupportDir.appendingPathComponent("pending_adopt.db")
            let pendingJsonURL = appSupportDir.appendingPathComponent("pending_adopt.json")

            let (schemaVersion, digest) = try await lanSyncClient.downloadSnapshot(
                host: host,
                token: token,
                destinationURL: pendingDbURL,
                pinnedFingerprint: pairedServerFingerprint
            )

            let marker: [String: Any] = [
                "sourceDeviceId": pairedServerId ?? "mac",
                "schemaVersion": schemaVersion,
                "digest": digest,
                "stagedAtEpochMs": Int64(Date().timeIntervalSince1970 * 1000)
            ]
            let markerData = try JSONSerialization.data(withJSONObject: marker, options: [.prettyPrinted])
            try markerData.write(to: pendingJsonURL)

            await MainActor.run {
                self.clearLocalSyncTrackingState()
                self.syncDivergence = nil
            }

            return .needsRestart(backupHint: appSupportDir.appendingPathComponent("backups").path)

        case .thisDevice:
            let tempExportURL = FileManager.default.temporaryDirectory.appendingPathComponent("adopt_export_\(UUID().uuidString).db")
            defer {
                try? FileManager.default.removeItem(at: tempExportURL)
            }

            let exportSuccess = try container.exportConsistentDatabaseCopy(targetPath: tempExportURL.path)
            guard exportSuccess && FileManager.default.fileExists(atPath: tempExportURL.path) else {
                throw NSError(domain: "Sync", code: -500, userInfo: [NSLocalizedDescriptionKey: "No se pudo generar la copia consistente de la base de datos local."])
            }

            let kmpFp = try await container.computeDatasetFingerprint()
            try await lanSyncClient.uploadSnapshot(
                host: host,
                token: token,
                fileURL: tempExportURL,
                schemaVersion: kmpFp.schemaVersion,
                digest: kmpFp.digest,
                pinnedFingerprint: pairedServerFingerprint
            )

            await MainActor.run {
                self.clearLocalSyncTrackingState()
                self.syncDivergence = nil
            }

            return .stagedOnMac
        }
    }

    private func clearLocalSyncTrackingState() {
        UserDefaults.standard.removeObject(forKey: "sync.pending.changes.v2")
        UserDefaults.standard.removeObject(forKey: "sync.last.cursor")
        UserDefaults.standard.removeObject(forKey: "sync.notebook.cache.v1")
        pendingOutboundChanges.removeAll()
        syncPendingChanges = 0
    }

    private func performPullSync(silent: Bool, sinceEpochMsOverride: Int64? = nil) async throws {
        try await performPullSync(
            silent: silent,
            sinceEpochMsOverride: sinceEpochMsOverride,
            refreshAfterApply: true
        )
    }

    private func performPullSync(
        silent: Bool,
        sinceEpochMsOverride: Int64? = nil,
        refreshAfterApply: Bool
    ) async throws {
        guard let host = pairedSyncHost?.trimmingCharacters(in: .whitespacesAndNewlines),
              !host.isEmpty,
              let token = syncToken,
              !token.isEmpty else {
            throw NSError(domain: "Sync", code: -40, userInfo: [NSLocalizedDescriptionKey: "No hay emparejamiento activo"])
        }

        let cursor = sinceEpochMsOverride ?? lastSyncCursorEpochMs
        if !silent {
            publishSyncState {
                $0.syncStatusMessage = "Sincronizando…"
            }
        }
        try Task.checkCancellation()
        let pull: LanPullResult
        do {
            pull = try await lanSyncClient.pull(
                host: host,
                token: token,
                sinceEpochMs: cursor,
                deviceId: localDeviceId,
                pinnedFingerprint: pairedServerFingerprint
            )
        } catch {
            guard recoverHostAfterNetworkChange(previousHost: host), let reboundHost = pairedSyncHost else {
                #if os(iOS)
                // El Mac no responde en la dirección guardada: buscarlo otra vez.
                restartDiscoveryIfDisconnected()
                #endif
                throw error
            }
            pull = try await lanSyncClient.pull(
                host: reboundHost,
                token: token,
                sinceEpochMs: cursor,
                deviceId: localDeviceId,
                pinnedFingerprint: pairedServerFingerprint
            )
        }

        try Task.checkCancellation()
        try await applyIncomingLanChanges(
            pull.changes,
            serverEpochMs: pull.serverEpochMs,
            refreshAfterApply: refreshAfterApply
        )
        _ = await syncWebSubmissionAssetsIfPaired()
        if !silent {
            publishSyncState {
                $0.syncStatusMessage = "Pull OK (\(pull.changeCount) cambios)"
            }
        }
    }

    private func applySyncEvent(_ event: LanSyncEvent) async {
        guard let changes = event.changes, !changes.isEmpty else {
            await syncNow(reason: "sse_event", forceFullPull: false, silent: true)
            return
        }
        do {
            try await applyIncomingLanChanges(
                changes,
                serverEpochMs: event.serverEpochMs,
                refreshAfterApply: true
            )
            publishSyncState {
                $0.syncStatusMessage = "Evento LAN OK (\(changes.count) cambios)"
            }
        } catch {
            await syncNow(reason: "sse_event_fallback", forceFullPull: false, silent: true)
        }
    }

    private func applyIncomingLanChanges(
        _ changes: [LanSyncChange],
        serverEpochMs: Int64,
        refreshAfterApply: Bool
    ) async throws {
        guard !changes.isEmpty else {
            lastSyncCursorEpochMs = serverEpochMs
            UserDefaults.standard.set(lastSyncCursorEpochMs, forKey: "sync.last.cursor")
            // Sin cambios, la hora de "última sincronización" se refresca como
            // mucho una vez por minuto: cada escritura en este @Published
            // redibuja todas las vistas que observan el bridge, y el bucle
            // automático pasa por aquí cada 15-30 s.
            let lastRun = syncLastRunAt ?? .distantPast
            if Date().timeIntervalSince(lastRun) >= 60 {
                publishSyncState {
                    $0.syncLastRunAt = Date()
                }
            }
            return
        }

        try await applyPulledChanges(changes)
        lastAppliedRemoteChangesAt = Date()
        lastSyncCursorEpochMs = serverEpochMs
        UserDefaults.standard.set(lastSyncCursorEpochMs, forKey: "sync.last.cursor")
        let pendingChangesCount = pendingOutboundChanges.count
        publishSyncState {
            $0.syncPendingChanges = pendingChangesCount
            $0.syncLastRunAt = Date()
        }

        guard refreshAfterApply else { return }

        // Las pantallas que cargan sus propios datos (Planner, Asistencia,
        // Reuniones, SdA, EF…) no observan el bridge: sin este aviso seguían
        // enseñando lo de antes y el docente editaba sobre datos viejos.
        let remoteEntities = Set(changes.filter { $0.deviceId != localDeviceId }.map(\.entity))
        if !remoteEntities.isEmpty {
            NotificationCenter.default.post(
                name: .lanSyncRemoteChangesApplied,
                object: nil,
                userInfo: [LanSyncRefreshPlan.entitiesUserInfoKey: remoteEntities]
            )
        }
        // Marcas Fuerte / Necesita apoyo: el tablero de grupos las relee. Aquí y no en
        // el Task de refresco, que puede cancelarse o fallar antes de llegar.
        if remoteEntities.contains(SchoolRecordsSync.companion.STUDENT_GROUP_MARKS) {
            NotificationCenter.default.post(name: .workGroupMarksDidChange, object: nil)
        }

        // Ejecutamos los refreshes en una Task de utilidad para no bloquear el
        // MainActor run loop durante las queries encadenadas. Esto evita que la UI
        // se congele cuando el servidor LAN tarda o no está disponible.
        let capturedChanges = changes
        let capturedLocalDeviceId = localDeviceId
        postSyncRefreshTask?.cancel()
        postSyncRefreshTask = Task(priority: .utility) { [weak self] in
            guard let self, !Task.isCancelled else { return }
            do {
                try await self.refreshDashboard()
                guard !Task.isCancelled else { return }
                let entities = Set(capturedChanges.map(\.entity))
                let plan = LanSyncRefreshPlan.steps(entities: entities)
                // Lesiones: la marca «lesionado hoy» se recalcula al final del lote, cuando
                // ya se han aplicado también los registros `student` (que traen su marca).
                if entities.contains(SchoolRecordsSync.companion.STUDENT_INJURIES) || plan.students {
                    await self.refreshInjuries()
                    guard !Task.isCancelled else { return }
                }
                if plan.classes {
                    try await self.refreshClasses()
                    guard !Task.isCancelled else { return }
                }
                if plan.students {
                    try await self.refreshStudentsDirectory()
                    guard !Task.isCancelled else { return }
                }
                if entities.contains(SchoolRecordsSync.companion.SUBJECT) {
                    try await self.refreshSubjects()
                    guard !Task.isCancelled else { return }
                }
                if plan.rubrics {
                    try await self.refreshRubrics()
                    guard !Task.isCancelled else { return }
                    try await self.refreshRubricClassLinks()
                    guard !Task.isCancelled else { return }
                }
                let hasNotebookChangesFromRemote = capturedChanges.contains {
                    plan.notebookEntities.contains($0.entity) && $0.deviceId != capturedLocalDeviceId
                }
                if hasNotebookChangesFromRemote {
                    self.refreshCurrentNotebook()
                }
            } catch {
                self.publishSyncState {
                    $0.syncStatusMessage = "Error al refrescar datos tras sincronizar: \(error.localizedDescription)"
                }
                print("No se pudieron refrescar los datos tras aplicar cambios LAN: \(error.localizedDescription)")
            }
        }
    }

    /// Envía los cambios en paquetes que el helper acepta y suelta de la cola cada
    /// paquete entregado. Solo quita entradas iguales a lo enviado: una edición más
    /// nueva hecha durante el envío no es igual y se conserva.
    private func pushInBatches(
        changes: [LanSyncChange],
        retryFailedBatches: Bool
    ) async throws -> LanSyncBatchedPushResult {
        guard let token = syncToken, !token.isEmpty,
              let initialHost = pairedSyncHost?.trimmingCharacters(in: .whitespacesAndNewlines),
              !initialHost.isEmpty else {
            throw NSError(domain: "Sync", code: -41, userInfo: [NSLocalizedDescriptionKey: "No hay emparejamiento activo"])
        }
        return try await LanSyncBatchedPush.run(
            changes: changes,
            retryFailedBatches: retryFailedBatches,
            send: { batch in
                let currentHost = self.pairedSyncHost?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let host = currentHost.isEmpty ? initialHost : currentHost
                do {
                    return try await self.lanSyncClient.push(
                        host: host,
                        token: token,
                        deviceId: self.localDeviceId,
                        changes: batch,
                        lastKnownServerEpochMs: self.lastSyncCursorEpochMs,
                        pinnedFingerprint: self.pairedServerFingerprint
                    )
                } catch {
                    try Task.checkCancellation()
                    guard self.recoverHostAfterNetworkChange(previousHost: host),
                          let reboundHost = self.pairedSyncHost else {
                        throw error
                    }
                    return try await self.lanSyncClient.push(
                        host: reboundHost,
                        token: token,
                        deviceId: self.localDeviceId,
                        changes: batch,
                        lastKnownServerEpochMs: self.lastSyncCursorEpochMs,
                        pinnedFingerprint: self.pairedServerFingerprint
                    )
                }
            },
            onDelivered: { batch in
                let delivered = Set(batch)
                self.pendingOutboundChanges.removeAll { delivered.contains($0) }
                self.syncPendingChanges = self.pendingOutboundChanges.count
                self.persistPendingChanges()
            }
        )
    }

    private func performPushSync(silent: Bool) async throws {
        guard pairedSyncHost != nil, syncToken != nil else {
            throw NSError(domain: "Sync", code: -41, userInfo: [NSLocalizedDescriptionKey: "No hay emparejamiento activo"])
        }
        guard !pendingOutboundChanges.isEmpty else {
            if !silent {
                publishSyncState {
                    $0.syncStatusMessage = "No hay cambios pendientes"
                }
            }
            return
        }

        if !silent {
            publishSyncState {
                $0.syncStatusMessage = "Sincronizando…"
            }
        }
        try Task.checkCancellation()

        // Snapshot lo que vamos a enviar. Los cambios que se encolen mientras la
        // petición de red está en curso (el `await`) no deben perderse cuando
        // limpiemos la cola al recibir la respuesta.
        let sentChanges = pendingOutboundChanges

        // Si hubo fallos en un paquete, ese paquete sigue pendiente para el siguiente
        // sync (sin IDs por cambio en el ack no podemos soltar solo los aplicados).
        let ack = try await pushInBatches(
            changes: sentChanges,
            retryFailedBatches: false
        )
        try Task.checkCancellation()
        if ack.desktopAuthoritative {
            try await performPullSync(
                silent: true,
                sinceEpochMsOverride: 0
            )
        }
        let pendingChangesCount = pendingOutboundChanges.count
        publishSyncState {
            $0.syncPendingChanges = pendingChangesCount
            $0.syncLastRunAt = Date()
        }
        if !silent {
            let statusMessage = SyncLanPushCloseCopy.statusMessage(
                applied: ack.applied,
                failed: ack.failed,
                sentTotal: ack.sentTotal,
                desktopAuthoritative: ack.desktopAuthoritative
            )
            publishSyncState {
                $0.syncStatusMessage = statusMessage
            }
        }
        // El resto ya ha llegado al Mac; estos siguen pendientes y se avisa de ellos.
        guard ack.oversized.isEmpty else {
            throw NSError(domain: "Sync", code: -511, userInfo: [
                NSLocalizedDescriptionKey: LanSyncBatchedPushCopy.oversizedMessage(ack.oversized)
            ])
        }
    }


    func publishSyncState(_ update: @escaping @MainActor (KmpBridge) -> Void) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            update(self)
        }
    }

    func setSyncStatusMessage(_ message: String) {
        publishSyncState {
            $0.syncStatusMessage = message
        }
    }

    func persistPendingChanges() {
        // La copia de la cola se toma al final de la tanda, no en cada cambio:
        // copiarla en cada `enqueueLocalChange` era O(n²) en una instantánea
        // del Cuaderno con cientos de cambios.
        pendingChangesPersistenceTask?.cancel()
        pendingChangesPersistenceTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, !Task.isCancelled else { return }
            let snapshot = self.pendingOutboundChanges
            await Task.detached(priority: .utility) {
                guard let encoded = try? JSONEncoder().encode(snapshot) else { return }
                UserDefaults.standard.set(encoded, forKey: "sync.pending.changes.v2")
            }.value
        }
    }

    /// Guarda la cola en el acto. Al pasar a segundo plano no se puede esperar
    /// a la tanda de `persistPendingChanges()`: iOS puede congelar la app antes
    /// y los cambios aún no enviados se perderían si el sistema la cierra.
    func persistPendingChangesNow() {
        pendingChangesPersistenceTask?.cancel()
        pendingChangesPersistenceTask = nil
        guard let encoded = try? JSONEncoder().encode(pendingOutboundChanges) else { return }
        UserDefaults.standard.set(encoded, forKey: "sync.pending.changes.v2")
    }

    func invalidateNotebookCellValueIndexCache() {
        cachedNotebookStateIdentity = nil
        cachedNotebookCellValueIndex = nil
    }

    func scheduleEditedNotebookValueSync(classId: Int64, studentId: Int64, column: NotebookColumnDefinition, value: String) {
        if !NotebookSyncScope.sendsOnlyEditedCell(column.type) {
            scheduleGradeSnapshotSync(forClassId: classId)
            return
        }
        pendingGradeSnapshotTask?.cancel()
        pendingGradeSnapshotTask = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled else { return }
            self.enqueueEditedNotebookValue(classId: classId, studentId: studentId, column: column, value: value)
            self.persistPendingChanges()
            self.triggerAutoSyncSoon(delayNanoseconds: 900_000_000)
        }
    }

    private func enqueueEditedNotebookValue(classId: Int64, studentId: Int64, column: NotebookColumnDefinition, value: String) {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let id = "\(classId)-\(studentId)-\(column.id)"
        if column.type == .numeric {
            enqueueLocalChange(
                entity: "grade",
                id: id,
                updatedAtEpochMs: nowMs,
                payload: [
                    "classId": classId,
                    "studentId": studentId,
                    "columnId": column.id,
                    "evaluationId": column.evaluationId?.int64Value ?? 0,
                    "value": Double(value.replacingOccurrences(of: ",", with: ".")) ?? NSNull()
                ],
                shouldPersist: false,
                shouldScheduleAutoSync: false
            )
            return
        }
        var payload: [String: Any] = [
            "classId": classId,
            "studentId": studentId,
            "columnId": column.id
        ]
        switch column.type {
        case .text, .attendance:
            payload["textValue"] = value
        case .check:
            payload["boolValue"] = value == "true"
        case .icon:
            payload["iconValue"] = value
        case .ordinal:
            payload["ordinalValue"] = value
        default:
            break
        }
        enqueueLocalChange(
            entity: "notebook_cell",
            id: id,
            updatedAtEpochMs: nowMs,
            payload: payload,
            shouldPersist: false,
            shouldScheduleAutoSync: false
        )
    }

    func scheduleGradeSnapshotSync(forClassId classId: Int64) {
        pendingGradeSnapshotTask?.cancel()
        pendingGradeSnapshotTask = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: 700_000_000)
            try? await self.enqueueNotebookSnapshot(forClassId: classId)
        }
    }

    /// Envía ya el snapshot de una clase concreta. `scheduleNotebookSnapshotSync` comparte una sola
    /// tarea con espera para todas las clases: si otra clase la reprograma antes de 0,9 s, la primera
    /// no se envía. Lo usa la evaluación con rúbrica del torneo, cuya clase no es la del Cuaderno abierto.
    func syncNotebookSnapshotNow(forClassId classId: Int64) async {
        try? await enqueueNotebookSnapshot(forClassId: classId)
    }

    func scheduleNotebookSnapshotSync(forClassId classId: Int64) {
        notebookSnapshotDebounceTask?.cancel()
        notebookSnapshotDebounceTask = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: 900_000_000)
            try? await self.enqueueNotebookSnapshot(forClassId: classId)
        }
    }

    /// Sincronización ligera solo de grupos de trabajo y sus miembros, evitando volcar
    /// las 9 tablas del cuaderno y todos los instrumentos estructurados en cada movimiento.
    func scheduleWorkGroupSync(forClassId classId: Int64) {
        workGroupSyncDebounceTask?.cancel()
        workGroupSyncDebounceTask = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled else { return }
            try? await self.enqueueWorkGroupSnapshot(forClassId: classId)
        }
    }

    private func enqueueWorkGroupSnapshot(forClassId classId: Int64) async throws {
        let workGroups = try await container.notebookConfigRepository.listWorkGroups(classId: classId, tabId: nil)
        let workGroupMembers = try await container.notebookConfigRepository.listWorkGroupMembers(classId: classId, tabId: nil)

        workGroups.forEach { group in
            let groupId = "\(group.id)"
            notebookSyncCache.deviceIdByEntityId[groupId] = group.trace.deviceId ?? localDeviceId
            enqueueLocalChange(
                entity: "notebook_group",
                id: groupId,
                updatedAtEpochMs: group.trace.updatedAt.toEpochMilliseconds(),
                payload: [
                    "id": group.id,
                    "classId": classId,
                    "tabId": group.tabId,
                    "name": group.name,
                    "order": Int(group.order)
                ],
                shouldPersist: false,
                shouldScheduleAutoSync: false
            )
        }

        workGroupMembers.forEach { member in
            let memberId = "\(member.classId)|\(member.tabId)|\(member.groupId)|\(member.studentId)"
            notebookSyncCache.deviceIdByEntityId[memberId] = member.trace.deviceId ?? localDeviceId
            enqueueLocalChange(
                entity: "notebook_group_member",
                id: memberId,
                updatedAtEpochMs: member.trace.updatedAt.toEpochMilliseconds(),
                payload: [
                    "classId": member.classId,
                    "tabId": member.tabId,
                    "groupId": member.groupId,
                    "studentId": member.studentId
                ],
                shouldPersist: false,
                shouldScheduleAutoSync: false
            )
        }

        persistPendingChanges()
        triggerAutoSyncSoon()
    }

    private func enqueueNotebookSnapshot(forClassId classId: Int64) async throws {
        let students = try await container.classesRepository.listStudentsInClass(classId: classId)
        let evaluations = try await container.evaluationsRepository.listClassEvaluations(classId: classId)
        let tabs = try await container.notebookConfigRepository.listTabs(classId: classId)
        let columns = try await container.notebookConfigRepository.listColumns(classId: classId)
        let columnCategories = try await container.notebookConfigRepository.listColumnCategories(classId: classId, tabId: nil)
        let workGroups = try await container.notebookConfigRepository.listWorkGroups(classId: classId, tabId: nil)
        let workGroupMembers = try await container.notebookConfigRepository.listWorkGroupMembers(classId: classId, tabId: nil)
        let grades = try await container.gradesRepository.listGradesForClass(classId: classId)
        let cells = try await container.notebookCellsRepository.listClassCells(classId: classId)
        let rubricEvaluations = evaluations.filter { $0.rubricId?.int64Value ?? 0 > 0 }

        students.forEach { student in
            notebookSyncCache.deviceIdByEntityId["\(student.id)"] = student.trace.deviceId ?? localDeviceId
            enqueueLocalChange(
                entity: "student",
                id: "\(student.id)",
                updatedAtEpochMs: student.trace.updatedAt.toEpochMilliseconds(),
                payload: [
                    "id": student.id,
                    "firstName": student.firstName,
                    "lastName": student.lastName,
                    "email": student.email ?? NSNull(),
                    "photoPath": student.photoPath ?? NSNull(),
                    "isInjured": student.isInjured,
                    "sex": student.sex.name,
                    "sexSource": student.sexSource.name,
                    "birthDate": student.birthDate == nil ? NSNull() : student.birthDate!.description()
                ],
                shouldPersist: false,
                shouldScheduleAutoSync: false
            )
        }

        enqueueLocalChange(
            entity: "class_roster",
            id: "\(classId)",
            updatedAtEpochMs: Int64(Date().timeIntervalSince1970 * 1000),
            payload: [
                "classId": classId,
                "studentIds": students.map(\.id).sorted()
            ],
            shouldPersist: false,
            shouldScheduleAutoSync: false
        )

        evaluations.forEach { evaluation in
            notebookSyncCache.deviceIdByEntityId["\(evaluation.id)"] = evaluation.trace.deviceId ?? localDeviceId
            enqueueLocalChange(
                entity: "evaluation",
                id: "\(evaluation.id)",
                updatedAtEpochMs: evaluation.trace.updatedAt.toEpochMilliseconds(),
                payload: [
                    "id": evaluation.id,
                    "classId": evaluation.classId,
                    "code": evaluation.code,
                    "name": evaluation.name,
                    "type": evaluation.type,
                    "weight": evaluation.weight,
                    "formula": evaluation.formula ?? "",
                    "rubricId": evaluation.rubricId?.int64Value ?? 0,
                    // `description` a secas es el `description` de NSObject (el toString del
                    // objeto Kotlin, "Evaluation(id=…, code=…)"); el campo real del dominio se
                    // expone en Swift como `description_`. Enviar el primero sincronizaba ese
                    // volcado como si fuera la descripción del criterio de evaluación.
                    "description": evaluation.description_ ?? ""
                ],
                shouldPersist: false,
                shouldScheduleAutoSync: false
            )
        }

        tabs.forEach { tab in
            notebookSyncCache.deviceIdByEntityId[tab.id] = tab.trace.deviceId ?? localDeviceId
            enqueueLocalChange(
                entity: "notebook_tab",
                id: tab.id,
                updatedAtEpochMs: tab.trace.updatedAt.toEpochMilliseconds(),
                payload: [
                    "id": tab.id,
                    "classId": classId,
                    "title": tab.title,
                    "description": tab.description,
                    "order": Int(tab.order),
                    "parentTabId": tab.parentTabId ?? "",
                    // Siempre presente (nulo incluido): sin la clave, el otro lado conserva el suyo.
                    "weight": tab.weight.map { $0.doubleValue as Any } ?? NSNull()
                ],
                shouldPersist: false,
                shouldScheduleAutoSync: false
            )
        }

        workGroups.forEach { group in
            let groupId = "\(group.id)"
            notebookSyncCache.deviceIdByEntityId[groupId] = group.trace.deviceId ?? localDeviceId
            enqueueLocalChange(
                entity: "notebook_group",
                id: groupId,
                updatedAtEpochMs: group.trace.updatedAt.toEpochMilliseconds(),
                payload: [
                    "id": group.id,
                    "classId": classId,
                    "tabId": group.tabId,
                    "name": group.name,
                    "order": Int(group.order)
                ],
                shouldPersist: false,
                shouldScheduleAutoSync: false
            )
        }

        workGroupMembers.forEach { member in
            let memberId = "\(member.classId)|\(member.tabId)|\(member.groupId)|\(member.studentId)"
            notebookSyncCache.deviceIdByEntityId[memberId] = member.trace.deviceId ?? localDeviceId
            enqueueLocalChange(
                entity: "notebook_group_member",
                id: memberId,
                updatedAtEpochMs: member.trace.updatedAt.toEpochMilliseconds(),
                payload: [
                    "classId": member.classId,
                    "tabId": member.tabId,
                    "groupId": member.groupId,
                    "studentId": member.studentId
                ],
                shouldPersist: false,
                shouldScheduleAutoSync: false
            )
        }

        columnCategories.forEach { category in
            notebookSyncCache.deviceIdByEntityId[category.id] = category.trace.deviceId ?? localDeviceId
            enqueueLocalChange(
                entity: "notebook_column_category",
                id: category.id,
                updatedAtEpochMs: category.trace.updatedAt.toEpochMilliseconds(),
                payload: [
                    "id": category.id,
                    "classId": category.classId,
                    "tabId": category.tabId,
                    "name": category.name,
                    "order": Int(category.order),
                    "isCollapsed": category.isCollapsed
                ],
                shouldPersist: false,
                shouldScheduleAutoSync: false
            )
        }

        let tabTitlesById = Dictionary(
            tabs.map { ($0.id, $0.title) },
            uniquingKeysWith: { first, _ in first }
        )

        columns.forEach { column in
            notebookSyncCache.deviceIdByEntityId[column.id] = column.trace.deviceId ?? localDeviceId
            let tabTitlesCsv = column.tabIds.compactMap { tabTitlesById[$0] }.joined(separator: ",")
            enqueueLocalChange(
                entity: "notebook_column",
                id: column.id,
                updatedAtEpochMs: column.trace.updatedAt.toEpochMilliseconds(),
                payload: [
                    "id": column.id,
                    "classId": classId,
                    "title": column.title,
                    "type": column.type.name,
                    "column_type": column.type.name,
                    "evaluationId": column.evaluationId?.int64Value ?? 0,
                    "rubricId": column.rubricId?.int64Value ?? 0,
                    "formula": column.formula ?? "",
                    "weight": column.weight,
                    "tabIdsCsv": column.tabIds.joined(separator: ","),
                    "tab_ids_csv": column.tabIds.joined(separator: ","),
                    "tabTitlesCsv": tabTitlesCsv,
                    "tab_titles_csv": tabTitlesCsv,
                    "categoryId": column.categoryId ?? "",
                    "category_id": column.categoryId ?? "",
                    "sharedAcrossTabs": column.sharedAcrossTabs,
                    "shared_across_tabs": column.sharedAcrossTabs,
                    "colorHex": column.colorHex ?? "",
                    "categoryKind": column.categoryKind.name,
                    "instrumentKind": column.instrumentKind.name,
                    "inputKind": column.inputKind.name,
                    "scaleKind": column.scaleKind.name,
                    "dateEpochMs": column.dateEpochMs?.int64Value ?? 0,
                    "unitOrSituation": column.unitOrSituation ?? "",
                    "competencyCriteriaIds": column.competencyCriteriaIds.map { "\($0)" }.joined(separator: ","),
                    "iconName": column.iconName ?? "",
                    "order": Int(column.order),
                    "widthDp": column.widthDp,
                    "countsTowardAverage": column.countsTowardAverage,
                    "isPinned": column.isPinned,
                    "isHidden": column.isHidden,
                    "visibility": column.visibility.name,
                    "isLocked": column.isLocked,
                    "isTemplate": column.isTemplate
                ],
                shouldPersist: false,
                shouldScheduleAutoSync: false
            )
        }

        grades.forEach { grade in
            enqueueLocalChange(
                entity: "grade",
                id: "\(grade.classId)-\(grade.studentId)-\(grade.columnId)",
                updatedAtEpochMs: grade.trace.updatedAt.toEpochMilliseconds(),
                payload: [
                    "classId": grade.classId,
                    "studentId": grade.studentId,
                    "columnId": grade.columnId,
                    "evaluationId": grade.evaluationId?.int64Value ?? 0,
                    "value": grade.value ?? NSNull(),
                    "evidence": grade.evidence ?? NSNull(),
                    "evidencePath": grade.evidencePath ?? NSNull(),
                    "rubricSelections": grade.rubricSelections ?? NSNull()
                ],
                shouldPersist: false,
                shouldScheduleAutoSync: false
            )
        }

        cells.forEach { cell in
            let cellUpdatedAt = cell.trace.updatedAt.toEpochMilliseconds()
            enqueueLocalChange(
                entity: "notebook_cell",
                id: "\(cell.classId)-\(cell.studentId)-\(cell.columnId)",
                updatedAtEpochMs: cellUpdatedAt > 0 ? cellUpdatedAt : 1,
                payload: [
                    "classId": cell.classId,
                    "studentId": cell.studentId,
                    "columnId": cell.columnId,
                    "textValue": cell.textValue ?? NSNull(),
                    "boolValue": cell.boolValue?.boolValue ?? NSNull(),
                    "iconValue": cell.iconValue ?? NSNull(),
                    "ordinalValue": cell.ordinalValue ?? NSNull(),
                    "note": cell.annotation?.note ?? NSNull(),
                    "colorHex": cell.annotation?.colorHex ?? NSNull(),
                    "attachmentUris": cell.annotation?.attachmentUris ?? []
                ],
                shouldPersist: false,
                shouldScheduleAutoSync: false
            )
        }

        // Instrumentos estructurados (plantilla, sus ítems y las respuestas por alumno). Sin esto
        // el dispositivo donde se importa la situación de aprendizaje se queda la rejilla para sí:
        // el resto solo recibe la columna, abre la celda y ve "Sin plantilla". `KmpBridge` y
        // `SqlDelightSyncAdapter` ya sabían aplicar estas tres entidades al recibirlas, pero nadie
        // las emitía.
        for column in columns where column.inputKind.isStructuredInstrument {
            guard let detail = try? await container.notebookInstrumentsRepository.getTemplateForColumn(columnId: column.id) else {
                continue
            }
            let template = detail.template_
            enqueueLocalChange(
                entity: "notebook_instrument_template",
                id: template.id,
                updatedAtEpochMs: template.trace.updatedAt.toEpochMilliseconds(),
                payload: [
                    "id": template.id,
                    "classId": template.classId,
                    "columnId": template.columnId,
                    "evaluationId": template.evaluationId?.int64Value ?? 0,
                    "title": template.title,
                    "kind": template.kind.name,
                    "inputKind": template.inputKind.name,
                    "source": template.source ?? "",
                    "createdAtEpochMs": template.trace.createdAt.toEpochMilliseconds()
                ],
                shouldPersist: false,
                shouldScheduleAutoSync: false
            )
            detail.items.forEach { item in
                enqueueLocalChange(
                    entity: "notebook_instrument_item",
                    id: item.id,
                    updatedAtEpochMs: item.trace.updatedAt.toEpochMilliseconds(),
                    payload: [
                        "id": item.id,
                        "templateId": item.templateId,
                        "itemKey": item.key,
                        "title": item.title,
                        "itemType": item.type.name,
                        "optionsCsv": item.options.joined(separator: "|"),
                        "required": item.required,
                        "sortOrder": Int(item.order),
                        "helpText": item.helpText ?? ""
                    ],
                    shouldPersist: false,
                    shouldScheduleAutoSync: false
                )
            }
            for student in students {
                let studentResponses = (try? await container.notebookInstrumentsRepository.listResponsesForCell(
                    classId: classId,
                    studentId: student.id,
                    columnId: column.id
                )) ?? []
                studentResponses.forEach { response in
                    enqueueLocalChange(
                        entity: "notebook_instrument_response",
                        id: "\(response.classId)-\(response.studentId)-\(response.columnId)-\(response.itemId)",
                        updatedAtEpochMs: response.trace.updatedAt.toEpochMilliseconds(),
                        payload: [
                            "classId": response.classId,
                            "studentId": response.studentId,
                            "columnId": response.columnId,
                            "itemId": response.itemId,
                            "valueText": response.textValue ?? "",
                            "valueBool": response.boolValue?.boolValue ?? false,
                            "valueNumber": response.numberValue.map { plainStructuredNumberString($0.doubleValue) } ?? ""
                        ],
                        shouldPersist: false,
                        shouldScheduleAutoSync: false
                    )
                }
            }
        }

        let studentIds = students.map { KotlinLong(value: $0.id) }
        for evaluation in rubricEvaluations {
            // Todos los alumnos de la evaluación en una consulta (antes: una por alumno).
            let assessments = try await container.rubricsRepository.listRubricAssessmentsForStudents(
                studentIds: studentIds,
                evaluationId: evaluation.id
            )
            assessments.forEach { assessment in
                enqueueLocalChange(
                    entity: "rubric_assessment",
                    id: "\(assessment.studentId)-\(assessment.evaluationId)-\(assessment.criterionId)",
                    updatedAtEpochMs: assessment.trace.updatedAt.toEpochMilliseconds(),
                    payload: [
                        "studentId": assessment.studentId,
                        "evaluationId": assessment.evaluationId,
                        "criterionId": assessment.criterionId,
                        "levelId": assessment.levelId,
                        "measuredValue": assessment.measuredValue ?? NSNull()
                    ],
                    shouldPersist: false,
                    shouldScheduleAutoSync: false
                )
            }
        }

        enqueueNotebookDeletes(
            entity: "evaluation",
            classId: classId,
            currentIds: Set(evaluations.map { "\($0.id)" }),
            payloadForId: { id in ["id": Int64(id) ?? 0] }
        )
        enqueueNotebookDeletes(
            entity: "notebook_tab",
            classId: classId,
            currentIds: Set(tabs.map(\.id)),
            payloadForId: { id in ["id": id] }
        )
        enqueueNotebookDeletes(
            entity: "notebook_group",
            classId: classId,
            currentIds: Set(workGroups.map { "group-\($0.id)" }),
            payloadForId: { id in ["id": Int64(id.replacingOccurrences(of: "group-", with: "")) ?? 0] }
        )
        enqueueNotebookDeletes(
            entity: "notebook_group_member",
            classId: classId,
            currentIds: Set(workGroupMembers.map { "group-member-\($0.classId)-\($0.tabId)-\($0.groupId)-\($0.studentId)" }),
            payloadForId: { id in
                let parts = id.replacingOccurrences(of: "group-member-", with: "").split(separator: "-").map(String.init)
                return [
                    "classId": Int64(parts[safe: 0] ?? "") ?? 0,
                    "tabId": parts[safe: 1] ?? "",
                    "groupId": Int64(parts[safe: 2] ?? "") ?? 0,
                    "studentId": Int64(parts[safe: 3] ?? "") ?? 0
                ]
            }
        )
        enqueueNotebookDeletes(
            entity: "notebook_column",
            classId: classId,
            currentIds: Set(columns.map(\.id)),
            payloadForId: { id in ["id": id] }
        )
        enqueueNotebookDeletes(
            entity: "notebook_column_category",
            classId: classId,
            currentIds: Set(columnCategories.map(\.id)),
            payloadForId: { id in ["id": id, "classId": classId] }
        )
        
        // Persistencia final de todos los cambios del snapshot
        persistPendingChanges()
        triggerAutoSyncSoon(delayNanoseconds: 900_000_000)
    }

    private func enqueueNotebookDeletes(
        entity: String,
        classId: Int64,
        currentIds: Set<String>,
        payloadForId: (String) -> [String: Any]
    ) {
        let scopeKey = notebookSyncScopeKey(classId: classId, entity: entity)
        let previousIds = Set(notebookSyncCache.entityIdsByScope[scopeKey] ?? [])
        
        // SEGURIDAD: Si currentIds está vacío pero antes teníamos datos para esta clase,
        // es probable que sea un error de carga de snapshot. Evitamos borrar todo.
        if currentIds.isEmpty && !previousIds.isEmpty {
            return
        }

        let deletedIds = previousIds.subtracting(currentIds)
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)

        deletedIds.forEach { deletedId in
            // SEGURIDAD: Solo encolamos el borrado si nosotros éramos los dueños de este ID
            // O si no tenemos registro de quién lo creó (fallback conservador).
            // Esto evita que iOS mande a borrar columnas de Desktop solo porque no las ve en "algunos" snapshots.
            let ownerId = notebookSyncCache.deviceIdByEntityId[deletedId]
            if let ownerId = ownerId, ownerId != localDeviceId {
                // El dueño es otro dispositivo, no lo borramos nosotros del sync queue local.
                return
            }

            // SEGURIDAD ADICIONAL: Si el deletedId empieza por COL_ pero tenemos un eval_ equivalente en currentIds,
            // no lo mandamos a borrar como 'delete' porque es una migración local controlada por el repositorio KMP.
            if deletedId.hasPrefix("COL_") {
                // Posible ID antiguo, lo dejamos que el repositorio KMP lo gestione
                return
            }

            enqueueLocalChange(
                entity: entity,
                id: deletedId,
                updatedAtEpochMs: nowMs,
                payload: payloadForId(deletedId),
                op: "delete",
                shouldPersist: false,
                shouldScheduleAutoSync: false
            )
            
            // Limpiar el dueño ya que se ha borrado
            notebookSyncCache.deviceIdByEntityId.removeValue(forKey: deletedId)
        }

        notebookSyncCache.entityIdsByScope[scopeKey] = Array(currentIds).sorted()
        persistNotebookSyncCache()
    }

    private func notebookSyncScopeKey(classId: Int64, entity: String) -> String {
        "\(classId)|\(entity)"
    }

    private func persistNotebookSyncCache() {
        if let encoded = try? JSONEncoder().encode(notebookSyncCache) {
            UserDefaults.standard.set(encoded, forKey: "sync.notebook.cache.v1")
        }
    }

    private func shouldApplyIncomingLanChange(
        _ change: LanSyncChange,
        existingUpdatedAtEpochMs: Int64?,
        existingDeviceId: String?,
        alternatePendingIds: [String] = []
    ) -> Bool {
        let candidateIds = Set([change.id] + alternatePendingIds)
        for pending in pendingOutboundChanges where pending.entity == change.entity && candidateIds.contains(pending.id) {
            if pending.updatedAtEpochMs > change.updatedAtEpochMs {
                return false
            }
            if pending.updatedAtEpochMs == change.updatedAtEpochMs && pending.deviceId > change.deviceId {
                return false
            }
        }
        guard let existing = existingUpdatedAtEpochMs, existing > 0 else {
            return true
        }
        if change.updatedAtEpochMs > existing {
            return true
        }
        if change.updatedAtEpochMs < existing {
            return false
        }
        return change.deviceId >= (existingDeviceId ?? "")
    }

    private func applyPulledChanges(_ changes: [LanSyncChange]) async throws {
        // Reuniones, acuerdos, medidas de apoyo, tutorías y asignaturas las aplica el
        // mismo código Kotlin que el Mac (`SchoolRecordsSync`). Antes caían en el
        // `default: continue` de abajo y nunca llegaban a este dispositivo.
        let schoolRecordChanges = changes.filter {
            SchoolRecordsSync.companion.handles(entity: $0.entity) && $0.deviceId != localDeviceId
        }
        // Plan semanal, Manual de Inclusión y pruebas físicas: igual, con `ModuleRecordsSync`.
        // `web_form_bundle` depende de clases, alumnos, columnas e ítems: se aplica después de `orderedChanges`.
        let moduleRecordChanges = changes.filter {
            ModuleRecordsSync.companion.handles(entity: $0.entity) && $0.deviceId != localDeviceId
        }
        let webFormBundleChanges = moduleRecordChanges.filter {
            $0.entity == ModuleRecordsSync.companion.WEB_FORM_BUNDLE
        }
        let preModuleChanges = moduleRecordChanges.filter {
            $0.entity != ModuleRecordsSync.companion.WEB_FORM_BUNDLE
        }
        var failedCount = 0
        if !schoolRecordChanges.isEmpty {
            let ack = try await SchoolRecordsSync(container: container, localDeviceId: localDeviceId)
                .applyAll(changes: schoolRecordChanges.map(\.kotlinSyncChange))
            failedCount += Int(ack.failed)
        }
        if !preModuleChanges.isEmpty {
            let ack = try await ModuleRecordsSync(container: container, localDeviceId: localDeviceId)
                .applyAll(changes: preModuleChanges.map(\.kotlinSyncChange))
            failedCount += Int(ack.failed)
        }
        let orderedChanges = orderedPulledChanges(
            changes.filter {
                !SchoolRecordsSync.companion.handles(entity: $0.entity)
                    && !ModuleRecordsSync.companion.handles(entity: $0.entity)
            }
        )
        let applyTotal = orderedChanges.count + schoolRecordChanges.count + moduleRecordChanges.count
        // Parseo JSON fuera de MainActor; las suspend de KMP siguen en MainActor.
        let payloadStrings = orderedChanges.map(\.payload)
        let parsedPayloads = await Task.detached(priority: .utility) {
            payloadStrings.map { LanSyncPayloadParser.dictionary(from: $0) }
        }.value
        // Los borrados conocidos se leen una vez (antes: una consulta por cada
        // cambio entrante, miles en una descarga completa).
        var tombstoneDeletedAt: [String: Int64] = [:]
        if let tombstones = try? await container.syncTombstoneRepository.listTombstones() {
            for tombstone in tombstones {
                tombstoneDeletedAt["\(tombstone.entity)|\(tombstone.entityId)"] = tombstone.deletedAtEpochMs
            }
        }
        for (index, change) in orderedChanges.enumerated() {
            let hechos = index + 1
            if SyncLanApplyProgressCopy.shouldPublishProgress(hechos: hechos, total: applyTotal) {
                publishSyncState {
                    $0.syncStatusMessage = SyncLanApplyProgressCopy.statusMessage(
                        hechos: hechos,
                        total: applyTotal
                    )
                }
            }
            if index.isMultiple(of: 25) {
                await Task.yield()
            }
            // El servidor ya filtra los cambios propios del dispositivo que pide el
            // pull (ver /sync/pull en LocalSyncServer.kt), pero mantenemos esta
            // comprobación como red de seguridad por si el peer aún no tiene ese
            // filtro (versión anterior del Mac) — reaplicar nuestro propio cambio
            // es, en el mejor caso, trabajo desperdiciado y, en el peor, un pull
            // completo periódico reprocesando toda la base de datos local.
            if change.deviceId == localDeviceId {
                continue
            }
            do {
            let payloadObject = parsedPayloads[index]

            if change.op == "delete" {
                let deleted = try await applyDeletedChange(change: change, payloadObject: payloadObject)
                guard deleted else { continue }
                // Deja un tombstone: si el otro dispositivo empuja más tarde un upsert
                // fechado ANTES de este borrado, no debe resucitar la entidad (ver el
                // chequeo simétrico justo antes del switch de abajo).
                try? await container.syncTombstoneRepository.recordTombstone(
                    entity: change.entity,
                    entityId: change.id,
                    deletedAtEpochMs: change.updatedAtEpochMs,
                    deviceId: change.deviceId
                )
                tombstoneDeletedAt["\(change.entity)|\(change.id)"] = change.updatedAtEpochMs
                continue
            }

            // Un upsert fechado antes (o igual) que el último borrado conocido de esta
            // misma entidad no debe resucitarla: el borrado es más reciente y gana LWW.
            let isBlockedByTombstone = tombstoneDeletedAt["\(change.entity)|\(change.id)"]
                .map { $0 >= change.updatedAtEpochMs } ?? false
            if isBlockedByTombstone {
                continue
            }

            switch change.entity {
            case "academic_year":
                guard
                    let yearId = int64Value(payloadObject["id"]),
                    let name = payloadObject["name"] as? String
                else { continue }
                let existing: AcademicYear?
                do {
                    existing = try await container.academicYearsRepository.listAcademicYears()
                        .first { $0.id == yearId }
                } catch {
                    continue
                }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId
                ) else { continue }
                let startKeyPresent = payloadObject.keys.contains("startEpochMs")
                let endKeyPresent = payloadObject.keys.contains("endEpochMs")
                let centerKeyPresent = payloadObject.keys.contains("centerId")
                let statusKeyPresent = payloadObject.keys.contains("status")
                let isActiveKeyPresent = payloadObject.keys.contains("isActive")
                let archivedKeyPresent = payloadObject.keys.contains("archivedAtEpochMs")
                let needsPrevious =
                    !startKeyPresent || !endKeyPresent || !centerKeyPresent
                    || !statusKeyPresent || !isActiveKeyPresent || !archivedKeyPresent
                // Sin lectura local no se inventan isActive/status/centro/fechas.
                if needsPrevious, existing == nil {
                    continue
                }
                let startEpochMs = AcademicYearSyncMerge.epochMs(
                    previous: existing?.startAt.toEpochMilliseconds() ?? 0,
                    incoming: int64Value(payloadObject["startEpochMs"]),
                    keyPresent: startKeyPresent
                )
                let endEpochMs = AcademicYearSyncMerge.epochMs(
                    previous: existing?.endAt.toEpochMilliseconds() ?? 0,
                    incoming: int64Value(payloadObject["endEpochMs"]),
                    keyPresent: endKeyPresent
                )
                guard startEpochMs > 0, endEpochMs > 0 else { continue }
                let centerId = AcademicYearSyncMerge.centerId(
                    previous: existing?.centerId ?? 1,
                    incoming: int64Value(payloadObject["centerId"]),
                    keyPresent: centerKeyPresent
                )
                let status = AcademicYearSyncMerge.status(
                    previous: existing?.status.name ?? "ACTIVE",
                    incoming: payloadObject["status"] as? String,
                    keyPresent: statusKeyPresent
                )
                let isActive = AcademicYearSyncMerge.flag(
                    previous: existing?.isActive ?? false,
                    incoming: payloadObject["isActive"] as? Bool,
                    keyPresent: isActiveKeyPresent
                )
                let archivedAtEpochMs = AcademicYearSyncMerge.optionalEpochMs(
                    previous: existing?.archivedAt?.toEpochMilliseconds(),
                    incoming: positiveInt64Value(payloadObject["archivedAtEpochMs"]),
                    keyPresent: archivedKeyPresent
                )
                _ = try await container.academicYearsRepository.upsertAcademicYear(
                    id: yearId,
                    centerId: centerId,
                    name: name,
                    startEpochMs: startEpochMs,
                    endEpochMs: endEpochMs,
                    status: status,
                    isActive: isActive,
                    archivedAtEpochMs: kotlinLong(archivedAtEpochMs),
                    updatedAtEpochMs: change.updatedAtEpochMs,
                    deviceId: change.deviceId,
                    syncVersion: 1
                )

            case "class":
                guard
                    let name = payloadObject["name"] as? String,
                    let course = payloadObject["course"] as? Int
                else { continue }
                let classId = int64Value(payloadObject["id"]) ?? 0
                let existing: SchoolClass?
                if classId > 0 {
                    do {
                        existing = try await container.classesRepository.listClasses()
                            .first { $0.id == classId }
                    } catch {
                        continue
                    }
                } else {
                    existing = nil
                }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId
                ) else { continue }
                let descriptionKeyPresent = payloadObject.keys.contains("description")
                let centerKeyPresent = payloadObject.keys.contains("centerId")
                let academicYearKeyPresent = payloadObject.keys.contains("academicYearId")
                let stageCycleKeyPresent = payloadObject.keys.contains("stageCycleId")
                let subjectKeyPresent = payloadObject.keys.contains("subjectId")
                let needsPrevious =
                    !descriptionKeyPresent || !centerKeyPresent || !academicYearKeyPresent
                    || !stageCycleKeyPresent || !subjectKeyPresent
                // Sin lectura local no se inventan description/centro/año/ciclo/materia.
                if needsPrevious, existing == nil {
                    continue
                }
                let description = ClassSyncMerge.optionalText(
                    previous: existing?.description_,
                    incoming: payloadObject["description"] as? String,
                    keyPresent: descriptionKeyPresent
                )
                let centerId = ClassSyncMerge.optionalLong(
                    previous: existing?.centerId?.int64Value,
                    incoming: positiveInt64Value(payloadObject["centerId"]),
                    keyPresent: centerKeyPresent
                )
                let academicYearId = ClassSyncMerge.optionalLong(
                    previous: existing?.academicYearId?.int64Value,
                    incoming: positiveInt64Value(payloadObject["academicYearId"]),
                    keyPresent: academicYearKeyPresent
                )
                let stageCycleId = ClassSyncMerge.optionalLong(
                    previous: existing?.stageCycleId?.int64Value,
                    incoming: positiveInt64Value(payloadObject["stageCycleId"]),
                    keyPresent: stageCycleKeyPresent
                )
                let subjectId = ClassSyncMerge.optionalLong(
                    previous: existing?.subjectId?.int64Value,
                    incoming: positiveInt64Value(payloadObject["subjectId"]),
                    keyPresent: subjectKeyPresent
                )
                _ = try await container.classesRepository.saveClass(
                    id: kotlinLong(classId > 0 ? classId : nil),
                    name: name,
                    course: Int32(course),
                    description: description,
                    centerId: kotlinLong(centerId),
                    academicYearId: kotlinLong(academicYearId),
                    stageCycleId: kotlinLong(stageCycleId),
                    subjectId: kotlinLong(subjectId),
                    updatedAtEpochMs: change.updatedAtEpochMs,
                    deviceId: change.deviceId,
                    syncVersion: 1
                )

            case "student":
                guard
                    let firstName = payloadObject["firstName"] as? String,
                    let lastName = payloadObject["lastName"] as? String
                else { continue }
                let studentId = int64Value(payloadObject["id"]) ?? 0
                let existing: Student?
                do {
                    if studentId > 0 {
                        existing = try await container.studentsRepository.getStudent(studentId: studentId)
                    } else {
                        existing = nil
                    }
                } catch {
                    continue
                }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId
                ) else { continue }
                let email = StudentSyncMerge.optionalText(
                    previous: existing?.email,
                    incoming: payloadObject["email"] as? String,
                    keyPresent: payloadObject.keys.contains("email")
                )
                let photoPath = StudentSyncMerge.optionalText(
                    previous: existing?.photoPath,
                    incoming: payloadObject["photoPath"] as? String,
                    keyPresent: payloadObject.keys.contains("photoPath")
                )
                let isInjured = StudentSyncMerge.flag(
                    previous: existing?.isInjured ?? false,
                    incoming: payloadObject["isInjured"] as? Bool,
                    keyPresent: payloadObject.keys.contains("isInjured")
                )
                let sex = StudentSyncMerge.value(
                    previous: existing?.sex ?? .unspecified,
                    incoming: studentSex(from: payloadObject["sex"]),
                    keyPresent: payloadObject.keys.contains("sex")
                )
                let sexSource = StudentSyncMerge.value(
                    previous: existing?.sexSource ?? .unknown,
                    incoming: studentSexSource(from: payloadObject["sexSource"]),
                    keyPresent: payloadObject.keys.contains("sexSource")
                )
                let birthDate = StudentSyncMerge.optionalValue(
                    previous: existing?.birthDate,
                    incoming: localDate(from: payloadObject["birthDate"]),
                    keyPresent: payloadObject.keys.contains("birthDate")
                )
                _ = try await container.studentsRepository.saveStudent(
                    id: kotlinLong(studentId > 0 ? studentId : nil),
                    firstName: firstName,
                    lastName: lastName,
                    email: email,
                    photoPath: photoPath,
                    isInjured: isInjured,
                    sex: sex,
                    sexSource: sexSource,
                    birthDate: birthDate,
                    updatedAtEpochMs: change.updatedAtEpochMs,
                    deviceId: change.deviceId,
                    syncVersion: 1
                )

            case "student_deleted":
                let studentId = int64Value(payloadObject["id"]) ?? 0
                if studentId > 0 {
                    let existing = try? await container.studentsRepository.getStudent(studentId: studentId)
                    guard shouldApplyIncomingLanChange(
                        change,
                        existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                        existingDeviceId: existing?.trace.deviceId,
                        alternatePendingIds: ["\(studentId)"]
                    ) else { continue }
                    try await container.studentsRepository.deleteStudent(studentId: studentId)
                }

            case "class_roster":
                let classId = int64Value(payloadObject["classId"]) ?? 0
                guard classId > 0 else { continue }
                let rawStudentIds = payloadObject["studentIds"] as? [Any] ?? []
                let remoteIds = Set(rawStudentIds.compactMap { int64Value($0) })
                let localIds = Set(try await container.classesRepository.listStudentsInClass(classId: classId).map { $0.id })
                for id in remoteIds.subtracting(localIds) {
                    // Añadir siempre es seguro (ver razonamiento equivalente en
                    // SqlDelightSyncAdapter.applyIncomingChangesLww, misma entidad).
                    try await container.classesRepository.addStudentToClass(classId: classId, studentId: id)
                }
                for id in localIds.subtracting(remoteIds) {
                    // Solo dar de baja si este snapshot es al menos tan reciente como
                    // la última alta/baja local conocida para ESTE alumno: evita que un
                    // snapshot de roster desactualizado borre a alguien recién añadido.
                    let localEnrollmentAt = (try await container.classesRepository.latestEnrollmentUpdatedAt(classId: classId, studentId: id))?.int64Value
                    if localEnrollmentAt == nil || change.updatedAtEpochMs >= localEnrollmentAt! {
                        try await container.classesRepository.removeStudentFromClass(classId: classId, studentId: id)
                    }
                }

            case "evaluation":
                guard
                    let classId = int64Value(payloadObject["classId"]),
                    let code = payloadObject["code"] as? String,
                    let name = payloadObject["name"] as? String,
                    let type = payloadObject["type"] as? String
                else { continue }
                let evaluationId = int64Value(payloadObject["id"]) ?? 0
                let existing: Evaluation?
                if evaluationId > 0 {
                    do {
                        existing = try await container.evaluationsRepository.getEvaluation(evaluationId: evaluationId)
                    } catch {
                        continue
                    }
                } else {
                    existing = nil
                }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: evaluationId > 0 ? ["\(evaluationId)"] : []
                ) else { continue }
                let weightKeyPresent = payloadObject.keys.contains("weight")
                let formulaKeyPresent = payloadObject.keys.contains("formula")
                let rubricKeyPresent = payloadObject.keys.contains("rubricId")
                let descriptionKeyPresent = payloadObject.keys.contains("description")
                let needsPrevious =
                    !weightKeyPresent || !formulaKeyPresent || !rubricKeyPresent || !descriptionKeyPresent
                // Sin lectura local no se puede conservar weight/formula/rubricId/description.
                if needsPrevious, existing == nil {
                    continue
                }
                let weight = EvaluationSyncMerge.weight(
                    previous: existing?.weight ?? 1.0,
                    incoming: doubleValue(payloadObject["weight"]),
                    keyPresent: weightKeyPresent
                )
                let formula = EvaluationSyncMerge.optionalText(
                    previous: existing?.formula,
                    incoming: payloadObject["formula"] as? String,
                    keyPresent: formulaKeyPresent
                )
                let rubricId = EvaluationSyncMerge.optionalLong(
                    previous: existing?.rubricId?.int64Value,
                    incoming: int64Value(payloadObject["rubricId"]).flatMap { $0 > 0 ? $0 : nil },
                    keyPresent: rubricKeyPresent
                )
                let description = EvaluationSyncMerge.optionalText(
                    previous: existing?.description_,
                    incoming: payloadObject["description"] as? String,
                    keyPresent: descriptionKeyPresent
                )
                _ = try await container.evaluationsRepository.saveEvaluation(
                    id: kotlinLong(evaluationId > 0 ? evaluationId : nil),
                    classId: classId,
                    code: code,
                    name: name,
                    type: type,
                    weight: weight,
                    formula: formula,
                    rubricId: kotlinLong(rubricId),
                    description: description,
                    authorUserId: nil,
                    createdAtEpochMs: change.updatedAtEpochMs,
                    updatedAtEpochMs: change.updatedAtEpochMs,
                    associatedGroupId: nil,
                    deviceId: change.deviceId,
                    syncVersion: 1
                )

            case "grade":
                let classId = int64Value(payloadObject["classId"]) ?? 0
                let studentId = int64Value(payloadObject["studentId"]) ?? 0
                let receivedColumnId = payloadObject["columnId"] as? String
                let evaluationIdValue = int64Value(payloadObject["evaluationId"])
                
                // Forzar ID estandarizado si tiene evaluación
                let columnId: String
                if let evalId = evaluationIdValue, evalId > 0 {
                    columnId = "eval_\(evalId)"
                } else if let col = receivedColumnId, !col.isEmpty {
                    columnId = col
                } else {
                    columnId = "eval_0"
                }

                if classId > 0, studentId > 0 {
                    let existing: Grade?
                    do {
                        existing = try await container.gradesRepository
                            .listGradesForStudentInClass(studentId: studentId, classId: classId)
                            .first(where: { $0.columnId == columnId })
                    } catch {
                        continue
                    }
                    guard shouldApplyIncomingLanChange(
                        change,
                        existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                        existingDeviceId: existing?.trace.deviceId,
                        alternatePendingIds: ["\(classId)-\(studentId)-\(columnId)"]
                    ) else { continue }
                    let value = GradeSyncMerge.optionalDouble(
                        previous: existing?.value?.doubleValue,
                        incoming: doubleValue(payloadObject["value"]),
                        keyPresent: payloadObject.keys.contains("value")
                    )
                    let evidence = GradeSyncMerge.optionalText(
                        previous: existing?.evidence,
                        incoming: payloadObject["evidence"] as? String,
                        keyPresent: payloadObject.keys.contains("evidence")
                    )
                    let evidencePath = GradeSyncMerge.optionalText(
                        previous: existing?.evidencePath,
                        incoming: payloadObject["evidencePath"] as? String,
                        keyPresent: payloadObject.keys.contains("evidencePath")
                    )
                    let rubricSelections = GradeSyncMerge.optionalText(
                        previous: existing?.rubricSelections,
                        incoming: payloadObject["rubricSelections"] as? String,
                        keyPresent: payloadObject.keys.contains("rubricSelections")
                    )
                    try await container.gradesRepository.upsertGrade(
                        classId: classId,
                        studentId: studentId,
                        columnId: columnId,
                        evaluationId: kotlinLong(evaluationIdValue),
                        value: value.map { KotlinDouble(value: $0) },
                        evidence: evidence,
                        evidencePath: evidencePath,
                        rubricSelections: rubricSelections,
                        updatedAtEpochMs: change.updatedAtEpochMs,
                        deviceId: change.deviceId,
                        syncVersion: 1
                    )
                }

            case "weekly_slot":
                guard
                    let classId = int64Value(payloadObject["schoolClassId"] ?? payloadObject["classId"]),
                    let dayOfWeek = int64Value(payloadObject["dayOfWeek"]).map(Int.init),
                    let startTime = payloadObject["startTime"] as? String,
                    let endTime = payloadObject["endTime"] as? String
                else { continue }
                let incomingId = int64Value(payloadObject["id"]) ?? 0
                let existingSlots = container.weeklyTemplateRepository
                    .getSlotsForClass(schoolClassId: classId)
                    .map {
                        WeeklySlotSyncMerge.ExistingSlot(
                            id: $0.id,
                            dayOfWeek: Int($0.dayOfWeek),
                            startTime: $0.startTime,
                            endTime: $0.endTime
                        )
                    }
                let matchedId = WeeklySlotSyncMerge.matchedId(
                    incomingId: incomingId,
                    dayOfWeek: dayOfWeek,
                    startTime: startTime,
                    endTime: endTime,
                    existing: existingSlots
                )
                let resolvedId = WeeklySlotSyncMerge.keptId(incoming: incomingId, matched: matchedId)
                // Sin id remoto ni franja local (grupo/día/horas), no inventar una copia.
                guard resolvedId > 0 else { continue }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: nil,
                    existingDeviceId: nil,
                    alternatePendingIds: ["\(resolvedId)"]
                ) else { continue }
                _ = try await container.weeklyTemplateRepository.insert(
                    slot: WeeklySlotTemplate(
                        id: resolvedId,
                        schoolClassId: classId,
                        dayOfWeek: Int32(dayOfWeek),
                        startTime: startTime,
                        endTime: endTime
                    )
                )

            case "notebook_tab":
                guard
                    let classId = int64Value(payloadObject["classId"]),
                    let tabId = payloadObject["id"] as? String,
                    let title = payloadObject["title"] as? String
                else { continue }
                let existing: NotebookTab?
                do {
                    existing = try await container.notebookConfigRepository.listTabs(classId: classId)
                        .first { $0.id == tabId }
                } catch {
                    continue
                }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: [tabId]
                ) else { continue }
                let orderKeyPresent = payloadObject.keys.contains("order")
                let parentKeyPresent = payloadObject.keys.contains("parentTabId")
                let descriptionKeyPresent = payloadObject.keys.contains("description")
                let needsPrevious = !orderKeyPresent || !parentKeyPresent || !descriptionKeyPresent
                // Sin lectura local no se inventan order/parentTabId/description.
                if needsPrevious, existing == nil {
                    continue
                }
                let incomingOrder = (payloadObject["order"] as? Int)
                    ?? (int64Value(payloadObject["order"]).map { Int($0) })
                let incomingParent = (payloadObject["parentTabId"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .nilIfEmpty
                let incomingDescription = (payloadObject["description"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .nilIfEmpty
                let order = NotebookTabSyncMerge.order(
                    previous: existing?.order ?? 0,
                    incoming: incomingOrder,
                    keyPresent: orderKeyPresent
                )
                let parentTabId = NotebookTabSyncMerge.optionalText(
                    previous: existing?.parentTabId,
                    incoming: incomingParent,
                    keyPresent: parentKeyPresent
                )
                let description = NotebookTabSyncMerge.optionalText(
                    previous: existing?.description,
                    incoming: incomingDescription,
                    keyPresent: descriptionKeyPresent
                )
                // Peso de bloque: sin la clave (dispositivo antiguo) se conserva el local.
                // No entra en needsPrevious para no descartar pestañas de un dispositivo antiguo.
                let weight: KotlinDouble? = payloadObject.keys.contains("weight")
                    ? NotebookTabSyncMerge.weight(payloadObject["weight"])
                    : existing?.weight
                let updatedAt = Instant.companion.fromEpochMilliseconds(epochMilliseconds: change.updatedAtEpochMs)
                let trace = AuditTrace(
                    authorUserId: nil,
                    createdAt: updatedAt,
                    updatedAt: updatedAt,
                    associatedGroupId: nil,
                    deviceId: change.deviceId,
                    syncVersion: 1
                )
                try await container.notebookRepository.saveTab(
                    classId: classId,
                    tab: NotebookTab(
                        id: tabId,
                        title: title,
                        description: description,
                        order: order,
                        parentTabId: parentTabId,
                        fixedColumnWidth: existing?.fixedColumnWidth,
                        trace: trace,
                        weight: weight
                    )
                )

            case "notebook_group":
                guard
                    let classId = int64Value(payloadObject["classId"]) ?? int64Value(payloadObject["class_id"]),
                    let tabId = (payloadObject["tabId"] as? String) ?? (payloadObject["tab_id"] as? String),
                    let name = payloadObject["name"] as? String
                else { continue }
                let groupId = int64Value(payloadObject["id"]) ?? int64Value(payloadObject["group_id"]) ?? 0
                let existing: NotebookWorkGroup?
                do {
                    existing = try await container.notebookConfigRepository.listWorkGroups(classId: classId, tabId: nil)
                        .first { $0.id == groupId }
                } catch {
                    continue
                }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: ["\(groupId)", "group-\(groupId)"]
                ) else { continue }
                let orderKeyPresent = payloadObject.keys.contains("order")
                let situationKeyPresent = payloadObject.keys.contains("learningSituationId")
                    || payloadObject.keys.contains("learning_situation_id")
                let needsPrevious = !orderKeyPresent || !situationKeyPresent
                // Sin lectura local no se inventan order/learningSituationId.
                if needsPrevious, existing == nil {
                    continue
                }
                let incomingOrder = (payloadObject["order"] as? Int)
                    ?? (int64Value(payloadObject["order"]).map { Int($0) })
                let incomingSituation = int64Value(payloadObject["learningSituationId"])
                    ?? int64Value(payloadObject["learning_situation_id"])
                let order = NotebookGroupSyncMerge.order(
                    previous: existing?.order ?? 0,
                    incoming: incomingOrder,
                    keyPresent: orderKeyPresent
                )
                let learningSituationId = NotebookGroupSyncMerge.optionalLong(
                    previous: existing?.learningSituationId?.int64Value,
                    incoming: incomingSituation,
                    keyPresent: situationKeyPresent
                )
                let updatedAt = Instant.companion.fromEpochMilliseconds(epochMilliseconds: change.updatedAtEpochMs)
                let trace = AuditTrace(
                    authorUserId: nil,
                    createdAt: updatedAt,
                    updatedAt: updatedAt,
                    associatedGroupId: nil,
                    deviceId: change.deviceId,
                    syncVersion: 1,
                )
                _ = try await container.notebookRepository.saveWorkGroup(
                    classId: classId,
                    workGroup: NotebookWorkGroup(
                        id: groupId,
                        classId: classId,
                        tabId: tabId,
                        name: name,
                        order: order,
                        learningSituationId: learningSituationId.map { KotlinLong(value: $0) },
                        trace: trace
                    )
                )

            case "notebook_group_member":
                guard
                    let classId = int64Value(payloadObject["classId"]) ?? int64Value(payloadObject["class_id"]),
                    let tabId = (payloadObject["tabId"] as? String) ?? (payloadObject["tab_id"] as? String),
                    let groupId = int64Value(payloadObject["groupId"]) ?? int64Value(payloadObject["group_id"]),
                    let studentId = int64Value(payloadObject["studentId"]) ?? int64Value(payloadObject["student_id"])
                else { continue }
                let existingMember = try? await container.notebookConfigRepository
                    .listWorkGroupMembers(classId: classId, tabId: tabId)
                    .first { $0.studentId == studentId }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existingMember?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existingMember?.trace.deviceId,
                    alternatePendingIds: [
                        "\(classId)|\(tabId)|\(groupId)|\(studentId)",
                        "group-member-\(classId)-\(tabId)-\(groupId)-\(studentId)"
                    ]
                ) else { continue }
                try await container.notebookConfigRepository.assignStudentsToWorkGroup(
                    classId: classId,
                    tabId: tabId,
                    groupId: groupId,
                    studentIds: [KotlinLong(value: studentId)]
                )

            case "notebook_column_category":
                guard
                    let classId = int64Value(payloadObject["classId"]),
                    let id = payloadObject["id"] as? String,
                    let tabId = payloadObject["tabId"] as? String,
                    let name = payloadObject["name"] as? String
                else { continue }
                let existingCategory = try? await container.notebookConfigRepository
                    .listColumnCategories(classId: classId, tabId: nil)
                    .first { $0.id == id }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existingCategory?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existingCategory?.trace.deviceId,
                    alternatePendingIds: [id]
                ) else { continue }
                let updatedAt = Instant.companion.fromEpochMilliseconds(epochMilliseconds: change.updatedAtEpochMs)
                let trace = AuditTrace(
                    authorUserId: nil,
                    createdAt: updatedAt,
                    updatedAt: updatedAt,
                    associatedGroupId: nil,
                    deviceId: change.deviceId,
                    syncVersion: 1
                )
                try await container.notebookRepository.saveColumnCategory(
                    classId: classId,
                    category: NotebookColumnCategory(
                        id: id,
                        classId: classId,
                        tabId: tabId,
                        name: name,
                        order: Int32(payloadObject["order"] as? Int ?? 0),
                        isCollapsed: boolValue(payloadObject["isCollapsed"] ?? payloadObject["is_collapsed"]) ?? false,
                        trace: trace
                    )
                )

            case "notebook_column":
                guard
                    let classId = int64Value(payloadObject["classId"]),
                    let _ = payloadObject["id"] as? String,
                    let title = payloadObject["title"] as? String
                else { continue }

                let evaluationIdValue = int64Value(payloadObject["evaluationId"]).flatMap { $0 > 0 ? $0 : nil }
                let rubricId = int64Value(payloadObject["rubricId"]).flatMap { $0 > 0 ? $0 : nil }

                let resolvedColumnId: String = {
                    if let evalId = evaluationIdValue, evalId > 0 { return "eval_\(evalId)" }
                    return payloadObject["id"] as? String ?? UUID().uuidString
                }()

                let existing: NotebookColumnDefinition?
                do {
                    existing = try await container.notebookConfigRepository.listColumns(classId: classId)
                        .first { $0.id == resolvedColumnId }
                } catch {
                    continue
                }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: [resolvedColumnId]
                ) else { continue }

                let typeKeyPresent = payloadObject.keys.contains("type") || payloadObject.keys.contains("column_type")
                let incomingTypeRaw = (payloadObject["type"] as? String) ?? (payloadObject["column_type"] as? String)
                let type = NotebookColumnSyncMerge.typeValue(
                    previous: existing?.type ?? .numeric,
                    incoming: incomingTypeRaw.map { notebookColumnType(from: $0) },
                    keyPresent: typeKeyPresent
                )

                let tabKeysPresent = payloadObject.keys.contains("tabIdsCsv")
                    || payloadObject.keys.contains("tab_ids_csv")
                    || payloadObject.keys.contains("tabIds")
                    || payloadObject.keys.contains("tab_ids")
                let sharedKeyPresent = payloadObject.keys.contains("sharedAcrossTabs")
                    || payloadObject.keys.contains("shared_across_tabs")

                let rawTabIds: [String] = {
                    if let csv = payloadObject["tabIdsCsv"] as? String {
                        return csv.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    } else if let csv = payloadObject["tab_ids_csv"] as? String {
                        return csv.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    } else if let arr = (payloadObject["tabIdsCsv"] ?? payloadObject["tabIds"]) as? [String] {
                        return arr
                    } else if let arr = (payloadObject["tab_ids_csv"] ?? payloadObject["tab_ids"]) as? [String] {
                        return arr
                    } else {
                        return []
                    }
                }()

                let existingTabs = try await container.notebookConfigRepository.listTabs(classId: classId)
                let incomingTitles = parseDelimitedStringList(payloadObject["tabTitlesCsv"] ?? payloadObject["tab_titles_csv"])
                let resolvedTabIds = resolveNotebookColumnTabIds(
                    rawTabIds: rawTabIds,
                    incomingTitles: incomingTitles,
                    existingTabs: existingTabs
                )

                let sharedAcrossTabs = NotebookColumnSyncMerge.flag(
                    previous: existing?.sharedAcrossTabs ?? false,
                    incoming: boolValue(payloadObject["sharedAcrossTabs"] ?? payloadObject["shared_across_tabs"]),
                    keyPresent: sharedKeyPresent
                )
                let finalTabIds: [String] = {
                    if sharedAcrossTabs { return existingTabs.map { $0.id } }
                    if tabKeysPresent { return resolvedTabIds }
                    return existing?.tabIds ?? resolvedTabIds
                }()
                let colorHex = NotebookColumnSyncMerge.optionalText(
                    previous: existing?.colorHex,
                    incoming: normalizeHexColor(payloadObject["colorHex"] as? String),
                    keyPresent: payloadObject.keys.contains("colorHex")
                )
                let formula = NotebookColumnSyncMerge.optionalText(
                    previous: existing?.formula,
                    incoming: payloadObject["formula"] as? String,
                    keyPresent: payloadObject.keys.contains("formula")
                )
                let categoryIdRaw = (payloadObject["categoryId"] as? String) ?? (payloadObject["category_id"] as? String)
                let categoryIdIncoming = categoryIdRaw?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? categoryIdRaw : nil
                let categoryId = NotebookColumnSyncMerge.optionalText(
                    previous: existing?.categoryId,
                    incoming: categoryIdIncoming,
                    keyPresent: payloadObject.keys.contains("categoryId") || payloadObject.keys.contains("category_id")
                )

                let updatedAt = Instant.companion.fromEpochMilliseconds(epochMilliseconds: change.updatedAtEpochMs)
                let trace = AuditTrace(
                    authorUserId: nil,
                    createdAt: updatedAt,
                    updatedAt: updatedAt,
                    associatedGroupId: nil,
                    deviceId: change.deviceId,
                    syncVersion: 1
                )

                // Evita perder columnas sincronizadas por FK cuando la evaluación aún no
                // ha llegado en este pull (desfase de cursores u orden de cambios).
                if let evalId = evaluationIdValue {
                    let existingEval = try await container.evaluationsRepository.getEvaluation(evaluationId: evalId)
                    if existingEval == nil {
                        let payloadType = (payloadObject["type"] as? String) ?? (payloadObject["column_type"] as? String) ?? "Evaluación"
                        _ = try await container.evaluationsRepository.saveEvaluation(
                            id: KotlinLong(value: evalId),
                            classId: classId,
                            code: "SYNC_\(evalId)",
                            name: title,
                            type: payloadType,
                            weight: NotebookColumnSyncMerge.weight(
                                previous: existing?.weight ?? 1.0,
                                incoming: doubleValue(payloadObject["weight"]),
                                keyPresent: payloadObject.keys.contains("weight")
                            ),
                            formula: formula,
                            rubricId: kotlinLong(rubricId),
                            description: nil,
                            authorUserId: nil,
                            createdAtEpochMs: change.updatedAtEpochMs,
                            updatedAtEpochMs: change.updatedAtEpochMs,
                            associatedGroupId: nil,
                            deviceId: change.deviceId,
                            syncVersion: 1
                        )
                    }
                }

                let mergedEvaluationId = NotebookColumnSyncMerge.optionalLong(
                    previous: existing?.evaluationId?.int64Value,
                    incoming: evaluationIdValue,
                    keyPresent: payloadObject.keys.contains("evaluationId")
                )
                let mergedRubricId = NotebookColumnSyncMerge.optionalLong(
                    previous: existing?.rubricId?.int64Value,
                    incoming: rubricId,
                    keyPresent: payloadObject.keys.contains("rubricId")
                )

                try await container.notebookRepository.saveColumn(
                    classId: classId,
                    column: NotebookColumnDefinition(
                        id: resolvedColumnId,
                        title: title,
                        type: type,
                        categoryKind: NotebookColumnSyncMerge.typeValue(
                            previous: existing?.categoryKind ?? .custom,
                            incoming: payloadObject.keys.contains("categoryKind")
                                ? notebookCategoryKind(payloadObject["categoryKind"] as? String)
                                : nil,
                            keyPresent: payloadObject.keys.contains("categoryKind")
                        ),
                        instrumentKind: NotebookColumnSyncMerge.typeValue(
                            previous: existing?.instrumentKind ?? .custom,
                            incoming: payloadObject.keys.contains("instrumentKind")
                                ? notebookInstrumentKind(payloadObject["instrumentKind"] as? String)
                                : nil,
                            keyPresent: payloadObject.keys.contains("instrumentKind")
                        ),
                        inputKind: NotebookColumnSyncMerge.typeValue(
                            previous: existing?.inputKind ?? .text,
                            incoming: payloadObject.keys.contains("inputKind")
                                ? notebookInputKind(payloadObject["inputKind"] as? String)
                                : nil,
                            keyPresent: payloadObject.keys.contains("inputKind")
                        ),
                        evaluationId: kotlinLong(mergedEvaluationId),
                        rubricId: kotlinLong(mergedRubricId),
                        formula: formula,
                        weight: NotebookColumnSyncMerge.weight(
                            previous: existing?.weight ?? 1.0,
                            incoming: doubleValue(payloadObject["weight"]),
                            keyPresent: payloadObject.keys.contains("weight")
                        ),
                        dateEpochMs: kotlinLong(
                            NotebookColumnSyncMerge.optionalLong(
                                previous: existing?.dateEpochMs?.int64Value,
                                incoming: int64Value(payloadObject["dateEpochMs"] ?? payloadObject["date_epoch_ms"]),
                                keyPresent: payloadObject.keys.contains("dateEpochMs") || payloadObject.keys.contains("date_epoch_ms")
                            )
                        ),
                        unitOrSituation: NotebookColumnSyncMerge.optionalText(
                            previous: existing?.unitOrSituation,
                            incoming: (payloadObject["unitOrSituation"] as? String) ?? (payloadObject["unit_name"] as? String),
                            keyPresent: payloadObject.keys.contains("unitOrSituation") || payloadObject.keys.contains("unit_name")
                        ),
                        competencyCriteriaIds: payloadObject.keys.contains("competencyCriteriaIds") || payloadObject.keys.contains("competency_criteria_ids_csv")
                            ? longList(payloadObject["competencyCriteriaIds"] ?? payloadObject["competency_criteria_ids_csv"])
                            : (existing?.competencyCriteriaIds ?? []),
                        scaleKind: NotebookColumnSyncMerge.typeValue(
                            previous: existing?.scaleKind ?? .custom,
                            incoming: payloadObject.keys.contains("scaleKind")
                                ? notebookScaleKind(payloadObject["scaleKind"] as? String)
                                : nil,
                            keyPresent: payloadObject.keys.contains("scaleKind")
                        ),
                        tabIds: finalTabIds,
                        sessions: existing?.sessions ?? [],
                        sharedAcrossTabs: sharedAcrossTabs,
                        colorHex: colorHex,
                        iconName: NotebookColumnSyncMerge.optionalText(
                            previous: existing?.iconName,
                            incoming: (payloadObject["iconName"] as? String) ?? (payloadObject["icon_name"] as? String),
                            keyPresent: payloadObject.keys.contains("iconName") || payloadObject.keys.contains("icon_name")
                        ),
                        order: NotebookColumnSyncMerge.order(
                            previous: existing?.order ?? -1,
                            incoming: payloadObject["order"] as? Int,
                            keyPresent: payloadObject.keys.contains("order")
                        ),
                        widthDp: NotebookColumnSyncMerge.weight(
                            previous: existing?.widthDp ?? 0.0,
                            incoming: doubleValue(payloadObject["widthDp"] ?? payloadObject["width_dp"]),
                            keyPresent: payloadObject.keys.contains("widthDp") || payloadObject.keys.contains("width_dp")
                        ),
                        categoryId: categoryId,
                        ordinalLevels: existing?.ordinalLevels ?? [],
                        availableIcons: existing?.availableIcons ?? [],
                        countsTowardAverage: NotebookColumnSyncMerge.flag(
                            previous: existing?.countsTowardAverage ?? true,
                            incoming: boolValue(payloadObject["countsTowardAverage"] ?? payloadObject["counts_toward_average"]),
                            keyPresent: payloadObject.keys.contains("countsTowardAverage") || payloadObject.keys.contains("counts_toward_average")
                        ),
                        isPinned: NotebookColumnSyncMerge.flag(
                            previous: existing?.isPinned ?? false,
                            incoming: boolValue(payloadObject["isPinned"] ?? payloadObject["is_pinned"]),
                            keyPresent: payloadObject.keys.contains("isPinned") || payloadObject.keys.contains("is_pinned")
                        ),
                        isHidden: NotebookColumnSyncMerge.flag(
                            previous: existing?.isHidden ?? false,
                            incoming: boolValue(payloadObject["isHidden"] ?? payloadObject["is_hidden"]),
                            keyPresent: payloadObject.keys.contains("isHidden") || payloadObject.keys.contains("is_hidden")
                        ),
                        visibility: NotebookColumnSyncMerge.typeValue(
                            previous: existing?.visibility ?? .visible,
                            incoming: payloadObject.keys.contains("visibility")
                                ? notebookColumnVisibility(payloadObject["visibility"] as? String)
                                : nil,
                            keyPresent: payloadObject.keys.contains("visibility")
                        ),
                        isLocked: NotebookColumnSyncMerge.flag(
                            previous: existing?.isLocked ?? false,
                            incoming: boolValue(payloadObject["isLocked"] ?? payloadObject["is_locked"]),
                            keyPresent: payloadObject.keys.contains("isLocked") || payloadObject.keys.contains("is_locked")
                        ),
                        isTemplate: NotebookColumnSyncMerge.flag(
                            previous: existing?.isTemplate ?? false,
                            incoming: boolValue(payloadObject["isTemplate"] ?? payloadObject["is_template"]),
                            keyPresent: payloadObject.keys.contains("isTemplate") || payloadObject.keys.contains("is_template")
                        ),
                        emptyCellPolicy: existing?.emptyCellPolicy ?? .excludeFromAverage,
                        trace: trace
                    )
                )

            case "notebook_cell":
                guard
                    let classId = int64Value(payloadObject["classId"]),
                    let studentId = int64Value(payloadObject["studentId"]),
                    let columnId = payloadObject["columnId"] as? String
                else { continue }

                let existing: PersistedNotebookCell?
                do {
                    existing = try await container.notebookCellsRepository.listClassCells(classId: classId)
                        .first { $0.studentId == studentId && $0.columnId == columnId }
                } catch {
                    continue
                }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: ["\(classId)-\(studentId)-\(columnId)"]
                ) else { continue }

                let textValue = NotebookCellSyncMerge.optionalText(
                    previous: existing?.textValue,
                    incoming: payloadObject["textValue"] as? String,
                    keyPresent: payloadObject.keys.contains("textValue")
                )
                let boolValue = NotebookCellSyncMerge.optionalBool(
                    previous: existing?.boolValue?.boolValue,
                    incoming: payloadObject["boolValue"] as? Bool,
                    keyPresent: payloadObject.keys.contains("boolValue")
                )
                let iconValue = NotebookCellSyncMerge.optionalText(
                    previous: existing?.iconValue,
                    incoming: payloadObject["iconValue"] as? String,
                    keyPresent: payloadObject.keys.contains("iconValue")
                )
                let ordinalValue = NotebookCellSyncMerge.optionalText(
                    previous: existing?.ordinalValue,
                    incoming: payloadObject["ordinalValue"] as? String,
                    keyPresent: payloadObject.keys.contains("ordinalValue")
                )
                let note = NotebookCellSyncMerge.optionalText(
                    previous: existing?.annotation?.note,
                    incoming: payloadObject["note"] as? String,
                    keyPresent: payloadObject.keys.contains("note")
                )
                let colorHex = NotebookCellSyncMerge.optionalText(
                    previous: existing?.annotation?.colorHex,
                    incoming: normalizeHexColor(payloadObject["colorHex"] as? String),
                    keyPresent: payloadObject.keys.contains("colorHex")
                )
                let attachmentUris = NotebookCellSyncMerge.attachmentUris(
                    previous: existing?.annotation?.attachmentUris ?? [],
                    incoming: payloadObject["attachmentUris"] as? [String],
                    keyPresent: payloadObject.keys.contains("attachmentUris")
                )

                try await container.notebookCellsRepository.saveCell(
                    classId: classId,
                    studentId: studentId,
                    columnId: columnId,
                    textValue: textValue,
                    boolValue: boolValue.map { KotlinBoolean(value: $0) },
                    iconValue: iconValue,
                    ordinalValue: ordinalValue,
                    note: note,
                    colorHex: colorHex,
                    attachmentUris: attachmentUris,
                    authorUserId: nil,
                    associatedGroupId: nil,
                    updatedAtEpochMs: change.updatedAtEpochMs,
                    deviceId: change.deviceId,
                    syncVersion: 1
                )

            case "notebook_instrument_template":
                guard
                    let id = payloadObject["id"] as? String,
                    let classId = int64Value(payloadObject["classId"]),
                    let columnId = payloadObject["columnId"] as? String,
                    let title = payloadObject["title"] as? String
                else { continue }

                let kindStr = (payloadObject["kind"] as? String) ?? "observation"
                let inputKindStr = (payloadObject["inputKind"] as? String) ?? "structuredObservation"
                let kind = notebookInstrumentTemplateKind(kindStr)
                let inputKind = notebookInputKind(inputKindStr)
                let evaluationId = int64Value(payloadObject["evaluationId"]).flatMap { $0 > 0 ? KotlinLong(value: $0) : nil }
                let source = payloadObject["source"] as? String
                let createdAtMs = int64Value(payloadObject["createdAtEpochMs"]) ?? change.updatedAtEpochMs
                let createdAt = Instant.companion.fromEpochMilliseconds(epochMilliseconds: createdAtMs)
                let updatedAt = Instant.companion.fromEpochMilliseconds(epochMilliseconds: change.updatedAtEpochMs)

                let template = NotebookInstrumentTemplate(
                    id: id,
                    classId: classId,
                    columnId: columnId,
                    evaluationId: evaluationId,
                    title: title,
                    kind: kind,
                    inputKind: inputKind,
                    source: source,
                    trace: AuditTrace(
                        authorUserId: nil,
                        createdAt: createdAt,
                        updatedAt: updatedAt,
                        associatedGroupId: KotlinLong(value: classId),
                        deviceId: change.deviceId,
                        syncVersion: 1
                    )
                )
                let existingDetail: NotebookInstrumentDetail?
                do {
                    existingDetail = try await container.notebookInstrumentsRepository.getTemplateForColumn(columnId: columnId)
                } catch {
                    continue
                }
                let existingTemplate = existingDetail?.template_
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existingTemplate?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existingTemplate?.trace.deviceId,
                    alternatePendingIds: [id]
                ) else { continue }
                let existingItems = existingDetail?.items ?? []
                try await container.notebookInstrumentsRepository.saveTemplate(template: template, items: existingItems)

            case "notebook_instrument_item":
                guard
                    let id = payloadObject["id"] as? String,
                    let templateId = payloadObject["templateId"] as? String,
                    let itemKey = payloadObject["itemKey"] as? String,
                    let title = payloadObject["title"] as? String
                else { continue }

                let updatedAt = Instant.companion.fromEpochMilliseconds(epochMilliseconds: change.updatedAtEpochMs)
                let targetColId = templateId.hasPrefix("template_") ? String(templateId.dropFirst(9)) : templateId
                let detail: NotebookInstrumentDetail
                do {
                    guard let loaded = try await container.notebookInstrumentsRepository.getTemplateForColumn(columnId: targetColId) else {
                        continue
                    }
                    detail = loaded
                } catch {
                    continue
                }
                let previous = detail.items.first { $0.id == id }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: previous?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: previous?.trace.deviceId,
                    alternatePendingIds: [id]
                ) else { continue }
                let itemType = payloadObject.keys.contains("itemType")
                    ? notebookInstrumentItemType((payloadObject["itemType"] as? String) ?? "scale14")
                    : (previous?.type ?? notebookInstrumentItemType("scale14"))
                let options = InstrumentItemMerge.options(
                    previous: previous?.options ?? [],
                    incoming: payloadObject.keys.contains("optionsCsv")
                        ? ((payloadObject["optionsCsv"] as? String) ?? "").split(separator: "|").map(String.init).filter { !$0.isEmpty }
                        : nil
                )
                let required = InstrumentItemMerge.flag(
                    previous: previous?.required ?? true,
                    incoming: payloadObject.keys.contains("required") ? boolValue(payloadObject["required"]) : nil
                )
                let sortOrder = InstrumentItemMerge.order(
                    previous: Int(previous?.order ?? 0),
                    incoming: payloadObject.keys.contains("sortOrder") ? int64Value(payloadObject["sortOrder"]).map(Int.init) : nil
                )
                let helpText = payloadObject.keys.contains("helpText")
                    ? payloadObject["helpText"] as? String
                    : previous?.helpText

                let item = NotebookInstrumentItem(
                    id: id,
                    templateId: templateId,
                    key: itemKey,
                    title: title,
                    type: itemType,
                    options: options,
                    required: required,
                    order: Int32(sortOrder),
                    helpText: helpText?.isEmpty == true ? nil : helpText,
                    trace: AuditTrace(
                        authorUserId: nil,
                        createdAt: updatedAt,
                        updatedAt: updatedAt,
                        associatedGroupId: nil,
                        deviceId: change.deviceId,
                        syncVersion: 1
                    )
                )
                var items = detail.items.filter { $0.id != id }
                items.append(item)
                items.sort { $0.order < $1.order }
                try await container.notebookInstrumentsRepository.saveTemplate(template: detail.template_, items: items)

            case "notebook_instrument_response":
                guard
                    let classId = int64Value(payloadObject["classId"]),
                    let studentId = int64Value(payloadObject["studentId"]),
                    let columnId = payloadObject["columnId"] as? String,
                    let itemId = payloadObject["itemId"] as? String
                else { continue }

                let loadedResponses: [NotebookInstrumentResponse]
                do {
                    loadedResponses = try await container.notebookInstrumentsRepository.listResponsesForCell(
                        classId: classId,
                        studentId: studentId,
                        columnId: columnId
                    )
                } catch {
                    continue
                }
                let previous = loadedResponses.first { $0.itemId == itemId }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: previous?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: previous?.trace.deviceId,
                    alternatePendingIds: ["\(classId)-\(studentId)-\(columnId)-\(itemId)"]
                ) else { continue }
                let textValue = payloadObject.keys.contains("valueText")
                    ? (payloadObject["valueText"] as? String ?? "")
                    : (previous?.textValue ?? "")
                let boolVal = payloadObject.keys.contains("valueBool")
                    ? boolValue(payloadObject["valueBool"])
                    : previous?.boolValue?.boolValue
                let numValue = payloadObject.keys.contains("valueNumber")
                    ? ((payloadObject["valueNumber"] as? String) ?? "")
                    : (previous?.numberValue?.doubleValue).map { String($0) } ?? ""

                guard let responses = InstrumentResponseMerge.replacing(
                    existing: loadedResponses,
                    removeWhere: { $0.itemId == itemId },
                    incoming: NotebookInstrumentResponse(
                    classId: classId,
                    studentId: studentId,
                    columnId: columnId,
                    itemId: itemId,
                    textValue: textValue,
                    boolValue: boolVal.map { KotlinBoolean(value: $0) },
                    numberValue: numValue.isEmpty ? nil : KotlinDouble(value: Double(numValue) ?? 0.0),
                    trace: AuditTrace(
                        authorUserId: nil,
                        createdAt: Instant.companion.fromEpochMilliseconds(epochMilliseconds: change.updatedAtEpochMs),
                        updatedAt: Instant.companion.fromEpochMilliseconds(epochMilliseconds: change.updatedAtEpochMs),
                        associatedGroupId: nil,
                        deviceId: change.deviceId,
                        syncVersion: 1
                    )
                )
                ) else { continue }
                _ = try await container.notebookInstrumentsRepository.saveResponses(
                    classId: classId,
                    studentId: studentId,
                    columnId: columnId,
                    responses: responses,
                    updatedAtEpochMs: change.updatedAtEpochMs,
                    deviceId: change.deviceId,
                    syncVersion: 1
                )

            case "teaching_unit":
                guard let name = payloadObject["name"] as? String else { continue }
                let incomingId = int64Value(payloadObject["id"]) ?? 0
                let existingUnits: [TeachingUnit]
                do {
                    existingUnits = try await container.plannerRepository.listAllTeachingUnits()
                } catch {
                    continue
                }
                let existing = existingUnits.first { $0.id == incomingId }
                let existingUnitRow = incomingId > 0
                    ? container.database.plannerQueries.selectAllTeachingUnits().executeAsList().first(where: { $0.id == incomingId })
                    : nil
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existingUnitRow?.updated_at_epoch_ms,
                    existingDeviceId: existingUnitRow?.device_id,
                    alternatePendingIds: incomingId > 0 ? ["\(incomingId)"] : []
                ) else { continue }
                let unit = TeachingUnit(
                    id: incomingId,
                    name: name,
                    description: TeachingUnitSyncMerge.text(
                        previous: existing?.description_ ?? "",
                        incoming: payloadObject["description"] as? String,
                        keyPresent: payloadObject.keys.contains("description")
                    ),
                    colorHex: payloadObject.keys.contains("colorHex")
                        ? (normalizeHexColor(payloadObject["colorHex"] as? String) ?? existing?.colorHex ?? "#4A90D9")
                        : (existing?.colorHex ?? "#4A90D9"),
                    groupId: payloadObject.keys.contains("groupId")
                        ? kotlinLong(int64Value(payloadObject["groupId"]))
                        : existing?.groupId,
                    schoolClassId: payloadObject.keys.contains("schoolClassId")
                        ? kotlinLong(int64Value(payloadObject["schoolClassId"]))
                        : existing?.schoolClassId,
                    startDate: payloadObject.keys.contains("startDate")
                        ? localDate(from: payloadObject["startDate"])
                        : existing?.startDate,
                    endDate: payloadObject.keys.contains("endDate")
                        ? localDate(from: payloadObject["endDate"])
                        : existing?.endDate
                )
                let savedUnitId = try await container.plannerRepository.upsertTeachingUnit(unit: unit)
                if savedUnitId.int64Value > 0 {
                    container.database.plannerQueries.upsertTeachingUnit(
                        id: savedUnitId,
                        group_id: unit.groupId,
                        school_class_id: unit.schoolClassId,
                        name: unit.name,
                        description: unit.description_,
                        color_hex: unit.colorHex,
                        start_date: unit.startDate?.description(),
                        end_date: unit.endDate?.description(),
                        updated_at_epoch_ms: change.updatedAtEpochMs,
                        device_id: change.deviceId,
                        sync_version: 1
                    )
                }

            case "learning_situation":
                let updatedAt = Instant.companion.fromEpochMilliseconds(epochMilliseconds: change.updatedAtEpochMs)
                let incomingId = int64Value(payloadObject["id"]) ?? 0
                let existing: LearningSituation?
                if incomingId > 0 {
                    do {
                        existing = try await container.learningSituationsRepository.getSituation(id: incomingId)
                    } catch {
                        continue
                    }
                } else {
                    existing = nil
                }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: incomingId > 0 ? ["\(incomingId)"] : []
                ) else { continue }
                func kept(_ key: String, previous: String) -> String {
                    TeachingUnitSyncMerge.text(
                        previous: previous,
                        incoming: payloadObject[key] as? String,
                        keyPresent: payloadObject.keys.contains(key)
                    )
                }
                let sessionCount = payloadObject.keys.contains("sessionCount")
                    ? Int32(int64Value(payloadObject["sessionCount"]) ?? Int64(existing?.sessionCount ?? 0))
                    : (existing?.sessionCount ?? 0)
                let isDraft = LearningSituationSyncMerge.staysDraft(
                    previousIsDraft: existing?.status == .draft,
                    incoming: payloadObject["status"] as? String,
                    keyPresent: payloadObject.keys.contains("status")
                )
                _ = try await container.learningSituationsRepository.saveSituation(
                    situation: LearningSituation(
                        id: incomingId,
                        title: kept("title", previous: existing?.title ?? "Situación"),
                        stageLabel: kept("stageLabel", previous: existing?.stageLabel ?? ""),
                        courseLabel: kept("courseLabel", previous: existing?.courseLabel ?? ""),
                        subjectLabel: kept("subjectLabel", previous: existing?.subjectLabel ?? ""),
                        termLabel: kept("termLabel", previous: existing?.termLabel ?? ""),
                        centerLabel: kept("centerLabel", previous: existing?.centerLabel ?? ""),
                        sessionCount: sessionCount,
                        challenge: kept("challenge", previous: existing?.challenge ?? ""),
                        finalProduct: kept("finalProduct", previous: existing?.finalProduct ?? ""),
                        payloadJson: kept("payloadJson", previous: existing?.payloadJson ?? "{}"),
                        status: isDraft ? .draft : .active,
                        trace: AuditTrace(
                            authorUserId: nil, createdAt: updatedAt, updatedAt: updatedAt,
                            associatedGroupId: nil, deviceId: change.deviceId, syncVersion: 1
                        )
                    )
                )

            case "learning_situation_version":
                guard let situationId = int64Value(payloadObject["learningSituationId"]),
                      let hash = payloadObject["sha256"] as? String else { continue }
                let existingVersions: [LearningSituationVersion]
                do {
                    existingVersions = try await container.learningSituationsRepository.listVersions(learningSituationId: situationId)
                } catch {
                    continue
                }
                let incomingVersionId = int64Value(payloadObject["id"]) ?? 0
                let existing = existingVersions.first { $0.id == incomingVersionId && incomingVersionId > 0 }
                    ?? existingVersions.first { $0.sha256 == hash }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: incomingVersionId > 0 ? ["\(incomingVersionId)"] : []
                ) else { continue }
                let downloadedPath = await downloadLearningSituationDocumentIfNeeded(sha256: hash)
                let updatedAt = Instant.companion.fromEpochMilliseconds(epochMilliseconds: change.updatedAtEpochMs)
                _ = try await container.learningSituationsRepository.saveVersion(
                    version: LearningSituationVersion(
                        id: SituationVersionSyncMerge.keptId(incoming: incomingVersionId, matched: existing?.id),
                        learningSituationId: situationId,
                        versionNumber: SituationVersionSyncMerge.number(
                            previous: existing?.versionNumber ?? 0,
                            incoming: int64Value(payloadObject["versionNumber"]).map(Int32.init),
                            keyPresent: payloadObject.keys.contains("versionNumber")
                        ),
                        originalFileName: TeachingUnitSyncMerge.text(
                            previous: existing?.originalFileName ?? "\(hash).docx",
                            incoming: payloadObject["originalFileName"] as? String,
                            keyPresent: payloadObject.keys.contains("originalFileName")
                        ),
                        sha256: hash,
                        localPath: (downloadedPath?.isEmpty == false) ? downloadedPath : existing?.localPath,
                        sizeBytes: payloadObject.keys.contains("sizeBytes")
                            ? (int64Value(payloadObject["sizeBytes"]) ?? existing?.sizeBytes ?? 0)
                            : (existing?.sizeBytes ?? 0),
                        payloadJson: TeachingUnitSyncMerge.text(
                            previous: existing?.payloadJson ?? "{}",
                            incoming: payloadObject["payloadJson"] as? String,
                            keyPresent: payloadObject.keys.contains("payloadJson")
                        ),
                        warningsJson: TeachingUnitSyncMerge.text(
                            previous: existing?.warningsJson ?? "[]",
                            incoming: payloadObject["warningsJson"] as? String,
                            keyPresent: payloadObject.keys.contains("warningsJson")
                        ),
                        trace: AuditTrace(
                            authorUserId: nil, createdAt: updatedAt, updatedAt: updatedAt,
                            associatedGroupId: nil, deviceId: change.deviceId, syncVersion: 1
                        )
                    )
                )

            case "learning_situation_sequence_version":
                guard let situationId = int64Value(payloadObject["learningSituationId"]),
                      let hash = payloadObject["sha256"] as? String else { continue }
                let existingVersions: [LearningSituationSessionSequenceVersion]
                do {
                    existingVersions = try await container.learningSituationsRepository.listSessionSequenceVersions(learningSituationId: situationId)
                } catch {
                    continue
                }
                let incomingVersionId = int64Value(payloadObject["id"]) ?? 0
                let existing = existingVersions.first { $0.id == incomingVersionId && incomingVersionId > 0 }
                    ?? existingVersions.first { $0.sha256 == hash }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: incomingVersionId > 0 ? ["\(incomingVersionId)"] : []
                ) else { continue }
                let downloadedPath = await downloadLearningSituationDocumentIfNeeded(sha256: hash)
                let updatedAt = Instant.companion.fromEpochMilliseconds(epochMilliseconds: change.updatedAtEpochMs)
                _ = try await container.learningSituationsRepository.saveSessionSequenceVersion(
                    version: LearningSituationSessionSequenceVersion(
                        id: SituationVersionSyncMerge.keptId(incoming: incomingVersionId, matched: existing?.id),
                        learningSituationId: situationId,
                        versionNumber: SituationVersionSyncMerge.number(
                            previous: existing?.versionNumber ?? 0,
                            incoming: int64Value(payloadObject["versionNumber"]).map(Int32.init),
                            keyPresent: payloadObject.keys.contains("versionNumber")
                        ),
                        originalFileName: TeachingUnitSyncMerge.text(
                            previous: existing?.originalFileName ?? "\(hash).docx",
                            incoming: payloadObject["originalFileName"] as? String,
                            keyPresent: payloadObject.keys.contains("originalFileName")
                        ),
                        sha256: hash,
                        localPath: (downloadedPath?.isEmpty == false) ? downloadedPath : existing?.localPath,
                        sizeBytes: payloadObject.keys.contains("sizeBytes")
                            ? (int64Value(payloadObject["sizeBytes"]) ?? existing?.sizeBytes ?? 0)
                            : (existing?.sizeBytes ?? 0),
                        payloadJson: TeachingUnitSyncMerge.text(
                            previous: existing?.payloadJson ?? "{}",
                            incoming: payloadObject["payloadJson"] as? String,
                            keyPresent: payloadObject.keys.contains("payloadJson")
                        ),
                        warningsJson: TeachingUnitSyncMerge.text(
                            previous: existing?.warningsJson ?? "[]",
                            incoming: payloadObject["warningsJson"] as? String,
                            keyPresent: payloadObject.keys.contains("warningsJson")
                        ),
                        trace: AuditTrace(
                            authorUserId: nil, createdAt: updatedAt, updatedAt: updatedAt,
                            associatedGroupId: nil, deviceId: change.deviceId, syncVersion: 1
                        )
                    )
                )

            case "learning_situation_session_plan":
                guard let situationId = int64Value(payloadObject["learningSituationId"]),
                      let sequenceVersionId = int64Value(payloadObject["sequenceVersionId"]),
                      let title = payloadObject["title"] as? String else { continue }
                let incomingId = int64Value(payloadObject["id"]) ?? 0
                let existing: LearningSituationSessionPlan?
                if incomingId > 0 {
                    do {
                        existing = try await container.learningSituationsRepository.getSessionPlan(id: incomingId)
                    } catch {
                        continue
                    }
                } else {
                    existing = nil
                }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: incomingId > 0 ? ["\(incomingId)"] : []
                ) else { continue }
                let updatedAt = Instant.companion.fromEpochMilliseconds(epochMilliseconds: change.updatedAtEpochMs)
                _ = try await container.learningSituationsRepository.saveSessionPlan(
                    plan: LearningSituationSessionPlan(
                        id: incomingId,
                        learningSituationId: situationId,
                        sequenceVersionId: sequenceVersionId,
                        sessionNumber: SituationVersionSyncMerge.number(
                            previous: existing?.sessionNumber ?? 0,
                            incoming: int64Value(payloadObject["sessionNumber"]).map(Int32.init),
                            keyPresent: payloadObject.keys.contains("sessionNumber")
                        ),
                        sourceLabel: TeachingUnitSyncMerge.text(
                            previous: existing?.sourceLabel ?? "",
                            incoming: payloadObject["sourceLabel"] as? String,
                            keyPresent: payloadObject.keys.contains("sourceLabel")
                        ),
                        title: title,
                        sessionType: TeachingUnitSyncMerge.text(
                            previous: existing?.sessionType ?? "",
                            incoming: payloadObject["sessionType"] as? String,
                            keyPresent: payloadObject.keys.contains("sessionType")
                        ),
                        effectiveMinutes: SituationVersionSyncMerge.number(
                            previous: existing?.effectiveMinutes ?? 0,
                            incoming: int64Value(payloadObject["effectiveMinutes"]).map(Int32.init),
                            keyPresent: payloadObject.keys.contains("effectiveMinutes")
                        ),
                        objective: TeachingUnitSyncMerge.text(
                            previous: existing?.objective ?? "",
                            incoming: payloadObject["objective"] as? String,
                            keyPresent: payloadObject.keys.contains("objective")
                        ),
                        criteriaJson: TeachingUnitSyncMerge.text(
                            previous: existing?.criteriaJson ?? "[]",
                            incoming: payloadObject["criteriaJson"] as? String,
                            keyPresent: payloadObject.keys.contains("criteriaJson")
                        ),
                        material: TeachingUnitSyncMerge.text(
                            previous: existing?.material ?? "",
                            incoming: payloadObject["material"] as? String,
                            keyPresent: payloadObject.keys.contains("material")
                        ),
                        developmentJson: TeachingUnitSyncMerge.text(
                            previous: existing?.developmentJson ?? "[]",
                            incoming: payloadObject["developmentJson"] as? String,
                            keyPresent: payloadObject.keys.contains("developmentJson")
                        ),
                        adaptationsJson: TeachingUnitSyncMerge.text(
                            previous: existing?.adaptationsJson ?? "[]",
                            incoming: payloadObject["adaptationsJson"] as? String,
                            keyPresent: payloadObject.keys.contains("adaptationsJson")
                        ),
                        trace: AuditTrace(
                            authorUserId: nil, createdAt: updatedAt, updatedAt: updatedAt,
                            associatedGroupId: nil, deviceId: change.deviceId, syncVersion: 1
                        )
                    )
                )

            case "learning_situation_tournament":
                guard let tournamentId = (payloadObject["id"] as? String) ?? (change.id.isEmpty ? nil : change.id),
                      let classId = int64Value(payloadObject["classId"]),
                      let name = payloadObject["name"] as? String,
                      let format = payloadObject["format"] as? String else { continue }
                // learningSituationId nulo = torneo solo de curso (válido).
                let situationId = int64Value(payloadObject["learningSituationId"])
                let existing: LearningSituationTournament?
                do {
                    existing = try await container.learningSituationsRepository.getTournament(id: tournamentId)
                } catch {
                    continue
                }
                // Última escritura gana: un cambio más antiguo que lo local no pisa el torneo.
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: [tournamentId]
                ) else { continue }
                let updatedAt = Instant.companion.fromEpochMilliseconds(epochMilliseconds: change.updatedAtEpochMs)
                try await container.learningSituationsRepository.saveTournamentFromSync(
                    tournament: LearningSituationTournament(
                        id: tournamentId,
                        learningSituationId: situationId.map { KotlinLong(value: $0) },
                        classId: classId,
                        tabId: payloadObject.keys.contains("tabId") ? (payloadObject["tabId"] as? String) : existing?.tabId,
                        name: name,
                        format: format,
                        status: TeachingUnitSyncMerge.text(
                            previous: existing?.status ?? "draft",
                            incoming: payloadObject["status"] as? String,
                            keyPresent: payloadObject.keys.contains("status")
                        ),
                        configJson: TeachingUnitSyncMerge.text(
                            previous: existing?.configJson ?? "{}",
                            incoming: payloadObject["configJson"] as? String,
                            keyPresent: payloadObject.keys.contains("configJson")
                        ),
                        teamSnapshotJson: TeachingUnitSyncMerge.text(
                            previous: existing?.teamSnapshotJson ?? "[]",
                            incoming: payloadObject["teamSnapshotJson"] as? String,
                            keyPresent: payloadObject.keys.contains("teamSnapshotJson")
                        ),
                        scheduleJson: TeachingUnitSyncMerge.text(
                            previous: existing?.scheduleJson ?? "[]",
                            incoming: payloadObject["scheduleJson"] as? String,
                            keyPresent: payloadObject.keys.contains("scheduleJson")
                        ),
                        resultsJson: TeachingUnitSyncMerge.text(
                            previous: existing?.resultsJson ?? "{}",
                            incoming: payloadObject["resultsJson"] as? String,
                            keyPresent: payloadObject.keys.contains("resultsJson")
                        ),
                        knockoutResultsJson: TeachingUnitSyncMerge.text(
                            previous: existing?.knockoutResultsJson ?? "{}",
                            incoming: payloadObject["knockoutResultsJson"] as? String,
                            keyPresent: payloadObject.keys.contains("knockoutResultsJson")
                        ),
                        trace: AuditTrace(
                            authorUserId: nil, createdAt: updatedAt, updatedAt: updatedAt,
                            associatedGroupId: nil, deviceId: change.deviceId, syncVersion: 1
                        )
                    )
                )

            case "learning_situation_class_link":
                guard let situationId = int64Value(payloadObject["learningSituationId"]),
                      let classId = int64Value(payloadObject["classId"]) else { continue }
                let current = try await container.learningSituationsRepository.listClassLinks(learningSituationId: situationId)
                let classIds = Set(current.map(\.classId) + [classId])
                try await container.learningSituationsRepository.replaceClassLinks(
                    learningSituationId: situationId,
                    classIds: Array(classIds).map { KotlinLong(value: $0) }
                )

            case "learning_situation_link":
                guard let situationId = int64Value(payloadObject["learningSituationId"]),
                      let resourceId = payloadObject["resourceId"] as? String else { continue }
                let existing: LearningSituationLinkedResource?
                do {
                    existing = try await container.learningSituationsRepository
                        .listLinkedResources(learningSituationId: situationId)
                        .first(where: { $0.resourceId == resourceId })
                } catch {
                    continue
                }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: existing.map { ["\($0.id)"] } ?? []
                ) else { continue }
                let kind: LearningSituationResourceKind
                if payloadObject.keys.contains("kind"), let kindName = payloadObject["kind"] as? String {
                    switch kindName {
                    case "TEACHING_UNIT": kind = .teachingUnit
                    case "PLANNING_SESSION": kind = .planningSession
                    case "EVALUATION": kind = .evaluation
                    case "RUBRIC": kind = .rubric
                    default: kind = .notebookColumn
                    }
                } else if let previous = existing?.kind {
                    kind = previous
                } else {
                    continue
                }
                let classId: KotlinLong?
                if payloadObject.keys.contains("classId") {
                    classId = int64Value(payloadObject["classId"]).map { KotlinLong(value: $0) }
                } else {
                    classId = existing?.classId
                }
                let updatedAt = Instant.companion.fromEpochMilliseconds(epochMilliseconds: change.updatedAtEpochMs)
                _ = try await container.learningSituationsRepository.saveLinkedResource(
                    resource: LearningSituationLinkedResource(
                        id: LearningSituationLinkSyncMerge.keptId(
                            incoming: int64Value(payloadObject["id"]) ?? 0,
                            matched: existing?.id
                        ),
                        learningSituationId: situationId,
                        kind: kind,
                        resourceId: resourceId,
                        classId: classId,
                        label: LearningSituationLinkSyncMerge.label(
                            previous: existing?.label ?? "",
                            incoming: payloadObject["label"] as? String,
                            keyPresent: payloadObject.keys.contains("label")
                        ),
                        trace: AuditTrace(
                            authorUserId: nil, createdAt: updatedAt, updatedAt: updatedAt,
                            associatedGroupId: nil, deviceId: change.deviceId, syncVersion: 1
                        )
                    )
                )

            case "planning_session":
                let sessionId = int64Value(payloadObject["id"]) ?? 0
                let existingSession: PlanningSession?
                if sessionId > 0 {
                    do {
                        existingSession = try await container.plannerRepository.getSession(id: sessionId)
                    } catch {
                        continue
                    }
                } else {
                    existingSession = nil
                }
                let existingSessionRow = sessionId > 0
                    ? container.database.plannerQueries.selectSessionById(id: sessionId).executeAsOneOrNull()
                    : nil
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existingSessionRow?.updated_at_epoch_ms,
                    existingDeviceId: existingSessionRow?.device_id,
                    alternatePendingIds: sessionId > 0 ? ["\(sessionId)"] : []
                ) else { continue }
                let teachingUnitId = payloadObject.keys.contains("teachingUnitId")
                    ? (int64Value(payloadObject["teachingUnitId"]) ?? existingSession?.teachingUnitId ?? 0)
                    : (existingSession?.teachingUnitId ?? 0)
                let dayOfWeek = PlanningSessionSyncMerge.placement(
                    previous: existingSession?.dayOfWeek ?? 1,
                    incoming: int64Value(payloadObject["dayOfWeek"]),
                    keyPresent: payloadObject.keys.contains("dayOfWeek")
                )
                let period = PlanningSessionSyncMerge.placement(
                    previous: existingSession?.period ?? 1,
                    incoming: int64Value(payloadObject["period"]),
                    keyPresent: payloadObject.keys.contains("period")
                )
                let weekNumber = PlanningSessionSyncMerge.placement(
                    previous: existingSession?.weekNumber ?? 1,
                    incoming: int64Value(payloadObject["weekNumber"]),
                    keyPresent: payloadObject.keys.contains("weekNumber")
                )
                let year = PlanningSessionSyncMerge.placement(
                    previous: existingSession?.year ?? 2026,
                    incoming: int64Value(payloadObject["year"]),
                    keyPresent: payloadObject.keys.contains("year")
                )
                let status: SessionStatus
                if payloadObject.keys.contains("status"), let statusRaw = payloadObject["status"] as? String {
                    switch statusRaw.uppercased() {
                    case "IN_PROGRESS":
                        status = .inProgress
                    case "COMPLETED":
                        status = .completed
                    case "CANCELLED":
                        status = .cancelled
                    default:
                        status = .planned
                    }
                } else {
                    status = existingSession?.status ?? .planned
                }
                func keptString(_ key: String, current: String) -> String {
                    guard payloadObject.keys.contains(key) else { return current }
                    return payloadObject[key] as? String ?? ""
                }
                func keptOptionalString(_ key: String, current: String?) -> String? {
                    guard payloadObject.keys.contains(key) else { return current }
                    return payloadObject[key] as? String
                }
                func keptOptionalLong(_ key: String, current: KotlinLong?) -> KotlinLong? {
                    guard payloadObject.keys.contains(key) else { return current }
                    guard let value = int64Value(payloadObject[key]), value > 0 else { return nil }
                    return KotlinLong(value: value)
                }
                let session = PlanningSession(
                    id: sessionId,
                    teachingUnitId: teachingUnitId,
                    teachingUnitName: payloadObject["teachingUnitName"] as? String ?? existingSession?.teachingUnitName ?? "Unidad",
                    teachingUnitColor: payloadObject["teachingUnitColor"] as? String ?? existingSession?.teachingUnitColor ?? "#4A90D9",
                    groupId: int64Value(payloadObject["groupId"]) ?? existingSession?.groupId ?? 0,
                    groupName: payloadObject["groupName"] as? String ?? existingSession?.groupName ?? "",
                    dayOfWeek: Int32(dayOfWeek),
                    period: Int32(period),
                    weekNumber: Int32(weekNumber),
                    year: Int32(year),
                    objectives: keptString("objectives", current: existingSession?.objectives ?? ""),
                    activities: keptString("activities", current: existingSession?.activities ?? ""),
                    evaluation: keptString("evaluation", current: existingSession?.evaluation ?? ""),
                    linkedAssessmentIdsCsv: keptString("linkedAssessmentIdsCsv", current: existingSession?.linkedAssessmentIdsCsv ?? ""),
                    teacherScheduleSlotId: keptOptionalLong("teacherScheduleSlotId", current: existingSession?.teacherScheduleSlotId),
                    startTime: keptOptionalString("startTime", current: existingSession?.startTime),
                    endTime: keptOptionalString("endTime", current: existingSession?.endTime),
                    learningSituationSessionPlanId: keptOptionalLong(
                        "learningSituationSessionPlanId",
                        current: existingSession?.learningSituationSessionPlanId
                    ),
                    status: status
                )
                do {
                    let savedSessionId = try await container.plannerRepository.upsertSession(session: session)
                    if let savedRow = container.database.plannerQueries.selectSessionById(id: savedSessionId.int64Value).executeAsOneOrNull() {
                        container.database.plannerQueries.updateSessionById(
                            date: savedRow.date,
                            group_id: savedRow.group_id,
                            period: savedRow.period,
                            unit_id: savedRow.unit_id,
                            objectives: savedRow.objectives,
                            activities: savedRow.activities,
                            evaluation: savedRow.evaluation,
                            linked_assessment_ids_csv: savedRow.linked_assessment_ids_csv,
                            teacher_schedule_slot_id: savedRow.teacher_schedule_slot_id,
                            start_time: savedRow.start_time,
                            end_time: savedRow.end_time,
                            learning_situation_session_plan_id: savedRow.learning_situation_session_plan_id,
                            status: savedRow.status,
                            updated_at_epoch_ms: change.updatedAtEpochMs,
                            device_id: change.deviceId,
                            sync_version: 1,
                            id: savedRow.id
                        )
                    }
                } catch {
                    print("LAN Sync: upsertSession failed for planning_session \(change.id): \(error)")
                    continue
                }

            case "teacher_schedule":
                let updatedAt = Instant.companion.fromEpochMilliseconds(epochMilliseconds: change.updatedAtEpochMs)
                let incomingId = int64Value(payloadObject["id"]) ?? 0
                let existing: TeacherSchedule?
                if incomingId > 0 {
                    do {
                        let primary = try await container.teacherScheduleRepository.getOrCreatePrimarySchedule()
                        existing = primary.id == incomingId ? primary : nil
                    } catch {
                        continue
                    }
                } else {
                    existing = nil
                }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: incomingId > 0 ? ["\(incomingId)"] : []
                ) else { continue }
                let schedule = TeacherSchedule(
                    id: incomingId,
                    ownerUserId: TeacherScheduleSyncMerge.longId(
                        previous: existing?.ownerUserId ?? 1,
                        incoming: int64Value(payloadObject["ownerUserId"]),
                        keyPresent: payloadObject.keys.contains("ownerUserId")
                    ),
                    academicYearId: TeacherScheduleSyncMerge.longId(
                        previous: existing?.academicYearId ?? 1,
                        incoming: int64Value(payloadObject["academicYearId"]),
                        keyPresent: payloadObject.keys.contains("academicYearId")
                    ),
                    name: TeacherScheduleSyncMerge.text(
                        previous: existing?.name ?? "Agenda docente",
                        incoming: payloadObject["name"] as? String,
                        keyPresent: payloadObject.keys.contains("name")
                    ),
                    startDateIso: TeacherScheduleSyncMerge.dates(
                        previous: existing?.startDateIso ?? "",
                        incoming: payloadObject["startDateIso"] as? String,
                        keyPresent: payloadObject.keys.contains("startDateIso")
                    ),
                    endDateIso: TeacherScheduleSyncMerge.dates(
                        previous: existing?.endDateIso ?? "",
                        incoming: payloadObject["endDateIso"] as? String,
                        keyPresent: payloadObject.keys.contains("endDateIso")
                    ),
                    activeWeekdaysCsv: TeacherScheduleSyncMerge.text(
                        previous: existing?.activeWeekdaysCsv ?? "1,2,3,4,5",
                        incoming: payloadObject["activeWeekdaysCsv"] as? String,
                        keyPresent: payloadObject.keys.contains("activeWeekdaysCsv")
                    ),
                    trace: AuditTrace(
                        authorUserId: payloadObject.keys.contains("authorUserId")
                            ? kotlinLong(int64Value(payloadObject["authorUserId"]))
                            : existing?.trace.authorUserId,
                        createdAt: Instant.companion.fromEpochMilliseconds(
                            epochMilliseconds: payloadObject.keys.contains("createdAtEpochMs")
                                ? (int64Value(payloadObject["createdAtEpochMs"]) ?? change.updatedAtEpochMs)
                                : (existing?.trace.createdAt.toEpochMilliseconds() ?? change.updatedAtEpochMs)
                        ),
                        updatedAt: updatedAt,
                        associatedGroupId: payloadObject.keys.contains("associatedGroupId")
                            ? kotlinLong(int64Value(payloadObject["associatedGroupId"]))
                            : existing?.trace.associatedGroupId,
                        deviceId: change.deviceId,
                        syncVersion: 1
                    )
                )
                do {
                    _ = try await container.teacherScheduleRepository.saveSchedule(schedule: schedule)
                } catch {
                    print("LAN Sync: saveSchedule failed for teacher_schedule \(change.id): \(error)")
                    continue
                }

            case "teacher_schedule_slot":
                guard let teacherScheduleId = int64Value(payloadObject["teacherScheduleId"]) else { continue }
                let incomingId = int64Value(payloadObject["id"]) ?? 0
                let existing: TeacherScheduleSlot?
                if incomingId > 0 {
                    do {
                        existing = try await container.teacherScheduleRepository.getScheduleSlot(slotId: incomingId)
                    } catch {
                        continue
                    }
                    if existing == nil {
                        let canCreateFromPayload =
                            payloadObject.keys.contains("schoolClassId")
                            && payloadObject.keys.contains("dayOfWeek")
                            && payloadObject.keys.contains("subjectLabel")
                            && payloadObject.keys.contains("startTime")
                            && payloadObject.keys.contains("endTime")
                        if !canCreateFromPayload { continue }
                    }
                } else {
                    existing = nil
                }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: nil,
                    existingDeviceId: nil,
                    alternatePendingIds: incomingId > 0 ? ["\(incomingId)"] : []
                ) else { continue }
                let startTime: String
                if payloadObject.keys.contains("startTime") {
                    guard let incomingStart = payloadObject["startTime"] as? String else { continue }
                    startTime = incomingStart
                } else if let previousStart = existing?.startTime {
                    startTime = previousStart
                } else {
                    continue
                }
                let endTime: String
                if payloadObject.keys.contains("endTime") {
                    guard let incomingEnd = payloadObject["endTime"] as? String else { continue }
                    endTime = incomingEnd
                } else if let previousEnd = existing?.endTime {
                    endTime = previousEnd
                } else {
                    continue
                }
                let schoolClassId = TeacherScheduleSlotSyncMerge.longId(
                    previous: existing?.schoolClassId ?? 0,
                    incoming: int64Value(payloadObject["schoolClassId"]),
                    keyPresent: payloadObject.keys.contains("schoolClassId")
                )
                guard schoolClassId > 0 else { continue }
                _ = try await container.teacherScheduleRepository.saveScheduleSlot(
                    slot: TeacherScheduleSlot(
                        id: incomingId,
                        teacherScheduleId: teacherScheduleId,
                        schoolClassId: schoolClassId,
                        subjectLabel: TeacherScheduleSlotSyncMerge.text(
                            previous: existing?.subjectLabel ?? "",
                            incoming: payloadObject["subjectLabel"] as? String,
                            keyPresent: payloadObject.keys.contains("subjectLabel")
                        ),
                        unitLabel: TeacherScheduleSlotSyncMerge.optionalText(
                            previous: existing?.unitLabel,
                            incoming: payloadObject["unitLabel"] as? String,
                            keyPresent: payloadObject.keys.contains("unitLabel")
                        ),
                        dayOfWeek: TeacherScheduleSlotSyncMerge.dayOfWeek(
                            previous: existing?.dayOfWeek ?? 1,
                            incoming: int64Value(payloadObject["dayOfWeek"]),
                            keyPresent: payloadObject.keys.contains("dayOfWeek")
                        ),
                        startTime: startTime,
                        endTime: endTime,
                        weeklyTemplateId: kotlinLong(
                            TeacherScheduleSlotSyncMerge.optionalLongId(
                                previous: existing?.weeklyTemplateId?.int64Value,
                                incoming: int64Value(payloadObject["weeklyTemplateId"]),
                                keyPresent: payloadObject.keys.contains("weeklyTemplateId")
                            )
                        )
                    )
                )

            case "planner_evaluation_period":
                guard
                    let teacherScheduleId = int64Value(payloadObject["teacherScheduleId"])
                else { continue }
                let incomingId = int64Value(payloadObject["id"]) ?? 0
                let existing: PlannerEvaluationPeriod?
                if incomingId > 0 {
                    do {
                        existing = try await container.teacherScheduleRepository
                            .listEvaluationPeriods(scheduleId: teacherScheduleId)
                            .first(where: { $0.id == incomingId })
                    } catch {
                        continue
                    }
                } else {
                    existing = nil
                }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: nil,
                    existingDeviceId: nil,
                    alternatePendingIds: incomingId > 0 ? ["\(incomingId)"] : []
                ) else { continue }
                _ = try await container.teacherScheduleRepository.saveEvaluationPeriod(
                    period: PlannerEvaluationPeriod(
                        id: incomingId,
                        teacherScheduleId: teacherScheduleId,
                        name: PlannerEvaluationPeriodSyncMerge.text(
                            previous: existing?.name ?? "",
                            incoming: payloadObject["name"] as? String,
                            keyPresent: payloadObject.keys.contains("name")
                        ),
                        startDateIso: PlannerEvaluationPeriodSyncMerge.dates(
                            previous: existing?.startDateIso ?? "",
                            incoming: payloadObject["startDateIso"] as? String,
                            keyPresent: payloadObject.keys.contains("startDateIso")
                        ),
                        endDateIso: PlannerEvaluationPeriodSyncMerge.dates(
                            previous: existing?.endDateIso ?? "",
                            incoming: payloadObject["endDateIso"] as? String,
                            keyPresent: payloadObject.keys.contains("endDateIso")
                        ),
                        sortOrder: PlannerEvaluationPeriodSyncMerge.sortOrder(
                            previous: existing?.sortOrder ?? 0,
                            incoming: int64Value(payloadObject["sortOrder"]),
                            keyPresent: payloadObject.keys.contains("sortOrder")
                        )
                    )
                )

            case "rubric_bundle":
                guard let rubricName = payloadObject["name"] as? String else { continue }
                let rubricId = int64Value(payloadObject["rubricId"]).flatMap { $0 > 0 ? $0 : nil }
                let descriptionKeyPresent = payloadObject.keys.contains("description")
                let classIdKeyPresent = payloadObject.keys.contains("classId")
                let teachingUnitIdKeyPresent = payloadObject.keys.contains("teachingUnitId")
                let criteria = payloadObject["criteria"] as? [[String: Any]] ?? []
                let criteriaNeedPrevious = criteria.contains { criterion in
                    !criterion.keys.contains("weight")
                        || !criterion.keys.contains("description")
                        || !criterion.keys.contains("order")
                        || {
                            let levels = criterion["levels"] as? [[String: Any]] ?? []
                            return levels.contains { level in
                                !level.keys.contains("points")
                                    || !level.keys.contains("description")
                                    || !level.keys.contains("order")
                            }
                        }()
                }
                let existingDetail: RubricDetail?
                if let rubricId {
                    do {
                        existingDetail = try await container.rubricsRepository.getRubricDetail(rubricId: rubricId)
                    } catch {
                        continue
                    }
                } else {
                    existingDetail = nil
                }
                // Una rúbrica nueva no tiene nada que conservar: sin descripción, clase o
                // unidad se guarda igual (un Mac antiguo no manda clase ni unidad). Solo se
                // descarta si faltan peso, orden o puntos, que no se pueden inventar.
                if RubricBundleSyncMerge.shouldSkipBundle(
                    existingFound: existingDetail != nil,
                    criteriaNeedPrevious: criteriaNeedPrevious
                ) {
                    continue
                }
                let existing = existingDetail?.rubric
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: rubricId.map { ["\($0)"] } ?? []
                ) else { continue }
                let description = RubricBundleSyncMerge.optionalText(
                    previous: existing?.description_,
                    incoming: payloadObject["description"] as? String,
                    keyPresent: descriptionKeyPresent
                )
                let classId = RubricBundleSyncMerge.optionalLong(
                    previous: existing?.classId?.int64Value,
                    incoming: int64Value(payloadObject["classId"]).flatMap { $0 > 0 ? $0 : nil },
                    keyPresent: classIdKeyPresent
                )
                let teachingUnitId = RubricBundleSyncMerge.optionalLong(
                    previous: existing?.teachingUnitId?.int64Value,
                    incoming: int64Value(payloadObject["teachingUnitId"]).flatMap { $0 > 0 ? $0 : nil },
                    keyPresent: teachingUnitIdKeyPresent
                )
                let savedRubricId = try await container.rubricsRepository.saveRubric(
                    id: kotlinLong(rubricId),
                    name: rubricName,
                    description: description,
                    classId: classId.map { KotlinLong(value: $0) },
                    teachingUnitId: teachingUnitId.map { KotlinLong(value: $0) },
                    createdAtEpochMs: change.updatedAtEpochMs,
                    updatedAtEpochMs: change.updatedAtEpochMs,
                    deviceId: change.deviceId,
                    syncVersion: 1
                )
                for criterion in criteria {
                    // Paquetes antiguos llegan sin id de criterio: se reutiliza el criterio
                    // existente con mismo texto y orden en vez de insertar un duplicado.
                    let criterionId = int64Value(criterion["id"]).flatMap { $0 > 0 ? $0 : nil }
                        ?? existingDetail?.criteria.first { existing in
                            existing.criterion.description_ == (criterion["description"] as? String)
                                && Int64(existing.criterion.order) == int64Value(criterion["order"])
                        }?.criterion.id
                    let existingCriterion = existingDetail?.criteria
                        .first { $0.criterion.id == criterionId }?
                        .criterion
                    let criterionDescriptionKeyPresent = criterion.keys.contains("description")
                    let weightKeyPresent = criterion.keys.contains("weight")
                    let orderKeyPresent = criterion.keys.contains("order")
                    if !criterionDescriptionKeyPresent, existingCriterion == nil {
                        continue
                    }
                    let criterionDescription = RubricBundleSyncMerge.text(
                        previous: existingCriterion?.description_ ?? "",
                        incoming: criterion["description"] as? String,
                        keyPresent: criterionDescriptionKeyPresent
                    )
                    let incomingOrder: Int? = {
                        if let value = criterion["order"] as? Int { return value }
                        if let value = criterion["order"] as? Int32 { return Int(value) }
                        return nil
                    }()
                    let savedCriterionId = try await container.rubricsRepository.saveCriterion(
                        id: kotlinLong(criterionId),
                        rubricId: savedRubricId.int64Value,
                        description: criterionDescription,
                        weight: RubricBundleSyncMerge.weight(
                            previous: existingCriterion?.weight ?? 1.0,
                            incoming: doubleValue(criterion["weight"]),
                            keyPresent: weightKeyPresent
                        ),
                        order: RubricBundleSyncMerge.order(
                            previous: existingCriterion.map { Int32($0.order) } ?? 0,
                            incoming: incomingOrder,
                            keyPresent: orderKeyPresent
                        ),
                        updatedAtEpochMs: change.updatedAtEpochMs,
                        deviceId: change.deviceId,
                        syncVersion: 1
                    )
                    // Un equipo sin rúbricas visuales no manda las claves: se conserva lo que hay.
                    if criterion.keys.contains("visualKey") || criterion.keys.contains("timingConfig") {
                        try await container.rubricsRepository.saveCriterionPresentation(
                            criterionId: savedCriterionId.int64Value,
                            visualKey: criterion.keys.contains("visualKey") ? criterion["visualKey"] as? String : existingCriterion?.visualKey,
                            timingConfig: criterion.keys.contains("timingConfig") ? criterion["timingConfig"] as? String : existingCriterion?.timingConfig
                        )
                    }
                    let levels = criterion["levels"] as? [[String: Any]] ?? []
                    let existingLevels = existingDetail?.criteria
                        .first { $0.criterion.id == criterionId }?
                        .levels ?? []
                    for level in levels {
                        guard let levelName = level["name"] as? String else { continue }
                        let levelId = int64Value(level["id"]).flatMap { $0 > 0 ? $0 : nil }
                            ?? existingLevels.first { Int64($0.order) == int64Value(level["order"]) }?.id
                        let existingLevel = existingLevels.first { $0.id == levelId }
                        let pointsKeyPresent = level.keys.contains("points")
                        let levelDescriptionKeyPresent = level.keys.contains("description")
                        let levelOrderKeyPresent = level.keys.contains("order")
                        if (!pointsKeyPresent || !levelDescriptionKeyPresent || !levelOrderKeyPresent),
                           existingLevel == nil {
                            continue
                        }
                        let incomingPoints: Int? = {
                            if let value = level["points"] as? Int { return value }
                            if let value = level["points"] as? Int32 { return Int(value) }
                            return nil
                        }()
                        let incomingLevelOrder: Int? = {
                            if let value = level["order"] as? Int { return value }
                            if let value = level["order"] as? Int32 { return Int(value) }
                            return nil
                        }()
                        _ = try await container.rubricsRepository.saveLevel(
                            id: kotlinLong(levelId),
                            criterionId: savedCriterionId.int64Value,
                            name: levelName,
                            points: RubricBundleSyncMerge.points(
                                previous: existingLevel.map { Int32($0.points) } ?? 0,
                                incoming: incomingPoints,
                                keyPresent: pointsKeyPresent
                            ),
                            description: RubricBundleSyncMerge.optionalText(
                                previous: existingLevel?.description_,
                                incoming: level["description"] as? String,
                                keyPresent: levelDescriptionKeyPresent
                            ),
                            order: RubricBundleSyncMerge.order(
                                previous: existingLevel.map { Int32($0.order) } ?? 0,
                                incoming: incomingLevelOrder,
                                keyPresent: levelOrderKeyPresent
                            ),
                            updatedAtEpochMs: change.updatedAtEpochMs,
                            deviceId: change.deviceId,
                            syncVersion: 1
                        )
                    }
                }

            case "attendance":
                guard
                    let studentId = int64Value(payloadObject["studentId"]),
                    let classId = int64Value(payloadObject["classId"]),
                    let dateEpochMs = int64Value(payloadObject["dateEpochMs"]),
                    let status = payloadObject["status"] as? String
                else { continue }
                let sessionIdValue = int64Value(payloadObject["sessionId"]).flatMap { $0 > 0 ? $0 : nil }
                let existing: Attendance_?
                do {
                    let records = try await container.attendanceRepository.listAttendanceByDate(
                        classId: classId,
                        dateEpochMs: dateEpochMs
                    )
                    existing = records.first { record in
                        record.studentId == studentId && record.sessionId?.int64Value == sessionIdValue
                    } ?? records.first { record in
                        record.studentId == studentId
                    }
                } catch {
                    continue
                }
                let attendanceNaturalKey = sessionIdValue.map {
                    "\(classId)-\(studentId)-\(dateEpochMs)-\($0)"
                } ?? "\(classId)-\(studentId)-\(dateEpochMs)"
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: [
                        attendanceNaturalKey,
                        "\(classId)-\(studentId)-\(dateEpochMs)",
                        existing.map { "\($0.id)" } ?? ""
                    ].filter { !$0.isEmpty }
                ) else { continue }
                let note = AttendanceSyncMerge.text(
                    previous: existing?.note ?? "",
                    incoming: payloadObject["note"] as? String,
                    keyPresent: payloadObject.keys.contains("note")
                )
                let hasIncident = AttendanceSyncMerge.flag(
                    previous: existing?.hasIncident ?? false,
                    incoming: payloadObject["hasIncident"] as? Bool,
                    keyPresent: payloadObject.keys.contains("hasIncident")
                )
                let followUpRequired = AttendanceSyncMerge.flag(
                    previous: existing?.followUpRequired ?? false,
                    incoming: payloadObject["followUpRequired"] as? Bool,
                    keyPresent: payloadObject.keys.contains("followUpRequired")
                )
                _ = try await container.attendanceRepository.saveAttendance(
                    id: kotlinLong(int64Value(payloadObject["id"]).flatMap { $0 > 0 ? $0 : nil }),
                    studentId: studentId,
                    classId: classId,
                    dateEpochMs: dateEpochMs,
                    status: status,
                    note: note,
                    hasIncident: hasIncident,
                    followUpRequired: followUpRequired,
                    sessionId: kotlinLong(sessionIdValue),
                    updatedAtEpochMs: change.updatedAtEpochMs,
                    deviceId: change.deviceId,
                    syncVersion: 1
                )

            case "incident":
                guard
                    let classId = int64Value(payloadObject["classId"]),
                    let title = payloadObject["title"] as? String,
                    let dateEpochMs = int64Value(payloadObject["dateEpochMs"])
                else { continue }
                let incomingId = int64Value(payloadObject["id"]).flatMap { $0 > 0 ? $0 : nil }
                let existing: Incident?
                do {
                    if let incomingId {
                        existing = try await container.incidentsRepository.listIncidents(classId: classId)
                            .first { $0.id == incomingId }
                    } else {
                        existing = nil
                    }
                } catch {
                    continue
                }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: incomingId.map { ["\($0)"] } ?? []
                ) else { continue }
                let detail = IncidentSyncMerge.optionalText(
                    previous: existing?.detail,
                    incoming: payloadObject["detail"] as? String,
                    keyPresent: payloadObject.keys.contains("detail")
                )
                let severity = IncidentSyncMerge.severity(
                    previous: existing?.severity,
                    incoming: payloadObject["severity"] as? String,
                    keyPresent: payloadObject.keys.contains("severity")
                )
                _ = try await container.incidentsRepository.saveIncident(
                    id: kotlinLong(incomingId),
                    classId: classId,
                    studentId: kotlinLong(int64Value(payloadObject["studentId"]).flatMap { $0 > 0 ? $0 : nil }),
                    title: title,
                    detail: detail,
                    severity: severity,
                    dateEpochMs: dateEpochMs,
                    authorUserId: nil,
                    updatedAtEpochMs: change.updatedAtEpochMs,
                    deviceId: change.deviceId,
                    syncVersion: 1
                )

            case "calendar_event":
                guard
                    let title = payloadObject["title"] as? String,
                    let startEpochMs = int64Value(payloadObject["startEpochMs"]),
                    let endEpochMs = int64Value(payloadObject["endEpochMs"])
                else { continue }
                let incomingId = int64Value(payloadObject["id"]).flatMap { $0 > 0 ? $0 : nil }
                let existing: CalendarEvent?
                do {
                    if let incomingId {
                        existing = try await container.calendarRepository.listEvents(classId: nil)
                            .first { $0.id == incomingId }
                    } else {
                        existing = nil
                    }
                } catch {
                    continue
                }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: incomingId.map { ["\($0)"] } ?? []
                ) else { continue }
                let description = CalendarEventSyncMerge.optionalText(
                    previous: existing?.description_,
                    incoming: payloadObject["description"] as? String,
                    keyPresent: payloadObject.keys.contains("description")
                )
                let classId = CalendarEventSyncMerge.optionalClassId(
                    previous: existing?.classId?.int64Value,
                    incoming: int64Value(payloadObject["classId"]),
                    keyPresent: payloadObject.keys.contains("classId")
                )
                _ = try await container.calendarRepository.saveEvent(
                    id: kotlinLong(incomingId),
                    classId: kotlinLong(classId),
                    title: title,
                    description: description,
                    startEpochMs: startEpochMs,
                    endEpochMs: endEpochMs,
                    externalProvider: payloadObject["externalProvider"] as? String,
                    externalId: payloadObject["externalId"] as? String,
                    authorUserId: nil,
                    updatedAtEpochMs: change.updatedAtEpochMs,
                    deviceId: change.deviceId,
                    syncVersion: 1
                )

            case "rubric_assessment":
                guard
                    let studentId = int64Value(payloadObject["studentId"]),
                    let evaluationId = int64Value(payloadObject["evaluationId"]),
                    let criterionId = int64Value(payloadObject["criterionId"]),
                    let levelId = int64Value(payloadObject["levelId"])
                else { continue }
                let existingAssessment = try? await container.rubricsRepository.listRubricAssessments(
                    studentId: studentId,
                    evaluationId: evaluationId
                ).first { $0.criterionId == criterionId }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existingAssessment?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existingAssessment?.trace.deviceId,
                    alternatePendingIds: ["\(studentId)-\(evaluationId)-\(criterionId)"]
                ) else { continue }
                let resolvedScore = try await container.rubricsRepository.saveRubricAssessment(
                    studentId: studentId,
                    evaluationId: evaluationId,
                    criterionId: criterionId,
                    levelId: levelId,
                    updatedAtEpochMs: change.updatedAtEpochMs,
                    deviceId: change.deviceId,
                    syncVersion: 1
                )
                // Tiempo del cronómetro: solo si el cambio entrante ganó (la fila quedó con su fecha).
                if payloadObject.keys.contains("measuredValue") {
                    let stored = try await container.rubricsRepository.listRubricAssessments(
                        studentId: studentId,
                        evaluationId: evaluationId
                    ).first { $0.criterionId == criterionId }
                    if stored?.trace.updatedAt.toEpochMilliseconds() == change.updatedAtEpochMs {
                        try await container.rubricsRepository.saveRubricAssessmentMeasurement(
                            studentId: studentId,
                            evaluationId: evaluationId,
                            criterionId: criterionId,
                            measuredValue: doubleValue(payloadObject["measuredValue"]).map { KotlinDouble(value: $0) }
                        )
                    }
                }
                if let evaluation = try await container.evaluationsRepository.getEvaluation(evaluationId: evaluationId),
                   let classId = int64Value(evaluation.classId),
                   classId > 0 {
                    let columnId = try await container.notebookRepository.getColumnIdForEvaluation(evaluationId: evaluationId) ?? "eval_\(evaluationId)"
                    let allAssessments = try await container.rubricsRepository.listRubricAssessments(
                        studentId: studentId,
                        evaluationId: evaluationId
                    )
                    let selections = allAssessments
                        .map { "\($0.criterionId):\($0.levelId)" }
                        .sorted()
                        .joined(separator: ",")
                    try await container.notebookRepository.upsertGrade(
                        classId: classId,
                        studentId: studentId,
                        columnId: columnId,
                        evaluationId: kotlinLong(evaluationId),
                        numericValue: resolvedScore?.doubleValue ?? 0.0,
                        rubricSelections: selections.isEmpty ? nil : selections,
                        evidence: nil,
                        createdAtEpochMs: change.updatedAtEpochMs,
                        updatedAtEpochMs: change.updatedAtEpochMs,
                        deviceId: change.deviceId,
                        syncVersion: 1
                    )
                }

            case "session_journal":
                guard let planningSessionId = SessionJournalSyncCodec.shared.planningSessionId(payload: change.payload)?.int64Value,
                      planningSessionId > 0 else { continue }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: nil,
                    existingDeviceId: nil,
                    alternatePendingIds: ["\(planningSessionId)"]
                ) else { continue }
                let existingJournal = try await container.sessionJournalRepository.getJournalForSession(
                    planningSessionId: planningSessionId
                )
                // Sin existing, un payload parcial vaciaría textos/puntuaciones del diario.
                guard let toSave = SessionJournalSyncCodec.shared.forLocalUpsert(
                    payload: change.payload,
                    localJournalId: existingJournal?.journal.id ?? 0,
                    existing: existingJournal
                ) else { continue }
                _ = try await container.sessionJournalRepository.saveJournalAggregate(aggregate: toSave)

            default:
                continue
            }
            // Si llegamos aquí, el upsert se aplicó (o quedó fuera antes de tiempo por
            // un guard interno). Retirar el tombstone es seguro/idempotente en ambos
            // casos: ya no bloquea futuros upserts legítimos de esta misma entidad.
            // Solo se escribe si había tombstone (antes: un DELETE por cada cambio).
            if tombstoneDeletedAt.removeValue(forKey: "\(change.entity)|\(change.id)") != nil {
                try? await container.syncTombstoneRepository.clearTombstone(entity: change.entity, entityId: change.id)
            }
            } catch {
                // No abortar el pull completo por un único cambio defectuoso
                // (p.ej. entidad fuera de orden o payload parcial).
                failedCount += 1
                continue
            }
        }
        // Lesiones con fecha: la marca «lesionado hoy» se recalcula aquí, al final del
        // lote y sin esperar al refresco en segundo plano (que se cancela si llega otro
        // sync): los registros `student` aplicados arriba traen su propia marca.
        if changes.contains(where: {
            $0.entity == SchoolRecordsSync.companion.STUDENT_INJURIES || $0.entity == "student"
        }) {
            _ = try? await container.studentInjuries.reconcileFlags()
        }
        if !webFormBundleChanges.isEmpty {
            let ack = try await ModuleRecordsSync(container: container, localDeviceId: localDeviceId)
                .applyAll(changes: webFormBundleChanges.map(\.kotlinSyncChange))
            failedCount += Int(ack.failed)
            #if os(iOS)
            ModuleRecordsOutbound.recordRemoteWebFormTimestamps(webFormBundleChanges)
            #endif
        }
        guard SyncLanApplyCloseCopy.isSuccessfulClose(failedCount: failedCount) else {
            let message = SyncLanApplyCloseCopy.failureStatusMessage(
                failedCount: failedCount,
                total: applyTotal
            )
            publishSyncState {
                $0.syncStatusMessage = message
            }
            throw NSError(
                domain: "Sync",
                code: -42,
                userInfo: [NSLocalizedDescriptionKey: message]
            )
        }
    }

    private func applyDeletedChange(change: LanSyncChange, payloadObject: [String: Any]) async throws -> Bool {
        switch change.entity {
        case "academic_year":
            let yearId = int64Value(payloadObject["id"]) ?? Int64(change.id) ?? 0
            if yearId > 0 {
                let existing = try? await container.academicYearsRepository.listAcademicYears().first { $0.id == yearId }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: ["\(yearId)"]
                ) else { return false }
                try? await container.academicYearsRepository.deleteArchivedAcademicYear(academicYearId: yearId)
                return true
            }
            return false
        case "student_deleted", "student":
            let studentId = int64Value(payloadObject["id"]) ?? Int64(change.id) ?? 0
            if studentId > 0 {
                let existing = try? await container.studentsRepository.getStudent(studentId: studentId)
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: ["\(studentId)"]
                ) else { return false }
                try await container.studentsRepository.deleteStudent(studentId: studentId)
                return true
            }
            return false
        case "evaluation":
            let evaluationId = int64Value(payloadObject["id"]) ?? Int64(change.id) ?? 0
            if evaluationId > 0 {
                let existing = try? await container.evaluationsRepository.getEvaluation(evaluationId: evaluationId)
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: ["\(evaluationId)"]
                ) else { return false }
                try await container.evaluationsRepository.deleteEvaluation(evaluationId: evaluationId)
                return true
            }
            return false
        case "weekly_slot":
            let slotId = int64Value(payloadObject["id"]) ?? Int64(change.id) ?? 0
            if slotId > 0 {
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: nil,
                    existingDeviceId: nil,
                    alternatePendingIds: ["\(slotId)"]
                ) else { return false }
                try await container.weeklyTemplateRepository.delete(slotId: slotId)
                return true
            }
            return false
        case "notebook_tab":
            let tabId = (payloadObject["id"] as? String) ?? change.id
            if !tabId.isEmpty {
                let classId = int64Value(payloadObject["classId"]) ?? notebookViewModel.currentClassId?.int64Value ?? 0
                let existing = classId > 0
                    ? (try? await container.notebookConfigRepository.listTabs(classId: classId).first { $0.id == tabId })
                    : nil
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: [tabId]
                ) else { return false }
                try await container.notebookRepository.deleteTab(tabId: tabId)
                return true
            }
            return false
        case "learning_situation_tournament":
            let tournamentId = (payloadObject["id"] as? String) ?? change.id
            if !tournamentId.isEmpty {
                let existing = try? await container.learningSituationsRepository.getTournament(id: tournamentId)
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: [tournamentId]
                ) else { return false }
                try await container.learningSituationsRepository.deleteTournament(id: tournamentId)
                return true
            }
            return false
        case "notebook_group":
            let groupId = int64Value(payloadObject["id"]) ?? Int64(change.id.replacingOccurrences(of: "group-", with: "")) ?? 0
            if groupId > 0 {
                let classId = int64Value(payloadObject["classId"]) ?? notebookViewModel.currentClassId?.int64Value ?? 0
                let existing = classId > 0
                    ? (try? await container.notebookConfigRepository.listWorkGroups(classId: classId, tabId: nil).first { $0.id == groupId })
                    : nil
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: ["\(groupId)", "group-\(groupId)"]
                ) else { return false }
                try await container.notebookRepository.deleteWorkGroup(groupId: groupId)
                return true
            }
            return false
        case "notebook_group_member":
            // Formato "classId|tabId|groupId|studentId" o tombstone "group-member-classId-tabId-groupId-studentId".
            let rawId = change.id.hasPrefix("group-member-")
                ? String(change.id.dropFirst("group-member-".count))
                : change.id
            let idParts: [String] = rawId.contains("|")
                ? rawId.split(separator: "|").map(String.init)
                : rawId.split(separator: "-").map(String.init)
            guard
                let classId = int64Value(payloadObject["classId"]) ?? int64Value(payloadObject["class_id"]) ?? idParts[safe: 0].flatMap(Int64.init),
                let tabId = (payloadObject["tabId"] as? String) ?? (payloadObject["tab_id"] as? String) ?? idParts[safe: 1],
                let studentId = int64Value(payloadObject["studentId"]) ?? int64Value(payloadObject["student_id"]) ?? idParts[safe: 3].flatMap(Int64.init)
            else { return false }
            let existing = try? await container.notebookConfigRepository
                .listWorkGroupMembers(classId: classId, tabId: tabId)
                .first { $0.studentId == studentId }
            guard shouldApplyIncomingLanChange(
                change,
                existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                existingDeviceId: existing?.trace.deviceId,
                alternatePendingIds: [change.id]
            ) else { return false }
            try await container.notebookConfigRepository.clearStudentsFromWorkGroup(
                classId: classId,
                tabId: tabId,
                studentIds: [KotlinLong(value: studentId)]
            )
            return true
        case "notebook_column":
            let columnId = (payloadObject["id"] as? String) ?? change.id
            if !columnId.isEmpty {
                let classId = int64Value(payloadObject["classId"]) ?? notebookViewModel.currentClassId?.int64Value ?? 0
                let existing = classId > 0
                    ? (try? await container.notebookConfigRepository.listColumns(classId: classId).first { $0.id == columnId })
                    : nil
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: [columnId]
                ) else { return false }
                try await container.notebookRepository.deleteColumn(columnId: columnId)
                return true
            }
            return false
        case "notebook_instrument_template":
            let templateId = (payloadObject["id"] as? String) ?? change.id
            let columnId = templateId.hasPrefix("template_") ? String(templateId.dropFirst(9)) : templateId
            if let detail = try? await container.notebookInstrumentsRepository.getTemplateForColumn(columnId: columnId) {
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: detail.template_.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: detail.template_.trace.deviceId,
                    alternatePendingIds: [templateId]
                ) else { return false }
                try await container.notebookInstrumentsRepository.saveTemplate(template: detail.template_, items: [])
                return true
            }
            return false
        case "notebook_instrument_response":
            if let classId = int64Value(payloadObject["classId"]),
               let studentId = int64Value(payloadObject["studentId"]),
               let columnId = payloadObject["columnId"] as? String,
               let itemId = payloadObject["itemId"] as? String {
                let loadedResponses: [NotebookInstrumentResponse]
                do {
                    loadedResponses = try await container.notebookInstrumentsRepository.listResponsesForCell(
                        classId: classId,
                        studentId: studentId,
                        columnId: columnId
                    )
                } catch {
                    return false
                }
                let previous = loadedResponses.first { $0.itemId == itemId }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: previous?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: previous?.trace.deviceId,
                    alternatePendingIds: ["\(classId)-\(studentId)-\(columnId)-\(itemId)"]
                ) else { return false }
                guard let responses = InstrumentResponseMerge.removing(
                    existing: loadedResponses,
                    removeWhere: { $0.itemId == itemId }
                ) else { return false }
                _ = try await container.notebookInstrumentsRepository.saveResponses(
                    classId: classId,
                    studentId: studentId,
                    columnId: columnId,
                    responses: responses,
                    updatedAtEpochMs: change.updatedAtEpochMs,
                    deviceId: change.deviceId,
                    syncVersion: 1
                )
                return true
            }
            return false
        case "notebook_column_category":
            let categoryId = (payloadObject["id"] as? String) ?? change.id
            let classId = int64Value(payloadObject["classId"]) ?? notebookViewModel.currentClassId?.int64Value ?? 0
            if classId > 0 && !categoryId.isEmpty {
                let existing = try? await container.notebookConfigRepository
                    .listColumnCategories(classId: classId, tabId: nil)
                    .first { $0.id == categoryId }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: [categoryId]
                ) else { return false }
                let preserveColumns = (payloadObject["preserveColumns"] as? Bool) ?? true
                try await container.notebookRepository.deleteColumnCategory(classId: classId, categoryId: categoryId, preserveColumns: preserveColumns)
                return true
            }
            return false
        case "rubric_bundle":
            let rubricId = int64Value(payloadObject["rubricId"]) ?? Int64(change.id) ?? 0
            if rubricId > 0 {
                let existing = try? await container.rubricsRepository.getRubricDetail(rubricId: rubricId)?.rubric
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: ["\(rubricId)"]
                ) else { return false }
                try await container.rubricsRepository.deleteRubric(rubricId: rubricId)
                return true
            }
            return false
        case "planning_session":
            let sessionId = int64Value(payloadObject["id"]) ?? Int64(change.id) ?? 0
            if sessionId > 0 {
                let existingRow = container.database.plannerQueries.selectSessionById(id: sessionId).executeAsOneOrNull()
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existingRow?.updated_at_epoch_ms,
                    existingDeviceId: existingRow?.device_id,
                    alternatePendingIds: ["\(sessionId)"]
                ) else { return false }
                try await container.plannerRepository.deleteSession(sessionId: sessionId)
                return true
            }
            return false
        case "session_journal":
            let planningSessionId = int64Value(payloadObject["planningSessionId"]) ?? Int64(change.id) ?? 0
            if planningSessionId > 0 {
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: nil,
                    existingDeviceId: nil,
                    alternatePendingIds: ["\(planningSessionId)"]
                ) else { return false }
                try await container.sessionJournalRepository.deleteJournalForSession(planningSessionId: planningSessionId)
                return true
            }
            return false
        case "teaching_unit":
            let unitId = int64Value(payloadObject["id"]) ?? Int64(change.id) ?? 0
            if unitId > 0 {
                let existingRow = container.database.plannerQueries.selectAllTeachingUnits().executeAsList().first(where: { $0.id == unitId })
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existingRow?.updated_at_epoch_ms,
                    existingDeviceId: existingRow?.device_id,
                    alternatePendingIds: ["\(unitId)"]
                ) else { return false }
                _ = try await container.plannerRepository.deleteTeachingUnit(unitId: unitId)
                return true
            }
            return false
        case "teacher_schedule_slot":
            let slotId = int64Value(payloadObject["id"]) ?? Int64(change.id) ?? 0
            if slotId > 0 {
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: nil,
                    existingDeviceId: nil,
                    alternatePendingIds: ["\(slotId)"]
                ) else { return false }
                try await container.teacherScheduleRepository.deleteScheduleSlot(slotId: slotId)
                return true
            }
            return false
        case "planner_evaluation_period":
            let periodId = int64Value(payloadObject["id"]) ?? Int64(change.id) ?? 0
            if periodId > 0 {
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: nil,
                    existingDeviceId: nil,
                    alternatePendingIds: ["\(periodId)"]
                ) else { return false }
                try await container.teacherScheduleRepository.deleteEvaluationPeriod(periodId: periodId)
                return true
            }
            return false
        default:
            return false
        }
    }

    private func orderedPulledChanges(_ changes: [LanSyncChange]) -> [LanSyncChange] {
        changes.sorted { lhs, rhs in
            let lhsPriority = syncApplyPriority(for: lhs.entity)
            let rhsPriority = syncApplyPriority(for: rhs.entity)
            if lhsPriority != rhsPriority {
                return lhsPriority < rhsPriority
            }
            if lhs.updatedAtEpochMs != rhs.updatedAtEpochMs {
                return lhs.updatedAtEpochMs < rhs.updatedAtEpochMs
            }
            return lhs.id < rhs.id
        }
    }

    private func resolveNotebookColumnTabIds(
        rawTabIds: [String],
        incomingTitles: [String],
        existingTabs: [NotebookTab]
    ) -> [String] {
        guard !existingTabs.isEmpty else { return [] }

        let tabsById = Dictionary(
            existingTabs.map { ($0.id.lowercased(), $0.id) },
            uniquingKeysWith: { first, _ in first }
        )
        var tabsByTitle: [String: String] = [:]
        for tab in existingTabs {
            let key = tab.title.lowercased()
            if tabsByTitle[key] == nil {
                tabsByTitle[key] = tab.id
            }
        }
        let candidateCount = max(rawTabIds.count, incomingTitles.count)
        var resolvedTabIds: [String] = []

        for index in 0..<candidateCount {
            if index < rawTabIds.count,
               let exactId = tabsById[rawTabIds[index].lowercased()] {
                appendResolvedTabId(exactId, into: &resolvedTabIds)
                continue
            }

            guard index < incomingTitles.count else { continue }
            if let matchingTabId = tabsByTitle[incomingTitles[index].lowercased()] {
                appendResolvedTabId(matchingTabId, into: &resolvedTabIds)
            }
        }

        return resolvedTabIds
    }

    private func appendResolvedTabId(_ tabId: String, into resolvedTabIds: inout [String]) {
        guard !resolvedTabIds.contains(tabId) else { return }
        resolvedTabIds.append(tabId)
    }

    private func parseDelimitedStringList(_ value: Any?) -> [String] {
        if let csv = value as? String {
            return csv
                .split(separator: ",")
                .map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        } else if let arr = value as? [String] {
            return arr
        } else {
            return []
        }
    }

    private func syncApplyPriority(for entity: String) -> Int {
        switch entity {
        case "academic_year":
            return 0
        case "class", "student", "rubric_bundle", "teaching_unit", "calendar_event", "teacher_schedule", "learning_situation":
            return 1
        case "evaluation", "weekly_slot", "teacher_schedule_slot", "planner_evaluation_period", "notebook_tab", "notebook_column", "notebook_column_category", "notebook_group", "notebook_group_member", "learning_situation_version", "learning_situation_class_link", "learning_situation_link", "notebook_instrument_template":
            return 2
        case "class_roster", "attendance", "incident", "notebook_instrument_item":
            return 3
        case "grade", "notebook_cell", "rubric_assessment", "planning_session", "notebook_instrument_response":
            return 4
        case "session_journal":
            return 5
        case "student_deleted":
            return 5
        default:
            return 5
        }
    }


    func loadOrCreateLocalDeviceId() -> String {
        if let existingSecure = syncSecureStore.loadString(key: "sync.device.id"), !existingSecure.isEmpty {
            return existingSecure
        }
        if let legacy = UserDefaults.standard.string(forKey: "sync.device.id"), !legacy.isEmpty {
            syncSecureStore.saveString(legacy, key: "sync.device.id")
            UserDefaults.standard.removeObject(forKey: "sync.device.id")
            return legacy
        }
        let id = "ios-\(UUID().uuidString.prefix(8))"
        syncSecureStore.saveString(id, key: "sync.device.id")
        return id
    }

    func migrateLegacySyncSecretsFromUserDefaults() {
        if let legacyToken = UserDefaults.standard.string(forKey: "sync.token"), !legacyToken.isEmpty {
            syncSecureStore.saveString(legacyToken, key: "sync.token")
            UserDefaults.standard.removeObject(forKey: "sync.token")
        }
        if let legacyHost = UserDefaults.standard.string(forKey: "sync.host"), !legacyHost.isEmpty {
            syncSecureStore.saveString(legacyHost, key: "sync.host")
            UserDefaults.standard.removeObject(forKey: "sync.host")
        }
    }

    private func persistSyncSecrets() {
        if let token = syncToken {
            syncSecureStore.saveString(token, key: "sync.token")
        }
        if let host = pairedSyncHost {
            syncSecureStore.saveString(host, key: "sync.host")
        }
        if let sid = pairedServerId {
            syncSecureStore.saveString(sid, key: "sync.server.id")
        }
        if let fingerprint = pairedServerFingerprint {
            syncSecureStore.saveString(fingerprint, key: "sync.server.fingerprint")
        }
    }

    private func clearPersistedPairing() {
        syncToken = nil
        pairedSyncHost = nil
        pairedServerId = nil
        pairedServerFingerprint = nil
        autoSyncLoopTask?.cancel()
        autoSyncLoopTask = nil
        autoSyncDebounceTask?.cancel()
        autoSyncDebounceTask = nil
        pendingChangesPersistenceTask?.cancel()
        pendingChangesPersistenceTask = nil
        syncEventListener.stop()
        syncSecureStore.delete(key: "sync.token")
        syncSecureStore.delete(key: "sync.host")
        syncSecureStore.delete(key: "sync.server.id")
        syncSecureStore.delete(key: "sync.server.fingerprint")
        // El cursor pertenece al servidor con el que estábamos emparejados; un Mac
        // distinto tiene su propio reloj/epoch y no debe heredar este valor.
        // (Los cambios pendientes de envío SÍ se conservan: son ediciones locales
        // reales aún no sincronizadas y deben llegar al próximo dispositivo emparejado.)
        lastSyncCursorEpochMs = 0
        UserDefaults.standard.removeObject(forKey: "sync.last.cursor")
    }

    func rebindPairedHostIfNeeded() {
        _ = recoverHostAfterNetworkChange(previousHost: pairedSyncHost)
    }

    private func recoverHostAfterNetworkChange(previousHost: String?) -> Bool {
        guard let matched = bestDiscoveredPeerForRecovery() else { return false }
        let previous = previousHost ?? pairedSyncHost
        var changed = false

        if pairedSyncHost != matched.host {
            pairedSyncHost = matched.host
            publishSyncState {
                $0.syncStatusMessage = "Host actualizado automáticamente: \(matched.host)"
            }
            changed = true
        }
        if (pairedServerId == nil || pairedServerId?.isEmpty == true), !matched.serverId.isEmpty {
            pairedServerId = matched.serverId
            changed = true
        }
        if (pairedServerFingerprint == nil || pairedServerFingerprint?.isEmpty == true), !matched.fingerprint.isEmpty {
            pairedServerFingerprint = matched.fingerprint
            changed = true
        }

        if changed {
            persistSyncSecrets()
            startSyncEventListenerIfPaired()
        }

        return changed && previous != matched.host
    }

    private func bestDiscoveredPeerForRecovery() -> LanDiscoveredPeer? {
        if let sid = pairedServerId, !sid.isEmpty,
           let byServerId = discoveredPeersByHost.values.first(where: { $0.serverId == sid }) {
            return byServerId
        }
        if let fingerprint = pairedServerFingerprint, !fingerprint.isEmpty,
           let byFingerprint = discoveredPeersByHost.values.first(where: { $0.fingerprint == fingerprint }) {
            return byFingerprint
        }
        return nil
    }

    nonisolated static func deduplicateDiscoveredPeers(_ peers: [LanDiscoveredPeer]) -> [LanDiscoveredPeer] {
        var peersByHost: [String: LanDiscoveredPeer] = [:]
        for peer in peers {
            if let existing = peersByHost[peer.host] {
                peersByHost[peer.host] = preferredDiscoveredPeer(existing, peer)
            } else {
                peersByHost[peer.host] = peer
            }
        }
        return peersByHost.values.sorted { lhs, rhs in
            if lhs.host == rhs.host {
                return lhs.identityScore > rhs.identityScore
            }
            return lhs.host < rhs.host
        }
    }

    nonisolated static func preferredDiscoveredPeer(_ lhs: LanDiscoveredPeer, _ rhs: LanDiscoveredPeer) -> LanDiscoveredPeer {
        if lhs.identityScore != rhs.identityScore {
            return lhs.identityScore >= rhs.identityScore ? lhs : rhs
        }
        if lhs.scheme != rhs.scheme {
            return lhs.scheme == "https" ? lhs : rhs
        }
        return lhs
    }

    func startAutoSyncLoop() {
        guard pairedSyncHost != nil, syncToken != nil else {
            autoSyncLoopTask?.cancel()
            autoSyncLoopTask = nil
            return
        }
        if let autoSyncLoopTask, !autoSyncLoopTask.isCancelled {
            return
        }
        autoSyncLoopTask = Task { [weak self] in
            guard let self else { return }
            defer {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if self.autoSyncLoopTask?.isCancelled ?? true {
                        self.autoSyncLoopTask = nil
                    }
                }
            }
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: self.nextAutoSyncIntervalNanoseconds())
                    guard self.isAppInForeground else { continue }
                    guard self.pairedSyncHost != nil, self.syncToken != nil else { continue }
                    #if os(iOS)
                    self.restartDiscoveryIfDisconnected()
                    #endif
                    guard !AppleBackupService.shared.needsRestart else { continue }
                    #if os(macOS)
                    await self.checkLocalDbFileModification()
                    #endif
                    await self.syncNow(reason: "periodic", forceFullPull: false, silent: true)
                } catch {
                    // Evitamos romper el bucle por errores transitorios de red.
                }
            }
        }
    }

    private func restartAutoSyncLoopIfPaired() {
        guard pairedSyncHost != nil, syncToken != nil else {
            autoSyncLoopTask?.cancel()
            autoSyncLoopTask = nil
            localChangesNotifyTask?.cancel()
            localChangesNotifyTask = nil
            pendingLocalSseChanges.removeAll()
            syncEventListener.stop()
            return
        }
        startAutoSyncLoop()
        startSyncEventListenerIfPaired()
    }

    func startSyncEventListenerIfPaired() {
        guard let host = pairedSyncHost, let token = syncToken else {
            syncEventListener.stop()
            return
        }
        syncEventListener.start(
            host: host,
            token: token,
            pinnedFingerprint: pairedServerFingerprint
        ) { [weak self] event in
            guard let self else { return }
            guard let event else {
                await self.syncNow(reason: "sse_event", forceFullPull: false, silent: true)
                return
            }
            await self.applySyncEvent(event)
        }
    }

    // MARK: - Helper lifecycle notifications (macOS only)

    /// Called by MacCommandCenterCoordinator (via Notification) when the helper process
    /// has published a valid LAN IP address. At that point it is safe to start the
    /// event listener and trigger an initial sync.
    func notifyHelperReady(host: String, port: Int) {
        #if os(macOS)
        let normalizedHost = LanSyncClient.normalizeHost(host)
        guard !normalizedHost.isEmpty else { return }
        print("[Sync] helper ready at \(normalizedHost):\(port) — starting listener")
        autoSyncLoopTask?.cancel()
        autoSyncLoopTask = nil
        autoSyncDebounceTask?.cancel()
        autoSyncDebounceTask = nil
        localChangesNotifyTask?.cancel()
        localChangesNotifyTask = nil
        pendingLocalSseChanges.removeAll()
        syncNeedsAnotherPass = false
        syncEventListener.stop()
        guard let localToken = MacCommandCenterCoordinator.helperLocalToken else {
            print("[Sync:error] helper ready sin contraseña local; no se inicia el listener")
            return
        }
        syncToken = localToken
        pairedSyncHost = normalizedHost
        startSyncEventListenerIfPaired()
        startAutoSyncLoop()
        Task { @MainActor [weak self] in
            guard let self else { return }
            // Sin descarga completa: la app y el helper comparten la misma base.
            await self.syncNow(reason: "helper_ready", forceFullPull: false, silent: true)
        }
        #endif
    }

    /// Called by MacCommandCenterCoordinator (via Notification) when the helper process
    /// has stopped. Stops the event listener and periodic sync loop without clearing
    /// the paired state, so the UI remains accurate.
    func notifyHelperStopped() {
        #if os(macOS)
        print("[Sync] helper stopped — suspending listener")
        syncEventListener.stop()
        autoSyncLoopTask?.cancel()
        autoSyncLoopTask = nil
        autoSyncDebounceTask?.cancel()
        autoSyncDebounceTask = nil
        localChangesNotifyTask?.cancel()
        localChangesNotifyTask = nil
        pendingLocalSseChanges.removeAll()
        syncNeedsAnotherPass = false
        pairedSyncHost = nil
        #endif
    }

    /// Detiene todo el trabajo en segundo plano que pueda tocar la base de
    /// datos: el bucle de auto-sync, los debounces de guardado (cambios
    /// locales, notas del cuaderno, snapshot de calificaciones) y el
    /// listener de eventos de sync. Se llama antes de cualquier operación
    /// que borre o sustituya los ficheros de la base de datos en disco
    /// (p.ej. el borrado nuclear de Ajustes → Zona de Riesgo): sin esto,
    /// una tarea en curso puede intentar leer/escribir un fichero que
    /// acaba de desaparecer y lanzar una excepción Kotlin que no está
    /// declarada `@Throws` en el contrato, y el runtime de Kotlin/Native
    /// la trata como fatal (aborta el proceso) en vez de propagarla como
    /// error de Swift capturable.
    func stopBackgroundSyncWork() {
        autoSyncLoopTask?.cancel()
        autoSyncLoopTask = nil
        autoSyncDebounceTask?.cancel()
        autoSyncDebounceTask = nil
        localChangesNotifyTask?.cancel()
        localChangesNotifyTask = nil
        pendingChangesPersistenceTask?.cancel()
        pendingChangesPersistenceTask = nil
        notebookSnapshotDebounceTask?.cancel()
        notebookSnapshotDebounceTask = nil
        workGroupSyncDebounceTask?.cancel()
        workGroupSyncDebounceTask = nil
        pendingGradeSnapshotTask?.cancel()
        pendingGradeSnapshotTask = nil
        columnGradeSaveDebounceTask?.cancel()
        columnGradeSaveDebounceTask = nil
        pendingDebouncedColumnGrade = nil
        postSyncRefreshTask?.cancel()
        postSyncRefreshTask = nil
        syncEventListener.stop()
    }

    /// Vacía todas las tablas de la base con la conexión que ya está abierta.
    ///
    /// Existe para que el borrado total (`SettingsDangerZoneView`) deje de eliminar el
    /// fichero SQLite del disco por debajo del driver: eso invalidaba los descriptores
    /// del pool y abortaba el proceso. El contenedor es privado, así que la vista no
    /// puede llegar a él sin abrir un driver nuevo por su cuenta.
    func wipeAllDatabaseData() throws {
        try container.wipeAllData()
    }

    func wipeSelectiveDatabaseData(categories: Set<WipeCategory>) throws {
        try container.wipeSelectiveData(categories: categories)
    }

    /// Ruta de la base de datos activa. Se pide al bootstrap, que a su vez la pide al
    /// módulo que abre el driver: es la única fuente de verdad. Reconstruirla a mano aquí
    /// ya produjo dos rutas divergentes (macOS apuntaba a un fichero fantasma, e iOS a
    /// "MiGestor/" cuando su directorio real es "MiGestorKMPiOS/").
    private func getDatabaseURL() -> URL? {
        URL(fileURLWithPath: appleBootstrap.databasePath)
    }

    private static let externalDbChangeQuietPeriod: TimeInterval = 15

    private func checkLocalDbFileModification() async {
        guard !AppleBackupService.shared.needsRestart else { return }
        guard let dbURL = getDatabaseURL() else { return }
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: dbURL.path)
            guard let modificationDate = attributes[.modificationDate] as? Date else { return }
            
            let isFirstCheck = lastCheckedDbModificationDate == .distantPast
            if isFirstCheck {
                lastCheckedDbModificationDate = modificationDate
                return
            }
            
            if modificationDate > lastCheckedDbModificationDate {
                // El fichero principal también cambia por escrituras propias que
                // SQLite vuelca tarde desde el WAL y por los cambios LAN que ya
                // se aplicaron (y refrescaron) aquí mismo. Solo se trata como
                // cambio externo si no hubo ninguno de los dos recientemente.
                let lastOwnWrite = max(lastLocalMutationAt, lastAppliedRemoteChangesAt)
                if Date().timeIntervalSince(lastOwnWrite) > Self.externalDbChangeQuietPeriod {
                    self.refreshCurrentNotebook()
                    WebPortalGradesWatcher.shared.noteChangeInAllGroups()
                    postSyncRefreshTask?.cancel()
                    postSyncRefreshTask = Task(priority: .utility) { [weak self] in
                        guard let self else { return }
                        try? await self.refreshDashboard()
                        try? await self.refreshClasses()
                        try? await self.refreshStudentsDirectory()
                        try? await self.refreshRubrics()
                        try? await self.refreshRubricClassLinks()
                    }
                }
                lastCheckedDbModificationDate = modificationDate
            }
        } catch {
            // El archivo no existe o no se puede leer
        }
    }

    func triggerAutoSyncSoon(delayNanoseconds: UInt64 = 250_000_000) {
        guard pairedSyncHost != nil, syncToken != nil else { return }
        autoSyncDebounceTask?.cancel()
        autoSyncDebounceTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await Task.sleep(nanoseconds: delayNanoseconds)
                await self.syncNow(reason: "debounced_local_change", forceFullPull: false, silent: true)
            } catch is CancellationError {
                // Otra edición reprogramó el envío: no es un fallo de red.
                return
            } catch {
                self.publishSyncState {
                    $0.syncStatusMessage = SyncCatchUpCopy.offline
                }
            }
        }
    }

    func onAppDidBecomeActive() {
        isAppInForeground = true
        #if os(iOS)
        // Al volver de segundo plano el navegador Bonjour puede tener resultados viejos.
        lanSyncDiscovery.restart()
        startNetworkMonitoring()
        #endif
        restartAutoSyncLoopIfPaired()
        reconcileAppleCalendarIfEnabled()
        // Lesiones con fecha: si la app vuelve otro día, la marca «lesionado hoy» y
        // «Vuelve hoy» se recalculan aunque no se pase por «Hoy».
        Task { @MainActor [weak self] in await self?.refreshInjuriesIfDayChanged() }
        let isPaired = pairedSyncHost != nil && syncToken != nil
        if isPaired {
            // Al volver, lo primero es ponerse al día: si el docente edita antes,
            // lo hace sobre datos que el otro dispositivo ya cambió.
            setSyncStatusMessage(SyncCatchUpCopy.catchingUp)
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let startedAt = Date()
            // Al abrir la app, `bootstrap()` ya está sincronizando: no encadenar otro pase.
            if !self.isSyncInFlight {
                await self.syncNow(reason: "foreground", forceFullPull: false, silent: true)
            }
            guard isPaired else { return }
            await self.waitForSyncToFinish(timeoutSeconds: 30)
            let caughtUp = self.lastSuccessfulSyncAt >= startedAt.addingTimeInterval(-1.5)
            // Al volver se mira ya si los dos dispositivos coinciden: antes solo cada
            // 15 min y el aviso solo se veía dentro de la pantalla de Sincronización.
            if caughtUp, self.pendingOutboundChanges.isEmpty,
               Date().timeIntervalSince(self.lastDivergenceCheckAt) > Self.foregroundDivergenceCheckInterval {
                Task { await self.checkSyncDivergence(force: true) }
            }
            // `syncNow` tiene varias salidas tempranas que no publican nada; el
            // aviso «Poniéndose al día…» no puede quedarse colgado.
            guard self.syncStatusMessage == SyncCatchUpCopy.catchingUp else { return }
            self.setSyncStatusMessage(caughtUp ? SyncCatchUpCopy.upToDate : SyncCatchUpCopy.offline)
        }
    }

    /// Despertar en segundo plano del iPad (`LanSyncBackgroundRefresh`): un envío y una
    /// descarga, sin listener ni bucle. iOS da unos 30 s; se deja margen.
    func runBackgroundRefreshSync() async {
        guard pairedSyncHost != nil, syncToken != nil else { return }
        guard !AppleBackupService.shared.needsRestart else { return }
        if !isSyncInFlight {
            await syncNow(reason: "background_refresh", forceFullPull: false, silent: true)
        }
        await waitForSyncToFinish(timeoutSeconds: 20)
        persistPendingChangesNow()
    }

    #if os(iOS)
    /// Plan semanal, Manual de Inclusión y pruebas físicas de EF. En el iPad casi
    /// ninguna de estas escrituras pasa por `enqueueLocalChange` (las tareas del manual
    /// las genera Kotlin solo), así que se recogen de la base antes de cada envío, como
    /// hace el helper en el Mac. Los borrados de planes y tareas se detectan por
    /// diferencia con las claves de la vez anterior.
    private func enqueueModuleRecordChanges(force: Bool) async {
        let now = Date()
        // Recorre varias tablas: no más de una vez cada 3 s salvo al irse o al despertar.
        guard force || now.timeIntervalSince(ModuleRecordsOutbound.lastScanAt) >= 3 else {
            if autoSyncDebounceTask == nil {
                triggerAutoSyncSoon(delayNanoseconds: 3_000_000_000)
            }
            return
        }
        ModuleRecordsOutbound.lastScanAt = now
        let defaults = UserDefaults.standard
        let since = (defaults.object(forKey: ModuleRecordsOutbound.cursorKey) as? NSNumber)?.int64Value ?? 0
        let startedAtMs = Int64(now.timeIntervalSince1970 * 1000)
        let sync = ModuleRecordsSync(container: container, localDeviceId: localDeviceId)
        guard let collected = try? await sync.collect(sinceEpochMs: since) else { return }

        // Lo que llegó del otro dispositivo trae su deviceId: no se devuelve.
        // En `web_form_bundle` no hay columna `device_id` en SQLite, así que filtramos por marca remota recibida.
        for change in collected.changes where change.deviceId == localDeviceId {
            if change.entity == ModuleRecordsSync.companion.WEB_FORM_BUNDLE,
               change.updatedAtEpochMs <= ModuleRecordsOutbound.remoteWebFormUpdatedAt(for: change.id) {
                continue
            }
            let payload = LanSyncPayloadParser.dictionary(from: change.payload)
            guard !payload.isEmpty else { continue }
            enqueueLocalChange(
                entity: change.entity,
                id: change.id,
                updatedAtEpochMs: change.updatedAtEpochMs,
                payload: payload,
                shouldPersist: false,
                shouldScheduleAutoSync: false
            )
        }

        var previousKeys = defaults.dictionary(forKey: ModuleRecordsOutbound.liveKeysKey) as? [String: [String]] ?? [:]
        for (entity, keys) in collected.liveKeysByEntity {
            let current = Set(keys)
            if let previous = previousKeys[entity] {
                for removedKey in Set(previous).subtracting(current) {
                    enqueueLocalChange(
                        entity: entity,
                        id: removedKey,
                        updatedAtEpochMs: startedAtMs,
                        payload: ["id": removedKey],
                        op: "delete",
                        shouldPersist: false,
                        shouldScheduleAutoSync: false
                    )
                }
            }
            previousKeys[entity] = Array(current)
        }
        defaults.set(previousKeys, forKey: ModuleRecordsOutbound.liveKeysKey)
        // Margen de 2 s: lo escrito mientras se recorría la base sale en la próxima vuelta.
        defaults.set(NSNumber(value: startedAtMs - 2_000), forKey: ModuleRecordsOutbound.cursorKey)
        persistPendingChanges()
    }
    #endif

    #if os(iOS)
    /// El iPad siempre es quien se conecta al Mac: por esa conexión viajan los cambios
    /// en los dos sentidos. Al cambiar de red, se reencuentra al Mac (Bonjour), se
    /// reabre el canal de avisos y se sincroniza ya, en vez de esperar a los reintentos.
    private func startNetworkMonitoring() {
        LanNetworkMonitor.shared.start { [weak self] in
            self?.handleNetworkChange()
        }
    }

    private func handleNetworkChange() {
        print("[Sync] cambio de red: se busca al Mac y se reabre el canal")
        lanSyncDiscovery.restart()
        guard pairedSyncHost != nil, syncToken != nil, isAppInForeground else { return }
        syncEventListener.stop()
        startSyncEventListenerIfPaired()
        // Un momento para que Bonjour encuentre al Mac si cambió de IP.
        triggerAutoSyncSoon(delayNanoseconds: 1_500_000_000)
    }

    /// Mientras no hay canal con el Mac, la búsqueda Bonjour se reinicia cada 30 s.
    private func restartDiscoveryIfDisconnected() {
        guard !syncEventListener.isConnected,
              Date().timeIntervalSince(lanSyncDiscovery.lastRestartAt) >= 30 else { return }
        lanSyncDiscovery.restart()
    }
    #endif

    /// Espera a que termine la sync en curso (si la hay) sin polling activo.
    /// `syncNow` vuelve al instante cuando ya hay una en vuelo, y quien necesita
    /// esperar el resultado (volver a primer plano, último envío al irse) se
    /// despierta directamente al finalizar o al vencer el timeout.
    private func waitForSyncToFinish(timeoutSeconds: TimeInterval) async {
        guard isSyncInFlight else { return }
        let waiterId = UUID()
        let timeoutNs = UInt64(max(0.05, timeoutSeconds) * 1_000_000_000)
        let timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: timeoutNs)
            guard let self, let continuation = self.syncCompletionWaiters.removeValue(forKey: waiterId) else { return }
            continuation.resume()
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            if !self.isSyncInFlight {
                timeoutTask.cancel()
                continuation.resume()
            } else {
                self.syncCompletionWaiters[waiterId] = continuation
            }
        }
        timeoutTask.cancel()
    }

    private func resumeSyncCompletionWaiters() {
        guard !syncCompletionWaiters.isEmpty else { return }
        let waiters = syncCompletionWaiters.values
        syncCompletionWaiters.removeAll(keepingCapacity: true)
        for continuation in waiters {
            continuation.resume()
        }
    }

    func onAppDidEnterBackground() {
        isAppInForeground = false
        autoSyncDebounceTask?.cancel()
        autoSyncDebounceTask = nil
        autoSyncLoopTask?.cancel()
        autoSyncLoopTask = nil
        syncEventListener.stop()
        if NotebookColumnGradeSave.shouldPersistNow(.enterBackground) {
            flushAnyPendingColumnGradeSave()
        }
        // Cerrar la ventana justo después de "Borrar todos los datos" dispara
        // esta transición de scenePhase (macOS pasa a `.background` al perder
        // el último foco), y sin este guard se lanzaba un `Task` nuevo que
        // `stopBackgroundSyncWork()` no puede cancelar porque todavía no
        // existe en ese momento — mismo crash que la propia siembra de
        // fondo: `syncNow` toca repositorios Kotlin no declarados `@Throws`
        // sobre un fichero de base de datos que acaba de desaparecer.
        guard !AppleBackupService.shared.needsRestart else { return }
        persistPendingChangesNow()
        // Sin pedir tiempo a iOS, el último envío se cortaba al congelar la app:
        // lo editado justo antes de bloquear el iPad no llegaba al Mac.
        #if os(iOS)
        var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "Envío Sync LAN") {
            UIApplication.shared.endBackgroundTask(backgroundTaskID)
            backgroundTaskID = .invalid
        }
        #endif
        Task { @MainActor [weak self] in
            defer {
                #if os(iOS)
                if backgroundTaskID != .invalid {
                    UIApplication.shared.endBackgroundTask(backgroundTaskID)
                    backgroundTaskID = .invalid
                }
                #endif
            }
            guard let self else { return }
            await self.syncNow(reason: "background_flush", forceFullPull: false, silent: true)
            await self.waitForSyncToFinish(timeoutSeconds: 20)
            // Guardar una nota al salir encola su cambio un instante después;
            // ese también tiene que salir antes de que iOS congele la app.
            if !self.pendingOutboundChanges.isEmpty {
                await self.syncNow(reason: "background_flush", forceFullPull: false, silent: true)
                await self.waitForSyncToFinish(timeoutSeconds: 10)
            }
            self.persistPendingChangesNow()
        }
    }

    static let fullPullSafetyInterval: TimeInterval = 24 * 60 * 60
    private static let lastFullPullDefaultsKey = "sync.last.full.pull"

    var persistedLastFullPullAt: Date {
        get { UserDefaults.standard.object(forKey: Self.lastFullPullDefaultsKey) as? Date ?? .distantPast }
        set { UserDefaults.standard.set(newValue, forKey: Self.lastFullPullDefaultsKey) }
    }

    func syncNow(reason: String, forceFullPull: Bool, silent: Bool) async {
        let perfStart = DispatchTime.now()
        defer { PerfLog.finish("Sync LAN", start: perfStart, detail: reason, thresholdMs: 1_000) }
        // Red de seguridad centralizada: `syncNow` tiene varios puntos de
        // entrada (arranque, primer plano, segundo plano, bucle de
        // auto-sync, listener SSE, helper listo...). Tras un borrado
        // nuclear (`needsRestart == true`) ninguno de ellos debe tocar la
        // base de datos, así que el guard vive aquí en vez de repetirlo en
        // cada llamante.
        guard !AppleBackupService.shared.needsRestart else { return }
        guard pairedSyncHost != nil, syncToken != nil else { return }
        guard !isPairingInFlight else { return }
        let now = Date()
        let latencyCriticalReason = reason == "sse_event" || reason == "debounced_local_change"
            || reason == "background_flush" || reason == "background_refresh"

        if silent,
           !forceFullPull,
           !latencyCriticalReason,
           pendingOutboundChanges.isEmpty,
           now.timeIntervalSince(lastSuccessfulSyncAt) < 1.5,
           now.timeIntervalSince(lastSilentSyncAttemptAt) < 1.5 {
            return
        }

        if silent {
            lastSilentSyncAttemptAt = now
        }

        if isSyncInFlight {
            syncNeedsAnotherPass = true
            return
        }

        isSyncInFlight = true
        defer {
            isSyncInFlight = false
            resumeSyncCompletionWaiters()
        }

        var shouldRunAnotherPass = false
        repeat {
            syncNeedsAnotherPass = false
            do {
                #if os(iOS)
                await enqueueModuleRecordChanges(force: reason == "background_flush" || reason == "background_refresh")
                #endif
                if !pendingOutboundChanges.isEmpty {
                    try await performPushSync(silent: true)
                }

                let now = Date()
                // La descarga completa es solo red de seguridad (una vez al día,
                // recordada entre arranques). Antes se repetía cada 3 minutos,
                // al volver a primer plano y dos veces al abrir: cada vez se
                // reaplicaba toda la base y se recargaban todas las pantallas.
                // En el Mac nunca: el helper escribe en la misma base que la app, así
                // que bajarla entera solo era reaplicarla sobre sí misma (~60 s).
                #if os(macOS)
                let shouldForceFullPull = false
                #else
                // Una sola descarga completa tras actualizar: recupera las rúbricas nuevas
                // que versiones anteriores descartaron al recibirlas del Mac.
                let rubricRecoveryKey = "sync.recovery.rubricas-nuevas.v1"
                let needsRubricRecovery = !UserDefaults.standard.bool(forKey: rubricRecoveryKey)
                let shouldForceFullPull = forceFullPull
                    || needsRubricRecovery
                    || now.timeIntervalSince(persistedLastFullPullAt) > Self.fullPullSafetyInterval
                #endif
                try await performPullSync(
                    silent: true,
                    sinceEpochMsOverride: shouldForceFullPull ? 0 : nil
                )
                if shouldForceFullPull {
                    persistedLastFullPullAt = now
                    #if !os(macOS)
                    // Solo aquí: si la descarga falla, se reintenta en la siguiente pasada.
                    UserDefaults.standard.set(true, forKey: "sync.recovery.rubricas-nuevas.v1")
                    #endif
                }
                lastSuccessfulSyncAt = now

                if pendingOutboundChanges.isEmpty {
                    Task { [weak self] in
                        await self?.checkSyncDivergence()
                    }
                }

                if !silent {
                    publishSyncState {
                        $0.syncStatusMessage = "Sincronizado (\(reason))"
                    }
                } else if SyncCatchUpCopy.isTransient(syncStatusMessage) {
                    // Sin esto, «reconectando» o «poniéndose al día» se quedaban
                    // fijos aunque la sync ya hubiera vuelto a funcionar.
                    publishSyncState {
                        $0.syncStatusMessage = SyncCatchUpCopy.upToDate
                    }
                }
            } catch {
                if !silent {
                    let statusMessage = "Sync fallido (\(reason)): \(error.localizedDescription)"
                    publishSyncState {
                        $0.syncStatusMessage = statusMessage
                    }
                } else {
                    publishSyncState {
                        $0.syncStatusMessage = SyncCatchUpCopy.offline
                    }
                }
            }

            shouldRunAnotherPass = syncNeedsAnotherPass
        } while shouldRunAnotherPass
    }

    private func nextAutoSyncIntervalNanoseconds() -> UInt64 {
        if !isAppInForeground {
            return 60_000_000_000 // 60s si está en background y la tarea aún no se detuvo
        }
        if !pendingOutboundChanges.isEmpty {
            return 1_200_000_000 // 1.2s para vaciar cambios pendientes
        }

        // Si el stream SSE está activamente conectado y recibiendo eventos en tiempo real,
        // no hacemos sondeo agresivo HTTP: solo un latido de seguridad cada 5 minutos.
        if syncEventListener.isConnected {
            return 300_000_000_000 // 5 minutos
        }

        // Si SSE está desconectado o en fallback, usamos intervalos adaptativos
        let now = Date()
        if now.timeIntervalSince(lastLocalMutationAt) < 10 {
            return 3_000_000_000 // 3s si hubo mutación local reciente
        }
        if now.timeIntervalSince(lastSuccessfulSyncAt) > 30 {
            return 15_000_000_000 // 15s si lleva tiempo sin sincronizar
        }
        return 30_000_000_000 // 30s en reposo sin SSE
    }

    private func runSyncOperationWithTimeout<T>(
        seconds: UInt64,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                try await Task.sleep(nanoseconds: seconds * 1_000_000_000)
                throw NSError(
                    domain: "Sync",
                    code: -206,
                    userInfo: [
                        NSLocalizedDescriptionKey: "Tiempo de espera agotado. Comprueba que la app macOS esté abierta y en la misma red."
                    ]
                )
            }

            let result = try await group.next()!
            group.cancelAll()
            return result
        }
    }
}

enum NotebookSyncScope {
    static func sendsOnlyEditedCell(_ type: NotebookColumnType) -> Bool {
        switch type {
        case .numeric, .text, .check, .icon, .ordinal, .attendance:
            return true
        default:
            return false
        }
    }
}

enum LanSyncRefreshPlan {
    struct Steps: Equatable {
        var classes = false
        var students = false
        var rubrics = false
        var planning = false
        var notebookEntities: Set<String> = []
    }

    static func steps(entities: Set<String>) -> Steps {
        let notebookEntities: Set<String> = [
            "grade", "notebook_tab", "notebook_column", "notebook_column_category", "notebook_cell",
            "rubric_assessment", "student", "class", "class_roster", "evaluation", "notebook_group",
            "notebook_group_member", "notebook_instrument_template", "notebook_instrument_item",
            "notebook_instrument_response"
        ]
        return Steps(
            classes: !entities.isDisjoint(with: ["class", "academic_year"]),
            students: !entities.isDisjoint(with: ["student", "class_roster", "class"]),
            rubrics: !entities.isDisjoint(with: ["rubric_bundle", "rubric_assessment"]),
            planning: !entities.isDisjoint(with: [
                "planning_session", "teaching_unit", "teacher_schedule", "teacher_schedule_slot",
                "planner_evaluation_period", "session_journal", "calendar_event", "weekly_slot"
            ]),
            notebookEntities: notebookEntities
        )
    }

    /// Clave del `userInfo` de `.lanSyncRemoteChangesApplied` (un `Set<String>`).
    static let entitiesUserInfoKey = "entities"

    /// Pantallas que cargan sus datos por su cuenta y deben recargarse cuando
    /// llegan cambios del otro dispositivo.
    enum Screen: CaseIterable {
        case planner
        case attendance
        case meetings
        case inclusion
        case learningSituations
        case physicalEducation
        case students
        case rubrics
        /// Notas, evaluaciones e informes (Centro de evaluación, Informes).
        case evaluation
        /// Resumen de todo: cualquier cambio le afecta.
        case dashboard
        /// Entregas web (formularios publicados, enlaces, entregas).
        case webSubmissions
    }

    static func affects(_ screen: Screen, entities: Set<String>) -> Bool {
        switch screen {
        case .planner:
            return steps(entities: entities).planning
                || entities.contains("planner_week_plan")
                || entities.contains { $0.hasPrefix("learning_situation") }
        case .attendance:
            return !entities.isDisjoint(with: ["attendance", "incident", "class_roster", "student", "class"])
        case .meetings:
            return !entities.isDisjoint(with: ["meetings", "meeting_agreements"])
        case .inclusion:
            return !entities.isDisjoint(with: [
                "student_support_measures", "student_tutoring_sessions", "incident", "student", "class_roster",
                "inclusion_task", "inclusion_group_setting"
            ])
        case .learningSituations:
            return entities.contains { $0.hasPrefix("learning_situation") }
                || !entities.isDisjoint(with: ["teaching_unit", "planning_session"])
        case .physicalEducation:
            return !entities.isDisjoint(with: [
                "incident", "planning_session", "session_journal", "evaluation", "grade", "attendance",
                "notebook_instrument_template", "notebook_instrument_item", "notebook_instrument_response"
            ]) || entities.contains { $0.hasPrefix("physical_test_") }
        case .students:
            return !entities.isDisjoint(with: [
                "student", "student_deleted", "class_roster", "class", "student_support_measures", "student_tutoring_sessions"
            ])
        case .rubrics:
            return !entities.isDisjoint(with: ["rubric_bundle", "rubric_assessment", "evaluation", "teaching_unit"])
        case .evaluation:
            return !entities.isDisjoint(with: [
                "grade", "evaluation", "rubric_assessment", "rubric_bundle", "notebook_cell", "notebook_column",
                "notebook_tab", "notebook_column_category", "notebook_instrument_response", "attendance",
                "class_roster", "student"
            ])
        case .dashboard:
            return !entities.isEmpty
        case .webSubmissions:
            return !entities.isDisjoint(with: [
                ModuleRecordsSync.companion.WEB_FORM_BUNDLE,
                "notebook_column",
                "notebook_instrument_template",
                "notebook_instrument_item",
                "class",
                "student",
                "class_roster",
            ])
        }
    }
}

extension KmpBridge {
    /// Sincroniza el paquete privado de Entregas web (enlaces, seguimiento y claves)
    /// por el canal TLS cifrado de Sync LAN. Devuelve los IDs presentes tras la fusión.
    @discardableResult
    func syncWebSubmissionAssetsIfPaired() async -> Set<String> {
        let host: String
        let token: String
        #if os(macOS)
        if let localToken = syncToken,
           LanLocalNotifyPolicy.shouldAttachBearer(token: localToken) {
            host = "127.0.0.1"
            token = localToken
        } else {
            let desktopStore = IosKeychainStore(service: "com.migestor.sync.desktop")
            guard let pairedToken = desktopStore.loadString(key: "paired-token"),
                  LanLocalNotifyPolicy.shouldAttachBearer(token: pairedToken) else {
                return []
            }
            host = (pairedSyncHost?.isEmpty == false ? pairedSyncHost! : "127.0.0.1")
            token = pairedToken
        }
        #else
        guard let pairedHost = pairedSyncHost, !pairedHost.isEmpty,
              let pairedToken = syncToken, !pairedToken.isEmpty else {
            return []
        }
        host = pairedHost
        token = pairedToken
        #endif

        let localFormIds = (try? await container.webSubmissionsRepository.listAllFormInstances().map(\.formInstanceId)) ?? []
        guard let remoteData = try? await lanSyncClient.fetchWebSubmissionAssets(
            host: host,
            token: token,
            pinnedFingerprint: pairedServerFingerprint
        ),
        let remoteBundle = try? JSONDecoder().decode(WebSubmissionAssetsBundle.self, from: remoteData) else {
            return []
        }

        let targetIds = Array(Set(localFormIds).union(remoteBundle.forms.keys))
        let localBundle = await Task.detached(priority: .userInitiated) {
            WebSubmissionLanSync.captureLocal(formInstanceIds: targetIds)
        }.value

        let outcome = WebSubmissionLanSync.merge(local: localBundle, remote: remoteBundle)
        if outcome.changedLocal {
            await Task.detached(priority: .userInitiated) {
                WebSubmissionLanSync.applyToLocal(outcome.merged)
            }.value
        }
        if outcome.changedRemote, let encoded = try? JSONEncoder().encode(outcome.merged) {
            try? await lanSyncClient.uploadWebSubmissionAssets(
                host: host,
                token: token,
                data: encoded,
                pinnedFingerprint: pairedServerFingerprint
            )
        }
        return Set(outcome.merged.forms.keys)
    }

    /// Garantiza paridad completa de Entregas web entre Mac e iPad al entrar o refrescar.
    func syncWebSubmissionsParity() async {
        let remoteFormIds = await syncWebSubmissionAssetsIfPaired()
        #if os(iOS)
        let localFormIds = Set((try? await container.webSubmissionsRepository.listAllFormInstances().map(\.formInstanceId)) ?? [])
        let missingIds = remoteFormIds.subtracting(localFormIds)
        let attemptedKey = "sync.web-form.parity-attempted.v1"
        let attemptedIds = Set(UserDefaults.standard.stringArray(forKey: attemptedKey) ?? [])
        let unattemptedMissing = missingIds.subtracting(attemptedIds)
        if !unattemptedMissing.isEmpty {
            let updatedAttempted = Array(attemptedIds.union(missingIds)).sorted()
            UserDefaults.standard.set(updatedAttempted, forKey: attemptedKey)
            await syncNow(reason: "web_submissions_parity", forceFullPull: true, silent: true)
            _ = await syncWebSubmissionAssetsIfPaired()
        }
        #endif
    }
}

#if os(iOS)
@MainActor
private enum ModuleRecordsOutbound {
    static let cursorKey = "sync.module-records.outbound-cursor"
    static let liveKeysKey = "sync.module-records.live-keys"
    static let remoteWebFormUpdatedKey = "sync.web-form.remote-updated.v1"
    static var lastScanAt: Date = .distantPast

    static func remoteWebFormUpdatedAt(for formInstanceId: String) -> Int64 {
        let dict = UserDefaults.standard.dictionary(forKey: remoteWebFormUpdatedKey) as? [String: NSNumber] ?? [:]
        return dict[formInstanceId]?.int64Value ?? 0
    }

    static func recordRemoteWebFormTimestamps(_ changes: [LanSyncChange]) {
        guard !changes.isEmpty else { return }
        var dict = UserDefaults.standard.dictionary(forKey: remoteWebFormUpdatedKey) as? [String: NSNumber] ?? [:]
        var changed = false
        for change in changes {
            let existing = dict[change.id]?.int64Value ?? 0
            if change.updatedAtEpochMs > existing {
                dict[change.id] = NSNumber(value: change.updatedAtEpochMs)
                changed = true
            }
        }
        if changed {
            UserDefaults.standard.set(dict, forKey: remoteWebFormUpdatedKey)
        }
    }
}
#endif

extension LanSyncChange {
    /// El mismo cambio en el tipo de Kotlin, para pasárselo a `SchoolRecordsSync`.
    var kotlinSyncChange: SyncChange {
        SyncChange(
            entity: entity,
            id: id,
            updatedAtEpochMs: updatedAtEpochMs,
            deviceId: deviceId,
            payload: payload,
            op: op,
            schemaVersion: Int32(schemaVersion)
        )
    }
}

extension Notification.Name {
    /// Se publica en el hilo principal tras aplicar cambios llegados del otro
    /// dispositivo. `userInfo[LanSyncRefreshPlan.entitiesUserInfoKey]` lleva las
    /// entidades. Las vistas se apuntan con `.reloadOnLanSync(_:perform:)`.
    static let lanSyncRemoteChangesApplied = Notification.Name("lanSyncRemoteChangesApplied")
}

fileprivate extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
