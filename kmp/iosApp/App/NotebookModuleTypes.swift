import SwiftUI
import MiGestorKit

enum NotebookAttendanceStatus {
    static let present = "PRESENTE"
    static let absent = "AUSENTE"
    static let late = "TARDE"
    static let justified = "JUSTIFICADO"
    static let noMaterial = "SIN_MATERIAL"
    static let exempt = "EXENTO"

    static func canonical(_ value: String) -> String {
        switch value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
        case present, "PRESENT", "PRES":
            return present
        case absent, "ABSENT", "AUS":
            return absent
        case late, "RETRASO", "LATE":
            return late
        case justified, "JUSTIFICADA", "JUSTIFIED":
            return justified
        case noMaterial:
            return noMaterial
        case exempt:
            return exempt
        default:
            return ""
        }
    }
}

struct NotebookInspectorSelection: Identifiable, Hashable {
    static let averageColumnId = "__notebook_average__"

    let studentId: Int64
    let columnId: String

    var id: String { "\(studentId)|\(columnId)" }
    var isAverage: Bool { columnId == Self.averageColumnId }
}

final class NotebookMacInspectorState: ObservableObject {
    @Published var selection: NotebookInspectorSelection?
    @Published var noteDraft = ""
    @Published var iconDraft = ""
    @Published var attachmentUris: [String] = []
    @Published var isPresented = false

    func resetDrafts() {
        noteDraft = ""
        iconDraft = ""
        attachmentUris = []
    }
}

enum NotebookMacPresentation: Equatable {
    case full
    case content
    case inspector
}

struct NotebookTableRow: Identifiable {
    let student: Student
    let row: NotebookRow
    let groupName: String
    var isFirstInGroup: Bool = false
    var groupMemberCount: Int = 0
    private let lookupBox = NotebookRowLookupBox()

    var id: Int64 { student.id }

    /// Índices por columna de `row`, construidos una vez por fila y compartidos
    /// entre copias del struct. `row` es inmutable, así que nunca quedan obsoletos.
    var lookup: NotebookRowLookup { lookupBox.lookup(for: row) }
}

struct NotebookRowLookup {
    let cellsByColumnId: [String: PersistedNotebookCell]
    let gradesByColumnId: [String: Grade]
    let gradesByEvaluationId: [Int64: Grade]
    let cellsByEvaluationId: [Int64: NotebookCell]

    /// Conserva la primera coincidencia de cada clave, igual que `first(where:)`.
    init(row: NotebookRow) {
        var cellsByColumnId: [String: PersistedNotebookCell] = [:]
        cellsByColumnId.reserveCapacity(row.persistedCells.count)
        for cell in row.persistedCells where cellsByColumnId[cell.columnId] == nil {
            cellsByColumnId[cell.columnId] = cell
        }

        var gradesByColumnId: [String: Grade] = [:]
        var gradesByEvaluationId: [Int64: Grade] = [:]
        gradesByColumnId.reserveCapacity(row.persistedGrades.count)
        for grade in row.persistedGrades {
            if gradesByColumnId[grade.columnId] == nil {
                gradesByColumnId[grade.columnId] = grade
            }
            if let evaluationId = grade.evaluationId?.int64Value,
               gradesByEvaluationId[evaluationId] == nil {
                gradesByEvaluationId[evaluationId] = grade
            }
        }

        var cellsByEvaluationId: [Int64: NotebookCell] = [:]
        cellsByEvaluationId.reserveCapacity(row.cells.count)
        for cell in row.cells where cellsByEvaluationId[cell.evaluationId] == nil {
            cellsByEvaluationId[cell.evaluationId] = cell
        }

        self.cellsByColumnId = cellsByColumnId
        self.gradesByColumnId = gradesByColumnId
        self.gradesByEvaluationId = gradesByEvaluationId
        self.cellsByEvaluationId = cellsByEvaluationId
    }
}

private final class NotebookRowLookupBox {
    private var cached: NotebookRowLookup?

    func lookup(for row: NotebookRow) -> NotebookRowLookup {
        if let cached { return cached }
        let built = NotebookRowLookup(row: row)
        cached = built
        return built
    }
}

enum NotebookDeletionKind {
    case column
    case category
    case columns
}

struct NotebookDeletionImpactDraft: Identifiable {
    let id = UUID()
    let kind: NotebookDeletionKind
    let targetId: String
    let targetName: String
    let affectedColumns: [NotebookColumnDefinition]
    let affectedGradeCount: Int
    let affectedFormulaColumnCount: Int
    let affectedAverageColumnCount: Int
    let hasLockedColumns: Bool

    var affectedColumnCount: Int { affectedColumns.count }
    var requiresStrongConfirmation: Bool { affectedGradeCount > 0 }
}

enum NotebookFixedColumn: String, Identifiable, CaseIterable {
    case photo
    case name
    case group
    case followUp
    case attendance
    case average

    var id: String { rawValue }

    var title: String {
        switch self {
        case .photo: return "Foto"
        case .name: return "Nombre"
        case .group: return "Grupo"
        case .followUp: return "Seguimiento"
        case .attendance: return "Asistencia"
        case .average: return "Media"
        }
    }

    var subtitle: String {
        switch self {
        case .photo: return "Alumno"
        case .name: return "Alumno"
        case .group: return "Contexto"
        case .followUp: return "Estado"
        case .attendance: return "Resumen"
        case .average: return "Promedio"
        }
    }

    var width: CGFloat {
        switch self {
        case .photo: return 82
        case .name: return 180
        case .group: return 110
        case .followUp: return 120
        case .attendance: return 120
        case .average: return 110
        }
    }
}

enum NotebookDisplaySegment: Identifiable {
    case fixed(NotebookFixedColumn)
    case column(NotebookColumnDefinition)
    case collapsedCategory(NotebookColumnCategory, [NotebookColumnDefinition])

    var id: String {
        switch self {
        case .fixed(let fixed):
            return "fixed_\(fixed.rawValue)"
        case .column(let column):
            return "column_\(column.id)"
        case .collapsedCategory(let category, _):
            return "collapsed_\(category.id)"
        }
    }

    var title: String {
        switch self {
        case .fixed(let fixed):
            return fixed.title
        case .column(let column):
            return column.title
        case .collapsedCategory(let category, _):
            return category.name
        }
    }
}

enum NotebookViewPreset: String, CaseIterable, Identifiable {
    case all
    case evaluation
    case followUp
    case attendance
    case extras
    case physicalEducation

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "Vista completa"
        case .evaluation: return "Vista evaluación"
        case .followUp: return "Vista seguimiento"
        case .attendance: return "Vista asistencia"
        case .extras: return "Vista extras"
        case .physicalEducation: return "Vista EF"
        }
    }
}

enum NotebookSurfaceMode: String, CaseIterable, Identifiable {
    case grid
    case seatingPlan

    var id: String { rawValue }

    var title: String {
        switch self {
        case .grid: return "Rejilla"
        case .seatingPlan: return "Plano"
        }
    }

    var systemImage: String {
        switch self {
        case .grid: return "tablecells"
        case .seatingPlan: return "square.grid.3x3.square"
        }
    }
}

enum NotebookMenuCopy {
    static let allStudents = "Grupo completo"
    static let clearSituationFilter = "Sin filtrar"
}

struct NotebookSeatPosition: Codable {
    var x: Double
    var y: Double
}

struct NotebookAddColumnContext: Identifiable {
    let categoryId: String?
    let startsCreatingCategory: Bool

    var id: String {
        "\(categoryId ?? "none")|\(startsCreatingCategory)"
    }
}

enum NotebookToastStyle: Equatable {
    case success
    case warning
    case info
    case neutral

    var tint: Color {
        switch self {
        case .success: return NotebookStyle.successTint
        case .warning: return NotebookStyle.warningTint
        case .info: return Color.accentColor
        case .neutral: return Color.secondary
        }
    }
}

struct NotebookToast: Identifiable {
    let id = UUID()
    let message: String
    let style: NotebookToastStyle
}

enum NotebookHeaderLaneItem: Identifiable {
    case spacer(id: String, width: CGFloat)
    case folder(NotebookColumnCategory, [NotebookColumnDefinition], CGFloat)

    var id: String {
        switch self {
        case .spacer(let id, _): return id
        case .folder(let category, _, _): return "folder_\(category.id)"
        }
    }
}

enum NotebookAIFlowMode {
    case createColumn
    case selection
}

enum NotebookAIColumnScope: String, CaseIterable, Identifiable {
    case visibleColumns
    case evaluableColumns
    case allManagedColumns

    var id: String { rawValue }

    var title: String {
        switch self {
        case .visibleColumns: return "Columnas visibles"
        case .evaluableColumns: return "Solo evaluables"
        case .allManagedColumns: return "Todas las gestionadas"
        }
    }
}

struct NotebookAISheetRequest: Identifiable {
    let mode: NotebookAIFlowMode
    let studentIds: [Int64]
    let targetColumnId: String?

    var id: String {
        let modeLabel = mode == .createColumn ? "create" : "selection"
        return "\(modeLabel)|\(studentIds.map(String.init).joined(separator: ","))|\(targetColumnId ?? "none")"
    }
}

struct NotebookSummarySheetRequest: Identifiable {
    let targetColumnId: String?

    var id: String { targetColumnId ?? "summary" }
}

struct NotebookColumnStatisticsRequest: Identifiable {
    let column: NotebookColumnDefinition

    var id: String { column.id }
}

struct NotebookCellStampRequest: Identifiable {
    let studentId: Int64
    let studentName: String
    let column: NotebookColumnDefinition
    let currentIcon: String?
    let currentNote: String?
    let currentValueText: String?

    var id: String { "\(studentId)|\(column.id)" }
}

struct StudentProfile360Request: Identifiable {
    let studentId: Int64
    let studentName: String
    let classId: Int64?

    var id: String { "\(studentId)|\(classId ?? 0)" }
}

enum NotebookNavigationDirection: String, CaseIterable, Identifiable {
    case up
    case down
    case left
    case right

    var id: String { rawValue }

    var title: String {
        switch self {
        case .up: return "Arriba"
        case .down: return "Abajo"
        case .left: return "Izquierda"
        case .right: return "Derecha"
        }
    }

    var systemImage: String {
        switch self {
        case .up: return "arrow.up"
        case .down: return "arrow.down"
        case .left: return "arrow.left"
        case .right: return "arrow.right"
        }
    }
}

struct NotebookFormulaEditRequest: Identifiable {
    let columnId: String

    var id: String { columnId }
}

struct NotebookFormulaCellDisplay {
    let text: String
    let isError: Bool
}

struct NotebookCellRange: Equatable {
    let columnId: String
    let anchorStudentId: Int64
    let endStudentId: Int64
}

/// Estado vigente de filas y segmentos navegables. Es una referencia para que los closures de las
/// celdas (que SwiftUI puede reutilizar sin reconstruir) lean siempre el estado actual.
final class NotebookGridNavigationContext {
    private(set) var rows: [NotebookTableRow] = []
    private(set) var segments: [NotebookDisplaySegment] = []
    /// Tinte por categoría precalculado una vez por render (evita `first(where:)` por celda).
    private(set) var categoryTintById: [String: Color] = [:]
    /// Límites del rango seleccionado precalculados una vez por render (evita 3x firstIndex en cada celda).
    private(set) var selectedRangeBounds: (columnId: String, lower: Int, upper: Int)?
    /// Pruebas físicas: columna de nota visible -> pareja marca/nota (una vez por render).
    private(set) var physicalPairsByScoreId: [String: NotebookPhysicalColumnPair] = [:]
    /// Hoja Kotlin (inmutable) de la que salen `categoryTintById` y `physicalPairsByScoreId`.
    /// Si es la misma instancia (`===`) que en la pasada anterior, las tablas siguen valiendo.
    private var tablesSourceSheet: AnyObject?

    /// `rows` y `segments` se asignan siempre (son referencias, coste O(1)) y el rango
    /// seleccionado se recalcula en cada pasada. Las tablas por columna/categoría solo se
    /// reconstruyen cuando cambia la hoja de la que salen (columnas o categorías nuevas).
    func update(
        rows: [NotebookTableRow],
        segments: [NotebookDisplaySegment],
        tablesSource sheet: AnyObject,
        categoryTintById: () -> [String: Color],
        physicalPairsByScoreId: () -> [String: NotebookPhysicalColumnPair],
        selectedCellRange: NotebookCellRange? = nil
    ) {
        self.rows = rows
        self.segments = segments
        if tablesSourceSheet !== sheet {
            self.categoryTintById = categoryTintById()
            self.physicalPairsByScoreId = physicalPairsByScoreId()
            tablesSourceSheet = sheet
        }
        if let range = selectedCellRange,
           let start = rows.firstIndex(where: { $0.student.id == range.anchorStudentId }),
           let end = rows.firstIndex(where: { $0.student.id == range.endStudentId }) {
            self.selectedRangeBounds = (range.columnId, min(start, end), max(start, end))
        } else {
            self.selectedRangeBounds = nil
        }
    }

    func isInsideGradeRange(columnId: String, rowIndex: Int) -> Bool {
        guard let bounds = selectedRangeBounds, bounds.columnId == columnId else { return false }
        return rowIndex >= bounds.lower && rowIndex <= bounds.upper
    }
}

struct NotebookCellUndoChange {
    let studentId: Int64
    let column: NotebookColumnDefinition
    let previousValue: String
    let previousDisplayLabel: String?
    /// Respuestas previas de un instrumento estructurado. Si existe, deshacer restaura las
    /// respuestas (y Kotlin recalcula la nota) en vez de escribir `previousValue` como nota.
    var structuredSnapshot: StructuredInstrumentEvaluationModel? = nil
    /// Niveles previos de una celda de rúbrica (criterio → nivel). Si existe, deshacer
    /// vuelve a guardar esos niveles y su nota.
    var rubricSnapshot: [Int64: Int64]? = nil
    /// Tiempos medidos previos de una celda de rúbrica (criterio → segundos).
    var rubricMeasuredSnapshot: [Int64: Double]? = nil
}

/// Lo último copiado desde celdas de lista de cotejo. Solo vale mientras el portapapeles del
/// sistema siga teniendo el mismo texto: si el docente copia otra cosa, se ignora.
struct NotebookStructuredClipboard {
    let columnId: String
    let studentIds: [Int64]
    let text: String
}

struct NotebookCellUndoEntry {
    let changes: [NotebookCellUndoChange]
}
