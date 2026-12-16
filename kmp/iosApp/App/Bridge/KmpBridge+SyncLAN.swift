import Foundation
import MiGestorKit
import Security
import CryptoKit
#if os(iOS)
import UIKit
#endif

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

    func performPullSync(silent: Bool, sinceEpochMsOverride: Int64? = nil) async throws {
        try await performPullSync(
            silent: silent,
            sinceEpochMsOverride: sinceEpochMsOverride,
            refreshAfterApply: true
        )
    }

    func performPullSync(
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

    func applySyncEvent(_ event: LanSyncEvent) async {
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

    func performPushSync(silent: Bool) async throws {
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
enum ModuleRecordsOutbound {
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
