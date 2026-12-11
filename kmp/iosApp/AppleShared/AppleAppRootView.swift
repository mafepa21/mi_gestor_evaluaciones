import SwiftUI
#if os(macOS)
import AppKit
#endif

@MainActor
private final class KmpBridgeOwner {
    let bridge = KmpBridge()
}

struct AppleAppRootView: View {
    /// Non-observing owner so `AppleAppRootView.body` does NOT subscribe to all
    /// 45 `@Published` properties on `KmpBridge` and re-diff the entire view tree
    /// on every background SyncLAN tick or notebook cell save.
    @State private var bridgeOwner = KmpBridgeOwner()
    @State private var lifecycleObserver: AppleLifecycleBridgeObserver?
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
    @AppStorage("mac_reduce_motion") private var prefersReducedMotion = false
    private let themeMode: AppThemeMode
    private let commandCenterState: AppleCommandCenterState

    private var bridge: KmpBridge { bridgeOwner.bridge }

    init(
        themeMode: AppThemeMode,
        commandCenterState: AppleCommandCenterState = .unavailable
    ) {
        self.themeMode = themeMode
        self.commandCenterState = commandCenterState
    }

    private var uiFeatureFlags: UiFeatureFlags {
        UiFeatureFlags.default.withReducedMotion(accessibilityReduceMotion || prefersReducedMotion)
    }

    var body: some View {
#if os(macOS)
        ContentView()
            .kmpBridgeEnvironment(bridge)
            .environment(\.uiFeatureFlags, uiFeatureFlags)
            .environment(\.appThemeMode, themeMode)
            .environment(\.appleCommandCenterState, commandCenterState)
            .preferredColorScheme(themeMode.colorSchemeOverride)
            .task {
                MainThreadHangWatchdog.startIfDebug()
                await bridge.bootstrap()
                await bridge.migrateLegacyTournamentsIfNeeded()
                bridge.onAppDidBecomeActive()
                if lifecycleObserver == nil {
                    lifecycleObserver = AppleLifecycleBridgeObserver(bridge: bridge)
                }
                AppleBackupService.shared.scanQuarantinedDatabases()
            }
            .quarantinedDataNotice(
                backupService: AppleBackupService.shared,
                rescueService: AppleDatabaseRescueService.shared
            )
#else
        IOSRootView()
            .kmpBridgeEnvironment(bridge)
            .environment(\.uiFeatureFlags, uiFeatureFlags)
            .environment(\.appThemeMode, themeMode)
            .environment(\.appleCommandCenterState, commandCenterState)
            .preferredColorScheme(themeMode.colorSchemeOverride)
            .task {
                MainThreadHangWatchdog.startIfDebug()
                AppleDatabaseRescueService.shared.checkForPendingRescue()
                LanSyncBackgroundRefresh.bridge = bridge
                await bridge.bootstrap()
                await bridge.migrateLegacyTournamentsIfNeeded()
                bridge.onAppDidBecomeActive()
                if lifecycleObserver == nil {
                    lifecycleObserver = AppleLifecycleBridgeObserver(bridge: bridge)
                }
                AppleBackupService.shared.scanQuarantinedDatabases()
            }
            .modifier(
                AppleIOSRootStatusOverlays(
                    backupService: AppleBackupService.shared,
                    rescueService: AppleDatabaseRescueService.shared
                )
            )
            .quarantinedDataNotice(
                backupService: AppleBackupService.shared,
                rescueService: AppleDatabaseRescueService.shared
            )
#endif
    }
}

#if !os(macOS)
private struct AppleIOSRootStatusOverlays: ViewModifier {
    @ObservedObject var backupService: AppleBackupService
    @ObservedObject var rescueService: AppleDatabaseRescueService

    func body(content: Content) -> some View {
        content
            .overlay {
                if backupService.needsRestart {
                    RestartRequiredOverlay()
                }
            }
            .alert(
                "No se pudo abrir la base de datos",
                isPresented: $rescueService.isAlertPresented,
                presenting: rescueService.pendingRescue
            ) { marker in
                Button("Reintentar apertura") {
                    rescueService.retryRescuedDatabase(marker)
                }
                Button("Seguir con base vacía", role: .destructive) {
                    rescueService.continueWithEmptyDatabase()
                }
            } message: { marker in
                Text(marker.displayMessage)
            }
    }
}
#endif

/// Avisa una sola vez de que el arranque apartó una base de datos que no pudo abrir.
///
/// Existe porque la app se abre vacía cuando eso pasa y, sin este aviso, la pérdida es
/// indistinguible de un borrado real: los datos siguen en disco pero nadie lo dice.
private struct QuarantinedDataNotice: ViewModifier {
    @ObservedObject var backupService: AppleBackupService
    @ObservedObject var rescueService: AppleDatabaseRescueService
    @AppStorage(AppleDatabaseRescueService.quarantineAcknowledgedUntilKey) private var acknowledgedUntil: Double = 0

    private var pending: AppleQuarantinedDatabase? {
        // Mientras sigue abierta la alerta de rescate, este aviso solo la duplicaría.
        guard rescueService.pendingRescue == nil else { return nil }
        return backupService.quarantinedDatabases.first {
            $0.looksRecoverable && $0.quarantinedAt.timeIntervalSince1970 > acknowledgedUntil
        }
    }

    func body(content: Content) -> some View {
        content.alert(
            "Se encontraron datos apartados",
            isPresented: .constant(pending != nil),
            presenting: pending
        ) { item in
            Button("Entendido") {
                AppleDatabaseRescueService.acknowledgeAllQuarantined(backupService.quarantinedDatabases)
            }
#if os(macOS)
            Button("Mostrar en Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
                AppleDatabaseRescueService.acknowledgeAllQuarantined(backupService.quarantinedDatabases)
            }
#endif
        } message: { item in
            Text(quarantineMessage(for: item))
        }
    }

    private func quarantineMessage(for item: AppleQuarantinedDatabase) -> String {
        let counts = item.summary.map {
            "\($0.classCount) clases y \($0.studentCount) alumnos"
        } ?? "contenido no legible"
        let date = item.quarantinedAt.formatted(date: .abbreviated, time: .shortened)
        return """
        El \(date) la aplicación no pudo abrir su base de datos y arrancó con una vacía. \
        La anterior no se ha borrado: contiene \(counts) y ocupa \(item.sizeText).

        Está en:
        \(item.url.path)

        Puedes recuperarla desde Ajustes › Copias de seguridad, o pedir ayuda antes de \
        seguir trabajando para no sobrescribirla.
        """
    }
}

private extension View {
    func quarantinedDataNotice(backupService: AppleBackupService, rescueService: AppleDatabaseRescueService) -> some View {
        modifier(QuarantinedDataNotice(backupService: backupService, rescueService: rescueService))
    }
}

struct RestartRequiredOverlay: View {
    var body: some View {
        VStack(spacing: 16) {
            #if os(macOS)
            ProgressView()
                .controlSize(.large)
            Text("Reiniciando MiGestor…")
                .font(.title3.weight(.semibold))
            Text("Los datos se han modificado en el dispositivo. La aplicación se reiniciará automáticamente en unos segundos.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            #else
            Image(systemName: "arrow.clockwise.circle.fill")
                .font(.system(size: 44, weight: .semibold))
                .foregroundStyle(.secondary)
            Text("Reinicia la aplicación")
                .font(.title3.weight(.semibold))
            Text("Los datos se han modificado en el dispositivo. Cierra y vuelve a abrir MiGestor para continuar con normalidad.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            #endif
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial)
        .ignoresSafeArea()
    }
}
