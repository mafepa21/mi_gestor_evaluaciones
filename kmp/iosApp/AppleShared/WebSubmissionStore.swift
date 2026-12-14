import Foundation
import Security
import MiGestorKit

/// Almacén de la clave privada de cada formulario, y adaptador entre la tabla de
/// correspondencias de la base de datos y el `WebSubmissionImportService`.
///
/// Dos piezas, con una razón cada una:
///
///  - **`WebSubmissionKeychain`**: la clave privada X25519 vive en el llavero del
///    sistema, no en la base de datos. Si alguien copia o restaura el fichero de
///    la base de datos en otro dispositivo, las entregas pendientes siguen sin
///    poder abrirse. La base solo guarda una referencia (`private_key_ref`).
///  - **`WebSubmissionSnapshot`**: todo lo que hace falta para examinar un lote,
///    cargado de una vez. La alternativa era un resolutor asíncrono, pero eso
///    obligaría a que `examine` fuese `async` y a una consulta por entrega. Los
///    datos son pocos (un alias y un ítem por alumno y por pregunta), así que se
///    cargan en bloque y se resuelven en memoria.

// MARK: - Llavero

enum WebSubmissionKeychain {
    /// Prefijo de la referencia que se guarda en `web_form_instances.private_key_ref`.
    static let refPrefix = "llavero://entregas-web/"
    private static let service = "com.migestor.entregas-web"

    static func reference(for formInstanceId: String) -> String {
        refPrefix + formInstanceId
    }

    private static func account(from reference: String) -> String? {
        guard reference.hasPrefix(refPrefix) else { return nil }
        return String(reference.dropFirst(refPrefix.count))
    }

    /// Guarda la clave privada de 32 bytes. Sobrescribe si ya había una.
    @discardableResult
    static func save(privateKey: Data, reference: String) -> Bool {
        guard let cuenta = account(from: reference), privateKey.count == 32 else { return false }
        return AppSecretVault.shared.saveData(privateKey, service: service, account: cuenta)
    }

    static func load(reference: String) -> Data? {
        guard let cuenta = account(from: reference),
              let datos = AppSecretVault.shared.loadData(service: service, account: cuenta),
              datos.count == 32 else { return nil }
        return datos
    }

    @discardableResult
    static func delete(reference: String) -> Bool {
        guard let cuenta = account(from: reference) else { return false }
        return AppSecretVault.shared.delete(service: service, account: cuenta)
    }
}

// MARK: - Snapshot

/// Resumen de entrega importada de un alumno concreto.
struct WebStudentSubmissionRecord: Hashable {
    let studentId: Int64
    let clientSubmittedAtEpochMs: Int64
    let importedAtEpochMs: Int64
    let submissionCount: Int

    var effectiveSubmittedAtEpochMs: Int64 {
        clientSubmittedAtEpochMs > 0 ? clientSubmittedAtEpochMs : importedAtEpochMs
    }
}

/// Todo lo que hace falta para examinar un lote de entregas de un formulario.
struct WebSubmissionSnapshot {
    let formInstanceId: String
    let classId: Int64
    let columnId: String
    let privateKeyRef: String
    let revoked: Bool
    let expiresAtEpochMs: Int64
    let title: String

    /// alias -> alumno.
    let studentIdByAlias: [String: Int64]
    /// `webItemId` -> `notebook_instrument_items.id`.
    let itemIdByWebItemId: [String: String]
    /// Nombre para mostrar en la previsualización.
    let studentNames: [Int64: String]
    /// Entregas ya vistas: `submissionId` -> momento de importación.
    let importedAtBySubmissionId: [String: Int64]
    /// Última entrega importada por alumno (`studentId` -> registro).
    let submissionsByStudentId: [Int64: WebStudentSubmissionRecord]
    /// Alumnado del grupo, para asignar a mano.
    let roster: [WebRosterEntry]
    /// Modo del formulario: "self" o "peer"
    let mode: String
    /// (evaluatorAlias, targetAlias) -> targetStudentId para coevaluación
    let peerTargetStudentIdByEvaluatorTarget: [String: Int64]

    init(
        formInstanceId: String,
        classId: Int64,
        columnId: String,
        privateKeyRef: String,
        revoked: Bool,
        expiresAtEpochMs: Int64,
        title: String,
        studentIdByAlias: [String: Int64],
        itemIdByWebItemId: [String: String],
        studentNames: [Int64: String],
        importedAtBySubmissionId: [String: Int64],
        roster: [WebRosterEntry],
        mode: String = "self",
        peerTargetStudentIdByEvaluatorTarget: [String: Int64] = [:],
        submissionsByStudentId: [Int64: WebStudentSubmissionRecord] = [:]
    ) {
        self.formInstanceId = formInstanceId
        self.classId = classId
        self.columnId = columnId
        self.privateKeyRef = privateKeyRef
        self.revoked = revoked
        self.expiresAtEpochMs = expiresAtEpochMs
        self.title = title
        self.studentIdByAlias = studentIdByAlias
        self.itemIdByWebItemId = itemIdByWebItemId
        self.studentNames = studentNames
        self.importedAtBySubmissionId = importedAtBySubmissionId
        self.submissionsByStudentId = submissionsByStudentId
        self.roster = roster
        self.mode = mode
        self.peerTargetStudentIdByEvaluatorTarget = peerTargetStudentIdByEvaluatorTarget
    }
}

/// Resolutor síncrono sobre un snapshot ya cargado.
struct WebSubmissionSnapshotResolver: WebSubmissionContextResolver {
    let snapshotsByFormInstanceId: [String: WebSubmissionSnapshot]

    init(snapshot: WebSubmissionSnapshot) {
        self.snapshotsByFormInstanceId = [snapshot.formInstanceId: snapshot]
    }

    init(snapshots: [String: WebSubmissionSnapshot]) {
        self.snapshotsByFormInstanceId = snapshots
    }

    private func snapshot(for formInstanceId: String) -> WebSubmissionSnapshot? {
        snapshotsByFormInstanceId[formInstanceId]
    }

    func formInstance(formInstanceId: String) -> WebFormInstanceContext? {
        guard let snapshot = snapshot(for: formInstanceId) else { return nil }
        return WebFormInstanceContext(
            formInstanceId: snapshot.formInstanceId,
            classId: snapshot.classId,
            columnId: snapshot.columnId,
            privateKeyRef: snapshot.privateKeyRef,
            revoked: snapshot.revoked,
            expiresAtEpochMs: snapshot.expiresAtEpochMs,
            mode: snapshot.mode
        )
    }

    func studentId(formInstanceId: String, alias: String) -> Int64? {
        snapshot(for: formInstanceId)?.studentIdByAlias[alias]
    }

    func peerTargetStudentId(formInstanceId: String, evaluatorAlias: String, targetAlias: String) -> Int64? {
        let clave = "\(evaluatorAlias)|\(targetAlias)"
        return snapshot(for: formInstanceId)?.peerTargetStudentIdByEvaluatorTarget[clave]
    }

    func studentName(studentId: Int64) -> String? {
        snapshotsByFormInstanceId.values
            .compactMap { $0.studentNames[studentId] }
            .first
    }

    func itemId(formInstanceId: String, webItemId: String) -> String? {
        snapshot(for: formInstanceId)?.itemIdByWebItemId[webItemId]
    }

    func alreadyImportedAtEpochMs(submissionId: String) -> Int64? {
        snapshotsByFormInstanceId.values
            .compactMap { $0.importedAtBySubmissionId[submissionId] }
            .first
    }

    func recipientPrivateKey(privateKeyRef: String) -> Data? {
        WebSubmissionKeychain.load(reference: privateKeyRef)
    }
}

// MARK: - Publicación

/// Una columna del Cuaderno con instrumento, candidata a publicarse.
struct WebPublishableInstrument: Identifiable, Hashable {
    var id: String { columnId }
    let columnId: String
    let columnTitle: String
    let templateTitle: String
    let itemCount: Int
    /// Ya tiene un formulario vivo. Publicar otro reparte códigos nuevos y deja
    /// los enlaces antiguos sin resolver, así que conviene avisar.
    let alreadyPublished: Bool
    /// Por qué NO se puede publicar, si es que no se puede. Se calcula al listar
    /// para poder avisar en la lista: descubrirlo al pulsar Publicar, después de
    /// haber elegido fecha y dirección, es la peor forma de enterarse.
    let blockingIssue: String?
    /// Paradas que tendría como pasaporte («Parada 1 · 3 preguntas»). Se calculan
    /// con los títulos de los apartados: ver `WebPassportSections`.
    var passportStops: [String] = []
    /// Apartados de escala 1-4, los únicos que admiten rúbrica visual.
    var scaleItems: [WebPublishableScaleItem] = []
    /// La columna entra en la media. Una coevaluación solo informativa no debería.
    var countsTowardAverage: Bool = true

    var canPublish: Bool { blockingIssue == nil }
}

struct WebPublishableScaleItem: Identifiable, Hashable {
    let id: String
    let title: String
}

struct WebPublishedLink: Identifiable, Hashable {
    var id: Int64 { studentId }
    let studentId: Int64
    let studentName: String
    let url: String
}

struct WebPublishResult {
    let formInstanceId: String
    let title: String
    let manifestPath: String
    let linksPath: String
    let folderPath: String
    let links: [WebPublishedLink]
    let linksText: String
    /// Los enlaces llevan el manifiesto dentro (`&m=…`): no hay que subir el fichero.
    var isSelfContained: Bool = false
}

enum WebSubmissionTaskStatus: String, CaseIterable, Hashable {
    case active
    case expired
    case revoked

    var label: String {
        switch self {
        case .active: return "Activa"
        case .expired: return "Caducada"
        case .revoked: return "Revocada"
        }
    }
}

/// Metadatos que la bandeja necesita para agrupar formularios publicados.
/// El mapa privado y las claves siguen viviendo en `WebSubmissionSnapshot`.
struct WebSubmissionTaskInfo: Identifiable, Hashable {
    var id: String { formInstanceId }
    let formInstanceId: String
    let classId: Int64
    let groupName: String
    let title: String
    let columnTitle: String
    let status: WebSubmissionTaskStatus
    let isArchived: Bool
    let expiresAtEpochMs: Int64
    let importedCount: Int
    let lastImportedAtEpochMs: Int64?
    let mode: String
    /// La columna ya no tiene el instrumento con el que se publicó (se borró o se
    /// volvió a importar): lo que llegue no tiene dónde guardarse hasta republicar.
    let instrumentOutdated: Bool
    /// Total de alumnado con enlace en la tarea y cuántos han entregado al menos una vez.
    let totalStudents: Int
    let submittedStudentCount: Int

    init(
        formInstanceId: String,
        classId: Int64,
        groupName: String,
        title: String,
        columnTitle: String,
        status: WebSubmissionTaskStatus,
        isArchived: Bool,
        expiresAtEpochMs: Int64,
        importedCount: Int,
        lastImportedAtEpochMs: Int64?,
        mode: String = "self",
        instrumentOutdated: Bool = false,
        totalStudents: Int = 0,
        submittedStudentCount: Int = 0
    ) {
        self.instrumentOutdated = instrumentOutdated
        self.totalStudents = totalStudents
        self.submittedStudentCount = submittedStudentCount
        self.formInstanceId = formInstanceId
        self.classId = classId
        self.groupName = groupName
        self.title = title
        self.columnTitle = columnTitle
        self.status = status
        self.isArchived = isArchived
        self.expiresAtEpochMs = expiresAtEpochMs
        self.importedCount = importedCount
        self.lastImportedAtEpochMs = lastImportedAtEpochMs
        self.mode = mode
    }

    var isPeerEvaluation: Bool { mode == "peer" }
    var isPassport: Bool { mode == "passport" }

    static let outdatedInstrumentMessage = "La columna de esta tarea ya no tiene el instrumento con el que se publicó. Vuelve a publicar la tarea y manda los enlaces nuevos."

    /// ¿Sigue la columna teniendo los apartados con los que se publicó? `nil` =
    /// la columna no tiene instrumento. Si falta alguno, lo recibido no tiene
    /// dónde guardarse (`saveResponses` lo ignoraría sin avisar).
    static func instrumentStillMatches(publishedItemIds: [String], currentItemIds: Set<String>?) -> Bool {
        guard let currentItemIds, !currentItemIds.isEmpty else { return false }
        return publishedItemIds.allSatisfy(currentItemIds.contains)
    }

    var statusLabel: String { status.label }
    var displayTitle: String {
        "\(groupName) · \(title)"
    }

    var managementLabel: String {
        isArchived ? "Archivada" : status.label
    }
}

/// Enlace privado de un alumno dentro de una tarea web.
///
/// El enlace no se guarda en la base de datos pública ni se sincroniza: se
/// reconstruye desde la hoja privada que se escribió al publicar el formulario
/// y se cruza con el correo actual de la ficha del alumno.
struct WebPublishedStudentLink: Identifiable, Hashable {
    let studentId: Int64
    let studentName: String
    let email: String?
    let url: URL

    var id: Int64 { studentId }

    var hasEmail: Bool {
        guard let email else { return false }
        return !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// Lee la hoja privada de enlaces creada al publicar una tarea.
///
/// La hoja de texto mantiene el formato cómodo para el docente. El alias del
/// fragmento (`a=`) permite recuperar el `studentId` sin confiar en el nombre
/// visible, que puede repetirse en un grupo.
enum WebSubmissionPrivateLinksStore {
    static func folderURL(for formInstanceId: String) -> URL? {
        guard let documents = FileManager.default.urls(
            for: .documentDirectory,
            in: .userDomainMask
        ).first else { return nil }
        return documents
            .appendingPathComponent("EntregasWeb", isDirectory: true)
            .appendingPathComponent(formInstanceId, isDirectory: true)
    }

    static func readLinks(
        formInstanceId: String,
        snapshot: WebSubmissionSnapshot,
        students: [Student]
    ) -> [WebPublishedStudentLink] {
        guard let folder = folderURL(for: formInstanceId),
              let text = try? String(
                  contentsOf: folder.appendingPathComponent("enlaces-alumnado.txt"),
                  encoding: .utf8
              ) else { return [] }

        let studentsById = Dictionary(
            students.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var result: [WebPublishedStudentLink] = []
        var seenStudentIds = Set<Int64>()

        for line in text.split(whereSeparator: \.isNewline) {
            guard let urlStart = line.range(of: "http://") ?? line.range(of: "https://") else {
                continue
            }
            let urlText = String(line[urlStart.lowerBound...]).trimmingCharacters(in: .whitespaces)
            guard let url = URL(string: urlText),
                  let fragment = url.fragment else { continue }

            let fragmentValues = Dictionary(
                fragment.split(separator: "&").compactMap { field -> (String, String)? in
                    let parts = field.split(separator: "=", maxSplits: 1).map(String.init)
                    guard parts.count == 2 else { return nil }
                    return (parts[0], parts[1])
                },
                uniquingKeysWith: { first, _ in first }
            )
            guard fragmentValues["f"] == formInstanceId,
                  let alias = fragmentValues["a"],
                  let studentId = snapshot.studentIdByAlias[alias],
                  seenStudentIds.insert(studentId).inserted else { continue }

            let student = studentsById[studentId]
            result.append(
                WebPublishedStudentLink(
                    studentId: studentId,
                    studentName: snapshot.studentNames[studentId]
                        ?? student.map { "\($0.firstName) \($0.lastName)" }
                        ?? "Alumno \(studentId)",
                    email: student?.email,
                    url: url
                )
            )
        }

        return result.sorted {
            $0.studentName.localizedCaseInsensitiveCompare($1.studentName) == .orderedAscending
        }
    }

    /// Extrae la clave de depósito (`b=`) de la hoja privada de enlaces para poder
    /// volver a registrar el mismo formulario en el buzón al ampliar su plazo sin
    /// invalidar los enlaces ya repartidos al alumnado.
    static func readDepositToken(
        formInstanceId: String,
        baseFolder: URL? = nil
    ) -> String? {
        let folder: URL?
        if let baseFolder {
            folder = baseFolder.appendingPathComponent(formInstanceId, isDirectory: true)
        } else {
            folder = folderURL(for: formInstanceId)
        }
        guard let folder,
              let text = try? String(
                  contentsOf: folder.appendingPathComponent("enlaces-alumnado.txt"),
                  encoding: .utf8
              ) else { return nil }
        return extractDepositToken(from: text, formInstanceId: formInstanceId)
    }

    static func extractDepositToken(from linksText: String, formInstanceId: String) -> String? {
        for line in linksText.split(whereSeparator: \.isNewline) {
            guard let urlStart = line.range(of: "http://") ?? line.range(of: "https://") else {
                continue
            }
            let urlText = String(line[urlStart.lowerBound...]).trimmingCharacters(in: .whitespaces)
            guard let url = URL(string: urlText),
                  let fragment = url.fragment else { continue }
            var foundForm: String?
            var foundToken: String?
            for field in fragment.split(separator: "&") {
                let parts = field.split(separator: "=", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { continue }
                if parts[0] == "f" { foundForm = parts[1] }
                if parts[0] == "b" { foundToken = parts[1] }
            }
            if foundForm == formInstanceId, let token = foundToken, !token.isEmpty {
                return token
            }
        }
        return nil
    }
}

#if DEBUG
/// Lo que devuelve el banco de pruebas al montar un formulario a mano.
/// Se borra cuando exista la publicación de formularios de verdad.
struct WebSubmissionTestFormResult {
    let classId: Int64
    let columnId: String
    let studentName: String
}
#endif

// MARK: - Resultado de importar

struct WebSubmissionImportOutcome {
    var imported: Int = 0
    var failures: [(studentName: String, reason: String)] = []

    var isFullySuccessful: Bool { failures.isEmpty }

    /// Resumen en una línea para enseñar al docente al terminar.
    var summary: String {
        if failures.isEmpty {
            return imported == 1
                ? "Se ha importado 1 entrega."
                : "Se han importado \(imported) entregas."
        }
        if imported == 0 {
            return "No se ha podido importar ninguna entrega."
        }
        return "Se han importado \(imported) entregas y \(failures.count) han fallado."
    }
}
