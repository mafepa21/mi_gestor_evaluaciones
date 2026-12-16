import SwiftUI
import AppKit

struct MacSyncView: View {
    let bridge: KmpBridge
    @StateObject private var bridgeWatch = KmpBridgeWatch()
    @ObservedObject var commandCenter: MacCommandCenterCoordinator
    @State private var diagnosticFeedback: String?
    @State private var showsAdvancedDiagnostics = false
    @State private var showingAdoptionSheet = false
    @State private var showingStagedAdoptionAlert = false
    @AppStorage(MacSyncBackgroundService.keepRunningDefaultsKey) private var keepsSyncRunningWhenClosed = true
    @State private var loginItemStatus = MacSyncBackgroundService.loginItemStatus

    private var connectionSummary: SyncConnectionSummary {
        SyncConnectionSummary(serviceState: commandCenter.serviceState)
    }

    private var isConnected: Bool {
        if case .connected = connectionSummary { return true }
        return false
    }

    /// Mismo criterio que Sync LAN en iPad: el mensaje publicado por el bridge manda.
    private var syncHeroSnapshot: SyncLanHeroCopy.Snapshot {
        SyncLanHeroCopy.snapshot(
            isPaired: isConnected || bridge.pairedSyncHost != nil,
            pendingChanges: bridge.syncPendingChanges,
            statusMessage: bridge.syncStatusMessage
        )
    }

    private var healthSummary: SyncHealthSummary {
        SyncHealthSummary(
            connection: connectionSummary,
            lastSyncAt: bridge.syncLastRunAt,
            conflictCount: syncConflictCount,
            syncHero: syncHeroSnapshot
        )
    }

    private var recommendedAction: String {
        if syncConflictCount > 0 {
            return "Se ha detectado un conflicto de datos. Revisa la base de datos y pulsa 'Resolver conflictos' para solucionarlo."
        }
        switch connectionSummary {
        case .connected:
            if syncHeroSnapshot.kind == .error {
                return "La sync no quedó al día. Revisa el mensaje de fallo y pulsa 'Reintentar sync'."
            }
            if syncHeroSnapshot.kind == .pending || bridge.syncPendingChanges > 0 {
                return "Pulsa 'Reintentar sync' para forzar la sincronización de los cambios pendientes, o espera a que el iPad inicie la transferencia."
            }
            return "La sincronización está activa y al día. No se requiere ninguna acción."
        case .ready:
            return "Abre la cámara del iPad y escanea el código QR de la derecha, o introduce el PIN manual para enlazar tu dispositivo."
        case .starting:
            return "Espera a que el servicio LAN publique una dirección IP local válida en tu red."
        case .stopped:
            return "Pulsa 'Conectar iPad' en las acciones rápidas para activar la sincronización local."
        case .networkError(let message):
            return "Error de red local (\(message)). Verifica que el Mac esté conectado a una red local/WiFi activa."
        case .failed(let message):
            return "Error del helper de sincronización (\(message)). Prueba a reiniciar el servicio de emparejamiento."
        }
    }

    private var activeError: String? {
        if let feedback = diagnosticFeedback, feedback.contains("Error") {
            return feedback
        }
        // El fallo de apply/push ya vive en el hero (SyncLanHeroCopy); no duplicar aquí.
        if syncHeroSnapshot.kind == .error {
            return nil
        }
        let status = bridge.syncStatusMessage
        if status.contains("Error") || status.contains("failed") {
            return status
        }
        if case .networkError(let msg) = connectionSummary {
            return "Error de red: \(msg)"
        }
        if case .failed(let msg) = connectionSummary {
            return "Fallo del servicio: \(msg)"
        }
        return nil
    }

    var body: some View {
        let _ = bridgeWatch.bridge(bridge) {
            [
                .init($0.discoveredSyncHosts),
                .init($0.pairedSyncHost),
                .init($0.syncDivergence),
                .init($0.syncLastRunAt),
                .init($0.syncPendingChanges),
                .init($0.syncStatusMessage),
            ]
        }
        // HStack + Divider en vez de HSplitView: evita el NSSplitView que, anidado en el
        // NavigationSplitView raíz, dispara el bucle de "Update Constraints in Window pass"
        // de AppKit y tumba la app (mismo crash corregido en reuniones y alumnado).
        HStack(spacing: 0) {
            // Panel Izquierdo: Observabilidad
            ScrollView {
                VStack(alignment: .leading, spacing: MacAppStyle.sectionSpacing) {
                    pageHeader
                    if let divergence = bridge.syncDivergence {
                        SyncDivergenceBanner(divergence: divergence)
                    }
                    observabilitySection
                    quickActionsSection
                    backgroundSyncSection
                    if let diagnosticFeedback, !diagnosticFeedback.contains("Error") {
                        Text(diagnosticFeedback)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(MacAppStyle.pagePadding)
            }
            .frame(minWidth: 440, maxWidth: .infinity)

            Divider()

            // Panel Derecho: Emparejamiento y Diagnóstico
            ScrollView {
                VStack(alignment: .leading, spacing: MacAppStyle.sectionSpacing) {
                    pairingSection
                    advancedDiagnosticsSection
                }
                .padding(MacAppStyle.pagePadding)
            }
            .frame(width: 400)
        }
        .background(MacAppStyle.pageBackground)
        .sheet(isPresented: $showingAdoptionSheet) {
            SyncAdoptionSheet()
        }
        .onReceive(NotificationCenter.default.publisher(for: .syncAdoptionStagedOnMac)) { _ in
            showingStagedAdoptionAlert = true
        }
        .alert("Datos de iPad recibidos", isPresented: $showingStagedAdoptionAlert) {
            Button("Reiniciar ahora", role: .destructive) {
                commandCenter.stop()
                MacCommandCenterCoordinator.relaunchApp()
            }
            Button("Más tarde", role: .cancel) {}
        } message: {
            Text("Se ha recibido la base de datos completa del iPad. Para completar la adopción, este Mac debe reiniciar la app. Se creará una copia de seguridad de los datos actuales automáticamente.")
        }
    }

    private var pageHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Sync LAN")
                .font(MacAppStyle.pageTitle)
            Text("Centro operativo para enlazar, reconectar y supervisar la sincronización local.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var observabilitySection: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Circle()
                    .fill(healthSummary.tint)
                    .frame(width: 12, height: 12)
                    .overlay {
                        Circle()
                            .stroke(healthSummary.tint.opacity(0.24), lineWidth: 6)
                    }
                
                Text(healthSummary.title)
                    .font(.title3.weight(.bold))
                
                Spacer()
                
                MacStatusPill(
                    label: healthSummary.visualStateLabel,
                    isActive: healthSummary.isAttentionState,
                    tint: healthSummary.tint
                )
            }
            
            Text(healthSummary.detail)
                .font(.callout)
                .foregroundStyle(.secondary)
            
            Divider()
            
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: MacAppStyle.cardSpacing) {
                statusMetric("Última sincronización", bridge.syncLastRunAt.map(relativeTime) ?? "Sin registro", "clock")
                statusMetric("Cambios pendientes", "\(bridge.syncPendingChanges)", "arrow.up.circle")
                statusMetric("Host emparejado", bridge.pairedSyncHost ?? "Ninguno", "network")
                statusMetric("Dispositivo", connectionSummary.deviceName ?? "No conectado", "ipad")
                // Lo mismo que ve el iPad del Mac: si ahora mismo hay canal abierto.
                statusMetric(
                    "iPad ahora",
                    commandCenter.isPairedDeviceOnline ? "Conectado" : "Sin conexión",
                    commandCenter.isPairedDeviceOnline ? "checkmark.circle" : "wifi.exclamationmark"
                )
            }
            
            if let activeError {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(MacAppStyle.dangerTint)
                    Text(activeError)
                        .font(.caption)
                        .foregroundStyle(MacAppStyle.dangerTint)
                        .textSelection(.enabled)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(MacAppStyle.dangerTint.opacity(0.1))
                .clipShape(RoundedRectangle(cornerRadius: MacAppStyle.cardRadius, style: .continuous))
            }
            
            Divider()
            
            VStack(alignment: .leading, spacing: 6) {
                Text("ACCIÓN RECOMENDADA")
                    .font(MacAppStyle.metricLabel)
                    .foregroundStyle(.secondary)
                    .tracking(0.4)
                
                Text(recommendedAction)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(healthSummary.tint == MacAppStyle.dangerTint ? MacAppStyle.dangerTint : .primary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(healthSummary.tint.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: MacAppStyle.cardRadius, style: .continuous))
        }
        .padding(MacAppStyle.innerPadding)
        .background(MacAppStyle.cardBackground)
        .overlay {
            RoundedRectangle(cornerRadius: MacAppStyle.cardRadius, style: .continuous)
                .stroke(MacAppStyle.cardBorder, lineWidth: 0.5)
        }
        .clipShape(RoundedRectangle(cornerRadius: MacAppStyle.cardRadius, style: .continuous))
    }

    private var quickActionsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Acciones rápidas")
                .font(MacAppStyle.sectionTitle)
            
            HStack(spacing: 8) {
                Button {
                    connectIPad()
                } label: {
                    Label("Conectar iPad", systemImage: "ipad.and.iphone")
                }
                .buttonStyle(.borderedProminent)
                .disabled(commandCenter.serviceState == .starting)

                Button {
                    retrySync()
                } label: {
                    Label("Reintentar sync", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .disabled(bridge.pairedSyncHost == nil)

                Button {
                    resolveConflicts()
                } label: {
                    Label("Resolver conflictos", systemImage: "exclamationmark.triangle")
                }
                .buttonStyle(.bordered)
                .disabled(syncConflictCount == 0)

                Button {
                    copyPairingLink()
                } label: {
                    Label("Copiar enlace", systemImage: "link")
                }
                .buttonStyle(.bordered)
                .disabled(commandCenter.serviceState.pairingPayload == nil)

                Button {
                    showingAdoptionSheet = true
                } label: {
                    Label("Igualar dispositivos", systemImage: "equal.circle")
                }
                .buttonStyle(.bordered)
                .disabled(bridge.pairedSyncHost == nil && !isConnected)

                Button {
                    unpairDevice()
                } label: {
                    Label("Desvincular", systemImage: "link.badge.slash")
                }
                .buttonStyle(.bordered)
                .disabled(commandCenter.serviceState == .stopped || commandCenter.serviceState == .starting)
            }
        }
    }

    private var backgroundSyncSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: $keepsSyncRunningWhenClosed) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Seguir sincronizando con la app cerrada")
                    Text("El iPad envía y recibe cambios aunque cierres Cuaderno Vivo, y también al iniciar sesión en el Mac.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)
            .appOnChange(of: keepsSyncRunningWhenClosed) { _ in
                loginItemStatus = MacSyncBackgroundService.syncLoginItem(allowRegister: false)
            }

            switch loginItemStatus {
            case .requiresApproval:
                Button("Permitir el arranque al iniciar sesión en Ajustes del Sistema") {
                    MacSyncBackgroundService.openLoginItemsSettings()
                }
                .buttonStyle(.link)
                .font(.caption)
            case .failed(let message):
                Text("No se pudo activar el arranque al iniciar sesión: \(message)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .enabled, .disabled:
                EmptyView()
            }
        }
        .onAppear {
            loginItemStatus = MacSyncBackgroundService.loginItemStatus
        }
    }

    private func statusMetric(_ title: String, _ value: String, _ systemImage: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title.uppercased(), systemImage: systemImage)
                .font(MacAppStyle.metricLabel)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.callout.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(MacAppStyle.subtleFill)
        .clipShape(RoundedRectangle(cornerRadius: MacAppStyle.chipRadius, style: .continuous))
    }

    private var pairingSection: some View {
        VStack(alignment: .leading, spacing: MacAppStyle.cardSpacing) {
            MacSectionHeader(title: "Emparejamiento")

            HStack(alignment: .center, spacing: 20) {
                if let payload = commandCenter.serviceState.pairingPayload {
                    QRCodeView(payload: payload, size: 150, padding: 12)
                } else {
                    RoundedRectangle(cornerRadius: MacAppStyle.cardRadius, style: .continuous)
                        .fill(MacAppStyle.subtleFill)
                        .frame(width: 150, height: 150)
                        .overlay {
                            VStack(spacing: 8) {
                                Image(systemName: connectionSummary.placeholderImage)
                                    .font(.system(size: 30, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                Text(connectionSummary.placeholderText)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                            }
                        }
                }

                VStack(alignment: .leading, spacing: 12) {
                    Text(connectionSummary.pairingTitle)
                        .font(.headline)
                    Text(connectionSummary.pairingDetail)
                        .font(.callout)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 12) {
                        pairingMetric("PIN", commandCenter.serviceState.pairingPin ?? "—")
                        pairingMetric("Enlace", commandCenter.serviceState.pairingPayload == nil ? "No disponible" : "Disponible")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(MacAppStyle.innerPadding)
            .background(MacAppStyle.cardBackground)
            .overlay {
                RoundedRectangle(cornerRadius: MacAppStyle.cardRadius, style: .continuous)
                    .stroke(MacAppStyle.cardBorder, lineWidth: 0.5)
            }
            .clipShape(RoundedRectangle(cornerRadius: MacAppStyle.cardRadius, style: .continuous))
        }
    }

    private func pairingMetric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased())
                .font(MacAppStyle.metricLabel)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(.callout, design: .monospaced).weight(.semibold))
                .textSelection(.enabled)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(MacAppStyle.subtleFill)
        .clipShape(RoundedRectangle(cornerRadius: MacAppStyle.chipRadius, style: .continuous))
    }

    private var advancedDiagnosticsSection: some View {
        VStack(alignment: .leading, spacing: MacAppStyle.cardSpacing) {
            MacSectionHeader(
                title: "Diagnóstico avanzado",
                action: { showsAdvancedDiagnostics.toggle() },
                actionLabel: showsAdvancedDiagnostics ? "Ocultar" : "Mostrar"
            )

            if showsAdvancedDiagnostics {
                VStack(alignment: .leading, spacing: 0) {
                    activityRow(title: "Último mensaje", value: commandCenter.statusMessage, systemImage: "text.bubble")
                    Divider()
                    activityRow(title: "Estado técnico", value: connectionSummary.shortTitle, systemImage: connectionSummary.systemImage)
                    Divider()
                    activityRow(title: "Host", value: connectionSummary.hostPort ?? "Sin host LAN", systemImage: "network")
                    Divider()
                    activityRow(title: "Dispositivo", value: connectionSummary.deviceName ?? "Sin dispositivo conectado", systemImage: "ipad")
                    Divider()
                    discoveredPeers
                    Divider()
                    HStack {
                        Button {
                            commandCenter.restartForNewPin()
                        } label: {
                            Label("Nuevo PIN", systemImage: "number.square")
                        }
                        .buttonStyle(.bordered)
                        .disabled(commandCenter.serviceState == .starting)

                        Button {
                            if commandCenter.serviceState == .stopped {
                                commandCenter.startIfNeeded()
                            } else {
                                commandCenter.stop()
                            }
                        } label: {
                            Label(commandCenter.serviceState == .stopped ? "Iniciar servicio" : "Detener servicio", systemImage: commandCenter.serviceState == .stopped ? "play.fill" : "stop.fill")
                        }
                        .buttonStyle(.bordered)

                        Button {
                            copyDiagnostic()
                        } label: {
                            Label("Copiar diagnóstico", systemImage: "doc.on.doc")
                        }
                        .buttonStyle(.bordered)

                        Button {
                            unpairDevice()
                        } label: {
                            Label("Restablecer enlace", systemImage: "link.badge.slash")
                        }
                        .buttonStyle(.bordered)
                        .disabled(commandCenter.serviceState == .stopped || commandCenter.serviceState == .starting)
                    }
                    .padding(.vertical, 12)
                }
                .padding(.horizontal, MacAppStyle.innerPadding)
                .background(MacAppStyle.cardBackground)
                .overlay {
                    RoundedRectangle(cornerRadius: MacAppStyle.cardRadius, style: .continuous)
                        .stroke(MacAppStyle.cardBorder, lineWidth: 0.5)
                }
                .clipShape(RoundedRectangle(cornerRadius: MacAppStyle.cardRadius, style: .continuous))
            }
        }
    }

    private func activityRow(title: String, value: String, systemImage: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .foregroundStyle(.secondary)
                .frame(width: 18)
            Text(title)
                .font(.callout.weight(.medium))
            Spacer()
            Text(value)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .multilineTextAlignment(.trailing)
        }
        .padding(.vertical, 11)
    }

    @ViewBuilder
    private var discoveredPeers: some View {
        if bridge.discoveredSyncHosts.isEmpty {
            activityRow(title: "Dispositivos detectados", value: "No hay hosts LAN descubiertos", systemImage: "desktopcomputer")
        } else {
            VStack(spacing: 0) {
                ForEach(Array(bridge.discoveredSyncHosts.enumerated()), id: \.element) { index, host in
                    HStack(spacing: 10) {
                        Image(systemName: "desktopcomputer")
                            .foregroundStyle(.secondary)
                            .frame(width: 18)
                        Text(index == 0 ? "Dispositivos detectados" : "")
                            .font(.callout.weight(.medium))
                        Spacer()
                        Text(host)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        if host == bridge.pairedSyncHost {
                            MacStatusPill(label: "Vinculado", isActive: true)
                        }
                    }
                    .padding(.vertical, 11)

                    if index < bridge.discoveredSyncHosts.count - 1 {
                        Divider()
                    }
                }
            }
        }
    }

    private func copyDiagnostic() {
        let lines = [
            "MiGestor Sync LAN",
            "Estado: \(connectionSummary.title)",
            "Salud: \(healthSummary.title)",
            "Host: \(connectionSummary.hostPort ?? "—")",
            "Dispositivo: \(connectionSummary.deviceName ?? "—")",
            "Pendientes: \(bridge.syncPendingChanges)",
            "Última sync: \(bridge.syncLastRunAt.map { $0.formatted(date: .abbreviated, time: .standard) } ?? "—")",
            "Peers: \(bridge.discoveredSyncHosts.isEmpty ? "—" : bridge.discoveredSyncHosts.joined(separator: ", "))",
            "Mensaje: \(commandCenter.statusMessage)"
        ]

        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
        diagnosticFeedback = "Diagnóstico copiado al portapapeles."
    }

    private func connectIPad() {
        if commandCenter.serviceState == .stopped {
            commandCenter.startIfNeeded()
        } else {
            commandCenter.reconnect()
        }
        diagnosticFeedback = "Preparando enlace para el iPad."
    }

    private func retrySync() {
        Task {
            await bridge.pullMissingSyncChanges()
            diagnosticFeedback = "Sync reintentada."
        }
    }

    private func showHistory() {
        showsAdvancedDiagnostics = true
        diagnosticFeedback = bridge.syncLastRunAt.map { "Última sincronización: \($0.formatted(date: .abbreviated, time: .standard))." } ?? "Aún no hay historial de sincronización."
    }

    private func resolveConflicts() {
        showsAdvancedDiagnostics = true
        diagnosticFeedback = syncConflictCount == 0 ? "No hay conflictos pendientes." : "Revisa el diagnóstico avanzado para resolver el conflicto."
    }

    private func copyPairingLink() {
        guard let payload = commandCenter.serviceState.pairingPayload else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(payload, forType: .string)
        diagnosticFeedback = "Enlace de emparejamiento copiado."
    }

    private func unpairDevice() {
        Task {
            await bridge.unpairLanSync()
            commandCenter.unpairDevice()
            diagnosticFeedback = "Vínculo revocado. Nuevo PIN generado para enlazar."
        }
    }

    private var currentDeviceName: String {
        Host.current().localizedName ?? "Este Mac"
    }

    private var syncConflictCount: Int {
        let normalizedMessage = bridge.syncStatusMessage.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        return normalizedMessage.contains("conflict") ? 1 : 0
    }

    private func relativeTime(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}

private enum SyncConnectionSummary {
    case stopped
    case starting
    case ready(host: String, port: Int)
    case connected(deviceName: String, host: String, port: Int)
    case networkError(String)
    case failed(String)

    init(serviceState: ApplePairingServiceState) {
        switch serviceState {
        case .stopped:
            self = .stopped
        case .starting:
            self = .starting
        case let .running(host, port, _, _, _):
            self = .ready(host: host, port: port)
        case let .connected(host, port, _, _, _, deviceName):
            self = .connected(deviceName: deviceName?.isEmpty == false ? deviceName! : "iPad", host: host, port: port)
        case let .networkError(message):
            self = .networkError(message)
        case let .failed(message):
            self = .failed(message)
        }
    }

    var title: String {
        switch self {
        case .stopped:
            return "Servicio detenido"
        case .starting:
            return "Iniciando servicio"
        case .ready:
            return "Preparado para enlazar"
        case let .connected(deviceName, _, _):
            return "Conectado a \(deviceName)"
        case .networkError:
            return "Error de red local"
        case .failed:
            return "Servicio no disponible"
        }
    }

    var shortTitle: String {
        switch self {
        case .stopped:
            return "Detenido"
        case .starting:
            return "Iniciando"
        case .ready:
            return "Preparado"
        case .connected:
            return "Conectado"
        case .networkError:
            return "Error de red"
        case .failed:
            return "Error"
        }
    }

    var subtitle: String {
        switch self {
        case .stopped:
            return "Inicia el servicio para aceptar enlaces desde iPhone o iPad."
        case .starting:
            return "Preparando el helper de red local y publicando el servicio."
        case let .ready(host, port):
            return "Escanea el QR desde el iPad para vincular este Mac · \(host):\(port)"
        case let .connected(_, host, port):
            return host.isEmpty ? "El iPad confirmó la conexión con este Mac." : "Sesión activa · \(host):\(port)"
        case let .networkError(message), let .failed(message):
            return message
        }
    }

    var pairingTitle: String {
        switch self {
        case .connected:
            return "Dispositivo enlazado"
        case .ready:
            return "Emparejar nuevo dispositivo"
        case .starting:
            return "Preparando emparejamiento"
        case .stopped:
            return "Servicio detenido"
        case .networkError, .failed:
            return "Emparejamiento no disponible"
        }
    }

    var pairingDetail: String {
        switch self {
        case .connected:
            return "El QR sigue disponible para repetir el enlace si cambias de dispositivo."
        case .ready:
            return "Escanea desde iPhone o iPad para vincular este Mac en la red local."
        case .starting:
            return "El QR aparecerá cuando el helper publique una IP LAN válida."
        case .stopped:
            return "Inicia Sync LAN para generar QR y PIN de emparejamiento."
        case .networkError:
            return "Revisa que el Mac esté conectado a una red local válida."
        case .failed:
            return "No se pudo preparar el helper de emparejamiento."
        }
    }

    var placeholderText: String {
        switch self {
        case .starting:
            return "Iniciando"
        case .networkError, .failed:
            return "Sin QR"
        default:
            return "QR inactivo"
        }
    }

    var placeholderImage: String {
        switch self {
        case .starting:
            return "hourglass"
        case .networkError, .failed:
            return "wifi.exclamationmark"
        default:
            return "qrcode"
        }
    }

    var hostPort: String? {
        switch self {
        case let .ready(host, port), let .connected(_, host, port):
            return host.isEmpty ? nil : "\(host):\(port)"
        case .stopped, .starting, .networkError, .failed:
            return nil
        }
    }

    var deviceName: String? {
        switch self {
        case let .connected(deviceName, _, _):
            return deviceName
        case .stopped, .starting, .ready, .networkError, .failed:
            return nil
        }
    }

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    var tint: Color {
        switch self {
        case .connected, .ready:
            return MacAppStyle.successTint
        case .starting:
            return MacAppStyle.infoTint
        case .networkError, .failed:
            return MacAppStyle.dangerTint
        case .stopped:
            return .secondary
        }
    }

    var systemImage: String {
        switch self {
        case .connected:
            return "checkmark.circle.fill"
        case .ready:
            return "qrcode.viewfinder"
        case .starting:
            return "arrow.triangle.2.circlepath"
        case .networkError:
            return "wifi.exclamationmark"
        case .failed:
            return "exclamationmark.triangle.fill"
        case .stopped:
            return "pause.circle"
        }
    }
}

private struct SyncHealthSummary {
    let title: String
    let detail: String
    let tint: Color
    let visualStateLabel: String
    let isAttentionState: Bool

    init(
        connection: SyncConnectionSummary,
        lastSyncAt: Date?,
        conflictCount: Int,
        syncHero: SyncLanHeroCopy.Snapshot
    ) {
        if conflictCount > 0 {
            title = "Conflicto de Sincronización"
            detail = "\(conflictCount) conflicto requiere revisión antes de continuar."
            tint = MacAppStyle.dangerTint
            visualStateLabel = "Conflicto"
            isAttentionState = true
            return
        }

        switch connection {
        case .connected:
            // Misma lectura que iPad: SyncLanHeroCopy sobre bridge.syncStatusMessage.
            title = syncHero.title
            switch syncHero.kind {
            case .error, .cancelled:
                detail = syncHero.detail
                tint = MacAppStyle.dangerTint
                visualStateLabel = "Rojo"
                isAttentionState = true
            case .pending, .syncing, .offline:
                detail = syncHero.detail
                tint = MacAppStyle.warningTint
                visualStateLabel = "Ámbar"
                isAttentionState = true
            case .synced:
                detail = "0 cambios pendientes · Última sync \(lastSyncAt.map(Self.relativeTime) ?? "sin registro todavía")"
                tint = MacAppStyle.successTint
                visualStateLabel = "Verde"
                isAttentionState = true
            case .unpaired:
                detail = syncHero.detail
                tint = .secondary
                visualStateLabel = "Gris"
                isAttentionState = false
            }
        case .ready:
            title = "iPad no conectado"
            detail = "Este Mac está listo para emparejar, pero todavía no hay iPad conectado."
            tint = .secondary
            visualStateLabel = "Gris"
            isAttentionState = false
        case .starting:
            title = "Arrancando"
            detail = "Preparando la conexión LAN."
            tint = .secondary
            visualStateLabel = "Gris"
            isAttentionState = false
        case .stopped:
            title = "Sin conexión"
            detail = "El servicio está detenido."
            tint = .secondary
            visualStateLabel = "Gris"
            isAttentionState = false
        case .networkError:
            title = "Error de red local"
            detail = "No se ha podido publicar una IP LAN válida."
            tint = MacAppStyle.dangerTint
            visualStateLabel = "Rojo"
            isAttentionState = true
        case .failed:
            title = "Requiere atención"
            detail = "El helper no pudo iniciarse correctamente."
            tint = MacAppStyle.dangerTint
            visualStateLabel = "Rojo"
            isAttentionState = true
        }
    }

    private static func relativeTime(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}
