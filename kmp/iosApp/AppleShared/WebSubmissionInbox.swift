import Foundation
import CryptoKit
import Security

/// Buzón de entregas (`buzon/buzon.php` del repo `entregas-alumnado`).
///
/// La web deposita allí el sobre cifrado y la app lo recoge sola, sin pasar por el
/// correo. El buzón no puede leer nada: la clave privada sigue en el llavero.
///
/// Tres claves, todas creadas aquí:
///  - **cuenta**: una por instalación, en el llavero. Registra formularios nuevos.
///    En el servidor solo está su huella (`cuenta.hash`).
///  - **depósito**: una por formulario, va en el enlace del alumno (`b=`).
///  - **lectura**: una por formulario, en el llavero. Recoge y borra.
enum WebSubmissionInbox {
    /// Ruta del buzón en la misma web que los formularios.
    static let path = "/buzon/buzon.php"

    static func url(baseURL: String) -> String {
        (baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL) + path
    }

    /// 32 bytes aleatorios en base64url: 43 caracteres, lo que espera la web.
    static func randomToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64URLEncodedString
    }

    static func fingerprint(_ token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Claves en el llavero

    private static let service = "com.migestor.buzon"
    private static let accountKeyName = "cuenta"

    static func readTokenName(formInstanceId: String) -> String { "lectura-\(formInstanceId)" }

    static func saveToken(_ token: String, name: String) -> Bool {
        AppSecretVault.shared.saveString(token, service: service, account: name)
    }

    static func loadToken(name: String) -> String? {
        AppSecretVault.shared.loadString(service: service, account: name)
    }

    @discardableResult
    static func deleteToken(name: String) -> Bool {
        AppSecretVault.shared.delete(service: service, account: name)
    }

    static var accountKey: String? { loadToken(name: accountKeyName) }

    /// Restaura la clave de cuenta del buzón desde una copia cifrada `.migestorbackupx`.
    @discardableResult
    static func restoreAccountKey(_ token: String) -> Bool {
        guard !token.isEmpty else { return false }
        return saveToken(token, name: accountKeyName)
    }

    /// Crea la clave de cuenta si no existe y devuelve su huella para el servidor.
    static func ensureAccountKey() -> String? {
        if let existing = accountKey { return fingerprint(existing) }
        let token = randomToken()
        return saveToken(token, name: accountKeyName) ? fingerprint(token) : nil
    }

    // MARK: - Registro de un formulario

    /// Claves de un formulario nuevo con buzón. `nil` si este dispositivo no lo tiene activado.
    struct Registration {
        let url: String
        let accountKey: String
        let depositToken: String
        let readToken: String

        /// Registra el formulario en el buzón y guarda en el llavero la clave de lectura.
        /// Si falla, quien llama no debe publicar: los enlaces apuntarían a un buzón que
        /// no conoce el formulario.
        func register(formInstanceId: String, expiresAt: Date, aliases: [String], session: URLSession = .shared) async throws {
            try await WebSubmissionInboxClient(url: url, session: session).register(
                formInstanceId: formInstanceId,
                accountKey: accountKey,
                depositToken: depositToken,
                readToken: readToken,
                expiresAt: expiresAt,
                aliases: aliases
            )
            guard WebSubmissionInbox.saveToken(readToken, name: WebSubmissionInbox.readTokenName(formInstanceId: formInstanceId)) else {
                throw InboxError.keychain
            }
        }
    }

    static func prepareRegistration(baseURL: String) -> Registration? {
        accountKey.map {
            Registration(url: url(baseURL: baseURL), accountKey: $0, depositToken: randomToken(), readToken: randomToken())
        }
    }

    /// Clave de lectura de un formulario, si se publicó con buzón.
    static func readToken(formInstanceId: String) -> String? {
        loadToken(name: readTokenName(formInstanceId: formInstanceId))
    }

    /// Ventana en la que el servidor conserva un formulario tras caducar (`DIAS_TRAS_CADUCAR = 7`
    /// en `purgar.php`), con 1 día de margen para diferencias horarias o la purga diaria.
    static let expiredCollectionGraceSeconds: TimeInterval = 8 * 86_400

    /// Indica si una tarea debe comprobarse en el buzón del servidor.
    ///
    /// Las tareas activas se comprueban siempre. Las caducadas también durante la ventana de
    /// retención del servidor, para recoger entregas hechas antes del cierre cuando el docente
    /// abre la app después de vencer el plazo.
    static func shouldCollectFromInbox(
        status: WebSubmissionTaskStatus,
        isArchived: Bool,
        expiresAtEpochMs: Int64,
        now: Date = Date()
    ) -> Bool {
        guard !isArchived else { return false }
        switch status {
        case .active:
            return true
        case .expired:
            let expiresAt = Date(timeIntervalSince1970: Double(expiresAtEpochMs) / 1000)
            return now.timeIntervalSince(expiresAt) <= expiredCollectionGraceSeconds
        case .revoked:
            return false
        }
    }

    // MARK: - Errores

    enum InboxError: LocalizedError, Equatable {
        case noAccountKey
        case unauthorized
        case server(Int)
        case network
        case keychain

        var errorDescription: String? {
            switch self {
            case .noAccountKey: return "Falta activar el buzón en este dispositivo."
            case .unauthorized: return "El buzón no reconoce la clave de este dispositivo."
            case .server(let code): return "El buzón respondió con un error (\(code))."
            case .network: return "No se pudo conectar con el buzón."
            case .keychain: return "No se pudo guardar la clave del buzón en el llavero."
            }
        }
    }
}

/// Llamadas al buzón. `URLSession` inyectable para probarlo sin red.
struct WebSubmissionInboxClient {
    let url: String
    var session: URLSession = .shared

    struct Collected {
        /// Sobre tal cual llegó, listo para `WebSubmissionImportService`.
        let data: Data
        let alias: String
        let submissionId: String
    }

    struct OpenRecord: Hashable {
        let firstOpenedAtEpochMs: Int64
        let lastOpenedAtEpochMs: Int64
        let count: Int
    }

    struct CollectResult {
        let entries: [Collected]
        let opensByAlias: [String: OpenRecord]
    }

    func register(
        formInstanceId: String,
        accountKey: String,
        depositToken: String,
        readToken: String,
        expiresAt: Date,
        aliases: [String]
    ) async throws {
        _ = try await post(
            action: "registrar",
            headers: ["Authorization": "Bearer \(accountKey)"],
            body: [
                "formInstanceId": formInstanceId,
                "depositHash": WebSubmissionInbox.fingerprint(depositToken),
                "readHash": WebSubmissionInbox.fingerprint(readToken),
                "expiresAt": Int(expiresAt.timeIntervalSince1970),
                "aliasHashes": aliases.map(WebSubmissionInbox.fingerprint),
            ]
        )
    }

    func collect(formInstanceId: String, readToken: String) async throws -> [Collected] {
        try await collectWithOpens(formInstanceId: formInstanceId, readToken: readToken).entries
    }

    func collectWithOpens(formInstanceId: String, readToken: String) async throws -> CollectResult {
        let data = try await post(
            action: "recoger",
            headers: ["X-Buzon-Token": readToken],
            body: ["formInstanceId": formInstanceId]
        )
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return CollectResult(entries: [], opensByAlias: [:])
        }
        let entries: [Collected] = (json["entregas"] as? [[String: Any]] ?? []).compactMap { entry in
            guard let alias = entry["participantAlias"] as? String,
                  let submissionId = entry["submissionId"] as? String,
                  let raw = try? JSONSerialization.data(withJSONObject: entry) else { return nil }
            return Collected(data: raw, alias: alias, submissionId: submissionId)
        }
        var opensByAlias: [String: OpenRecord] = [:]
        if let rawOpens = json["aperturas"] as? [String: [String: Any]] {
            for (alias, info) in rawOpens {
                let firstSec = Self.epochMs(from: info["firstOpenedAt"])
                let lastSec = Self.epochMs(from: info["lastOpenedAt"])
                let count = (info["count"] as? NSNumber)?.intValue ?? 1
                if firstSec > 0 || lastSec > 0 {
                    opensByAlias[alias] = OpenRecord(
                        firstOpenedAtEpochMs: firstSec > 0 ? firstSec : lastSec,
                        lastOpenedAtEpochMs: lastSec > 0 ? lastSec : firstSec,
                        count: max(1, count)
                    )
                }
            }
        }
        return CollectResult(entries: entries, opensByAlias: opensByAlias)
    }

    private static func epochMs(from value: Any?) -> Int64 {
        guard let num = value as? NSNumber else { return 0 }
        let raw = num.int64Value
        guard raw > 0 else { return 0 }
        // El servidor envía segundos Unix; la app usa milisegundos.
        return raw < 100_000_000_000 ? raw * 1000 : raw
    }

    /// Borra del servidor lo ya importado. Si el alumno reenvió entretanto, el buzón lo conserva.
    func delete(formInstanceId: String, readToken: String, entries: [(alias: String, submissionId: String)]) async throws {
        guard !entries.isEmpty else { return }
        _ = try await post(
            action: "borrar",
            headers: ["X-Buzon-Token": readToken],
            body: [
                "formInstanceId": formInstanceId,
                "entregas": entries.map { ["alias": $0.alias, "submissionId": $0.submissionId] },
            ]
        )
    }

    private func post(action: String, headers: [String: String], body: [String: Any]) async throws -> Data {
        guard let endpoint = URL(string: "\(url)?accion=\(action)") else { throw WebSubmissionInbox.InboxError.network }
        var request = URLRequest(url: endpoint, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw WebSubmissionInbox.InboxError.network
        }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 { throw WebSubmissionInbox.InboxError.unauthorized }
        guard (200..<300).contains(code) else { throw WebSubmissionInbox.InboxError.server(code) }
        return data
    }
}

/// Qué hacer con lo recogido del buzón, sin pantalla de revisión.
///
/// Se importa solo lo que la app sabe a quién pertenece. Se borra del servidor lo que
/// ya está en la app (nuevo o repetido). Lo demás se queda en el buzón para revisarlo.
enum WebSubmissionInboxTriage {
    struct Result {
        var decisions: [WebSubmissionImportDecision] = []
        /// `submissionId` tal como los guarda el buzón.
        var deletable: Set<String> = []
        var pending = 0
    }

    /// Una coevaluación se parte en un borrador por compañero (`envío#compañero`);
    /// el buzón la guarda entera con el `submissionId` de antes del `#`.
    static func serverId(_ submissionId: String) -> String {
        String(submissionId.split(separator: "#", maxSplits: 1).first ?? Substring(submissionId))
    }

    static func triage(_ preview: WebSubmissionImportPreview) -> Result {
        var result = Result()
        var incompletos = Set<String>()
        for draft in preview.drafts {
            if let studentId = draft.studentId {
                result.decisions.append(WebSubmissionImportDecision(draft: draft, studentId: studentId))
            } else {
                incompletos.insert(serverId(draft.submissionId))
            }
        }
        // Un envío se borra solo si TODOS sus borradores se han podido importar.
        let completos = Set(result.decisions.map { serverId($0.draft.submissionId) }).subtracting(incompletos)
        result.deletable = completos.union(preview.alreadyImported.map { serverId($0.submissionId) })
        result.pending = incompletos.count + preview.rejections.count
        return result
    }
}
