import Foundation
import MiGestorKit
import Security
import CryptoKit
#if os(iOS)
import UIKit
#endif

extension KmpBridge {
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

    func persistSyncSecrets() {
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

    func clearPersistedPairing() {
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

    func recoverHostAfterNetworkChange(previousHost: String?) -> Bool {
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

    func restartAutoSyncLoopIfPaired() {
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
        cancelAllPendingColumnGradeSaves()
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
    func getDatabaseURL() -> URL? {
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
    func enqueueModuleRecordChanges(force: Bool) async {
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
    func restartDiscoveryIfDisconnected() {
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

    func runSyncOperationWithTimeout<T>(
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
