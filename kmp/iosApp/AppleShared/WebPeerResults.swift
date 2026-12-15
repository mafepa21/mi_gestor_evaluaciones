import Foundation

/// Resumen de una auto + coevaluación para el docente: separa la autoevaluación
/// del alumno de las evaluaciones recibidas de sus compañeros, mantiene la media
/// combinada que aparece en el Cuaderno y detecta parejas que no casan.
///
/// El correo al alumnado (`WebPeerResultsMail`) sigue hablando únicamente de lo
/// que dicen sus parejas y nunca nombra a quién evaluó.
struct WebPeerResults {
    enum SourceStatus: String, Equatable, Hashable {
        case complete
        case selfOnly
        case peerOnly
        case pending

        var shortLabel: String {
            switch self {
            case .complete: return "Auto + Co"
            case .selfOnly: return "Solo Auto"
            case .peerOnly: return "Solo Co"
            case .pending: return "Pendiente"
            }
        }

        var isIncomplete: Bool {
            self == .selfOnly || self == .peerOnly
        }
    }

    struct Criterion: Identifiable, Hashable {
        let webItemId: String
        let title: String
        var id: String { webItemId }
    }

    struct Row: Identifiable, Hashable {
        let studentId: Int64
        let name: String
        let email: String?
        let evaluationCount: Int
        /// Media 1-4 de cada criterio (solo compañeros), en el orden de `criteria`.
        /// `nil` si nadie respondió ese criterio.
        let averages: [Double?]
        /// Si el alumno envió su propia autoevaluación.
        let hasSelfEvaluation: Bool
        /// Puntuación 1-4 de la autoevaluación en cada criterio, en el orden de `criteria`.
        let selfAverages: [Double?]
        /// Media general de la autoevaluación (escalas 1-4 o numéricas).
        let selfOverall: Double?
        /// Media general de los compañeros (escalas 1-4 o numéricas).
        let peerOverall: Double?
        /// Media combinada (autoevaluación + compañeros), equivalente a la celda del Cuaderno.
        let combinedOverall: Double?
        /// Estado de cobertura respecto a lo esperado en el formulario.
        let sourceStatus: SourceStatus

        var id: Int64 { studentId }

        /// Media general de compañeros. Mantiene compatibilidad con el correo y los tests.
        var overall: Double? {
            if let peerOverall { return peerOverall }
            let valores = averages.compactMap { $0 }
            guard !valores.isEmpty else { return nil }
            return valores.reduce(0, +) / Double(valores.count)
        }

        /// Diferencia Autoevaluación − Coevaluación (positiva si se valora por encima de sus compañeros).
        var selfPeerDelta: Double? {
            guard let selfOverall, let peer = overall else { return nil }
            return selfOverall - peer
        }

        init(
            studentId: Int64,
            name: String,
            email: String?,
            evaluationCount: Int,
            averages: [Double?],
            hasSelfEvaluation: Bool = false,
            selfAverages: [Double?] = [],
            selfOverall: Double? = nil,
            peerOverall: Double? = nil,
            combinedOverall: Double? = nil,
            sourceStatus: SourceStatus? = nil
        ) {
            self.studentId = studentId
            self.name = name
            self.email = email
            self.evaluationCount = evaluationCount
            self.averages = averages
            self.hasSelfEvaluation = hasSelfEvaluation
            self.selfAverages = selfAverages
            self.selfOverall = selfOverall
            self.peerOverall = peerOverall
            self.combinedOverall = combinedOverall
            self.sourceStatus = sourceStatus ?? WebPeerResults.classifyStatus(
                hasSelf: hasSelfEvaluation,
                peerCount: evaluationCount,
                includesSelf: hasSelfEvaluation
            )
        }
    }

    /// Alguien dice que evaluó a una persona que nunca le evaluó a él. Puede ser
    /// un nombre mal elegido o que la otra persona aún no haya enviado nada.
    struct Mismatch: Identifiable, Hashable {
        let evaluatorName: String
        let targetName: String
        /// La persona evaluada no ha enviado ninguna evaluación todavía.
        let targetHasNotSent: Bool
        var id: String { "\(evaluatorName)|\(targetName)" }
    }

    let title: String
    let groupName: String
    let locale: String
    let includesSelf: Bool
    let isSplitInNotebook: Bool
    let criteria: [Criterion]
    let rows: [Row]
    let mismatches: [Mismatch]
    let studentsWhoSent: Int
    let evaluationCount: Int
    let selfEvaluationCount: Int

    var completeCount: Int {
        rows.filter { $0.sourceStatus == .complete }.count
    }

    var incompleteCount: Int {
        rows.filter { $0.sourceStatus.isIncomplete }.count
    }

    var hasAnySubmission: Bool {
        evaluationCount > 0 || selfEvaluationCount > 0
    }

    struct RosterEntry {
        let id: Int64
        let name: String
        let email: String?
    }

    static func classifyStatus(hasSelf: Bool, peerCount: Int, includesSelf: Bool) -> SourceStatus {
        if includesSelf {
            switch (hasSelf, peerCount > 0) {
            case (true, true): return .complete
            case (true, false): return .selfOnly
            case (false, true): return .peerOnly
            case (false, false): return .pending
            }
        } else {
            return peerCount > 0 ? .complete : .pending
        }
    }

    static func build(
        title: String,
        groupName: String,
        manifest: WebFormManifest,
        roster: [RosterEntry],
        evaluations: [WebPeerEvaluationStore.Evaluation],
        studentIdByAlias: [String: Int64],
        includesSelf: Bool? = nil,
        isSplitInNotebook: Bool = false
    ) -> WebPeerResults {
        let criteria = manifest.items
            .filter { $0.type == .scale1To4 }
            .map { Criterion(webItemId: $0.webItemId, title: $0.title) }
        let names = Dictionary(roster.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })

        var ajenas: [(evaluator: Int64, evaluation: WebPeerEvaluationStore.Evaluation)] = []
        var propias: [Int64: [WebPeerEvaluationStore.Evaluation]] = [:]

        for ev in evaluations {
            guard let evaluador = studentIdByAlias[ev.evaluatorAlias] else { continue }
            if evaluador == ev.targetStudentId {
                propias[ev.targetStudentId, default: []].append(ev)
            } else {
                ajenas.append((evaluador, ev))
            }
        }

        let effectiveIncludesSelf = includesSelf ?? !propias.isEmpty

        let rows = roster.map { alumno -> Row in
            let recibidas = ajenas.filter { $0.evaluation.targetStudentId == alumno.id }.map(\.evaluation)
            let propiasAlumno = propias[alumno.id] ?? []
            let todas = propiasAlumno + recibidas

            let peerMedias = criteriaAverages(criteria: criteria, evaluations: recibidas)
            let selfMedias = criteriaAverages(criteria: criteria, evaluations: propiasAlumno)

            let peerOverall = overallNumericAverage(criteria: criteria, criteriaAverages: peerMedias, evaluations: recibidas)
            let selfOverall = overallNumericAverage(criteria: criteria, criteriaAverages: selfMedias, evaluations: propiasAlumno)
            let combinedMedias = criteriaAverages(criteria: criteria, evaluations: todas)
            let combinedOverall = overallNumericAverage(criteria: criteria, criteriaAverages: combinedMedias, evaluations: todas)

            let status = classifyStatus(
                hasSelf: !propiasAlumno.isEmpty,
                peerCount: recibidas.count,
                includesSelf: effectiveIncludesSelf
            )

            return Row(
                studentId: alumno.id,
                name: alumno.name,
                email: alumno.email,
                evaluationCount: recibidas.count,
                averages: peerMedias,
                hasSelfEvaluation: !propiasAlumno.isEmpty,
                selfAverages: selfMedias,
                selfOverall: selfOverall,
                peerOverall: peerOverall,
                combinedOverall: combinedOverall,
                sourceStatus: status
            )
        }

        let evaluadores = Set(evaluations.compactMap { studentIdByAlias[$0.evaluatorAlias] })
        let parejas = Set(ajenas.map { Pair(from: $0.evaluator, to: $0.evaluation.targetStudentId) })
        let mismatches = parejas
            .filter { !parejas.contains(Pair(from: $0.to, to: $0.from)) }
            .map { par in
                Mismatch(
                    evaluatorName: names[par.from] ?? "Alumno \(par.from)",
                    targetName: names[par.to] ?? "Alumno \(par.to)",
                    targetHasNotSent: !evaluadores.contains(par.to)
                )
            }
            .sorted { ($0.evaluatorName, $0.targetName) < ($1.evaluatorName, $1.targetName) }

        return WebPeerResults(
            title: title,
            groupName: groupName,
            locale: manifest.locale,
            includesSelf: effectiveIncludesSelf,
            isSplitInNotebook: isSplitInNotebook,
            criteria: criteria,
            rows: rows,
            mismatches: mismatches,
            studentsWhoSent: evaluadores.count,
            evaluationCount: ajenas.count,
            selfEvaluationCount: propias.count
        )
    }

    /// Calcula el desglose Auto vs. Coevaluación por alumno para una columna del Cuaderno.
    static func buildCellBreakdowns(
        formTitle: String,
        evaluations: [WebPeerEvaluationStore.Evaluation],
        studentIdByAlias: [String: Int64],
        includesSelf: Bool,
        isSplitColumn: Bool = false
    ) -> [Int64: WebPeerCellBreakdown] {
        var propiasPorAlumno: [Int64: [WebPeerEvaluationStore.Evaluation]] = [:]
        var ajenasPorAlumno: [Int64: [WebPeerEvaluationStore.Evaluation]] = [:]
        var alumnosConDatos: Set<Int64> = []

        for ev in evaluations {
            guard let evaluador = studentIdByAlias[ev.evaluatorAlias] else { continue }
            alumnosConDatos.insert(ev.targetStudentId)
            if evaluador == ev.targetStudentId {
                propiasPorAlumno[ev.targetStudentId, default: []].append(ev)
            } else {
                ajenasPorAlumno[ev.targetStudentId, default: []].append(ev)
            }
        }

        let effectiveIncludesSelf = includesSelf || !propiasPorAlumno.isEmpty
        var salida: [Int64: WebPeerCellBreakdown] = [:]

        for studentId in alumnosConDatos {
            let propias = propiasPorAlumno[studentId] ?? []
            let ajenas = ajenasPorAlumno[studentId] ?? []
            let todas = propias + ajenas

            let selfAvg = averageAcrossNumericAnswers(propias)
            let peerAvg = averageAcrossNumericAnswers(ajenas)
            let combinedAvg = averageAcrossNumericAnswers(todas)
            let status = classifyStatus(
                hasSelf: !propias.isEmpty,
                peerCount: ajenas.count,
                includesSelf: effectiveIncludesSelf
            )

            salida[studentId] = WebPeerCellBreakdown(
                formTitle: formTitle,
                includesSelf: effectiveIncludesSelf,
                hasSelfEvaluation: !propias.isEmpty,
                selfAverage: selfAvg,
                peerCount: ajenas.count,
                peerAverage: peerAvg,
                combinedAverage: combinedAvg,
                sourceStatus: status,
                isSplitColumn: isSplitColumn
            )
        }

        return salida
    }

    private static func criteriaAverages(
        criteria: [Criterion],
        evaluations: [WebPeerEvaluationStore.Evaluation]
    ) -> [Double?] {
        criteria.map { criterio -> Double? in
            let valores = evaluations.compactMap { ev in
                ev.answers.first { $0.webItemId == criterio.webItemId }?.numberValue
            }
            guard !valores.isEmpty else { return nil }
            return valores.reduce(0, +) / Double(valores.count)
        }
    }

    private static func overallNumericAverage(
        criteria: [Criterion],
        criteriaAverages: [Double?],
        evaluations: [WebPeerEvaluationStore.Evaluation]
    ) -> Double? {
        if !criteria.isEmpty {
            let valores = criteriaAverages.compactMap { $0 }
            guard !valores.isEmpty else { return nil }
            return valores.reduce(0, +) / Double(valores.count)
        }
        return averageAcrossNumericAnswers(evaluations)
    }

    /// Media por ítem numérico/escala y después media de los ítems, replicando el
    /// cálculo que `WebAnswerCombiner` deja en la celda del Cuaderno.
    private static func averageAcrossNumericAnswers(_ evaluations: [WebPeerEvaluationStore.Evaluation]) -> Double? {
        guard !evaluations.isEmpty else { return nil }
        var byItem: [String: [Double]] = [:]
        for ev in evaluations {
            for ans in ev.answers where ans.type == .scale1To4 || ans.type == .number {
                if let val = ans.numberValue {
                    byItem[ans.webItemId, default: []].append(val)
                }
            }
        }
        let itemMeans = byItem.values.compactMap { values -> Double? in
            guard !values.isEmpty else { return nil }
            return values.reduce(0, +) / Double(values.count)
        }
        guard !itemMeans.isEmpty else { return nil }
        return itemMeans.reduce(0, +) / Double(itemMeans.count)
    }

    private struct Pair: Hashable {
        let from: Int64
        let to: Int64
    }
}

/// Desglose compacto Auto vs. Coevaluación para una celda del Cuaderno.
struct WebPeerCellBreakdown: Equatable, Hashable {
    let formTitle: String
    let includesSelf: Bool
    let hasSelfEvaluation: Bool
    let selfAverage: Double?
    let peerCount: Int
    let peerAverage: Double?
    let combinedAverage: Double?
    let sourceStatus: WebPeerResults.SourceStatus
    /// `true` cuando el formulario ya separa autoevaluación y coevaluación en dos
    /// columnas distintas del Cuaderno (no hace falta el aviso de celda incompleta).
    var isSplitColumn: Bool = false

    var isIncomplete: Bool {
        sourceStatus.isIncomplete
    }

    var selfPeerDelta: Double? {
        guard let selfAverage, let peerAverage else { return nil }
        return selfAverage - peerAverage
    }

    /// Etiqueta corta para el aviso discreto en la celda del Cuaderno cuando solo
    /// llegó una de las dos partes en una columna combinada.
    var incompleteCellBadge: String? {
        guard !isSplitColumn else { return nil }
        switch sourceStatus {
        case .selfOnly: return "Solo Auto"
        case .peerOnly: return "Solo Co"
        case .complete, .pending: return nil
        }
    }

    var incompleteCellTooltip: String? {
        switch sourceStatus {
        case .selfOnly:
            return "Solo autoevaluación: ningún compañero le ha evaluado todavía."
        case .peerOnly:
            return "Solo coevaluación (\(peerCount)): falta la autoevaluación del alumno."
        case .complete, .pending:
            return nil
        }
    }
}

// MARK: - Correo de resultados

/// Texto del correo con la media de cada alumno. Nunca nombra a quien evaluó.
enum WebPeerResultsMail {
    static func subject(title: String, locale: String) -> String {
        locale == "es" ? "Tus resultados de la coevaluación · \(title)" : "Your peer review results · \(title)"
    }

    static func body(row: WebPeerResults.Row, criteria: [WebPeerResults.Criterion], locale: String, signature: String) -> String {
        let es = locale == "es"
        let nombre = firstName(row.name)
        let veces = row.evaluationCount
        var lineas: [String] = []
        lineas.append(es ? "Hola, \(nombre):" : "Hi \(nombre),")
        lineas.append("")
        if es {
            lineas.append("Tus parejas te evaluaron en \(veces) \(veces == 1 ? "partido" : "partidos"). Esta es la media, de 1 a 4:")
        } else {
            lineas.append("Your partners reviewed your play in \(veces) \(veces == 1 ? "match" : "matches"). This is the average, from 1 to 4:")
        }
        lineas.append("")
        for (criterio, media) in zip(criteria, row.averages) {
            lineas.append("\(criterio.title): \(media.map { format($0, locale: locale) } ?? "–")")
        }
        let conMedia = zip(criteria, row.averages).compactMap { c, m in m.map { (c.title, $0) } }
        if conMedia.count >= 2,
           let fuerte = conMedia.max(by: { $0.1 < $1.1 }),
           let flojo = conMedia.min(by: { $0.1 < $1.1 }),
           fuerte.1 > flojo.1 {
            lineas.append("")
            lineas.append(es
                ? "Tu punto fuerte: \(fuerte.0.lowercased()). Tu próxima meta: \(flojo.0.lowercased())."
                : "Your strongest point: \(fuerte.0.lowercased()). Next goal: \(flojo.0.lowercased()).")
        }
        lineas.append("")
        lineas.append(es
            ? "Es solo para que mejores: no cuenta para tu nota."
            : "This is feedback only. It does not count towards your grade.")
        if !signature.isEmpty {
            lineas.append("")
            lineas.append(signature)
        }
        return lineas.joined(separator: "\n")
    }

    /// A quién se le puede escribir y a quién no, con el motivo.
    static func plan(
        results: WebPeerResults,
        selected: Set<Int64>,
        signature: String
    ) -> WebSubmissionMailPlan {
        var mensajes: [WebSubmissionMailMessage] = []
        var fuera: [WebSubmissionMailSkip] = []
        for fila in results.rows where selected.contains(fila.studentId) {
            let correo = (fila.email ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if fila.evaluationCount == 0 {
                fuera.append(WebSubmissionMailSkip(studentId: fila.studentId, studentName: fila.name, reason: "Nadie le ha evaluado todavía."))
            } else if !WebSubmissionBulkMailPlanner.isPlausibleAddress(correo) {
                fuera.append(WebSubmissionMailSkip(studentId: fila.studentId, studentName: fila.name, reason: "No tiene correo en su ficha."))
            } else {
                mensajes.append(
                    WebSubmissionMailMessage(
                        studentId: fila.studentId,
                        studentName: fila.name,
                        recipient: correo,
                        subject: subject(title: results.title, locale: results.locale),
                        body: body(row: fila, criteria: results.criteria, locale: results.locale, signature: signature)
                    )
                )
            }
        }
        return WebSubmissionMailPlan(messages: mensajes, skipped: fuera)
    }

    static func format(_ value: Double, locale: String) -> String {
        let texto = String(format: "%.1f", value)
        return locale == "es" ? texto.replacingOccurrences(of: ".", with: ",") : texto
    }

    private static func firstName(_ full: String) -> String {
        full.split(separator: " ").first.map(String.init) ?? full
    }
}
