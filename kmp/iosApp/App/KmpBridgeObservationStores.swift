import Combine
import Foundation
import SwiftUI
import MiGestorKit

extension ObservableObject where Self: AnyObject {
    /// Reenvía un @Published del bridge al store solo cuando el valor cambia de verdad
    /// (los tipos Kotlin comparan con `isEqual`/`equals`). Usa `weak self` para no crear ciclos de retención.
    @MainActor
    fileprivate func bridgeSink<Value>(
        _ publisher: Published<Value>.Publisher,
        _ keyPath: ReferenceWritableKeyPath<Self, Value>,
        into cancellables: inout Set<AnyCancellable>,
        isEqual: @escaping (Value, Value) -> Bool
    ) {
        publisher
            .removeDuplicates(by: isEqual)
            .sink { [weak self] value in self?[keyPath: keyPath] = value }
            .store(in: &cancellables)
    }

    @MainActor
    fileprivate func bridgeSink<Value: Equatable>(
        _ publisher: Published<Value>.Publisher,
        _ keyPath: ReferenceWritableKeyPath<Self, Value>,
        into cancellables: inout Set<AnyCancellable>
    ) {
        bridgeSink(publisher, keyPath, into: &cancellables, isEqual: ==)
    }
}

@MainActor
final class NotebookBridgeStore: ObservableObject {
    /// Vive aquí y no en la vista: al salir del Cuaderno y volver no se rehace
    /// lo ya preparado. Su caché se invalida por grupo, pestaña y columnas.
    let gridLayoutModel = NotebookGridLayoutModel()
    /// Situaciones de aprendizaje ya filtradas por grupo, para pintarlas al volver.
    var cachedClassSituations: [Int64: [LearningSituation]] = [:]
    // `NotebookModuleView` no observa este store entero: ver `NotebookStoreRenderWatch`.
    // Un `@Published` nuevo que deba repintar el Cuaderno hay que añadirlo allí.
    @Published private(set) var classes: [SchoolClass] = []
    @Published private(set) var notebookState: NotebookUiState = NotebookUiStateLoading()
    @Published private(set) var notebookStructureState = NotebookStructureState(
        classId: nil,
        tabs: [],
        columns: [],
        categories: [],
        workGroups: [],
        workGroupMembers: [],
        isLoading: true,
        errorMessage: nil
    )
    @Published private(set) var notebookRowsState = NotebookRowsState(
        classId: nil,
        rows: [],
        numericDrafts: [:],
        textDrafts: [:],
        checkDrafts: [:],
        isLoading: true,
        errorMessage: nil
    )
    @Published private(set) var notebookSelectionState = NotebookSelectionState(
        selectedColumnIds: [],
        isColumnSelectionMode: false,
        activeCell: nil,
        activeCellEditor: nil,
        isLoading: true,
        errorMessage: nil
    )
    @Published private(set) var notebookSaveState: NotebookViewModelSaveState = NotebookViewModelSaveState.saved
    @Published private(set) var notebookSplitSaveState = NotebookSaveState(
        state: NotebookViewModelSaveState.saved,
        isDirty: false,
        isSaving: false,
        isSaved: true
    )
    @Published private(set) var notebookInspectorState = NotebookInspectorState(
        rubricEvaluationTarget: nil,
        activeCellEditor: nil,
        activeCell: nil,
        isLoading: true,
        errorMessage: nil
    )
    @Published private(set) var notebookAverageState = NotebookAverageState(
        classId: nil,
        averagesByStudentId: [:],
        explanationsByStudentId: [:],
        isLoading: true,
        errorMessage: nil
    )
    @Published private(set) var rubricEvaluationState: RubricEvaluationUiState = RubricEvaluationUiState.companion.default()
    @Published private(set) var isNotebookRubricAutoAdvanceActive = false
    @Published private(set) var showingBulkRubricEvaluation = false
    @Published private(set) var syncPendingChanges = 0

    private weak var bridge: KmpBridge?
    private var cancellables = Set<AnyCancellable>()

    func bind(to bridge: KmpBridge) {
        guard self.bridge !== bridge else { return }
        self.bridge = bridge
        cancellables.removeAll()

        classes = bridge.classes
        notebookState = bridge.notebookState
        notebookStructureState = bridge.notebookStructureState
        notebookRowsState = bridge.notebookRowsState
        notebookSelectionState = bridge.notebookSelectionState
        notebookSaveState = bridge.notebookSaveState
        notebookSplitSaveState = bridge.notebookSplitSaveState
        notebookInspectorState = bridge.notebookInspectorState
        notebookAverageState = bridge.notebookAverageState
        rubricEvaluationState = bridge.rubricEvaluationState
        isNotebookRubricAutoAdvanceActive = bridge.isNotebookRubricAutoAdvanceActive
        showingBulkRubricEvaluation = bridge.showingBulkRubricEvaluation
        syncPendingChanges = bridge.syncPendingChanges

        bridgeSink(bridge.$classes, \.classes, into: &cancellables)
        bridgeSink(bridge.$notebookState, \.notebookState, into: &cancellables) {
            ($0 as AnyObject).isEqual($1 as AnyObject)
        }
        // Fin de la medida "Cuaderno: cambio de grupo" (empieza en `selectClass`).
        bridge.$notebookState
            .filter { $0 is NotebookUiStateData }
            // 400 ms. El estado del grupo nuevo se publica en cuanto llegan sus filas
            // (`publishNotebookDataWhenReady`), sin el debounce de 150 ms del bridge.
            .sink { _ in PerfLog.end("Cuaderno: cambio de grupo", thresholdMs: 400) }
            .store(in: &cancellables)
        bridgeSink(bridge.$notebookStructureState, \.notebookStructureState, into: &cancellables)
        bridgeSink(bridge.$notebookRowsState, \.notebookRowsState, into: &cancellables)
        bridgeSink(bridge.$notebookSelectionState, \.notebookSelectionState, into: &cancellables)
        bridgeSink(bridge.$notebookSaveState, \.notebookSaveState, into: &cancellables)
        bridgeSink(bridge.$notebookSplitSaveState, \.notebookSplitSaveState, into: &cancellables)
        bridgeSink(bridge.$notebookInspectorState, \.notebookInspectorState, into: &cancellables)
        bridgeSink(bridge.$notebookAverageState, \.notebookAverageState, into: &cancellables)
        bridgeSink(bridge.$rubricEvaluationState, \.rubricEvaluationState, into: &cancellables)
        bridgeSink(bridge.$isNotebookRubricAutoAdvanceActive, \.isNotebookRubricAutoAdvanceActive, into: &cancellables)
        bridgeSink(bridge.$showingBulkRubricEvaluation, \.showingBulkRubricEvaluation, into: &cancellables)
        bridgeSink(bridge.$syncPendingChanges, \.syncPendingChanges, into: &cancellables)
    }
}

/// Recalcula `NotebookModuleView` con los cambios de `NotebookBridgeStore` salvo
/// los de guardado (`notebookSaveState`, `notebookSplitSaveState`): esos los
/// pintan `NotebookToolbarSaveStatus` y `NotebookSaveStatusOverlay`, que observan
/// el store por su cuenta. Cada nota pasaba por «sin guardar → guardando →
/// guardado» y cada paso recalculaba la pantalla entera.
/// Lista cerrada: todo `@Published` nuevo de `NotebookBridgeStore` que deba
/// repintar el Cuaderno tiene que añadirse aquí.
@MainActor
final class NotebookStoreRenderWatch: ObservableObject {
    private var cancellable: AnyCancellable?

    init(store: NotebookBridgeStore) {
        // `$x` emite el valor actual al suscribirse: `dropFirst` para no publicar al crear.
        // Emite en `willSet`, igual que `objectWillChange`: misma vuelta que antes.
        func trigger<P: Publisher>(_ publisher: P) -> AnyPublisher<Void, Never> where P.Failure == Never {
            publisher.dropFirst().map { _ in () }.eraseToAnyPublisher()
        }
        // Solo escuchamos lo que `NotebookModuleView` lee realmente en su `body`.
        // Los estados divididos (`notebookRowsState`, `notebookAverageState`, etc.) y
        // `syncPendingChanges` no se leen en el grid; escucharlos causaba 3-5 repintados
        // completos por cada edición de celda. De `rubricEvaluationState` solo importa
        // si la pantalla de rúbrica está presentada o acaba de guardar (para auto-avance),
        // evitando repintar el Cuaderno oculto con cada toque de nivel en la rúbrica.
        let rubricPresentationOrSave: AnyPublisher<(Bool, Bool), Never> = store.$rubricEvaluationState
            .map { state -> (Bool, Bool) in
                let isPresented = state.isLoading || state.rubricDetail != nil || state.error != nil
                return (isPresented, state.isSaveSuccessful)
            }
            .removeDuplicates { lhs, rhs in
                lhs.0 == rhs.0 && lhs.1 == rhs.1
            }
            .eraseToAnyPublisher()
        cancellable = Publishers.MergeMany([
            trigger(store.$classes),
            trigger(store.$notebookState),
            trigger(rubricPresentationOrSave),
            trigger(store.$isNotebookRubricAutoAdvanceActive),
            trigger(store.$showingBulkRubricEvaluation)
        ])
        .sink { [weak self] in self?.objectWillChange.send() }
    }
}

@MainActor
final class DashboardBridgeStore: ObservableObject {
    @Published private(set) var classes: [SchoolClass] = []
    @Published private(set) var studentsInClass: [Student] = []
    @Published private(set) var dashboardSnapshot: DashboardSnapshot?
    @Published private(set) var syncStatusMessage = "Sync local inactivo"
    @Published private(set) var syncPendingChanges = 0
    @Published private(set) var syncLastRunAt: Date?
    @Published private(set) var pairedSyncHost: String?
    @Published private(set) var syncDivergence: SyncDivergenceReport?

    private weak var bridge: KmpBridge?
    private var cancellables = Set<AnyCancellable>()

    func bind(to bridge: KmpBridge) {
        guard self.bridge !== bridge else { return }
        self.bridge = bridge
        cancellables.removeAll()

        classes = bridge.classes
        studentsInClass = bridge.studentsInClass
        dashboardSnapshot = bridge.dashboardSnapshot
        syncStatusMessage = bridge.syncStatusMessage
        syncPendingChanges = bridge.syncPendingChanges
        syncLastRunAt = bridge.syncLastRunAt
        pairedSyncHost = bridge.pairedSyncHost
        syncDivergence = bridge.syncDivergence

        bridgeSink(bridge.$classes, \.classes, into: &cancellables)
        bridgeSink(bridge.$studentsInClass, \.studentsInClass, into: &cancellables)
        bridgeSink(bridge.$dashboardSnapshot, \.dashboardSnapshot, into: &cancellables)
        // Fin de la medida "arranque hasta Hoy visible": primer resumen con datos.
        bridge.$dashboardSnapshot
            .compactMap { $0 }
            .first()
            .sink { _ in PerfLog.markLaunchCompleted() }
            .store(in: &cancellables)
        bridgeSink(bridge.$syncStatusMessage, \.syncStatusMessage, into: &cancellables)
        bridgeSink(bridge.$syncPendingChanges, \.syncPendingChanges, into: &cancellables)
        bridgeSink(bridge.$syncLastRunAt, \.syncLastRunAt, into: &cancellables)
        bridgeSink(bridge.$pairedSyncHost, \.pairedSyncHost, into: &cancellables)
        bridgeSink(bridge.$syncDivergence, \.syncDivergence, into: &cancellables)
    }
}

@MainActor
final class StudentsBridgeStore: ObservableObject {
    @Published private(set) var classes: [SchoolClass] = []
    @Published private(set) var studentsInClass: [Student] = []
    @Published private(set) var allStudents: [Student] = []
    @Published private(set) var selectedStudentsClassId: Int64?
    @Published private(set) var studentImportPreview: AppleStudentImportPreview?
    @Published private(set) var isImportingStudents = false

    private weak var bridge: KmpBridge?
    private var cancellables = Set<AnyCancellable>()

    func bind(to bridge: KmpBridge) {
        guard self.bridge !== bridge else { return }
        self.bridge = bridge
        cancellables.removeAll()

        classes = bridge.classes
        studentsInClass = bridge.studentsInClass
        allStudents = bridge.allStudents
        selectedStudentsClassId = bridge.selectedStudentsClassId
        studentImportPreview = bridge.studentImportPreview
        isImportingStudents = bridge.isImportingStudents

        bridgeSink(bridge.$classes, \.classes, into: &cancellables)
        bridgeSink(bridge.$studentsInClass, \.studentsInClass, into: &cancellables)
        bridgeSink(bridge.$allStudents, \.allStudents, into: &cancellables)
        bridgeSink(bridge.$selectedStudentsClassId, \.selectedStudentsClassId, into: &cancellables)
        bridgeSink(bridge.$studentImportPreview, \.studentImportPreview, into: &cancellables) { _, _ in false }
        bridgeSink(bridge.$isImportingStudents, \.isImportingStudents, into: &cancellables)
    }
}

@MainActor
final class AttendanceBridgeStore: ObservableObject {
    @Published private(set) var classes: [SchoolClass] = []
    @Published private(set) var studentsInClass: [Student] = []
    @Published private(set) var allStudents: [Student] = []
    @Published private(set) var selectedStudentsClassId: Int64?

    private weak var bridge: KmpBridge?
    private var cancellables = Set<AnyCancellable>()

    func bind(to bridge: KmpBridge) {
        guard self.bridge !== bridge else { return }
        self.bridge = bridge
        cancellables.removeAll()

        classes = bridge.classes
        studentsInClass = bridge.studentsInClass
        allStudents = bridge.allStudents
        selectedStudentsClassId = bridge.selectedStudentsClassId

        bridgeSink(bridge.$classes, \.classes, into: &cancellables)
        bridgeSink(bridge.$studentsInClass, \.studentsInClass, into: &cancellables)
        bridgeSink(bridge.$allStudents, \.allStudents, into: &cancellables)
        bridgeSink(bridge.$selectedStudentsClassId, \.selectedStudentsClassId, into: &cancellables)
    }
}

/// Lo poco que leen las pantallas base (shell iOS/iPad/Mac y `ContentView`).
/// Las pantallas base ya no observan `KmpBridge` entero: con ~50 valores
/// publicados, cualquier cambio (una nota guardándose, la hora del último
/// sync cada 15-30 s) las obligaba a recalcularse enteras.
@MainActor
final class ShellBridgeStore: ObservableObject {
    @Published private(set) var classes: [SchoolClass] = []
    @Published private(set) var studentsInClass: [Student] = []
    @Published private(set) var allStudents: [Student] = []
    @Published private(set) var selectedStudentsClassId: Int64?
    @Published private(set) var syncPendingChanges = 0
    @Published private(set) var showingBulkRubricEvaluation = false
    @Published private(set) var isRubricEvaluationPresented = false

    private weak var bridge: KmpBridge?
    private var cancellables = Set<AnyCancellable>()

    func bind(to bridge: KmpBridge) {
        guard self.bridge !== bridge else { return }
        self.bridge = bridge
        cancellables.removeAll()

        classes = bridge.classes
        studentsInClass = bridge.studentsInClass
        allStudents = bridge.allStudents
        selectedStudentsClassId = bridge.selectedStudentsClassId
        syncPendingChanges = bridge.syncPendingChanges
        showingBulkRubricEvaluation = bridge.showingBulkRubricEvaluation
        isRubricEvaluationPresented = Self.isPresented(bridge.rubricEvaluationState)

        bridgeSink(bridge.$classes, \.classes, into: &cancellables)
        bridgeSink(bridge.$studentsInClass, \.studentsInClass, into: &cancellables)
        bridgeSink(bridge.$allStudents, \.allStudents, into: &cancellables)
        bridgeSink(bridge.$selectedStudentsClassId, \.selectedStudentsClassId, into: &cancellables)
        bridgeSink(bridge.$syncPendingChanges, \.syncPendingChanges, into: &cancellables)
        bridgeSink(bridge.$showingBulkRubricEvaluation, \.showingBulkRubricEvaluation, into: &cancellables)
        bridge.$rubricEvaluationState
            .map(Self.isPresented)
            .removeDuplicates()
            .sink { [weak self] value in self?.isRubricEvaluationPresented = value }
            .store(in: &cancellables)
    }

    private static func isPresented(_ state: RubricEvaluationUiState) -> Bool {
        state.isLoading || state.rubricDetail != nil || state.error != nil
    }
}

/// Contenedor de los stores por módulo. No publica nada a propósito: así la
/// pantalla base que lo posee no se redibuja cuando cambia uno de ellos; solo
/// lo hacen las vistas hijas que observan cada store.
@MainActor
final class WorkspaceBridgeStores: ObservableObject {
    let notebook = NotebookBridgeStore()
    let dashboard = DashboardBridgeStore()
    let students = StudentsBridgeStore()
    let attendance = AttendanceBridgeStore()
    /// El Planner vive aquí y no en su vista: al salir y volver conserva la semana
    /// cargada y solo se refresca por detrás (`refreshOnReappear`). Se enlaza al
    /// bridge en su primer `bind`, no en `bind(to:)`.
    let planner = PlannerWorkspaceViewModel()

    func bind(to bridge: KmpBridge) {
        notebook.bind(to: bridge)
        dashboard.bind(to: bridge)
        students.bind(to: bridge)
        attendance.bind(to: bridge)
    }
}

/// Referencia a `KmpBridge` sin suscribirse a sus cambios. Para vistas que
/// solo llaman a acciones del bridge; los datos que pintan llegan por un store.
private struct KmpBridgeReferenceKey: EnvironmentKey {
    static let defaultValue: KmpBridge? = nil
}

extension EnvironmentValues {
    var kmpBridgeReference: KmpBridge? {
        get { self[KmpBridgeReferenceKey.self] }
        set { self[KmpBridgeReferenceKey.self] = newValue }
    }
}

extension View {
    /// Pone el bridge en el entorno de las dos formas: como objeto observado (vistas
    /// que aún usan `@EnvironmentObject`) y como referencia sin suscripción
    /// (`kmpBridgeReference`). Las ventanas y hojas de Mac solo recibían la primera.
    func kmpBridgeEnvironment(_ bridge: KmpBridge) -> some View {
        environmentObject(bridge)
            .environment(\.kmpBridgeReference, bridge)
    }
}

/// Redibuja una vista solo cuando cambian los valores del bridge que ella lee.
/// Uso: `@StateObject private var bridgeWatch = KmpBridgeWatch()` y
/// `var bridge: KmpBridge { bridgeWatch.bridge(bridgeReference) { [.init($0.classes)] } }`.
/// Con `@EnvironmentObject` la vista se recalculaba con cualquier cambio del bridge
/// (una nota guardándose, el estado de SyncLAN cada pocos segundos).
@MainActor
final class KmpBridgeWatch: ObservableObject {
    /// Valor vigilado: cualquier `Equatable` (los tipos Kotlin comparan con `isEqual`).
    struct Value: Equatable {
        private let base: Any
        private let isEqualTo: (Any) -> Bool

        init<T: Equatable>(_ value: T) {
            base = value
            isEqualTo = { ($0 as? T) == value }
        }

        static func == (lhs: Value, rhs: Value) -> Bool {
            lhs.isEqualTo(rhs.base)
        }
    }

    private var cancellable: AnyCancellable?
    private var lastValues: [Value] = []

    /// Devuelve el bridge y, la primera vez, empieza a vigilar `select`.
    /// No publica nada al suscribirse: se puede llamar dentro de `body`.
    func bridge(_ bridge: KmpBridge?, watching select: @escaping (KmpBridge) -> [Value]) -> KmpBridge {
        guard let bridge else {
            preconditionFailure("Falta kmpBridgeReference en el entorno (usa kmpBridgeEnvironment)")
        }
        if cancellable == nil {
            lastValues = select(bridge)
            cancellable = bridge.objectWillChange
                // `objectWillChange` llega antes del cambio: se lee en la vuelta siguiente,
                // y varios cambios seguidos cuentan como uno.
                .debounce(for: .zero, scheduler: DispatchQueue.main)
                .sink { [weak self, weak bridge] _ in
                    guard let self, let bridge else { return }
                    let values = select(bridge)
                    guard values != self.lastValues else { return }
                    self.lastValues = values
                    self.objectWillChange.send()
                }
        }
        return bridge
    }
}

/// Lo último que enseñó cada pantalla que guarda sus datos en `@State`. Al cambiar
/// de pantalla, la vista se destruye (`.id(activeModule)`); al volver arranca con
/// esto y refresca por detrás, sin pantalla vacía ni ruedita. Va ligada a una
/// instancia de bridge (se vacía si cambia). Tras borrar o restaurar datos la app
/// pide reiniciar, así que no se llegan a ver datos borrados.
/// Supone una sola ventana por bridge: el store de Inclusión es compartido.
@MainActor
final class WorkspaceScreenMemory {
    static let shared = WorkspaceScreenMemory()

    private weak var owner: KmpBridge?
    private var values: [String: Any] = [:]
    private var inclusionStore: InclusionTrackerStore?

    private func adopt(_ bridge: KmpBridge) {
        guard owner !== bridge else { return }
        owner = bridge
        values = [:]
        inclusionStore = nil
    }

    func value<T>(_ key: String, bridge: KmpBridge) -> T? {
        adopt(bridge)
        return values[key] as? T
    }

    func store<T>(_ value: T, _ key: String, bridge: KmpBridge) {
        adopt(bridge)
        if values.count >= 64 && values[key] == nil {
            values.removeAll(keepingCapacity: true)
        }
        values[key] = value
    }

    /// El store de Inclusión ya conserva su tablero si el grupo no cambia.
    func inclusion(bridge: KmpBridge) -> InclusionTrackerStore {
        adopt(bridge)
        if let inclusionStore { return inclusionStore }
        let created = InclusionTrackerStore()
        inclusionStore = created
        return created
    }
}
