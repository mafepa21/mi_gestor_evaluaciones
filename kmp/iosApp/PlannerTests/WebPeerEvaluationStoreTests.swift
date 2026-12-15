import XCTest
@testable import MiGestorKMPMac

/// Coevaluación por buzón: las evaluaciones llegan en tandas y la media debe incluirlas todas.
final class WebPeerEvaluationStoreTests: XCTestCase {
    private func nota(_ valor: Double) -> WebResolvedAnswer {
        WebResolvedAnswer(itemId: "i1", webItemId: "w1", title: "Nota", type: .scale1To4,
                          textValue: nil, boolValue: nil, numberValue: valor)
    }

    private func fichero() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("coevaluaciones.json")
    }

    func testLaMediaIncluyeLasEvaluacionesDeTandasAnteriores() throws {
        let url = fichero()
        var primera = WebPeerEvaluationStore(fileURL: url)
        primera.record(evaluatorAlias: "A", targetStudentId: 7, clientSubmittedAt: "2026-10-24T10:00:00Z", answers: [nota(2)])
        primera.record(evaluatorAlias: "B", targetStudentId: 7, clientSubmittedAt: "2026-10-24T10:01:00Z", answers: [nota(4)])
        try primera.save()

        // Segunda recogida, más tarde: se vuelve a leer del disco.
        var segunda = WebPeerEvaluationStore(fileURL: url)
        segunda.record(evaluatorAlias: "C", targetStudentId: 7, clientSubmittedAt: "2026-10-24T11:00:00Z", answers: [nota(3)])
        let respuestas = segunda.evaluations(for: 7).flatMap(\.answers)
        XCTAssertEqual(respuestas.count, 3)
        XCTAssertEqual(WebAnswerCombiner.combine(respuestas)?.number, 3)
    }

    func testUnReenvioSustituyeAlAnteriorYNoVotaDosVeces() {
        var almacen = WebPeerEvaluationStore(fileURL: fichero())
        almacen.record(evaluatorAlias: "A", targetStudentId: 7, clientSubmittedAt: "2026-10-24T10:00:00Z", answers: [nota(1)])
        almacen.record(evaluatorAlias: "A", targetStudentId: 7, clientSubmittedAt: "2026-10-24T12:00:00Z", answers: [nota(4)])
        // Una copia antigua que llega tarde no pisa la nueva.
        almacen.record(evaluatorAlias: "A", targetStudentId: 7, clientSubmittedAt: "2026-10-24T11:00:00Z", answers: [nota(2)])
        let respuestas = almacen.evaluations(for: 7).flatMap(\.answers)
        XCTAssertEqual(respuestas.map(\.numberValue), [4])
    }

    func testSoloCuentanLasEvaluacionesDeEseAlumno() {
        var almacen = WebPeerEvaluationStore(fileURL: fichero())
        almacen.record(evaluatorAlias: "A", targetStudentId: 7, clientSubmittedAt: "x", answers: [nota(1)])
        almacen.record(evaluatorAlias: "A", targetStudentId: 8, clientSubmittedAt: "x", answers: [nota(4)])
        XCTAssertEqual(almacen.evaluations(for: 7).count, 1)
    }

    func testCombinador() {
        let si = WebResolvedAnswer(itemId: "c", webItemId: "c", title: "", type: .check, textValue: nil, boolValue: true, numberValue: nil)
        let no = WebResolvedAnswer(itemId: "c", webItemId: "c", title: "", type: .check, textValue: nil, boolValue: false, numberValue: nil)
        XCTAssertEqual(WebAnswerCombiner.combine([si, si, no])?.bool, true)
        XCTAssertEqual(WebAnswerCombiner.combine([si, no])?.bool, false)
        XCTAssertEqual(WebAnswerCombiner.combine([nota(2), nota(3)])?.text, "2.50")
        let texto = { (t: String) in WebResolvedAnswer(itemId: "t", webItemId: "t", title: "", type: .text, textValue: t, boolValue: nil, numberValue: nil) }
        XCTAssertEqual(WebAnswerCombiner.combine([texto("Bien"), texto(" "), texto("Mejor")])?.text, "Bien\nMejor")
        XCTAssertNil(WebAnswerCombiner.combine([]))
    }

    // MARK: Reparto de lo recogido del buzón

    private func borrador(_ submissionId: String, studentId: Int64?) -> WebSubmissionDraft {
        WebSubmissionDraft(
            submissionId: submissionId, formInstanceId: "F", alias: "A", studentId: studentId, studentName: nil,
            classId: 1, columnId: "col", clientSubmittedAt: "x", answers: [nota(3)],
            requiredTotal: 1, requiredAnswered: 1, missingRequiredTitles: [],
            targetAlias: submissionId.contains("#") ? "T" : nil, isPeerEvaluation: submissionId.contains("#")
        )
    }

    func testRepartoImportaLoQueTieneDuenoYBorraSoloEnviosCompletos() {
        var vista = WebSubmissionImportPreview()
        vista.drafts = [
            borrador("s1", studentId: 1),
            borrador("s2#t1", studentId: 2),
            borrador("s2#t2", studentId: 3),
            borrador("s3#t1", studentId: 2),
            borrador("s3#t2", studentId: nil),
        ]
        let reparto = WebSubmissionInboxTriage.triage(vista)
        XCTAssertEqual(reparto.decisions.count, 4)
        XCTAssertEqual(reparto.deletable, ["s1", "s2"])
        XCTAssertEqual(reparto.pending, 1)
    }

    // MARK: Pareja elegida: cada partido cuenta aparte

    func testCadaPartidoCuentaAparteYCorregirLoSustituye() {
        var almacen = WebPeerEvaluationStore(fileURL: fichero())
        almacen.record(evaluatorAlias: "A", targetStudentId: 7, round: 1, clientSubmittedAt: "2026-11-02T10:00:00Z", answers: [nota(2)])
        almacen.record(evaluatorAlias: "A", targetStudentId: 7, round: 2, clientSubmittedAt: "2026-11-03T10:00:00Z", answers: [nota(4)])
        // Corregir el partido 2: sustituye, no suma.
        almacen.record(evaluatorAlias: "A", targetStudentId: 7, round: 2, clientSubmittedAt: "2026-11-03T12:00:00Z", answers: [nota(3)])
        let respuestas = almacen.evaluations(for: 7).flatMap(\.answers)
        XCTAssertEqual(respuestas.map(\.numberValue), [2, 3])
        XCTAssertEqual(WebAnswerCombiner.combine(respuestas)?.number, 2.5)
    }

    func testUnFicheroDeAntesSinPartidoSigueCasandoConElPartido1() throws {
        let url = fichero()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let antiguo = """
        {"A|7":{"evaluatorAlias":"A","targetStudentId":7,"clientSubmittedAt":"2026-10-01T10:00:00Z","answers":[{"itemId":"i1","webItemId":"w1","title":"Nota","type":"SCALE_1_4","numberValue":1}]}}
        """
        try Data(antiguo.utf8).write(to: url)
        var almacen = WebPeerEvaluationStore(fileURL: url)
        XCTAssertEqual(almacen.allEvaluations.first?.round, 1)
        almacen.record(evaluatorAlias: "A", targetStudentId: 7, clientSubmittedAt: "2026-10-02T10:00:00Z", answers: [nota(4)])
        XCTAssertEqual(almacen.evaluations(for: 7).map { $0.answers.first?.numberValue }, [4])
    }

    func testLaEntregaSinPartidoEsElPartido1() throws {
        let sin = try JSONDecoder().decode(WebSubmissionPayload.self, from: Data(#"{"schemaVersion":2,"formInstanceId":"f","targets":[]}"#.utf8))
        let con = try JSONDecoder().decode(WebSubmissionPayload.self, from: Data(#"{"schemaVersion":2,"formInstanceId":"f","targets":[],"round":3}"#.utf8))
        XCTAssertNil(sin.round)
        XCTAssertEqual(con.round, 3)
    }

    // MARK: Resultados y correo

    private func manifiesto() throws -> WebFormManifest {
        try JSONDecoder().decode(WebFormManifest.self, from: Data("""
        {"schemaVersion":2,"formInstanceId":"f","title":"Tactics","locale":"en","recipientKey":"x","expiresAt":"2027-01-01T00:00:00Z","mode":"peer",
         "items":[{"webItemId":"w1","type":"SCALE_1_4","title":"Shot placement","required":true},
                  {"webItemId":"w2","type":"SCALE_1_4","title":"Back to base","required":true}]}
        """.utf8))
    }

    private func respuesta(_ web: String, _ valor: Double) -> WebResolvedAnswer {
        WebResolvedAnswer(itemId: web, webItemId: web, title: web, type: .scale1To4, textValue: nil, boolValue: nil, numberValue: valor)
    }

    func testResultadosSinAutoevaluacionYConParejasQueNoCasan() throws {
        let ev = { (de: String, a: Int64, ronda: Int, v1: Double, v2: Double) in
            WebPeerEvaluationStore.Evaluation(evaluatorAlias: de, targetStudentId: a, round: ronda, clientSubmittedAt: "x",
                                              answers: [self.respuesta("w1", v1), self.respuesta("w2", v2)])
        }
        let resultados = WebPeerResults.build(
            title: "Tactics", groupName: "1º BAC",
            manifest: try manifiesto(),
            roster: [.init(id: 1, name: "Alex M.", email: "alex@centro.test"),
                     .init(id: 2, name: "Bea R.", email: nil),
                     .init(id: 3, name: "Carlos P.", email: "carlos@centro.test")],
            evaluations: [ev("aB", 1, 1, 3, 2), ev("aB", 1, 2, 4, 3), ev("aA", 2, 1, 2, 2), ev("aA", 1, 1, 1, 1), ev("aC", 2, 1, 3, 3)],
            studentIdByAlias: ["aA": 1, "aB": 2, "aC": 3]
        )
        let alex = try XCTUnwrap(resultados.rows.first { $0.studentId == 1 })
        // La autoevaluación de Alex (aA -> 1) no cuenta: solo los dos partidos de Bea.
        XCTAssertEqual(alex.evaluationCount, 2)
        XCTAssertEqual(alex.averages, [3.5, 2.5])
        XCTAssertEqual(resultados.evaluationCount, 4)
        XCTAssertEqual(resultados.studentsWhoSent, 3)
        // Carlos evaluó a Bea, pero Bea nunca evaluó a Carlos.
        XCTAssertEqual(resultados.mismatches.map(\.evaluatorName), ["Carlos P."])
        XCTAssertEqual(resultados.mismatches.first?.targetHasNotSent, false)

        let plan = WebPeerResultsMail.plan(results: resultados, selected: [1, 2, 3], signature: "Mario")
        XCTAssertEqual(plan.messages.map(\.studentId), [1])
        XCTAssertEqual(Set(plan.skipped.map(\.studentId)), [2, 3])
        let cuerpo = try XCTUnwrap(plan.messages.first?.body)
        XCTAssertTrue(cuerpo.contains("2 matches"))
        XCTAssertTrue(cuerpo.contains("Shot placement: 3.5"))
        XCTAssertTrue(cuerpo.contains("Next goal: back to base"))
        // Nunca nombra a quien evaluó.
        XCTAssertFalse(cuerpo.contains("Bea"))
    }

    func testDesgloseAutoVsCoevaluacionYEstados() throws {
        let ev = { (de: String, a: Int64, ronda: Int, v1: Double, v2: Double) in
            WebPeerEvaluationStore.Evaluation(
                evaluatorAlias: de,
                targetStudentId: a,
                round: ronda,
                clientSubmittedAt: "2026-12-15T10:00:00Z",
                answers: [self.respuesta("w1", v1), self.respuesta("w2", v2)]
            )
        }

        let evals = [
            // Alex (1): autoeval 4,4 + 2 coevals (2,2 y 4,2) -> auto 4.0, co 2.5, combinada 3.0
            ev("aA", 1, 1, 4, 4),
            ev("aB", 1, 1, 2, 2),
            ev("aC", 1, 1, 4, 2),
            // Bea (2): solo autoeval 3,3
            ev("aB", 2, 1, 3, 3),
            // Carlos (3): solo coeval de Alex 2,4
            ev("aA", 3, 1, 2, 4),
        ]
        let aliases: [String: Int64] = ["aA": 1, "aB": 2, "aC": 3, "aD": 4]

        let resultados = WebPeerResults.build(
            title: "Tactics",
            groupName: "1º BAC",
            manifest: try manifiesto(),
            roster: [
                .init(id: 1, name: "Alex M.", email: "alex@centro.test"),
                .init(id: 2, name: "Bea R.", email: "bea@centro.test"),
                .init(id: 3, name: "Carlos P.", email: "carlos@centro.test"),
                .init(id: 4, name: "Diana S.", email: "diana@centro.test"),
            ],
            evaluations: evals,
            studentIdByAlias: aliases,
            includesSelf: true
        )

        XCTAssertTrue(resultados.includesSelf)
        XCTAssertEqual(resultados.completeCount, 1)
        XCTAssertEqual(resultados.incompleteCount, 2)
        XCTAssertEqual(resultados.selfEvaluationCount, 2)

        let alex = try XCTUnwrap(resultados.rows.first { $0.studentId == 1 })
        XCTAssertEqual(alex.sourceStatus, .complete)
        XCTAssertTrue(alex.hasSelfEvaluation)
        XCTAssertEqual(alex.selfOverall ?? -1, 4.0, accuracy: 0.001)
        XCTAssertEqual(alex.overall ?? -1, 2.5, accuracy: 0.001)
        XCTAssertEqual(alex.selfPeerDelta ?? -1, 1.5, accuracy: 0.001)
        XCTAssertEqual(alex.combinedOverall ?? -1, 3.0, accuracy: 0.001)

        let bea = try XCTUnwrap(resultados.rows.first { $0.studentId == 2 })
        XCTAssertEqual(bea.sourceStatus, .selfOnly)
        XCTAssertTrue(bea.hasSelfEvaluation)
        XCTAssertEqual(bea.evaluationCount, 0)
        XCTAssertEqual(bea.selfOverall ?? -1, 3.0, accuracy: 0.001)
        XCTAssertNil(bea.overall)
        XCTAssertEqual(bea.combinedOverall ?? -1, 3.0, accuracy: 0.001)

        let carlos = try XCTUnwrap(resultados.rows.first { $0.studentId == 3 })
        XCTAssertEqual(carlos.sourceStatus, .peerOnly)
        XCTAssertFalse(carlos.hasSelfEvaluation)
        XCTAssertEqual(carlos.evaluationCount, 1)
        XCTAssertNil(carlos.selfOverall)
        XCTAssertEqual(carlos.overall ?? -1, 3.0, accuracy: 0.001)
        XCTAssertEqual(carlos.combinedOverall ?? -1, 3.0, accuracy: 0.001)

        let diana = try XCTUnwrap(resultados.rows.first { $0.studentId == 4 })
        XCTAssertEqual(diana.sourceStatus, .pending)

        // Desglose por celda para el Cuaderno
        let breakdowns = WebPeerResults.buildCellBreakdowns(
            formTitle: "Tactics",
            evaluations: evals,
            studentIdByAlias: aliases,
            includesSelf: true
        )
        XCTAssertNil(breakdowns[1]?.incompleteCellBadge)
        XCTAssertEqual(breakdowns[2]?.incompleteCellBadge, "Solo Auto")
        XCTAssertEqual(breakdowns[3]?.incompleteCellBadge, "Solo Co")
        XCTAssertNil(breakdowns[4])
    }

    func testFormularioSoloCoevaluacionNoMarcaFaltaAutoevaluacion() throws {
        let evals = [
            WebPeerEvaluationStore.Evaluation(
                evaluatorAlias: "aA",
                targetStudentId: 2,
                round: 1,
                clientSubmittedAt: "2026-12-15T10:00:00Z",
                answers: [respuesta("w1", 3), respuesta("w2", 4)]
            )
        ]
        let aliases: [String: Int64] = ["aA": 1, "aB": 2]

        let breakdowns = WebPeerResults.buildCellBreakdowns(
            formTitle: "Solo Co",
            evaluations: evals,
            studentIdByAlias: aliases,
            includesSelf: false
        )
        let bea = try XCTUnwrap(breakdowns[2])
        XCTAssertEqual(bea.sourceStatus, .complete)
        XCTAssertFalse(bea.isIncomplete)
        XCTAssertNil(bea.incompleteCellBadge)
        XCTAssertEqual(bea.peerAverage ?? -1, 3.5, accuracy: 0.001)
    }

    func testSplitRouterSeparaAutoYCoEnColumnasDistintasYRemapeaItems() throws {
        let split = WebPeerColumnSplit(
            selfColumnId: "auto_1234",
            selfColumnTitle: "Tactics · Auto",
            selfItemIdByWebItemId: ["w1": "item_auto_w1", "w2": "item_auto_w2"]
        )
        let ev = { (de: String, a: Int64, v1: Double, v2: Double) in
            WebPeerEvaluationStore.Evaluation(
                evaluatorAlias: de,
                targetStudentId: a,
                round: 1,
                clientSubmittedAt: "2026-12-15T10:00:00Z",
                answers: [self.respuesta("w1", v1), self.respuesta("w2", v2)]
            )
        }
        let aliases: [String: Int64] = ["aA": 1, "aB": 2, "aC": 3]

        // Alex (1): tiene Auto (4,4) + 2 Co (2,2 y 4,2)
        let alexPart = WebPeerSplitRouter.partition(
            evaluations: [ev("aA", 1, 4, 4), ev("aB", 1, 2, 2), ev("aC", 1, 4, 2)],
            targetStudentId: 1,
            studentIdByAlias: aliases,
            split: split
        )
        XCTAssertEqual(alexPart.selfAnswerSets.count, 1)
        XCTAssertEqual(alexPart.selfAnswerSets[0].map(\.itemId), ["item_auto_w1", "item_auto_w2"])
        XCTAssertEqual(alexPart.peerAnswerSets.count, 2)
        XCTAssertEqual(alexPart.peerAnswerSets[0].map(\.itemId), ["w1", "w2"])

        // Bea (2): solo tiene Auto -> peerAnswerSets vacío (no ensucia la columna Co)
        let beaPart = WebPeerSplitRouter.partition(
            evaluations: [ev("aB", 2, 3, 3)],
            targetStudentId: 2,
            studentIdByAlias: aliases,
            split: split
        )
        XCTAssertEqual(beaPart.selfAnswerSets.count, 1)
        XCTAssertTrue(beaPart.peerAnswerSets.isEmpty)

        // Carlos (3): solo tiene Co -> selfAnswerSets vacío (no ensucia la columna Auto)
        let carlosPart = WebPeerSplitRouter.partition(
            evaluations: [ev("aA", 3, 2, 4)],
            targetStudentId: 3,
            studentIdByAlias: aliases,
            split: split
        )
        XCTAssertTrue(carlosPart.selfAnswerSets.isEmpty)
        XCTAssertEqual(carlosPart.peerAnswerSets.count, 1)

        // En columnas separadas no hace falta badge de celda incompleta, pero el desglose sigue completo.
        let breakdowns = WebPeerResults.buildCellBreakdowns(
            formTitle: "Tactics",
            evaluations: [ev("aB", 2, 3, 3)],
            studentIdByAlias: aliases,
            includesSelf: true,
            isSplitColumn: true
        )
        let beaBreakdown = try XCTUnwrap(breakdowns[2])
        XCTAssertEqual(beaBreakdown.sourceStatus, .selfOnly)
        XCTAssertNil(beaBreakdown.incompleteCellBadge)
        XCTAssertEqual(beaBreakdown.selfAverage ?? -1, 3.0, accuracy: 0.001)
    }

    func testLanSyncFusionaCoevaluacionesDeDosDispositivosYActualizaFicheroExistente() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sync-peer-merge-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let formId = "FORM-SYNC-1"
        let folder = dir.appendingPathComponent(formId, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        // Mac tiene 1 evaluación vieja (aA -> 1, 2026-12-13)
        var localStore = WebPeerEvaluationStore(fileURL: folder.appendingPathComponent("coevaluaciones.json"))
        localStore.record(evaluatorAlias: "aA", targetStudentId: 1, clientSubmittedAt: "2026-12-13T20:00:00Z", answers: [respuesta("w1", 2)])
        try localStore.save()
        let localJSON = try String(contentsOf: localStore.fileURL, encoding: .utf8)

        // iPad tiene una versión más reciente de aA -> 1 (2026-12-15) + 2 evaluaciones nuevas (aB -> 1 y aB -> 2)
        let remoteURL = dir.appendingPathComponent("remote-coe.json")
        var remoteStore = WebPeerEvaluationStore(fileURL: remoteURL)
        remoteStore.record(evaluatorAlias: "aA", targetStudentId: 1, clientSubmittedAt: "2026-12-15T15:00:00Z", answers: [respuesta("w1", 4)])
        remoteStore.record(evaluatorAlias: "aB", targetStudentId: 1, clientSubmittedAt: "2026-12-15T15:30:00Z", answers: [respuesta("w1", 3)])
        remoteStore.record(evaluatorAlias: "aB", targetStudentId: 2, clientSubmittedAt: "2026-12-15T15:30:00Z", answers: [respuesta("w1", 3)])
        try remoteStore.save()
        let remoteJSON = try String(contentsOf: remoteURL, encoding: .utf8)

        // 1. merge() une ambos diccionarios conservando la versión más reciente
        let localBundle = WebSubmissionAssetsBundle(forms: [formId: WebSubmissionFormAsset(peerJSON: localJSON)])
        let remoteBundle = WebSubmissionAssetsBundle(forms: [formId: WebSubmissionFormAsset(peerJSON: remoteJSON)])
        let outcome = WebSubmissionLanSync.merge(local: localBundle, remote: remoteBundle)
        XCTAssertTrue(outcome.changedLocal)

        // 2. applyToLocal() actualiza el coevaluaciones.json existente en disco (antes lo saltaba si existía)
        WebSubmissionLanSync.applyToLocal(outcome.merged, baseFolder: dir)
        let reloaded = WebPeerEvaluationStore(fileURL: localStore.fileURL)
        XCTAssertEqual(reloaded.allEvaluations.count, 3)
        let aA = try XCTUnwrap(reloaded.allEvaluations.first { $0.evaluatorAlias == "aA" && $0.targetStudentId == 1 })
        XCTAssertEqual(aA.answers.first?.numberValue, 4)
    }
}
