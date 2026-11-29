import Foundation
import XCTest
@testable import MiGestorKMPMac

final class LearningSituationDocumentImportTests: XCTestCase {
    /// Estas pruebas leen los Word reales del docente (Escritorio o Documentos). Cambian
    /// cuando él edita sus documentos, así que solo corren si se piden:
    /// `TEST_RUNNER_MIGESTOR_PERSONAL_DOCS=1 xcodebuild test …` (o la variable en el esquema).
    private func requirePersonalDocuments() throws {
        guard ProcessInfo.processInfo.environment["MIGESTOR_PERSONAL_DOCS"] == "1" else {
            throw XCTSkip("Lee documentos personales del docente. Activar con MIGESTOR_PERSONAL_DOCS=1.")
        }
    }

    func testAssessmentChecklistIgnoresNarrativeParagraphsWhenTableProvidesItems() throws {
        let docxURL = try makeAssessmentInstrumentDocx()
        defer { try? FileManager.default.removeItem(at: docxURL.deletingLastPathComponent()) }

        let data = try Data(contentsOf: docxURL)
        let draft = try LearningSituationAssessmentInstrumentsImportService().preview(
            from: docxURL,
            data: data
        )
        let instrument = try XCTUnwrap(draft.instruments.first)

        XCTAssertEqual(
            instrument.checklistItems.map(\.title),
            ["Safety", "Technical control", "Cooperation", "Autonomy"]
        )
        XCTAssertEqual(instrument.weightPercent, 100)
        XCTAssertEqual(instrument.scoreStrategy, .checklistProportional)
        XCTAssertTrue(instrument.countsTowardAverage)
        XCTAssertEqual(draft.instruments.count, 1)
    }

    // MARK: - Pasaporte por paradas

    private func paragraph(_ text: String, style: String? = nil) -> String {
        let estilo = style.map { "<w:pPr><w:pStyle w:val=\"\($0)\"/></w:pPr>" } ?? ""
        return "<w:p>\(estilo)<w:r><w:t xml:space=\"preserve\">\(text)</w:t></w:r></w:p>"
    }

    func testPassportDocumentImportsEveryStopAndQuestion() throws {
        let body = [
            paragraph("Mi Pasaporte de progreso — SA 9: Prueba", style: "Heading1"),
            paragraph("Educación Física — 1.º de Bachillerato · Curso 2026–2027", style: "Heading2"),
            paragraph("Technical Passport · Es tuyo: no se entrega ni se califica."),
            paragraph("Nombre y apellidos: ______________ Grupo: _____"),
            paragraph("¿Para qué sirve?", style: "Heading3"),
            paragraph("Cuatro paradas cortas en clase (2–4 minutos): escribe poco y en concreto."),
            paragraph("Parada 1 · U01 — Mi punto de partida", style: "Heading3"),
            paragraph("Mi mejor reto de hoy: ☐ 10 con mi mano buena ☐ 20 seguidos"),
            paragraph("Lo que más me cuesta: ☐ agarre de derecha ☐ agarre de revés ☐ otro: __________"),
            paragraph("Una cosa que quiero mejorar: ______________________"),
            paragraph("Parada 2 · U03 — Nuestro mejor rally", style: "Heading3"),
            paragraph("Nuestro mejor Rally Length: _____ golpes (reto: 16)"),
            paragraph("Parada 3 · U07 — A mitad de camino", style: "Heading3"),
            paragraph("Un error que he corregido: antes __________ → ahora __________"),
            paragraph("Mi semáforo de hoy:"),
            paragraph("Técnica: ☐ rojo ☐ ámbar ☐ verde"),
            paragraph("Fair play: ☐ rojo ☐ ámbar ☐ verde"),
            paragraph("Parada 4 · U12 — Mi balance", style: "Heading3"),
            paragraph("Mi siguiente paso en bádminton: ______________"),
            paragraph("Después de la última sesión: tienes 48 horas para rellenar la autoevaluación."),
        ].joined(separator: "\n")
        let docxURL = try makeDocx(named: "pasaporte", body: body)
        defer { try? FileManager.default.removeItem(at: docxURL.deletingLastPathComponent()) }

        let draft = try LearningSituationAssessmentInstrumentsImportService().preview(
            from: docxURL,
            data: Data(contentsOf: docxURL)
        )

        XCTAssertEqual(draft.instruments.count, 1)
        let pasaporte = try XCTUnwrap(draft.instruments.first)
        XCTAssertEqual(pasaporte.title, "Mi Pasaporte de progreso — SA 9: Prueba")
        XCTAssertEqual(pasaporte.kind, .quizQuestions)
        XCTAssertEqual(pasaporte.scoreStrategy, AssessmentInstrumentScoreStrategy.none)
        XCTAssertFalse(pasaporte.countsTowardAverage)
        XCTAssertTrue(pasaporte.isSelected)
        XCTAssertEqual(pasaporte.quizQuestions.map(\.questionText), [
            "Parada 1: U01 — Mi punto de partida · Mi mejor reto de hoy",
            "Parada 1: U01 — Mi punto de partida · Lo que más me cuesta",
            "Parada 1: U01 — Mi punto de partida · Lo que más me cuesta (otro)",
            "Parada 1: U01 — Mi punto de partida · Una cosa que quiero mejorar",
            "Parada 2: U03 — Nuestro mejor rally · Nuestro mejor Rally Length: … golpes (reto: 16)",
            "Parada 3: U07 — A mitad de camino · Un error que he corregido: antes … → ahora",
            "Parada 3: U07 — A mitad de camino · Mi semáforo de hoy: Técnica",
            "Parada 3: U07 — A mitad de camino · Mi semáforo de hoy: Fair play",
            "Parada 4: U12 — Mi balance · Mi siguiente paso en bádminton",
        ])
        XCTAssertEqual(pasaporte.quizQuestions[1].options, ["agarre de derecha", "agarre de revés", "Otro"])
        XCTAssertEqual(pasaporte.quizQuestions[6].options, ["rojo", "ámbar", "verde"])
        XCTAssertTrue(pasaporte.quizQuestions[3].options.isEmpty)

        // Al publicarlo en modo Pasaporte salen las cuatro paradas.
        let reparto = WebPassportSections.split(
            titles: pasaporte.quizQuestions.map(\.questionText),
            fallbackTitle: pasaporte.title
        )
        XCTAssertEqual(reparto.stops.map(\.title), [
            "Parada 1: U01 — Mi punto de partida",
            "Parada 2: U03 — Nuestro mejor rally",
            "Parada 3: U07 — A mitad de camino",
            "Parada 4: U12 — Mi balance",
        ])
    }

    func testPassportSectionWithoutStopsWarnsInsteadOfCreatingOneCheckbox() throws {
        let body = [
            paragraph("1. Rúbrica de juego - CE 2.2 - 100%"),
            "<w:tbl><w:tr><w:tc><w:p><w:r><w:t>Indicador</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>1</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>2</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>3</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>4</w:t></w:r></w:p></w:tc></w:tr><w:tr><w:tc><w:p><w:r><w:t>Decisiones</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>a</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>b</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>c</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>d</w:t></w:r></w:p></w:tc></w:tr></w:tbl>",
            paragraph("2. El Pasaporte técnico: material del alumnado, sin peso"),
            paragraph("El Pasaporte acompaña al alumnado en cuatro paradas breves para que reflexione sobre su progreso."),
        ].joined(separator: "\n")
        let docxURL = try makeDocx(named: "instrumentos-con-pasaporte", body: body)
        defer { try? FileManager.default.removeItem(at: docxURL.deletingLastPathComponent()) }

        let draft = try LearningSituationAssessmentInstrumentsImportService().preview(
            from: docxURL,
            data: Data(contentsOf: docxURL)
        )

        XCTAssertEqual(draft.instruments.map(\.title), ["Rúbrica de juego"])
        XCTAssertTrue(draft.warnings.contains { $0.contains("no trae paradas") })
        XCTAssertFalse(draft.warnings.contains { $0.contains("No se ha podido interpretar") })
    }

    private func tableXML(_ rows: [[String]]) -> String {
        let body = rows.map { row in
            "<w:tr>" + row.map { "<w:tc><w:p><w:r><w:t xml:space=\"preserve\">\($0)</w:t></w:r></w:p></w:tc>" }.joined() + "</w:tr>"
        }.joined()
        return "<w:tbl>\(body)</w:tbl>"
    }

    /// Un instrumento de observación con varias tablas repetía `obs_i0`… y el id del ítem
    /// chocaba con UNIQUE al crear la columna en el Cuaderno.
    func testObservationInstrumentWithSeveralTablesGetsUniqueFieldKeys() throws {
        let body = [
            paragraph("1. Teacher observation grid - CE 2.1 - 20%"),
            tableXML([["Indicador", "1", "2", "3", "4"], ["Postura", "a", "b", "c", "d"], ["Equilibrio", "a", "b", "c", "d"]]),
            tableXML([["Indicador", "1", "2", "3", "4"], ["Diálogo", "a", "b", "c", "d"], ["Roles", "a", "b", "c", "d"]]),
        ].joined(separator: "\n")
        let docxURL = try makeDocx(named: "observacion-varias-tablas", body: body)
        defer { try? FileManager.default.removeItem(at: docxURL.deletingLastPathComponent()) }

        let draft = try LearningSituationAssessmentInstrumentsImportService().preview(
            from: docxURL,
            data: Data(contentsOf: docxURL)
        )
        let instrument = try XCTUnwrap(draft.instruments.first)

        XCTAssertEqual(instrument.observationFields.map(\.title), ["Postura", "Equilibrio", "Diálogo", "Roles"])
        XCTAssertEqual(instrument.observationFields.compactMap(\.key), ["obs_i0", "obs_i1", "obs_i2", "obs_i3"])
    }

    /// Dos rejillas sesión × indicador en el mismo instrumento siguen la numeración de
    /// sesiones y conservan la forma `obs_s<N>_i<M>` que agrupa la nota en KMP.
    func testSessionGridsInSeveralTablesContinueSessionNumbering() throws {
        let header = ["Alumno/a", "Momento", "Postura", "Diálogo", "Nota (1-4)"]
        let body = [
            paragraph("1. Teacher observation grid - CE 2.1 - 20%"),
            tableXML([header, ["", "U03", "", "", ""], ["", "U04", "", "", ""]]),
            tableXML([header, ["", "U05", "", "", ""]]),
        ].joined(separator: "\n")
        let docxURL = try makeDocx(named: "observacion-sesiones-varias-tablas", body: body)
        defer { try? FileManager.default.removeItem(at: docxURL.deletingLastPathComponent()) }

        let draft = try LearningSituationAssessmentInstrumentsImportService().preview(
            from: docxURL,
            data: Data(contentsOf: docxURL)
        )
        let keys = try XCTUnwrap(draft.instruments.first).observationFields.compactMap(\.key)

        XCTAssertEqual(keys, ["obs_s0_i0", "obs_s0_i1", "obs_s1_i0", "obs_s1_i1", "obs_s2_i0", "obs_s2_i1"])
    }

    func testSeveralWordDocumentsMergeIntoOneReview() throws {
        let instrumentos = try makeDocx(named: "instrumentos", body: [
            paragraph("1. Rúbrica de juego - CE 2.2 - 100%"),
            "<w:tbl><w:tr><w:tc><w:p><w:r><w:t>Indicador</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>1</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>2</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>3</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>4</w:t></w:r></w:p></w:tc></w:tr><w:tr><w:tc><w:p><w:r><w:t>Decisiones</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>a</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>b</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>c</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>d</w:t></w:r></w:p></w:tc></w:tr></w:tbl>",
            paragraph("2. El Pasaporte técnico: material del alumnado, sin peso"),
            paragraph("El Pasaporte acompaña al alumnado en cuatro paradas breves para que reflexione sobre su progreso."),
        ].joined(separator: "\n"))
        let pasaporte = try makeDocx(named: "pasaporte", body: [
            paragraph("Mi Pasaporte de progreso — SA 9", style: "Heading1"),
            paragraph("Parada 1 · Inicio", style: "Heading3"),
            paragraph("Una cosa que quiero mejorar: ______________"),
        ].joined(separator: "\n"))
        defer {
            try? FileManager.default.removeItem(at: instrumentos.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: pasaporte.deletingLastPathComponent())
        }
        let servicio = LearningSituationAssessmentInstrumentsImportService()
        let borradorInstrumentos = try servicio.preview(from: instrumentos, data: Data(contentsOf: instrumentos))
        let borradorPasaporte = try servicio.preview(from: pasaporte, data: Data(contentsOf: pasaporte))

        // Un solo Word: igual que antes.
        let solo = try XCTUnwrap(LearningSituationAssessmentImportDraft.merged([borradorInstrumentos]))
        XCTAssertEqual(solo.id, borradorInstrumentos.id)
        XCTAssertTrue(solo.warnings.contains { $0.contains("no trae paradas") })

        let junto = try XCTUnwrap(LearningSituationAssessmentImportDraft.merged([borradorInstrumentos, borradorPasaporte]))
        XCTAssertEqual(junto.instruments.map(\.title), ["Rúbrica de juego", "Mi Pasaporte de progreso — SA 9"])
        XCTAssertEqual(junto.sourceFileName, "\(instrumentos.lastPathComponent) + \(pasaporte.lastPathComponent)")
        XCTAssertFalse(junto.warnings.contains { $0.contains("no trae paradas") })
        XCTAssertNil(LearningSituationAssessmentImportDraft.merged([]))
    }

    func testEnglishPassportWithStopsImports() throws {
        let docxURL = try makeDocx(named: "passport-en", body: [
            paragraph("My Progress Passport — SA 9", style: "Heading1"),
            paragraph("Technical Passport · It is yours: it is not handed in or marked."),
            paragraph("Stop 1 · U01 — My starting point", style: "Heading3"),
            paragraph("What I find hardest: ☐ forehand grip ☐ backhand grip ☐ other: __________"),
            paragraph("My traffic light today:"),
            paragraph("Technique: ☐ red ☐ amber ☐ green"),
            paragraph("Stop 2 · U03 — Our best rally", style: "Heading3"),
            paragraph("What I will try next time: ______________"),
        ].joined(separator: "\n"))
        defer { try? FileManager.default.removeItem(at: docxURL.deletingLastPathComponent()) }

        let draft = try LearningSituationAssessmentInstrumentsImportService().preview(
            from: docxURL,
            data: Data(contentsOf: docxURL)
        )

        let passport = try XCTUnwrap(draft.instruments.first)
        XCTAssertEqual(draft.instruments.count, 1)
        XCTAssertEqual(passport.quizQuestions.map(\.questionText), [
            "Stop 1: U01 — My starting point · What I find hardest",
            "Stop 1: U01 — My starting point · What I find hardest (other)",
            "Stop 1: U01 — My starting point · My traffic light today: Technique",
            "Stop 2: U03 — Our best rally · What I will try next time",
        ])
        XCTAssertEqual(passport.quizQuestions[0].options, ["forehand grip", "backhand grip", "Other"])
    }

    func testPassportChecklistWithCheckboxesStaysAChecklist() throws {
        let body = [
            paragraph("1. Pasaporte saludable - checklist"),
            paragraph("☐ Me hidrato antes de clase ☐ Caliento 10 minutos"),
        ].joined(separator: "\n")
        let docxURL = try makeDocx(named: "pasaporte-checklist", body: body)
        defer { try? FileManager.default.removeItem(at: docxURL.deletingLastPathComponent()) }

        let draft = try LearningSituationAssessmentInstrumentsImportService().preview(
            from: docxURL,
            data: Data(contentsOf: docxURL)
        )

        let instrumento = try XCTUnwrap(draft.instruments.first)
        XCTAssertEqual(instrumento.kind, .checklist)
        XCTAssertEqual(instrumento.checklistItems.map(\.title), ["Me hidrato antes de clase", "Caliento 10 minutos"])
    }

    func testStudentSelfAssessmentWithoutOpenQuestionsDoesNotGenerateOpenQuestions() throws {
        let docxURL = try makeStudentAssessmentDocx(includeOpenQuestions: false)
        defer { try? FileManager.default.removeItem(at: docxURL.deletingLastPathComponent()) }

        let data = try Data(contentsOf: docxURL)
        let draft = try LearningSituationAssessmentInstrumentsImportService().preview(
            from: docxURL,
            data: data
        )
        let instrument = try XCTUnwrap(draft.instruments.first)

        XCTAssertEqual(instrument.kind, .selfAssessment)
        XCTAssertEqual(instrument.weightPercent, 25)
        XCTAssertEqual(instrument.rubric?.criteria.count, 2)
        XCTAssertTrue(instrument.quizQuestions.isEmpty, "Metadata line with slash ('E08 / U12') must not produce spurious quizQuestions")
        XCTAssertTrue(instrument.note?.contains("Momentos de recogida") == true)
        XCTAssertTrue(instrument.note?.contains("Lo rellena el alumnado (25%)") == true)
        XCTAssertFalse(instrument.note?.contains("Las 0 preguntas abiertas") == true)
    }

    func testStudentSelfAssessmentWithOpenQuestionsParsesOnlyReflectionQuestions() throws {
        let docxURL = try makeStudentAssessmentDocx(includeOpenQuestions: true)
        defer { try? FileManager.default.removeItem(at: docxURL.deletingLastPathComponent()) }

        let data = try Data(contentsOf: docxURL)
        let draft = try LearningSituationAssessmentInstrumentsImportService().preview(
            from: docxURL,
            data: data
        )
        let instrument = try XCTUnwrap(draft.instruments.first)

        XCTAssertEqual(instrument.kind, .selfAssessment)
        XCTAssertEqual(instrument.weightPercent, 25)
        XCTAssertEqual(instrument.rubric?.criteria.count, 2)
        XCTAssertEqual(instrument.quizQuestions.count, 2)
        XCTAssertEqual(instrument.quizQuestions[0].questionText, "¿Qué aspecto de tu juego has mejorado más?")
        XCTAssertTrue(instrument.quizQuestions[0].options.isEmpty)
        XCTAssertEqual(instrument.quizQuestions[1].questionText, "¿Qué ayuda diste a tu compañero/a durante los partidos?")
        XCTAssertTrue(instrument.quizQuestions[1].options.isEmpty)
        XCTAssertTrue(instrument.note?.contains("Momentos de recogida") == true)
        XCTAssertTrue(instrument.note?.contains("Las 2 preguntas abiertas no puntúan") == true)
    }

    func testHockeyRubricImportsWithStopwatchCutsAndVisualKeysFromBothDocuments() throws {
        let service = LearningSituationAssessmentInstrumentsImportService()
        let instrumentosBody = [
            paragraph("SA 2: Hockey - Instrumentos de evaluación", style: "Heading1"),
            paragraph("2. Rúbrica Analítica de Técnica con Implemento (visual y con cronómetro) - CE 2.2 - 34%"),
            """
            <w:tbl>
              <w:tr><w:tc><w:p><w:r><w:t>Criterio</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Nivel 1 (1.0-4.9)</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Nivel 2 (5.0-6.9)</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Nivel 3 (7.0-8.9)</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Nivel 4 (9.0-10.0)</w:t></w:r></w:p></w:tc></w:tr>
              <w:tr><w:tc><w:p><w:r><w:t>Tiempo total del circuito (ida, pared y vuelta) (25 %)</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>18 s o más, o no completa el recorrido de ida y vuelta.</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>De 15 a 18 s.</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>De 12 a 15 s.</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Menos de 12 s sin derribar ni saltarse conos.</w:t></w:r></w:p></w:tc></w:tr>
              <w:tr><w:tc><w:p><w:r><w:t>Slalom de ida en 4 conos (30 cm) con cara plana (25 %)</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Toca la bola con la cara redondeada o se salta conos del slalom.</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Usa la cara plana pero derriba algún cono o pierde el control en los giros estrechos (30 cm).</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Supera los 4 conos a 30 cm usando solo la cara plana y sin tocarlos.</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Slalom rápido y fluido en los 4 conos a 30 cm con cambios limpios de mano y bola pegada al stick.</w:t></w:r></w:p></w:tc></w:tr>
              <w:tr><w:tc><w:p><w:r><w:t>Pase push a la pared y control tras rebote (25 %)</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Golpea seco levantando el stick o el pase no llega a rebotar en la pared.</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Empuja a la pared pero la bola se le escapa al volver y tiene que perseguirla.</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Pase push raso a la pared y recepción amortiguada con la cara plana en 1-2 toques.</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Push firme y tenso a la pared con control orientado tras el rebote que enlaza directo con el regreso.</w:t></w:r></w:p></w:tc></w:tr>
              <w:tr><w:tc><w:p><w:r><w:t>Vuelta al slalom y finalización antes de la línea de inicio (25 %)</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>No completa el slalom de vuelta o pierde la bola antes de llegar.</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Completa la vuelta pero no frena a tiempo y la bola rebasa suelta la línea de inicio.</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Completa el slalom de vuelta y detiene la bola controlada justo antes de la línea de inicio.</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Vuelta rápida sin tocar los 4 conos y parada en seco sobre la zona previa a la línea de inicio.</w:t></w:r></w:p></w:tc></w:tr>
            </w:tbl>
            """
        ].joined(separator: "\n")
        let instrumentosURL = try makeDocx(named: "hockey-instrumentos", body: instrumentosBody)
        defer { try? FileManager.default.removeItem(at: instrumentosURL.deletingLastPathComponent()) }

        let draft = try service.preview(from: instrumentosURL, data: Data(contentsOf: instrumentosURL))
        let rubric = try XCTUnwrap(draft.instruments.first?.rubric)
        XCTAssertEqual(rubric.criteria.count, 4)
        XCTAssertEqual(rubric.criteria.map(\.timingConfig), ["lower;12.0;15.0;18.0", nil, nil, nil])
        XCTAssertEqual(rubric.criteria.map(\.visualKey), [
            nil,
            "hockey.dribble_flat_face",
            "hockey.push_flick",
            "hockey.shot_on_goal"
        ])

        let standaloneBody = [
            paragraph("Rúbrica visual de técnica · Hockey", style: "Heading1"),
            paragraph("SA 2 · Hockey (4º ESO) · CE 2.2 · Colegio Sagrado Corazón (Mislata) · Curso 2026-2027"),
            paragraph("1. Tiempo total del circuito (ida, pared y vuelta)   25 %"),
            "<w:tbl><w:tr><w:tc><w:p><w:r><w:t>1  Nivel 1 (1.0-4.9) 1 punto</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>2  Nivel 2 (5.0-6.9) 2 puntos</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>3  Nivel 3 (7.0-8.9) 3 puntos</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>4  Nivel 4 (9.0-10.0) 4 puntos</w:t></w:r></w:p></w:tc></w:tr><w:tr><w:tc><w:p><w:r><w:t>18 s o más, o no completa el recorrido de ida y vuelta.</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>De 15 a 18 s.</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>De 12 a 15 s.</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Menos de 12 s sin derribar ni saltarse conos.</w:t></w:r></w:p></w:tc></w:tr></w:tbl>",
            paragraph("2. Slalom de ida en 4 conos (30 cm) con cara plana   25 %"),
            "<w:tbl><w:tr><w:tc><w:p><w:r><w:t>1  Nivel 1 (1.0-4.9) 1 punto</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>2  Nivel 2 (5.0-6.9) 2 puntos</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>3  Nivel 3 (7.0-8.9) 3 puntos</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>4  Nivel 4 (9.0-10.0) 4 puntos</w:t></w:r></w:p></w:tc></w:tr><w:tr><w:tc><w:p><w:r><w:t>Toca la bola con la cara redondeada o se salta conos del slalom.</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Usa la cara plana pero derriba algún cono o pierde el control en los giros estrechos (30 cm).</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Supera los 4 conos a 30 cm usando solo la cara plana y sin tocarlos.</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Slalom rápido y fluido en los 4 conos a 30 cm con cambios limpios de mano y bola pegada al stick.</w:t></w:r></w:p></w:tc></w:tr></w:tbl>",
            paragraph("3. Pase push a la pared y control tras rebote   25 %"),
            "<w:tbl><w:tr><w:tc><w:p><w:r><w:t>1  Nivel 1 (1.0-4.9) 1 punto</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>2  Nivel 2 (5.0-6.9) 2 puntos</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>3  Nivel 3 (7.0-8.9) 3 puntos</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>4  Nivel 4 (9.0-10.0) 4 puntos</w:t></w:r></w:p></w:tc></w:tr><w:tr><w:tc><w:p><w:r><w:t>Golpea seco levantando el stick o el pase no llega a rebotar en la pared.</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Empuja a la pared pero la bola se le escapa al volver y tiene que perseguirla.</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Pase push raso a la pared y recepción amortiguada con la cara plana en 1-2 toques.</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Push firme y tenso a la pared con control orientado tras el rebote que enlaza directo con el regreso.</w:t></w:r></w:p></w:tc></w:tr></w:tbl>",
            paragraph("4. Vuelta al slalom y finalización antes de la línea de inicio   25 %"),
            "<w:tbl><w:tr><w:tc><w:p><w:r><w:t>1  Nivel 1 (1.0-4.9) 1 punto</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>2  Nivel 2 (5.0-6.9) 2 puntos</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>3  Nivel 3 (7.0-8.9) 3 puntos</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>4  Nivel 4 (9.0-10.0) 4 puntos</w:t></w:r></w:p></w:tc></w:tr><w:tr><w:tc><w:p><w:r><w:t>No completa el slalom de vuelta o pierde la bola antes de llegar.</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Completa la vuelta pero no frena a tiempo y la bola rebasa suelta la línea de inicio.</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Completa el slalom de vuelta y detiene la bola controlada justo antes de la línea de inicio.</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Vuelta rápida sin tocar los 4 conos y parada en seco sobre la zona previa a la línea de inicio.</w:t></w:r></w:p></w:tc></w:tr></w:tbl>"
        ].joined(separator: "\n")
        let standaloneURL = try makeDocx(named: "rubrica-visual-hockey", body: standaloneBody)
        defer { try? FileManager.default.removeItem(at: standaloneURL.deletingLastPathComponent()) }

        let standaloneDraft = try service.preview(from: standaloneURL, data: Data(contentsOf: standaloneURL))
        let standaloneInstrument = try XCTUnwrap(standaloneDraft.instruments.first)
        XCTAssertEqual(standaloneDraft.instruments.count, 1)
        XCTAssertEqual(standaloneInstrument.title, "Rúbrica visual de técnica · Hockey")
        XCTAssertEqual(standaloneInstrument.criterionLabel, "CE 2.2")
        XCTAssertEqual(standaloneInstrument.kind, .rubric)
        let standaloneRubric = try XCTUnwrap(standaloneInstrument.rubric)
        XCTAssertEqual(standaloneRubric.criteria.map(\.title), [
            "Tiempo total del circuito (ida, pared y vuelta)",
            "Slalom de ida en 4 conos (30 cm) con cara plana",
            "Pase push a la pared y control tras rebote",
            "Vuelta al slalom y finalización antes de la línea de inicio"
        ])
        XCTAssertEqual(standaloneRubric.criteria.map(\.timingConfig), ["lower;12.0;15.0;18.0", nil, nil, nil])
        XCTAssertEqual(standaloneRubric.criteria.map(\.visualKey), [
            nil,
            "hockey.dribble_flat_face",
            "hockey.push_flick",
            "hockey.shot_on_goal"
        ])
    }

    func testDevelopmentPayloadDecodesV1V2AndCorruptInputWithoutCrashing() throws {
        let section = LearningSituationSessionSectionDraft(title: "Bloque", lines: ["0'-10' · Entrada · Actividad"])
        let legacy = String(data: try JSONEncoder().encode([section]), encoding: .utf8)!
        let v1 = LearningSituationSessionDevelopmentPayload.decode(from: legacy)
        XCTAssertEqual(v1?.schemaVersion, 1)
        XCTAssertEqual(v1?.sections.first?.title, "Bloque")

        let legacyObject = #"{"schemaVersion":3,"sections":[{"id":"00000000-0000-0000-0000-000000000001","title":"Legacy block","lines":["Legacy line"]}],"activities":[{"id":"00000000-0000-0000-0000-000000000002","activityKey":"W01-L-01","activityType":"core","plannedMinutes":10,"timeLabel":"0'-10'","phase":"Entry","activity":"Legacy activity","studentInstructions":"Legacy instruction","studentActions":"Legacy output"}]}"#
        let v3 = LearningSituationSessionDevelopmentPayload.decode(from: legacyObject)
        XCTAssertEqual(v3?.schemaVersion, 3)
        XCTAssertEqual(v3?.activities.first?.activityKey, "W01-L-01")
        XCTAssertEqual(v3?.activities.first?.studentActions, "Legacy output")

        let activity = LearningSituationSessionActivityDraft(
            activityKey: "W01-L-03", plannedMinutes: 50, timeLabel: "25′–75′", phase: "Main",
            activity: "Training principles jigsaw", purpose: "Purpose", organisation: "Groups", setup: "Set-up",
            teacherActions: "Teacher narrative", studentInstructions: "Instructions",
            studentActions: "Student output", timingBreakdown: "Timing",
            clilFocus: "CLIL", evidence: "Evidence", materials: "Materials",
            adaptations: "Adaptations", slowGroupPlan: "If slow", fastGroupExtension: "If ahead",
            prepares: "Activate the prior learning.", consolidates: "Retrieve the long-block evidence."
        )
        let payload = LearningSituationSessionDevelopmentPayload(
            organisation: "Eight groups", coreKnowledge: "FITT-PV", assessment: "Health Passport",
            sections: [], activities: [activity], guidingQuestions: ["What changed?"], closure: "Exit note"
        )
        let v2JSON = String(data: try JSONEncoder().encode(payload), encoding: .utf8)!
        XCTAssertTrue(v2JSON.contains("session-plan-v2"))
        XCTAssertTrue(v2JSON.contains("\"teacherNarrative\""))
        XCTAssertTrue(v2JSON.contains("\"prepares\""))
        XCTAssertTrue(v2JSON.contains("\"consolidates\""))
        let v2 = LearningSituationSessionDevelopmentPayload.decode(from: v2JSON)
        XCTAssertEqual(v2?.activities.first?.activityKey, "W01-L-03")
        XCTAssertEqual(v2?.activities.first?.prepares, "Activate the prior learning.")
        XCTAssertEqual(v2?.activities.first?.consolidates, "Retrieve the long-block evidence.")
        XCTAssertEqual(v2?.guidingQuestions, ["What changed?"])
        XCTAssertNil(LearningSituationSessionDevelopmentPayload.decode(from: "{not-json"))
    }

    func testFormatCActivityMismatchWarnsAndKeepsQuickViewRows() throws {
        let blocks: [WordDocumentBlock] = [
            .paragraph("Session 1 - Double (90 minutes) — Week 1"),
            .paragraph("Specific objective: Keep the task safe."),
            .paragraph("QUICK VIEW"),
            .table([
                ["Time", "Activity ID", "Type", "Minutes", "Phase", "Activity", "Student output"],
                ["0′–10′", "W01-L-01", "setup", "10", "Entry", "Briefing", "Quick View output"]
            ]),
            .paragraph("ACTIVITY DETAILS"),
            .paragraph("Activity W01-L-01 — Briefing"),
            .paragraph("Purpose: First detail must win."),
            .paragraph("Activity W01-L-01 — Briefing duplicate"),
            .paragraph("Student output: Injected duplicate output."),
            .paragraph("Activity W01-L-99 — Unknown"),
            .paragraph("Purpose: Must not create a second row."),
            .paragraph("GUIDING QUESTIONS AND CLOSURE"),
            .paragraph("Ask one question."),
            .paragraph("Close with one evidence note.")
        ]

        let draft = try LearningSituationSessionSequenceDocumentImportService().preview(
            blocks: blocks, data: Data("mismatch".utf8), url: URL(fileURLWithPath: "/tmp/format-c-mismatch.docx")
        )
        XCTAssertEqual(draft.plans.count, 1)
        XCTAssertEqual(draft.plans.first?.activities.map(\.activityKey), ["W01-L-01"])
        XCTAssertEqual(draft.plans.first?.activities.first?.purpose, "First detail must win.")
        XCTAssertEqual(draft.plans.first?.activities.first?.studentActions, "Quick View output")
        XCTAssertTrue(draft.warnings.contains { $0.contains("W01-L-99") })
        XCTAssertTrue(draft.warnings.contains { $0.contains("duplicado en ACTIVITY DETAILS") })
        XCTAssertEqual(draft.plans.first?.guidingQuestions, ["Ask one question."])
        XCTAssertEqual(draft.plans.first?.closure, "Close with one evidence note.")
    }

    func testLegacyFormatCBlockIDMismatchStillWarns() throws {
        let blocks: [WordDocumentBlock] = [
            .paragraph("Session 1 - Simple (30 minutes) — Legacy validation"),
            .paragraph("QUICK VIEW"),
            .table([
                ["Time", "Activity ID", "Type", "Minutes", "Phase", "Activity"],
                ["0′–10′", "W01-L-01", "setup", "10", "Entry", "Legacy activity"]
            ])
        ]

        let draft = try LearningSituationSessionSequenceDocumentImportService().preview(
            blocks: blocks,
            data: Data("legacy-block-id-mismatch".utf8),
            url: URL(fileURLWithPath: "/tmp/legacy-block-id-mismatch.docx")
        )

        XCTAssertTrue(draft.warnings.contains { $0.contains("W01-L-01") && $0.contains("no corresponde al bloque") })
    }

    func testRouteAwareFormatCAcceptsRouteActivityIDsWithoutLegacyBlockWarnings() throws {
        func routeSession(activityID: String, title: String) -> [WordDocumentBlock] {
            [
                .paragraph("Session 1 - SHORT (30 minutes) — \(title)"),
                .paragraph("QUICK VIEW"),
                .table([
                    ["Time", "Activity ID", "Type", "Minutes", "Phase", "Activity"],
                    ["0′–30′", activityID, "core", "30", "Main", "Route activity"]
                ]),
                .paragraph("ACTIVITY DETAILS"),
                .paragraph("Activity \(activityID) — Route activity"),
                .paragraph("Purpose: Keep the route-specific activity.")
            ]
        }

        let blocks: [WordDocumentBlock] = [
            .paragraph("ROUTE OPTION: shortFirst")
        ] + routeSession(activityID: "SF-S1-A01", title: "Short-first route") + [
            .paragraph("ROUTE OPTION: longFirst")
        ] + routeSession(activityID: "LF-S1-A01", title: "Long-first route")

        let draft = try LearningSituationSessionSequenceDocumentImportService().preview(
            blocks: blocks,
            data: Data("route-aware-activity-ids".utf8),
            url: URL(fileURLWithPath: "/tmp/route-aware-activity-ids.docx")
        )

        XCTAssertEqual(draft.routeVariants.count, 2)
        XCTAssertEqual(draft.routeVariants[.shortFirst]?.first?.activities.map(\.activityKey), ["SF-S1-A01"])
        XCTAssertEqual(draft.routeVariants[.longFirst]?.first?.activities.map(\.activityKey), ["LF-S1-A01"])
        XCTAssertFalse(draft.warnings.contains { $0.contains("no corresponde") })
    }

    func testFormatCAcceptsMultilineLabelsAndHeaderlessFichaTables() throws {
        let blocks: [WordDocumentBlock] = [
            .paragraph("Session 1 - Double (90 minutes) — Week 1"),
            .paragraph("Specific objective"),
            .paragraph("Keep the task safe."),
            .table([
                ["Materials", "Cones and passports"],
                ["Group organisation", "Pairs"],
                ["Assessment", "Health Passport record"]
            ]),
            .paragraph("QUICK VIEW"),
            .table([
                ["Time", "Activity ID", "Type", "Minutes", "Phase", "Activity", "Student output"],
                ["0′–10′", "W01-L-01", "setup", "10", "Entry", "Briefing", "One completed record"]
            ]),
            .paragraph("ACTIVITY DETAILS"),
            .paragraph("Activity W01-L-01"),
            .paragraph("Purpose"),
            .paragraph("Establish a safe baseline."),
            .paragraph("Instructions for students:"),
            .paragraph("Listen, record and swap roles."),
            .paragraph("Prepares: Rehearse the long-block vocabulary."),
            .paragraph("Consolidates: Record the evidence in the passport.")
        ]

        let draft = try LearningSituationSessionSequenceDocumentImportService().preview(
            blocks: blocks, data: Data("format-c-multiline".utf8), url: URL(fileURLWithPath: "/tmp/format-c-multiline.docx")
        )
        let plan = try XCTUnwrap(draft.plans.first)
        XCTAssertEqual(plan.objective, "Keep the task safe.")
        XCTAssertEqual(plan.material, "Cones and passports")
        XCTAssertEqual(plan.organisation, "Pairs")
        XCTAssertEqual(plan.assessment, "Health Passport record")
        XCTAssertEqual(plan.activities.first?.studentActions, "One completed record")
        XCTAssertEqual(plan.activities.first?.studentInstructions, "Listen, record and swap roles.")
        XCTAssertEqual(plan.activities.first?.purpose, "Establish a safe baseline.")
        XCTAssertEqual(plan.activities.first?.prepares, "Rehearse the long-block vocabulary.")
        XCTAssertEqual(plan.activities.first?.consolidates, "Record the evidence in the passport.")
    }

    func testDurationLineMarksSessionAsDoubleWhenHeaderHasNoType() throws {
        let blocks: [WordDocumentBlock] = [
            .paragraph("Sesión S01 · Gimnasia · Equilibrios y giros"),
            .paragraph("Objetivo de hoy: mantener 4 equilibrios estáticos."),
            .paragraph("1. Explicación inicial · 4 minutos"),
            .paragraph("Presentamos los roles de ayuda."),
            .paragraph("Duración útil: 60 minutos (sesión doble · turno de mañana)"),
            .paragraph("Sesión S02 · Acrosport de pie · Figuras en parejas"),
            .paragraph("Objetivo de hoy: construir 3 figuras de pareja."),
            .paragraph("1. Explicación inicial · 4 minutos"),
            .paragraph("Recordamos la señal de desmontaje.")
        ]

        let draft = try LearningSituationSessionSequenceDocumentImportService().preview(
            blocks: blocks, data: Data("duration-double".utf8), url: URL(fileURLWithPath: "/tmp/duration-double.docx")
        )

        XCTAssertEqual(draft.plans.map(\.sessionType), ["Doble", "Simple"])
        XCTAssertEqual(draft.plans.first?.effectiveMinutes, 60)
    }

    func testParagraphSessionSplitsFichaAndTurnsNumberedPhasesIntoActivities() throws {
        let draft = try LearningSituationSessionSequenceDocumentImportService().preview(
            blocks: Self.tavernesSessionBlocks, data: Data("tavernes-phases".utf8), url: URL(fileURLWithPath: "/tmp/tavernes-phases.docx")
        )

        let plan = try XCTUnwrap(draft.plans.first)
        XCTAssertEqual(plan.objective, "al terminar, el alumnado será capaz de mantener 4 equilibrios estáticos.")
        XCTAssertEqual(plan.material, "pabellón; 2 bancos suecos, conos y aros; 10 tríos.")
        XCTAssertEqual(plan.adaptations.first, "quien tenga poco equilibrio usa la mano del ayudante.")
        XCTAssertEqual(plan.activities.map(\.activity), ["Explicación inicial", "Calentamiento mediante juego", "Actividad principal", "Vuelta a la calma, registro y recogida"])
        XCTAssertEqual(plan.activities.map(\.plannedMinutes), [4, 8, 40, 8])
        XCTAssertEqual(plan.activities[2].clilFocus, "«Eyes on a point — Hold the balance!»")
        XCTAssertTrue(plan.activities[2].teacherActions.contains("Ajuste docente y DUA"))
        XCTAssertFalse(plan.activities.contains { $0.teacherActions.contains("Tight tummy") })
        XCTAssertFalse(plan.activities.contains { $0.teacherActions.contains("Unidad curricular") })
        XCTAssertFalse(plan.activities.contains { $0.teacherActions.contains("Esquema de organización") })
        let chunks = try XCTUnwrap(plan.development.first { $0.title.hasPrefix("Chunks") })
        let parsed = try XCTUnwrap(LearningSituationSessionDevelopmentPayload.parseCLILChunks(from: chunks.lines.joined(separator: "\n")))
        XCTAssertEqual(parsed.teacherCues, ["Tight tummy", "Soft knees on landing"])
        XCTAssertEqual(parsed.studentInteraction, ["Ready?", "I’ve got you!"])
        XCTAssertEqual(parsed.debrief, ["What helps you keep your balance?"])
    }

    static let tavernesSessionBlocks: [WordDocumentBlock] = [
        .paragraph("Sesión S01 · Gimnasia · Equilibrios, giros y saltos con recepción"),
        .paragraph("Objetivo de hoy: al terminar, el alumnado será capaz de mantener 4 equilibrios estáticos. Material, espacio y agrupamiento: pabellón; 2 bancos suecos, conos y aros; 10 tríos. Atención especial: quien tenga poco equilibrio usa la mano del ayudante."),
        .paragraph("1. Explicación inicial · 4 minutos"),
        .paragraph("Presentación del reto de la SA y de los roles del trío."),
        .paragraph("2. Calentamiento mediante juego · 8 minutos"),
        .paragraph("«Espejos rítmicos» por parejas."),
        .paragraph("3. Actividad principal · 40 minutos"),
        .paragraph("Bloque 1 · Circuito de 5 estaciones (30’)."),
        .paragraph("Bloque 2 · Mini-reto de enlace (10’)."),
        .paragraph("Consigna CLIL: 🗣️ «Eyes on a point — Hold the balance!»"),
        .paragraph("Chunks lingüísticos (CLIL)"),
        .paragraph("Docente: «Tight tummy», «Soft knees on landing»"),
        .paragraph("Alumnado: «Ready?», «I’ve got you!»"),
        .paragraph("Reflexión: «What helps you keep your balance?»"),
        .paragraph("Ajuste docente y DUA: el docente se sitúa entre las estaciones 2 y 4."),
        .paragraph("Esquema de organización: circuito de equilibrios, giros y saltos"),
        .paragraph("4. Vuelta a la calma, registro y recogida · 8 minutos"),
        .paragraph("Respiración y estiramiento suave de pie (2’)."),
        .paragraph("Trazabilidad curricular"),
        .paragraph("Unidad curricular: SA02 · U01"),
        .paragraph("Duración útil: 60 minutos (sesión doble · turno de mañana)"),
        .paragraph("Evidencia: rúbrica CE 3.1, indicador «Equilibrios, giros y recepciones».")
    ]

    func testDurationLineMarksTableSessionAsDouble() throws {
        let blocks: [WordDocumentBlock] = [
            .paragraph("Sesión S01 · Gimnasia · Equilibrios y giros"),
            .table([
                ["Fase", "Descripción"],
                ["Calentamiento", "Juego de estatuas"]
            ]),
            .paragraph("Duración útil: 60 minutos (sesión doble · turno de mañana)")
        ]

        let draft = try LearningSituationSessionSequenceDocumentImportService().preview(
            blocks: blocks, data: Data("duration-double-table".utf8), url: URL(fileURLWithPath: "/tmp/duration-double-table.docx")
        )

        XCTAssertEqual(draft.plans.first?.sessionType, "Doble")
        XCTAssertEqual(draft.plans.first?.effectiveMinutes, 60)
    }

    func testFormatCDuplicateSessionNumberKeepsFirstPlanAndWarns() throws {
        let blocks: [WordDocumentBlock] = [
            .paragraph("Session 1 - Double (90 minutes) — First session"),
            .paragraph("QUICK VIEW"),
            .table([
                ["Time", "Activity ID", "Type", "Minutes", "Phase", "Activity"],
                ["0′–10′", "W01-L-01", "setup", "10", "Entry", "First activity"]
            ]),
            .paragraph("Session 1 - Double (90 minutes) — Duplicate session"),
            .paragraph("QUICK VIEW"),
            .table([
                ["Time", "Activity ID", "Type", "Minutes", "Phase", "Activity"],
                ["0′–10′", "W01-L-02", "setup", "10", "Entry", "Duplicate activity"]
            ])
        ]

        let draft = try LearningSituationSessionSequenceDocumentImportService().preview(
            blocks: blocks, data: Data("duplicate-session".utf8), url: URL(fileURLWithPath: "/tmp/format-c-duplicate-session.docx")
        )

        XCTAssertEqual(draft.plans.count, 1)
        XCTAssertTrue(draft.plans.first?.title.contains("First session") == true)
        XCTAssertFalse(draft.plans.first?.title.contains("Duplicate session") == true)
        XCTAssertEqual(draft.plans.first?.activities.map(\.activityKey), ["W01-L-01"])
        XCTAssertTrue(draft.warnings.contains { $0.contains("sesión 1 aparece repetida") })
    }

    func testBatchPreviewKeepsEveryUnreadableFileAsAnIndependentFailure() {
        let urls = [
            URL(fileURLWithPath: "/tmp/primera-situacion.docx"),
            URL(fileURLWithPath: "/tmp/segunda-situacion.docx")
        ]

        let batch = LearningSituationDocumentImportService().preview(from: urls)

        XCTAssertTrue(batch.drafts.isEmpty)
        XCTAssertEqual(batch.failures.map(\.fileName), [
            "primera-situacion.docx",
            "segunda-situacion.docx"
        ])
        XCTAssertEqual(batch.failures.count, urls.count)
    }

    func testWeeklyTableImportsExecutableActivitiesAndClilFields() throws {
        let blocks: [WordDocumentBlock] = [
            .paragraph("WEEK 1 - Cooperative challenge"),
            .paragraph("Objective: Build a safe cooperative routine."),
            .paragraph("LONG BLOCK (90 minutes)"),
            .table([
                ["Time", "Phase", "Activity", "Teacher instructions", "Student actions", "CLIL", "Evidence"],
                ["0-10", "Warm-up", "Traffic lights", "Model stop and go.", "Move and freeze.", "Use: stop, go, freeze.", "Safe response"]
            ]),
            .paragraph("SHORT BLOCK (30 minutes)"),
            .table([
                ["Time", "Phase", "Activity", "Teacher instructions", "Student actions", "CLIL", "Evidence"],
                ["0-30", "Practice", "Peer coaching", "Ask one open question.", "Give one feedback point.", "Sentence stem: I noticed...", "Peer note"]
            ])
        ]

        let draft = try LearningSituationSessionSequenceDocumentImportService().preview(
            blocks: blocks,
            data: Data("fixture".utf8),
            url: URL(fileURLWithPath: "/tmp/weekly-session-fixture.docx")
        )

        XCTAssertEqual(draft.plans.count, 2)
        XCTAssertEqual(draft.plans[0].effectiveMinutes, 90)
        XCTAssertEqual(draft.plans[1].effectiveMinutes, 30)
        XCTAssertEqual(draft.plans[0].cycleIndex, 1)
        XCTAssertEqual(draft.plans[0].weekKey, "week-1")
        XCTAssertEqual(draft.plans[0].blockRole, .long)
        XCTAssertEqual(draft.plans[1].cycleIndex, 1)
        XCTAssertEqual(draft.plans[1].blockRole, .short)
        XCTAssertEqual(draft.plans[0].sequenceFormat, "weekly-long-short-v1")
        XCTAssertEqual(draft.plans[0].activities.first?.teacherActions, "Model stop and go.")
        XCTAssertEqual(draft.plans[0].activities.first?.clilFocus, "Use: stop, go, freeze.")
        XCTAssertEqual(draft.plans[1].activities.first?.evidence, "Peer note")
    }

    func testWeeklyShortQuickViewWithVariantColumnsImportsActivitiesByID() throws {
        let blocks: [WordDocumentBlock] = [
            .paragraph("WEEK 1 - Cooperative challenge"),
            .paragraph("LONG BLOCK (90 effective minutes)"),
            .table([
                ["Time", "Activity ID", "Activity"],
                ["0′–90′", "W01-L-01", "Long-only challenge"]
            ]),
            .paragraph("SHORT BLOCK (30 effective minutes)"),
            .paragraph("SHORT QUICK VIEW"),
            .table([
                ["Time", "Activity ID", "Type", "Minutes", "Phase", "Activity", "Organisation", "Student output", "PREPARES", "CONSOLIDATES", "Evidence"],
                ["0′–10′", "W01-S-01", "entry", "10", "Entry", "Short retrieval launch", "Pairs", "One recalled idea.", "Activate prior knowledge.", "Retrieve the long-block learning.", "Recall note"],
                ["10′–30′", "W01-S-02", "closure", "20", "Closure", "Short evidence check", "Pairs", "One completed check.", "Rehearse the challenge roles.", "Consolidate the evidence record.", "Checked passport"]
            ])
        ]

        let draft = try LearningSituationSessionSequenceDocumentImportService().preview(
            blocks: blocks,
            data: Data("short-quick-view-variants".utf8),
            url: URL(fileURLWithPath: "/tmp/short-quick-view-variants.docx")
        )

        let shortPlan = try XCTUnwrap(draft.plans.first { $0.blockRole == .short })
        XCTAssertEqual(shortPlan.activities.map(\.activityKey), ["W01-S-01", "W01-S-02"])
        XCTAssertEqual(shortPlan.activities.map(\.activity), ["Short retrieval launch", "Short evidence check"])
        XCTAssertEqual(shortPlan.activities.map(\.plannedMinutes), [10, 20])
        XCTAssertEqual(shortPlan.activities.map(\.evidence), ["Recall note", "Checked passport"])
        XCTAssertEqual(shortPlan.activities.map(\.prepares), ["Activate prior knowledge.", "Rehearse the challenge roles."])
        XCTAssertEqual(shortPlan.activities.map(\.consolidates), ["Retrieve the long-block learning.", "Consolidate the evidence record."])
        XCTAssertTrue(shortPlan.activities.allSatisfy { !$0.activityKey.hasPrefix("LEGACY-") })
        XCTAssertTrue(shortPlan.activities.allSatisfy { !$0.activityKey.contains("-L-") })
        XCTAssertEqual(shortPlan.effectiveMinutes, 30)
        XCTAssertFalse(shortPlan.activities.contains { $0.activity == "Long-only challenge" })
    }

    func testTimeTableLinesNeverUsesActivityIDAsActivity() throws {
        let blocks: [WordDocumentBlock] = [
            .paragraph("WEEK 1 - Activity ID regression"),
            .paragraph("LONG BLOCK (90 effective minutes)"),
            .table([
                ["Time", "Activity ID", "Type", "Minutes", "Phase", "Activity", "Evidence"],
                ["0′–10′", "W01-L-01", "setup", "10", "Entry", "Real briefing", "Entry note"]
            ])
        ]

        let draft = try LearningSituationSessionSequenceDocumentImportService().preview(
            blocks: blocks,
            data: Data("activity-id-regression".utf8),
            url: URL(fileURLWithPath: "/tmp/activity-id-regression.docx")
        )
        let plan = try XCTUnwrap(draft.plans.first)
        XCTAssertEqual(plan.activities.map(\.activity), ["Real briefing"])
        XCTAssertTrue(plan.development.flatMap(\.lines).contains { $0.contains("Real briefing") })
        XCTAssertFalse(plan.development.flatMap(\.lines).contains { $0.contains("W01-L-01") })
    }

    func testActivityIDHeaderSynonymsRemainIdentifiersAndNeverBecomeActivities() throws {
        for headerName in ["Activity Identifier", "Identificador de actividad"] {
            let blocks: [WordDocumentBlock] = [
                .paragraph("WEEK 1 - Activity ID synonym \(headerName)"),
                .paragraph("LONG BLOCK (90 effective minutes)"),
                .table([
                    ["Time", headerName, "Activity", "Evidence"],
                    ["0′–10′", "W01-L-01", "Real briefing", "Entry note"]
                ])
            ]

            let draft = try LearningSituationSessionSequenceDocumentImportService().preview(
                blocks: blocks,
                data: Data(headerName.utf8),
                url: URL(fileURLWithPath: "/tmp/activity-id-\(headerName).docx")
            )
            let plan = try XCTUnwrap(draft.plans.first)
            XCTAssertEqual(plan.activities.map(\.activityKey), ["W01-L-01"])
            XCTAssertEqual(plan.activities.map(\.activity), ["Real briefing"])
            XCTAssertFalse(plan.development.flatMap(\.lines).contains { $0.contains("W01-L-01") })
        }
    }

    func testWorkspaceDocxHasNoLegacyActivitiesOrIdentifierTitles() throws {
        let repositoryRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let url = repositoryRoot.appendingPathComponent("sesiones_secuenciadas.docx")
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw XCTSkip("El DOCX local no está disponible en este checkout.")
        }

        let draft = try LearningSituationSessionSequenceDocumentImportService().preview(from: url)
        let idPattern = try NSRegularExpression(pattern: #"^W[0-9]{2}-[LS]-[0-9]{2}$"#)
        let titlePattern = try NSRegularExpression(pattern: #"(?:LEGACY-[0-9-]+|W[0-9]{2}-[LS]-[0-9]{2})"#, options: .caseInsensitive)
        for activity in draft.plans.flatMap(\.activities) {
            XCTAssertFalse(activity.activityKey.hasPrefix("LEGACY-"), activity.activityKey)
            XCTAssertNotNil(idPattern.firstMatch(in: activity.activityKey, range: NSRange(activity.activityKey.startIndex..., in: activity.activityKey)))
            XCTAssertFalse(titlePattern.firstMatch(in: activity.activity, range: NSRange(activity.activity.startIndex..., in: activity.activity)) != nil, activity.activity)
            XCTAssertFalse(activity.activity.hasPrefix("LEGACY-"), activity.activity)
        }

        let counts = draft.plans.filter { $0.sessionNumber <= 4 }.map {
            "\($0.sessionNumber):\($0.activities.count)"
        }.joined(separator: ",")
        print("DOCX_SESSION_ACTIVITY_COUNTS=\(counts)")
    }

    func testWorkspaceDocxDumpsW01ShortDevelopmentJSON() throws {
        let repositoryRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let url = repositoryRoot.appendingPathComponent("sesiones_secuenciadas.docx")
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw XCTSkip("El DOCX local no está disponible en este checkout.")
        }

        let draft = try LearningSituationSessionSequenceDocumentImportService().preview(from: url)
        let shortPlan = try XCTUnwrap(draft.plans.first { $0.sessionNumber == 2 })
        let payload = LearningSituationSessionDevelopmentPayload(
            organisation: shortPlan.organisation,
            coreKnowledge: shortPlan.coreKnowledge,
            assessment: shortPlan.assessment,
            sections: shortPlan.development,
            activities: shortPlan.activities,
            guidingQuestions: shortPlan.guidingQuestions,
            closure: shortPlan.closure
        )
        let json = String(data: try JSONEncoder().encode(payload), encoding: .utf8)!
        let attachment = XCTAttachment(string: json)
        attachment.name = "W01-SHORT-developmentJson"
        add(attachment)
        XCTAssertEqual(payload.schema, "session-plan-v2")
        XCTAssertEqual(payload.activities.count, shortPlan.activities.count)
        print("W01_SHORT_DEVELOPMENT_JSON=\(json)")
    }

    func testWeeklyActivityDetailHeadingWithTitleSuffixMergesByActivityID() throws {
        let blocks: [WordDocumentBlock] = [
            .paragraph("WEEK 1 - Cooperative challenge"),
            .paragraph("LONG BLOCK (90 effective minutes)"),
            .table([
                ["Time", "Activity ID", "Activity"],
                ["0′–90′", "W01-L-01", "Long-block challenge"]
            ]),
            .paragraph("SHORT BLOCK (30 effective minutes)"),
            .table([
                ["Time", "Activity ID", "Activity"],
                ["0′–30′", "W01-S-01", "Retrieval relay"]
            ]),
            .paragraph("ACTIVITY DETAILS"),
            .paragraph("ACTIVITY W01-S-01 — Retrieval relay"),
            .paragraph("Purpose: Consolidate the evidence from the long block."),
            .paragraph("Teacher instructions: Model one retrieval prompt before pairs begin.")
        ]

        let draft = try LearningSituationSessionSequenceDocumentImportService().preview(
            blocks: blocks,
            data: Data("weekly-detail-title-suffix".utf8),
            url: URL(fileURLWithPath: "/tmp/weekly-detail-title-suffix.docx")
        )

        let shortPlan = try XCTUnwrap(draft.plans.first { $0.blockRole == .short })
        let activity = try XCTUnwrap(shortPlan.activities.first { $0.activityKey == "W01-S-01" })
        XCTAssertEqual(activity.purpose, "Consolidate the evidence from the long block.")
        XCTAssertEqual(activity.teacherActions, "Model one retrieval prompt before pairs begin.")
    }

    func testWeeklyVariantOnlyTimeTableKeepsSeparateSectionsWithoutSyntheticActivities() throws {
        let blocks: [WordDocumentBlock] = [
            .paragraph("WEEK 1 - Cooperative challenge"),
            .paragraph("LONG BLOCK (90 effective minutes)"),
            .table([
                ["Time", "Activity ID", "Activity"],
                ["0′–90′", "W01-L-01", "Long-block challenge"]
            ]),
            .paragraph("SHORT BLOCK (30 effective minutes)"),
            .table([
                ["Time", "Phase", "Variante PREPARA", "Variante CONSOLIDA"],
                ["0′–15′", "Entry", "Activate prior knowledge.", "Retrieve the long-block learning."],
                ["15′–30′", "Closure", "Rehearse the roles.", "Consolidate the evidence record."]
            ])
        ]

        let draft = try LearningSituationSessionSequenceDocumentImportService().preview(
            blocks: blocks,
            data: Data("variant-only-time-table".utf8),
            url: URL(fileURLWithPath: "/tmp/variant-only-time-table.docx")
        )

        let shortPlan = try XCTUnwrap(draft.plans.first { $0.blockRole == .short })
        XCTAssertTrue(shortPlan.activities.isEmpty)
        XCTAssertEqual(shortPlan.development.map(\.title), ["Variante PREPARA", "Variante CONSOLIDA"])
        XCTAssertEqual(shortPlan.development[0].lines, [
            "0′–15′ · Entry · Activate prior knowledge.",
            "15′–30′ · Closure · Rehearse the roles."
        ])
        XCTAssertEqual(shortPlan.development[1].lines, [
            "0′–15′ · Entry · Retrieve the long-block learning.",
            "15′–30′ · Closure · Consolidate the evidence record."
        ])
    }

    func testEnglishSessionHeadingImportsAsOnePlan() throws {
        let blocks: [WordDocumentBlock] = [
            .paragraph("Session 1 - Double (90 minutes) — Week 1: training principles — Long block"),
            .table([
                ["Field", "Detail"],
                ["Specific objective", "Understand the training principles and record a safe baseline."],
                ["Criteria worked", "CE 1.1 · CE 1.2"],
                ["Materials needed", "Health Passport, cones and stopwatches"],
                ["Assessment", "Baseline record"]
            ]),
            .table([
                ["Time", "Phase", "Activity", "Organisation", "Student output", "Evidence"],
                ["0′–15′", "Entry", "Safety and readiness check", "Eight groups", "Agree roles and begin the record.", "Completed readiness check"]
            ])
        ]

        let draft = try LearningSituationSessionSequenceDocumentImportService().preview(
            blocks: blocks,
            data: Data("english-session-heading".utf8),
            url: URL(fileURLWithPath: "/tmp/english-session-heading.docx")
        )

        XCTAssertEqual(draft.plans.count, 1)
        XCTAssertEqual(draft.plans.first?.sessionNumber, 1)
        XCTAssertEqual(draft.plans.first?.sessionType, "Doble")
        XCTAssertEqual(draft.plans.first?.effectiveMinutes, 90)
        XCTAssertEqual(draft.plans.first?.title, "Week 1: training principles — Long block")
        XCTAssertNil(draft.plans.first?.cycleIndex)
        XCTAssertNil(draft.plans.first?.blockRole)
        XCTAssertEqual(draft.plans.first?.objective, "Understand the training principles and record a safe baseline.")
        XCTAssertFalse(draft.plans.first?.development.isEmpty ?? true)
        XCTAssertTrue(draft.warnings.isEmpty)
    }

    func testLegacyPlanPayloadDecodesWithoutWeeklyMetadata() throws {
        let plan = LearningSituationSessionPlanDraft(
            sessionNumber: 1,
            sourceLabel: "Session 1 - Legacy",
            title: "Legacy",
            sessionType: "Simple",
            effectiveMinutes: 30,
            objective: "Objective",
            criteria: [],
            material: "",
            development: [],
            adaptations: []
        )
        let encoded = try JSONEncoder().encode(plan)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object.removeValue(forKey: "cycleIndex")
        object.removeValue(forKey: "weekKey")
        object.removeValue(forKey: "blockRole")
        object.removeValue(forKey: "sequenceFormat")
        let legacyData = try JSONSerialization.data(withJSONObject: object)

        let decoded = try JSONDecoder().decode(LearningSituationSessionPlanDraft.self, from: legacyData)

        XCTAssertEqual(decoded.sessionNumber, 1)
        XCTAssertEqual(decoded.title, "Legacy")
        XCTAssertNil(decoded.cycleIndex)
        XCTAssertNil(decoded.weekKey)
        XCTAssertNil(decoded.blockRole)
        XCTAssertNil(decoded.sequenceFormat)
    }

    func testQuickViewAndActivityDetailsMergeByStableActivityID() throws {
        let blocks: [WordDocumentBlock] = [
            .paragraph("WEEK 1 - Building Health"),
            .paragraph("LONG BLOCK (90 effective minutes)"),
            .table([
                ["Time", "Activity ID", "Type", "Minutes", "Phase", "Activity", "Organisation", "Student output", "Materials", "Evidence"],
                ["0′–20′", "W01-L-01", "core", "20", "Practice", "Partner diagnosis", "Pairs of two", "Complete the record.", "Health Passport", "Completed record"]
            ]),
            .paragraph("ACTIVITY DETAILS"),
            .paragraph("ACTIVITY W01-L-01"),
            .paragraph("Purpose: Establish a safe baseline."),
            .paragraph("Set-up: Place one sheet per pair before students enter."),
            .paragraph("Teacher instructions: Model the pulse count and check the first pair."),
            .paragraph("Instructions for students: Count, record and swap roles."),
            .paragraph("Timing breakdown: 5 minutes model, 12 minutes practice, 3 minutes check."),
            .paragraph("CLIL focus: Use the stem: Our evidence shows…"),
            .paragraph("Prepares: Activate the prior learning before the short block."),
            .paragraph("Consolidates: Retrieve the long-block evidence record."),
            .paragraph("If the group is slow: Keep the first test only."),
            .paragraph("SHORT BLOCK (30 effective minutes)"),
            .table([
                ["Time", "Activity ID", "Type", "Minutes", "Phase", "Activity", "Organisation", "Student output", "Materials", "Evidence"],
                ["0′–30′", "W01-S-01", "closure", "30", "Closure", "Exit response", "Pairs", "Submit one sentence.", "Passport", "Exit ticket"]
            ])
        ]

        let draft = try LearningSituationSessionSequenceDocumentImportService().preview(
            blocks: blocks,
            data: Data("quick-view-fixture".utf8),
            url: URL(fileURLWithPath: "/tmp/quick-view-fixture.docx")
        )

        XCTAssertEqual(draft.plans.count, 2)
        XCTAssertEqual(draft.plans[0].activities.map(\.activityKey), ["W01-L-01"])
        XCTAssertEqual(draft.plans[0].activities.first?.purpose, "Establish a safe baseline.")
        XCTAssertEqual(draft.plans[0].activities.first?.teacherActions, "Model the pulse count and check the first pair.")
        XCTAssertEqual(draft.plans[0].activities.first?.studentInstructions, "Count, record and swap roles.")
        XCTAssertEqual(draft.plans[0].activities.first?.studentActions, "Complete the record.")
        XCTAssertEqual(draft.plans[0].activities.first?.timingBreakdown, "5 minutes model, 12 minutes practice, 3 minutes check.")
        XCTAssertEqual(draft.plans[0].activities.first?.prepares, "Activate the prior learning before the short block.")
        XCTAssertEqual(draft.plans[0].activities.first?.consolidates, "Retrieve the long-block evidence record.")
        XCTAssertEqual(draft.plans[1].activities.map(\.activityKey), ["W01-S-01"])
        XCTAssertEqual(draft.plans[1].activities.first?.activity, "Exit response")
    }

    func testNarrativeActivityDetailsImportIntoOperationalFields() throws {
        let blocks: [WordDocumentBlock] = [
            .paragraph("WEEK 2 - Building Health"),
            .paragraph("LONG BLOCK (90 effective minutes)"),
            .table([
                ["Time", "Activity ID", "Type", "Minutes", "Phase", "Activity", "Organisation", "Teacher narrative", "Student narrative", "Transition cue", "Evidence"],
                ["0′–12′", "W02-L-01", "entry", "12", "Entry", "Arrival and readiness check", "Pairs", "Welcome the group at the door and explain why the first check protects the quality of the training data.", "Students enter, collect one passport per pair and quietly agree who records first.", "At minute 10, give the two-minute warning and ask pairs to leave the passport open on the floor.", "Completed readiness check"]
            ])
        ]

        let draft = try LearningSituationSessionSequenceDocumentImportService().preview(
            blocks: blocks,
            data: Data("narrative-fixture".utf8),
            url: URL(fileURLWithPath: "/tmp/narrative-fixture.docx")
        )

        let activity = try XCTUnwrap(draft.plans.first?.activities.first)
        XCTAssertEqual(activity.teacherActions, "Welcome the group at the door and explain why the first check protects the quality of the training data.")
        XCTAssertEqual(activity.studentActions, "Students enter, collect one passport per pair and quietly agree who records first.")
        XCTAssertEqual(activity.timingBreakdown, "At minute 10, give the two-minute warning and ask pairs to leave the passport open on the floor.")
    }

    func testFormatCActivityDetailAliasesImportCompoundLabels() throws {
        let blocks: [WordDocumentBlock] = [
            .paragraph("Session 1 - Double (80 minutes) — Alias labels"),
            .paragraph("QUICK VIEW"),
            .table([
                ["Time", "Activity ID", "Type", "Minutes", "Phase", "Activity", "Student output", "Evidence"],
                ["0′–10′", "W01-L-01", "setup", "10", "Entry", "Safe start", "", ""]
            ]),
            .paragraph("ACTIVITY DETAILS"),
            .paragraph("ACTIVITY W01-L-01 — Safe start"),
            .paragraph("Purpose: Establish a safe start."),
            .paragraph("Set-up and organisation: Place nine zones and stable teams before entry."),
            .paragraph("Teacher action and cue: Model the stop signal and check spacing."),
            .paragraph("Student action: Students identify their zone and choose an active role."),
            .paragraph("Evidence and check: Record one safety decision."),
            .paragraph("Safety/adaptation: Offer a walking or seated version.")
        ]

        let draft = try LearningSituationSessionSequenceDocumentImportService().preview(
            blocks: blocks,
            data: Data("format-c-aliases".utf8),
            url: URL(fileURLWithPath: "/tmp/format-c-aliases.docx")
        )

        let activity = try XCTUnwrap(draft.plans.first?.activities.first)
        XCTAssertEqual(activity.setup, "Place nine zones and stable teams before entry.")
        XCTAssertEqual(activity.teacherActions, "Model the stop signal and check spacing.")
        XCTAssertEqual(activity.studentInstructions, "Students identify their zone and choose an active role.")
        XCTAssertEqual(activity.studentActions, "")
        XCTAssertEqual(activity.evidence, "Record one safety decision.")
        XCTAssertEqual(activity.adaptations, "Offer a walking or seated version.")
    }

    func testWeeklyActivityDetailAliasesImportCompoundLabels() throws {
        let blocks: [WordDocumentBlock] = [
            .paragraph("WEEK 3 — Alias labels"),
            .paragraph("LONG BLOCK (80 effective minutes)"),
            .table([
                ["Time", "Activity ID", "Type", "Minutes", "Phase", "Activity", "Student output", "Evidence"],
                ["0′–10′", "W03-L-01", "setup", "10", "Entry", "Safe start", "", ""]
            ]),
            .paragraph("ACTIVITY DETAILS"),
            .paragraph("ACTIVITY W03-L-01 — Safe start"),
            .paragraph("Purpose: Establish a safe start."),
            .paragraph("Set-up and organisation: Place nine zones and stable teams before entry."),
            .paragraph("Teacher action and cue: Model the stop signal and check spacing."),
            .paragraph("Student action: Students identify their zone and choose an active role."),
            .paragraph("Evidence and check: Record one safety decision."),
            .paragraph("Safety/adaptation: Offer a walking or seated version.")
        ]

        let draft = try LearningSituationSessionSequenceDocumentImportService().preview(
            blocks: blocks,
            data: Data("weekly-aliases".utf8),
            url: URL(fileURLWithPath: "/tmp/weekly-aliases.docx")
        )

        let activity = try XCTUnwrap(draft.plans.flatMap(\.activities).first)
        XCTAssertEqual(activity.setup, "Place nine zones and stable teams before entry.")
        XCTAssertEqual(activity.teacherActions, "Model the stop signal and check spacing.")
        XCTAssertEqual(activity.studentInstructions, "Students identify their zone and choose an active role.")
        XCTAssertEqual(activity.studentActions, "")
        XCTAssertEqual(activity.evidence, "Record one safety decision.")
        XCTAssertEqual(activity.adaptations, "Offer a walking or seated version.")
    }

    func testSessionDocxRendererKeepsTablesAndImagesInSessionOrder() throws {
        let docxURL = try makeMinimalDocx()
        defer { try? FileManager.default.removeItem(at: docxURL.deletingLastPathComponent()) }

        let result = try PlannerSessionDocxRenderer().render(
            from: docxURL,
            sourceLabel: "Sesión 1 - Acogida",
            sessionNumber: 1
        )

        XCTAssertEqual(result.tableCount, 1)
        XCTAssertEqual(result.imageCount, 1)
        XCTAssertTrue(result.html.contains("<h1>Sesión 1 - Acogida</h1>"))
        XCTAssertTrue(result.html.contains("<table>"))
        XCTAssertTrue(result.html.contains("data:image/png;base64,"))
        XCTAssertLessThan(result.html.range(of: "<h1>")!.lowerBound, result.html.range(of: "<table>")!.lowerBound)
    }

    func testSessionDocxRendererSelectsOnlyRequestedWeeklyBlock() throws {
        let docxURL = try makeWeeklyDocx()
        defer { try? FileManager.default.removeItem(at: docxURL.deletingLastPathComponent()) }

        let longResult = try PlannerSessionDocxRenderer().render(
            from: docxURL,
            sourceLabel: "WEEK 1 · BLOQUE LARGO (90′)",
            sessionNumber: 1
        )
        let shortResult = try PlannerSessionDocxRenderer().render(
            from: docxURL,
            sourceLabel: "WEEK 1 · BLOQUE CORTO (30′)",
            sessionNumber: 1
        )

        XCTAssertTrue(longResult.html.contains("Long-only activity"))
        XCTAssertFalse(longResult.html.contains("Short-only activity"))
        XCTAssertTrue(shortResult.html.contains("Short-only activity"))
        XCTAssertFalse(shortResult.html.contains("Long-only activity"))
    }

    func testSessionDocxRendererSelectsTavernesSessionWithSPrefix() throws {
        let docxURL = try makeDocx(named: "planner-tavernes-docx", body: """
          <w:p/>
          <w:p><w:r><w:t>Mapa general de la secuencia</w:t></w:r></w:p>
          <w:tbl><w:tr><w:tc><w:p><w:r><w:t>Map row</w:t></w:r></w:p></w:tc></w:tr></w:tbl>
          <w:p><w:r><w:t>Sesión S01 (Mar 27/10) · Basketball · Bote</w:t></w:r></w:p>
          <w:p/>
          <w:p><w:r><w:t>First-session activity</w:t></w:r></w:p>
          <w:p><w:r><w:t>Sesión S02 (Mar 03/11) · Basketball · Parada</w:t></w:r></w:p>
          <w:p><w:r><w:t>Second-session activity</w:t></w:r></w:p>
        """)
        defer { try? FileManager.default.removeItem(at: docxURL.deletingLastPathComponent()) }

        let first = try PlannerSessionDocxRenderer().render(from: docxURL, sourceLabel: "", sessionNumber: 1)
        let second = try PlannerSessionDocxRenderer().render(from: docxURL, sourceLabel: "", sessionNumber: 2)

        XCTAssertTrue(first.html.contains("First-session activity"))
        XCTAssertFalse(first.html.contains("Map row"))
        XCTAssertFalse(first.html.contains("Second-session activity"))
        XCTAssertTrue(second.html.contains("Second-session activity"))
        XCTAssertFalse(second.html.contains("First-session activity"))
    }

    func testNarrativeRouteLedgerImportsBothRoutesAndPartialLong() throws {
        func unit(_ key: String, _ objective: String) -> [WordDocumentBlock] {
            [
                .paragraph("\(key) · Unidad diagnóstica · 40 minutos útiles"),
                .paragraph("Objetivo de hoy: \(objective)"),
                .paragraph("Material, espacio y agrupamiento: Tres zonas paralelas y material seguro."),
                .paragraph("Atención especial: Parar ante dolor o pérdida de control."),
                .paragraph("1. Explicación inicial · 4 minutos"),
                .paragraph("Presentar una sola prueba y su criterio de seguridad."),
                .paragraph("2. Rotación de tres grupos · 24 minutos"),
                .table([
                    ["Ronda", "Grupo con el profesor", "Mini-juego 1"],
                    ["1", "G1", "Juego A"]
                ]),
                .paragraph("3. Registro, reflexión y recogida · 6 minutos"),
                .paragraph("Registrar el resultado bruto y el siguiente paso.")
            ]
        }

        func route(_ name: String, _ finalWeek: Bool = false) -> [WordDocumentBlock] {
            var blocks: [WordDocumentBlock] = [.paragraph("ROUTE OPTION: \(name)"), .paragraph("WEEK 1 — Evaluación inicial")]
            if name == "shortFirst" {
                blocks += [.paragraph("BLOQUE CORTO (30 minutos útiles) · U01")]
                blocks += unit("U01", "Coordinarse con una elección segura")
                blocks += [.paragraph("BLOQUE LARGO (80 minutos útiles) · U02 + U03")]
                blocks += unit("U02", "Mantener el equilibrio con control")
                blocks += [.paragraph("BREAK — 15–20 minutos")]
                blocks += [.paragraph("Descanso legal, hidratación y cambio seguro.")]
                blocks += unit("U03", "Regular sentadillas controladas")
                blocks += [.paragraph("BLOQUE CORTO (30 minutos útiles) · U04")]
                blocks += unit("U04", "Interpretar el dato y fijar un paso SMART")
            } else {
                blocks += [.paragraph("BLOQUE LARGO (80 minutos útiles) · U01 + U02")]
                blocks += unit("U01", "Coordinarse con una elección segura")
                blocks += unit("U02", "Mantener el equilibrio con control")
                blocks += [.paragraph("BLOQUE CORTO (30 minutos útiles) · U03")]
                blocks += unit("U03", "Regular sentadillas controladas")
                if finalWeek { blocks += [.paragraph("WEEK 2 — Frontera manual")]
                }
                blocks += [.paragraph("BLOQUE LARGO · LONG_PART_1 (40 minutos útiles) · U04")]
                blocks += unit("U04", "Interpretar el dato y fijar un paso SMART")
            }
            return blocks
        }

        let blocks = route("shortFirst") + route("longFirst", true)
        let draft = try LearningSituationSessionSequenceDocumentImportService().preview(
            blocks: blocks,
            data: Data("sa0-narrative-route".utf8),
            url: URL(fileURLWithPath: "/tmp/sa0-narrative-route.docx")
        )

        XCTAssertEqual(draft.routeVariants.count, 2)
        XCTAssertEqual(draft.plans.count, 3)
        XCTAssertEqual(draft.routeVariants[.shortFirst]?.map(\.sessionType), ["SHORT", "LONG", "SHORT"])
        XCTAssertEqual(draft.routeVariants[.longFirst]?.map(\.sessionType), ["LONG", "SHORT", "LONG_PART_1"])
        XCTAssertEqual(draft.routeVariants[.longFirst]?.last?.blockRole, .longPart1)
        XCTAssertEqual(draft.routeVariants[.longFirst]?.last?.weekKey, "week-2")
        XCTAssertEqual(draft.routeVariants[.shortFirst]?.first?.objective, "Coordinarse con una elección segura")
        XCTAssertEqual(draft.routeVariants[.shortFirst]?.first?.material, "Tres zonas paralelas y material seguro.")
        XCTAssertEqual(draft.routeVariants[.shortFirst]?.first?.activities.count, 3)
        XCTAssertEqual(draft.routeVariants[.shortFirst]?.map { $0.activities.count }, [3, 6, 3])
        XCTAssertEqual(draft.routeVariants[.longFirst]?.map { $0.activities.count }, [6, 3, 3])
        XCTAssertEqual(draft.routeVariants[.shortFirst]?.first?.activities.map(\.activity), [
            "Explicación inicial", "Actividad principal", "Reflexión"
        ])
        XCTAssertEqual(
            draft.routeVariants[.shortFirst]?[1].activities.compactMap(\.segmentKey),
            ["U02", "U02", "U02", "U03", "U03", "U03"]
        )
        XCTAssertEqual(
            draft.routeVariants[.shortFirst]?[1].development.map(\.title).filter { $0.hasPrefix("BREAK") },
            ["BREAK — 15–20 minutos"]
        )
        XCTAssertTrue(draft.routeVariants[.shortFirst]?[1].development.contains { section in
            section.title == "BREAK — 15–20 minutos" && section.lines.contains("Descanso legal, hidratación y cambio seguro.")
        } == true)
        XCTAssertFalse(draft.warnings.contains { $0.contains("seis") || $0.contains("duplic") })
    }

    func testNarrativeCompactorUsesFourMomentsAndMovesAdaptationIntoMainActivity() throws {
        let visual = LearningSituationSessionVisualDraft(
            sourceRelationshipID: "rId-visual",
            title: "Circuito",
            altText: "Esquema del circuito"
        )
        let source = [
            LearningSituationSessionActivityDraft(
                activityKey: "SF-U05-A01", activityType: "narrative", plannedMinutes: 4,
                timeLabel: "1. Explicación inicial · 4 minutos", phase: "Explicación inicial",
                activity: "Explicación inicial", teacherActions: "Explicar el criterio.",
                studentInstructions: "Explicar el criterio."
            ),
            LearningSituationSessionActivityDraft(
                activityKey: "SF-U05-A02", activityType: "narrative", plannedMinutes: 6,
                timeLabel: "2. Activación · 6 minutos", phase: "Activación",
                activity: "Activación", teacherActions: "Activar al grupo."
            ),
            LearningSituationSessionActivityDraft(
                activityKey: "SF-U05-A03", activityType: "narrative", plannedMinutes: 24,
                timeLabel: "3. Actividad principal · 24 minutos", phase: "Actividad principal",
                activity: "Actividad principal", teacherActions: "Resolver la tarea principal."
            ),
            LearningSituationSessionActivityDraft(
                activityKey: "SF-U05-A04", activityType: "narrative", plannedMinutes: 6,
                timeLabel: "4. Cierre operativo · 6 minutos", phase: "Cierre operativo",
                activity: "Cierre operativo", teacherActions: "Registrar el resultado."
            ),
            LearningSituationSessionActivityDraft(
                activityKey: "SF-U05-A05", activityType: "narrative", plannedMinutes: nil,
                timeLabel: "Adaptación equivalente", phase: "Adaptación equivalente",
                activity: "Adaptación equivalente", teacherActions: "Reducir la distancia."
            )
        ]
        let payload = LearningSituationSessionDevelopmentPayload(
            sections: [], activities: source, visuals: [visual]
        )

        let activities = PlannerSessionPlanPayloadNormalizer.activities(from: payload)
        XCTAssertEqual(activities.map(\.activity), [
            "Explicación inicial", "Activación", "Actividad principal", "Reflexión"
        ])
        XCTAssertEqual(activities.count, 4)
        XCTAssertTrue(activities[2].adaptations.contains("Reducir la distancia."))
        XCTAssertEqual(activities[2].visuals.map(\.sourceRelationshipID), ["rId-visual"])
        XCTAssertTrue(activities[0].studentInstructions.isEmpty)
        XCTAssertEqual(activities.compactMap(\.segmentKey), ["U05", "U05", "U05", "U05"])

        let normalizedSections = PlannerSessionPlanPayloadNormalizer.sections(from: payload)
        XCTAssertEqual(normalizedSections.count, 4)
        XCTAssertTrue(normalizedSections.map(\.title).allSatisfy { $0.contains("(") })

        let normalizedJSON = try XCTUnwrap(PlannerSessionPlanPayloadNormalizer.normalizedJSON(
            from: String(data: try JSONEncoder().encode(payload), encoding: .utf8)!
        ))
        let normalizedPayload = try XCTUnwrap(LearningSituationSessionDevelopmentPayload.decode(from: normalizedJSON))
        XCTAssertEqual(normalizedPayload.activities.map(\.activityKey), activities.map(\.activityKey))
        XCTAssertEqual(normalizedPayload.sections.count, 4)
        XCTAssertEqual(
            PlannerSessionPlanPayloadNormalizer.activities(from: normalizedPayload).map(\.activityKey),
            activities.map(\.activityKey)
        )
    }

    func testNarrativeRouteLedgerSupportsUnitsBeyondU04() throws {
        func unit(_ key: String) -> [WordDocumentBlock] {
            [
                .paragraph("\(key) · Unidad ampliada · 40 minutos útiles"),
                .paragraph("Objetivo de hoy: Trabajar \(key) con seguridad."),
                .paragraph("Material, espacio y agrupamiento: Conos y grupos estables."),
                .paragraph("1. Explicación inicial · 4 minutos"),
                .paragraph("Explicar la tarea."),
                .paragraph("2. Activación con balón · 6 minutos"),
                .paragraph("Activar con un juego breve."),
                .paragraph("3. Actividad principal · 24 minutos"),
                .paragraph("Resolver la tarea principal."),
                .paragraph("4. Cierre operativo · 6 minutos"),
                .paragraph("Registrar el resultado.")
            ]
        }

        func route(_ name: String) -> [WordDocumentBlock] {
            var blocks: [WordDocumentBlock] = [
                .paragraph("ROUTE OPTION: \(name)"),
                .paragraph("WEEK 1 — Unidades ampliadas")
            ]
            if name == "shortFirst" {
                blocks += [.paragraph("BLOQUE CORTO (30 minutos útiles) · U05")]
                blocks += unit("U05")
                blocks += [.paragraph("BLOQUE LARGO (80 minutos útiles) · U09 + U10")]
                blocks += unit("U09") + unit("U10")
            } else {
                blocks += [.paragraph("BLOQUE LARGO (80 minutos útiles) · U09 + U10")]
                blocks += unit("U09") + unit("U10")
                blocks += [.paragraph("BLOQUE CORTO (30 minutos útiles) · U05")]
                blocks += unit("U05")
            }
            return blocks
        }

        let draft = try LearningSituationSessionSequenceDocumentImportService().preview(
            blocks: route("shortFirst") + route("longFirst"),
            data: Data("narrative-u10".utf8),
            url: URL(fileURLWithPath: "/tmp/narrative-u10.docx")
        )

        XCTAssertEqual(draft.routeVariants[.shortFirst]?.count, 2)
        XCTAssertEqual(draft.routeVariants[.longFirst]?.count, 2)
        XCTAssertTrue(draft.routeVariants[.shortFirst]?.last?.title.contains("U10") == true)
        XCTAssertEqual(draft.routeVariants[.shortFirst]?.map { $0.activities.count }, [4, 8])
        XCTAssertEqual(draft.routeVariants[.longFirst]?.map { $0.activities.count }, [8, 4])
        XCTAssertEqual(
            draft.routeVariants[.shortFirst]?[1].activities.compactMap(\.segmentKey),
            ["U09", "U09", "U09", "U09", "U10", "U10", "U10", "U10"]
        )
        XCTAssertTrue(draft.routeVariants[.longFirst]?.last?.activities.contains { $0.activity == "Reflexión" } == true)
    }

    func testProvidedSA0DOCXImportsWithoutSyntheticWeeklyDuplicates() throws {
        guard let path = ProcessInfo.processInfo.environment["MIGESTOR_SA0_DOCX_PATH"], !path.isEmpty else {
            throw XCTSkip("Se ejecuta solo cuando se proporciona MIGESTOR_SA0_DOCX_PATH con el DOCX de SA0.")
        }
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw XCTSkip("El DOCX indicado no está disponible.")
        }

        let draft = try LearningSituationSessionSequenceDocumentImportService().preview(from: url)
        XCTAssertEqual(draft.routeVariants.count, 2)
        XCTAssertEqual(draft.routeVariants[.shortFirst]?.count, 3)
        XCTAssertEqual(draft.routeVariants[.longFirst]?.count, 3)
        XCTAssertEqual(draft.routeVariants[.shortFirst]?.map(\.sessionType), ["SHORT", "LONG", "SHORT"])
        XCTAssertEqual(draft.routeVariants[.longFirst]?.map(\.sessionType), ["LONG", "SHORT", "LONG_PART_1"])
        XCTAssertEqual(Set(draft.routeVariants[.shortFirst]?.flatMap(\.visuals).map(\.sourceRelationshipID) ?? []).count, 5)
        XCTAssertEqual(draft.routeVariants[.shortFirst]?.map { $0.activities.count }, [4, 8, 4])
        XCTAssertEqual(draft.routeVariants[.longFirst]?.map { $0.activities.count }, [8, 4, 4])
        XCTAssertEqual(
            draft.routeVariants[.shortFirst]?[1].activities.compactMap(\.segmentKey),
            ["U02", "U02", "U02", "U02", "U03", "U03", "U03", "U03"]
        )
        XCTAssertTrue(draft.routeVariants.values.flatMap { $0 }.allSatisfy { !$0.objective.isEmpty && !$0.development.isEmpty })
    }

    func testProvidedSA4bDOCXImportsAllTenUnitsAndPreservesLongSegments() throws {
        guard let path = ProcessInfo.processInfo.environment["MIGESTOR_SA4B_DOCX_PATH"], !path.isEmpty else {
            throw XCTSkip("Se ejecuta solo cuando se proporciona MIGESTOR_SA4B_DOCX_PATH con el DOCX de Balonmano.")
        }
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw XCTSkip("El DOCX indicado no está disponible.")
        }

        let draft = try LearningSituationSessionSequenceDocumentImportService().preview(from: url)
        XCTAssertEqual(draft.routeVariants[.shortFirst]?.count, 7)
        XCTAssertEqual(draft.routeVariants[.longFirst]?.count, 7)
        XCTAssertEqual(draft.routeVariants[.shortFirst]?.map { $0.activities.count }, [4, 8, 4, 8, 4, 8, 4])
        XCTAssertEqual(draft.routeVariants[.longFirst]?.map { $0.activities.count }, [8, 4, 8, 4, 8, 4, 4])
        XCTAssertEqual(
            draft.routeVariants[.shortFirst]?[1].activities.compactMap(\.segmentKey),
            ["U02", "U02", "U02", "U02", "U03", "U03", "U03", "U03"]
        )
        XCTAssertTrue(draft.routeVariants[.shortFirst]?[1].activities.contains { !$0.visuals.isEmpty && $0.segmentKey == "U02" } == true)
        XCTAssertTrue(draft.routeVariants[.shortFirst]?[1].activities.contains { !$0.visuals.isEmpty && $0.segmentKey == "U03" } == true)
        XCTAssertTrue(draft.routeVariants.values.flatMap { $0 }.contains { $0.title.contains("U10") })
        XCTAssertTrue(draft.routeVariants.values.flatMap { $0 }.allSatisfy { $0.visuals.isEmpty == false })
    }

    func testNarrativeImageAnchorsKeepDocxMetadataAndRendererCanSupplementRoute() throws {
        let docxURL = try makeMinimalDocx()
        defer { try? FileManager.default.removeItem(at: docxURL.deletingLastPathComponent()) }
        let data = try Data(contentsOf: docxURL)
        let anchors = try wordDocumentImageAnchors(from: data)

        XCTAssertEqual(anchors.count, 1)
        XCTAssertEqual(anchors.first?.relationshipID, "rId1")
        XCTAssertEqual(anchors.first?.title, "Rotación")
        XCTAssertEqual(anchors.first?.description, "Esquema de rotación")
        XCTAssertEqual(anchors.first?.paragraphIndex, 2)

        let visual = LearningSituationSessionVisualDraft(
            sourceRelationshipID: "rId1",
            title: "Rotación",
            altText: "Esquema de rotación"
        )
        let result = try PlannerSessionDocxRenderer().render(
            from: docxURL,
            sourceLabel: "Sesión 2 - Continuidad",
            sessionNumber: 2,
            visualReferences: [visual]
        )
        XCTAssertEqual(result.imageCount, 1)
        XCTAssertTrue(result.html.contains("alt=\"Esquema de rotación\""))
        XCTAssertTrue(result.html.contains("Rotación"))
        let activityResult = try PlannerSessionDocxRenderer().renderVisualReferences(
            from: docxURL,
            references: [visual]
        )
        XCTAssertEqual(activityResult.imageCount, 1)
        XCTAssertTrue(activityResult.html.contains("data:image/png;base64,"))
    }

    func testESOSessionHeadersAndFichaImport() throws {
        let blocks: [WordDocumentBlock] = [
            .paragraph("Estructura temporal: 4 sesiones uniformes de 55 minutos (30 minutos útiles de práctica motriz por sesión en pista de Mislata)"),
            .paragraph("Sesión S01 · U01 · Agilidad y control de apoyos en desplazamientos rápidos"),
            .paragraph("Objetivo de hoy: Al terminar la sesión, el alumnado ajusta desaceleraciones tras carrera frontal."),
            .paragraph("Material, espacio y agrupamiento: Pista polideportiva completa, 20 conos y petos."),
            .paragraph("Atención especial: Adaptar amplitud de apoyos si hay sobrecarga articular."),
            .paragraph("1. Explicación inicial · 2–3 minutos"),
            .paragraph("Presentar las reglas y normas de seguridad."),
            .paragraph("2. Calentamiento mediante juego · 5–7 minutos"),
            .paragraph("Juego de activación progresiva."),
            .paragraph("3. Actividad principal · 18–20 minutos"),
            .paragraph("Circuito de postas de agilidad con cambio de dirección."),
            .paragraph("4. Reflexión o registro · 0–4 minutos · (OPCIONAL)"),
            .paragraph("Puesta en común sobre frenadas y balance corporal."),
            .paragraph("Trazabilidad curricular"),
            .paragraph("- Duración útil: 30 minutos"),
            .paragraph("- Evidencia: Registro individual de tiempo en 4×10 m y checklist de apoyos seguros"),
            .paragraph("Sesión S02 · U02 · Estabilidad lumbopélvica y fuerza-resistencia de Core"),
            .paragraph("Objetivo de hoy: Mantener alineación neutra durante planchas dinámicas."),
            .paragraph("Material, espacio y agrupamiento: Gimnasio y esterillas individuales."),
            .paragraph("1. Explicación inicial · 3 minutos"),
            .paragraph("Demostración de alineación lumbopélvica."),
            .paragraph("Trazabilidad curricular"),
            .paragraph("- Duración útil: 30 minutos")
        ]

        let draft = try LearningSituationSessionSequenceDocumentImportService().preview(
            blocks: blocks,
            data: Data("eso-mislata".utf8),
            url: URL(fileURLWithPath: "/tmp/eso-mislata.docx")
        )

        XCTAssertEqual(draft.plans.count, 2)
        XCTAssertEqual(draft.plans[0].sessionNumber, 1)
        XCTAssertEqual(draft.plans[0].title, "U01 · Agilidad y control de apoyos en desplazamientos rápidos")
        XCTAssertEqual(draft.plans[0].effectiveMinutes, 30)
        XCTAssertTrue(draft.plans[0].objective.contains("ajusta desaceleraciones"))
        XCTAssertTrue(draft.plans[0].material.contains("Pista polideportiva completa"))
        XCTAssertTrue(draft.plans[0].adaptations.contains { $0.contains("sobrecarga articular") })
        XCTAssertEqual(draft.plans[1].sessionNumber, 2)
        XCTAssertEqual(draft.plans[1].title, "U02 · Estabilidad lumbopélvica y fuerza-resistencia de Core")
        XCTAssertEqual(draft.plans[1].effectiveMinutes, 30)
    }

    func testBachilleratoSpanishRoutesAndEncuentrosImport() throws {
        let blocks: [WordDocumentBlock] = [
            .paragraph("RUTA 1: OPCIÓN shortFirst (Grupo A)"),
            .paragraph("WEEK 1 — Evaluación diagnóstica inicial"),
            .paragraph("Encuentro E01 · SHORT (30 minutos útiles) · U01 — Coordinación dinámica y decisiones seguras"),
            .paragraph("Objetivo de hoy: Completar el circuito inicial con fluidez."),
            .paragraph("Material, espacio y agrupamiento: Pista completa y balones."),
            .paragraph("1. Explicación inicial · 4 minutos"),
            .paragraph("Explicar normas del circuito."),
            .paragraph("Encuentro E02 · LONG (80 minutos útiles) · U02 + U03 — Estabilidad monopodal y fuerza-resistencia"),
            .paragraph("BLOQUE 1 (40 minutos útiles) · U02 — Circuito cooperativo y estabilidad monopodal"),
            .paragraph("Objetivo del Bloque 1: Mantener balance monopodal durante 30 segundos."),
            .paragraph("DESCANSO LEGAL OBLIGATORIO · 15 minutos (Fuera de cómputo activo)"),
            .paragraph("Descanso, rehidratación y transición ordenada."),
            .paragraph("BLOQUE 2 (40 minutos útiles) · U03 — Fuerza-resistencia de tren inferior"),
            .paragraph("Objetivo del Bloque 2: Realizar sentadillas controladas en 60 segundos."),
            .paragraph("RUTA 2: OPCIÓN longFirst (Grupo B)"),
            .paragraph("WEEK 1 — Evaluación diagnóstica inicial"),
            .paragraph("Encuentro E01 · LONG (80 minutos útiles) · U01 + U02 — Coordinación y estabilidad"),
            .paragraph("BLOQUE 1 (40 minutos útiles) · U01 — Coordinación"),
            .paragraph("Objetivo del Bloque 1: Coordinar apoyos."),
            .paragraph("BLOQUE 2 (40 minutos útiles) · U02 — Estabilidad"),
            .paragraph("Objetivo del Bloque 2: Estabilizar apoyos."),
            .paragraph("Encuentro E02 · SHORT (30 minutos útiles) · U03 — Fuerza-resistencia"),
            .paragraph("Objetivo de hoy: Sentadillas controladas.")
        ]

        let draft = try LearningSituationSessionSequenceDocumentImportService().preview(
            blocks: blocks,
            data: Data("bac-mislata".utf8),
            url: URL(fileURLWithPath: "/tmp/bac-mislata.docx")
        )

        XCTAssertEqual(draft.routeVariants.count, 2)
        XCTAssertEqual(draft.routeVariants[.shortFirst]?.count, 2)
        XCTAssertEqual(draft.routeVariants[.shortFirst]?[0].sessionType, "SHORT")
        XCTAssertEqual(draft.routeVariants[.shortFirst]?[0].effectiveMinutes, 30)
        XCTAssertEqual(draft.routeVariants[.shortFirst]?[1].sessionType, "LONG")
        XCTAssertEqual(draft.routeVariants[.shortFirst]?[1].effectiveMinutes, 80)
        XCTAssertTrue(draft.routeVariants[.shortFirst]?[1].development.contains { $0.title.contains("DESCANSO LEGAL") } == true)

        XCTAssertEqual(draft.routeVariants[.longFirst]?.count, 2)
        XCTAssertEqual(draft.routeVariants[.longFirst]?[0].sessionType, "LONG")
        XCTAssertEqual(draft.routeVariants[.longFirst]?[0].effectiveMinutes, 80)
        XCTAssertEqual(draft.routeVariants[.longFirst]?[1].sessionType, "SHORT")
        XCTAssertEqual(draft.routeVariants[.longFirst]?[1].effectiveMinutes, 30)
    }

    func testBachilleratoSA2BadmintonSessionsImportBothRoutes() throws {
        try requirePersonalDocuments()
        let candidates = [
            URL(fileURLWithPath: "/Users/mariofernandez/Desktop/Programaciones/output/Programación aula/Situaciones de aprendizaje/1º Bachillerato/SA 2 - Smash Together Badminton (1 BAC)/02_SESIONES/sesiones_secuenciadas.docx"),
            URL(fileURLWithPath: "/Users/mariofernandez/Documents/3. Documents HHDC/Curso 2026:2027/Programaciones/output/Programación aula/Situaciones de aprendizaje/1º Bachillerato/SA 2 - Smash Together Badminton (1 BAC)/02_SESIONES/sesiones_secuenciadas.docx")
        ]
        guard let url = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else { return }
        let draft = try LearningSituationSessionSequenceDocumentImportService().preview(from: url)
        for route in [LearningSituationWeeklySequenceRoute.shortFirst, .longFirst] {
            let plans = try XCTUnwrap(draft.routeVariants[route])
            XCTAssertEqual(plans.count, 8)
            for plan in plans {
                let expected = plan.sessionType == "LONG" ? 80 : 30
                let unitKeys = Set(plan.activities.compactMap(\.segmentKey))
                print("SA2-IMPORT \(route.rawValue) \(plan.sourceLabel.prefix(30)) type=\(plan.sessionType) min=\(plan.effectiveMinutes) acts=\(plan.activities.count) units=\(unitKeys.sorted()) sum=\(plan.activities.compactMap(\.plannedMinutes).reduce(0, +)) dev=\(plan.development.count)")
                XCTAssertEqual(plan.effectiveMinutes, expected)
                XCTAssertEqual(plan.activities.compactMap(\.plannedMinutes).reduce(0, +), expected, "\(route.rawValue) \(plan.sourceLabel)")
            }
            let session6 = try XCTUnwrap(plans.first(where: { $0.sessionNumber == 6 }))
            XCTAssertTrue(
                session6.objective.contains("Double-Rotation") ||
                session6.sourceLabel.contains("Lightning Ladder") ||
                session6.title.contains("Lightning Ladder") ||
                session6.title.contains("Escalafón")
            )
            if route == .longFirst {
                XCTAssertEqual(session6.effectiveMinutes, 30)
                XCTAssertEqual(session6.activities.count, 4)
            }
        }
    }

    func testBachilleratoSA4bHandballSessionsImportBothRoutes() throws {
        try requirePersonalDocuments()
        let url = URL(fileURLWithPath: "/Users/mariofernandez/Desktop/Programaciones/output/Programación aula/Situaciones de aprendizaje/1º Bachillerato/SA 4b - Balonmano (1 BAC)/02_SESIONES/sesiones_secuenciadas.docx")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let draft = try LearningSituationSessionSequenceDocumentImportService().preview(from: url)
        for route in [LearningSituationWeeklySequenceRoute.shortFirst, .longFirst] {
            let plans = try XCTUnwrap(draft.routeVariants[route])
            XCTAssertEqual(plans.count, 7)
            var units = Set<String>()
            for plan in plans {
                let expected = plan.sessionType == "SHORT" ? 30 : (plan.sessionType == "LONG_PART_1" ? 40 : 80)
                let keys = Set(plan.activities.compactMap(\.segmentKey))
                units.formUnion(keys)
                print("SA4B-IMPORT \(route.rawValue) type=\(plan.sessionType) min=\(plan.effectiveMinutes) acts=\(plan.activities.count) units=\(keys.sorted()) sum=\(plan.activities.compactMap(\.plannedMinutes).reduce(0, +))")
                XCTAssertEqual(plan.effectiveMinutes, expected)
                XCTAssertEqual(plan.activities.compactMap(\.plannedMinutes).reduce(0, +), expected, "\(route.rawValue) \(plan.sourceLabel)")
            }
            XCTAssertEqual(units.count, 10, "\(route.rawValue) debe cubrir U01-U10")
        }
    }

    /// SA de 1º BAC en formato narrativo (BLOQUE CORTO/LARGO): ambas rutas importan con los minutos exactos.
    func testBachilleratoNarrativeSAsImportBothRoutes() throws {
        try requirePersonalDocuments()
        let root = "/Users/mariofernandez/Desktop/Programaciones/output/Programación aula/Situaciones de aprendizaje/1º Bachillerato"
        let cases: [(folder: String, units: Int)] = [
            ("SA 5 - Primeros Auxilios y RCP (1 BAC)", 3),
            ("SA 6 - Ultimate Frisbee (1 BAC)", 8),
            ("SA 7 - Acrosport y Evento Sostenible (1 BAC)", 8),
            ("SA 2b - Challenge Yourself (1 BAC)", 8),
            ("SA 3 - Building Health", 10),
            ("SA 4 - Pilota Valenciana (1 BAC)", 6),
            ("00 - Evaluación Inicial (1 BAC)", 4),
        ]
        for item in cases {
            let url = URL(fileURLWithPath: "\(root)/\(item.folder)/02_SESIONES/sesiones_secuenciadas.docx")
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            let draft = try LearningSituationSessionSequenceDocumentImportService().preview(from: url)
            for route in [LearningSituationWeeklySequenceRoute.shortFirst, .longFirst] {
                let plans = try XCTUnwrap(draft.routeVariants[route], item.folder)
                var units = Set<String>()
                for plan in plans {
                    let expected = plan.sessionType == "SHORT" ? 30 : (plan.sessionType == "LONG_PART_1" ? 40 : 80)
                    units.formUnion(plan.activities.compactMap(\.segmentKey))
                    print("NARR-IMPORT visuals=\(plan.visuals.count) \(item.folder.prefix(5)) \(route.rawValue) type=\(plan.sessionType) min=\(plan.effectiveMinutes) acts=\(plan.activities.count) sum=\(plan.activities.compactMap(\.plannedMinutes).reduce(0, +))")
                    XCTAssertEqual(plan.effectiveMinutes, expected, "\(item.folder) \(route.rawValue)")
                    XCTAssertEqual(plan.activities.compactMap(\.plannedMinutes).reduce(0, +), expected, "\(item.folder) \(route.rawValue) \(plan.sourceLabel)")
                }
                XCTAssertEqual(units.count, item.units, "\(item.folder) \(route.rawValue) debe cubrir todas las unidades")
            }
        }
    }

    func testBachilleratoSA1BaseballWeeklySessionsImport() throws {
        try requirePersonalDocuments()
        let url = URL(fileURLWithPath: "/Users/mariofernandez/Desktop/Programaciones/output/Programación aula/Situaciones de aprendizaje/1º Bachillerato/SA 1 - Béisbol (1 BAC)/02_SESIONES/sesiones_secuenciadas.docx")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let draft = try LearningSituationSessionSequenceDocumentImportService().preview(from: url)
        for plan in draft.plans {
            print("SA1-IMPORT visuals=\(plan.visuals.count) \(plan.sessionNumber) type=\(plan.sessionType) min=\(plan.effectiveMinutes) acts=\(plan.activities.count) dev=\(plan.development.count) week=\(plan.weekKey ?? "-")")
        }
        XCTAssertEqual(draft.plans.count, 10)
        XCTAssertTrue(draft.plans.allSatisfy { !$0.objective.isEmpty })
    }

    func testMislataCurricularFilesImportSuccessfully() throws {
        try requirePersonalDocuments()
        let service = LearningSituationSessionSequenceDocumentImportService()

        // 3º ESO SA 0
        let eso3SA0URL = URL(fileURLWithPath: "/Users/mariofernandez/Desktop/Programaciones/output/Programación aula/Situaciones de aprendizaje/3º ESO/SA 0 - Evaluación Inicial (3º ESO)/02_SESIONES/sesiones_secuenciadas.docx")
        if FileManager.default.fileExists(atPath: eso3SA0URL.path) {
            let draft = try service.preview(from: eso3SA0URL)
            XCTAssertEqual(draft.plans.count, 4)
            XCTAssertTrue(draft.plans.allSatisfy { !$0.title.isEmpty && !$0.objective.isEmpty && $0.effectiveMinutes == 30 })
        }

        // 3º ESO SA 1
        let eso3SA1URL = URL(fileURLWithPath: "/Users/mariofernandez/Desktop/Programaciones/output/Programación aula/Situaciones de aprendizaje/3º ESO/SA 1 - Colpbol Pinfuvote (3º ESO)/02_SESIONES/sesiones_secuenciadas_colpbol.docx")
        if FileManager.default.fileExists(atPath: eso3SA1URL.path) {
            let draft = try service.preview(from: eso3SA1URL)
            XCTAssertEqual(draft.plans.count, 8)
            XCTAssertTrue(draft.plans.allSatisfy { !$0.title.isEmpty && !$0.objective.isEmpty && $0.effectiveMinutes == 30 })
        }

        // 4º ESO SA 0
        let eso4SA0URL = URL(fileURLWithPath: "/Users/mariofernandez/Desktop/Programaciones/output/Programación aula/Situaciones de aprendizaje/4º ESO/SA 0 - Evaluación Inicial (4º ESO)/02_SESIONES/sesiones_secuenciadas.docx")
        if FileManager.default.fileExists(atPath: eso4SA0URL.path) {
            let draft = try service.preview(from: eso4SA0URL)
            XCTAssertEqual(draft.plans.count, 3)
            XCTAssertTrue(draft.plans.allSatisfy { !$0.title.isEmpty && !$0.objective.isEmpty && $0.effectiveMinutes == 30 })
        }

        // 4º ESO SA 1
        let eso4SA1URL = URL(fileURLWithPath: "/Users/mariofernandez/Desktop/Programaciones/output/Programación aula/Situaciones de aprendizaje/4º ESO/SA 1 - Balonmano (4º ESO)/02_SESIONES/sesiones_secuenciadas.docx")
        if FileManager.default.fileExists(atPath: eso4SA1URL.path) {
            let draft = try service.preview(from: eso4SA1URL)
            XCTAssertEqual(draft.plans.count, 8)
            XCTAssertTrue(draft.plans.allSatisfy { !$0.title.isEmpty && !$0.objective.isEmpty && $0.effectiveMinutes == 30 })
        }

        // 1º Bachillerato SA 0
        let bacSA0URL = URL(fileURLWithPath: "/Users/mariofernandez/Desktop/Programaciones/output/Programación aula/Situaciones de aprendizaje/1º Bachillerato/00 - Evaluación Inicial (1 BAC)/02_SESIONES/sesiones_secuenciadas.docx")
        if FileManager.default.fileExists(atPath: bacSA0URL.path) {
            let draft = try service.preview(from: bacSA0URL)
            XCTAssertEqual(draft.routeVariants.count, 2)
            XCTAssertEqual(draft.routeVariants[.shortFirst]?.count, 3)
            XCTAssertEqual(draft.routeVariants[.longFirst]?.count, 3)
            XCTAssertTrue(draft.routeVariants.values.flatMap { $0 }.allSatisfy { !$0.title.isEmpty && !$0.objective.isEmpty })
        }

        // 1º Bachillerato SA 1
        let bacSA1URL = URL(fileURLWithPath: "/Users/mariofernandez/Desktop/Programaciones/output/Programación aula/Situaciones de aprendizaje/1º Bachillerato/SA 1 - Building Health/02_SESIONES/sesiones_secuenciadas.docx")
        if FileManager.default.fileExists(atPath: bacSA1URL.path) {
            let draft = try service.preview(from: bacSA1URL)
            XCTAssertEqual(draft.routeVariants.count, 2)
            XCTAssertEqual(draft.routeVariants[.shortFirst]?.count, 7)
            XCTAssertEqual(draft.routeVariants[.longFirst]?.count, 7)
            XCTAssertTrue(draft.routeVariants.values.flatMap { $0 }.allSatisfy { !$0.title.isEmpty && !$0.objective.isEmpty })
        }
    }

    func testCooperativeChallengeCriteriaGetVisualKeysAndStopwatch() {
        let service = LearningSituationAssessmentInstrumentsImportService.self
        let cases: [(String, String?)] = [
            ("🤸 Motor Adaptability under Constraints (2.1)", "coop.motor_adaptability"),
            ("💡 Tactical Design & Shared Leadership (3.2)", "coop.tactical_roles"),
            ("🤝 Inclusive Dialogue & Conflict Resolution (3.3)", "coop.inclusive_dialogue"),
            ("⏱️ Rally Official Time · cronómetro (2.1)", nil),
            ("🏁 Rally Execution: Transitions & Penalties (2.1 · 3.3)", "coop.rally_execution"),
            ("🧩 Cooperative Challenge Creation (3.2)", "coop.challenge_creation"),
            ("Slalom de ida en 4 conos (30 cm) con cara plana", "hockey.dribble_flat_face"),
            ("Pase push a la pared y control tras rebote", "hockey.push_flick"),
            ("Vuelta al slalom y finalización antes de la línea de inicio", "hockey.shot_on_goal"),
        ]
        for (title, expected) in cases {
            XCTAssertEqual(service.inferCriterionPresentation(title: title, descriptors: []).visualKey, expected, title)
        }

        let stopwatch = service.inferCriterionPresentation(
            title: "⏱️ Rally Official Time · cronómetro (2.1)",
            descriptors: [
                "150 s or more, or the team does not finish the three stations.",
                "Between 120 and 150 s.",
                "Between 90 and 120 s.",
                "Under 90 s."
            ]
        )
        XCTAssertNil(stopwatch.visualKey)
        XCTAssertEqual(stopwatch.timingConfig, "lower;90.0;120.0;150.0")
    }

    func testCooperativeChallengeVisualsHaveFourScenesPerKey() {
        for key in ["coop.motor_adaptability", "coop.tactical_roles", "coop.inclusive_dialogue",
                    "coop.rally_execution", "coop.challenge_creation"] {
            XCTAssertTrue(RubricVisuals.isKnown(key), key)
            for rank in 0..<4 {
                XCTAssertNotNil(RubricVisuals.scene(key: key, rank: rank), "\(key) nivel \(rank + 1)")
            }
            XCTAssertNil(RubricVisuals.scene(key: key, rank: 4), key)
        }
        let template = RubricTemplateCatalog.templates.first { $0.id == "ef-retos-cooperativos-visual" }
        XCTAssertEqual(template?.criteria.count, 6)
        XCTAssertEqual(template?.criteria.map(\.weight).reduce(0, +) ?? 0, 1.0, accuracy: 0.0001)
    }

    private func makeAssessmentInstrumentDocx() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("assessment-instrument-docx-\(UUID().uuidString)", isDirectory: true)
        let wordDirectory = root.appendingPathComponent("word", isDirectory: true)
        try FileManager.default.createDirectory(at: wordDirectory, withIntermediateDirectories: true)

        let document = """
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>
          <w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>SA 0 - Assessment instruments</w:t></w:r></w:p>
          <w:p><w:r><w:t>1. Initial diagnostic checklist - 100%</w:t></w:r></w:p>
          <w:p><w:r><w:t>Completed by the teacher: mark an item when the student demonstrates it safely.</w:t></w:r></w:p>
          <w:tbl>
            <w:tr><w:tc><w:p><w:r><w:t>Checklist item</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Select when achieved</w:t></w:r></w:p></w:tc></w:tr>
            <w:tr><w:tc><w:p><w:r><w:t>Safety</w:t></w:r></w:p></w:tc><w:tc><w:p/></w:tc></w:tr>
            <w:tr><w:tc><w:p><w:r><w:t>Technical control</w:t></w:r></w:p></w:tc><w:tc><w:p/></w:tc></w:tr>
            <w:tr><w:tc><w:p><w:r><w:t>Cooperation</w:t></w:r></w:p></w:tc><w:tc><w:p/></w:tc></w:tr>
            <w:tr><w:tc><w:p><w:r><w:t>Autonomy</w:t></w:r></w:p></w:tc><w:tc><w:p/></w:tc></w:tr>
          </w:tbl>
          <w:p><w:r><w:t>Numeric rule in the app: checked items ÷ 4 × 10.</w:t></w:r></w:p>
          <w:p><w:r><w:t>App import mapping</w:t></w:r></w:p>
          <w:p><w:r><w:t>Import this DOCX through the app's assessment-instrument importer.</w:t></w:r></w:p>
        </w:body></w:document>
        """
        try Data(document.utf8).write(to: wordDirectory.appendingPathComponent("document.xml"))

        let archiveURL = root.appendingPathComponent("assessment-instrument.docx")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.currentDirectoryURL = root
        process.arguments = ["-q", "-r", archiveURL.path, "word"]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return archiveURL
    }

    private func makeStudentAssessmentDocx(includeOpenQuestions: Bool) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("student-assessment-docx-\(UUID().uuidString)", isDirectory: true)
        let wordDirectory = root.appendingPathComponent("word", isDirectory: true)
        try FileManager.default.createDirectory(at: wordDirectory, withIntermediateDirectories: true)

        let openQuestionsXML = includeOpenQuestions ? """
          <w:p><w:r><w:t>Preguntas de reflexión metacognitiva:</w:t></w:r></w:p>
          <w:p><w:r><w:t>1. ¿Qué aspecto de tu juego has mejorado más?: ____________________</w:t></w:r></w:p>
          <w:p><w:r><w:t>2. ¿Qué ayuda diste a tu compañero/a durante los partidos?: ____________________</w:t></w:r></w:p>
        """ : ""

        let document = """
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>
          <w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>SA 2 - Bádminton</w:t></w:r></w:p>
          <w:p><w:r><w:t>4. Rúbrica de autoevaluación y coevaluación del progreso - 25%</w:t></w:r></w:p>
          <w:p><w:r><w:t>* Tipo: Evaluación del alumnado</w:t></w:r></w:p>
          <w:p><w:r><w:t>* Criterios evaluados: 2.3 y 3.3</w:t></w:r></w:p>
          <w:p><w:r><w:t>* Peso: 25%</w:t></w:r></w:p>
          <w:p><w:r><w:t>* Evidencia principal: Pasaporte técnico</w:t></w:r></w:p>
          <w:p><w:r><w:t>* Momentos de recogida: M2 (Encuentro E05) y M3 (Encuentro E08 / U12: balance final de la SA).</w:t></w:r></w:p>
          <w:tbl>
            <w:tr>
              <w:tc><w:p><w:r><w:t>Indicador</w:t></w:r></w:p></w:tc>
              <w:tc><w:p><w:r><w:t>1 Inicial</w:t></w:r></w:p></w:tc>
              <w:tc><w:p><w:r><w:t>2 Básico</w:t></w:r></w:p></w:tc>
              <w:tc><w:p><w:r><w:t>3 Adecuado</w:t></w:r></w:p></w:tc>
              <w:tc><w:p><w:r><w:t>4 Avanzado</w:t></w:r></w:p></w:tc>
            </w:tr>
            <w:tr>
              <w:tc><w:p><w:r><w:t>Autoconciencia reflexiva</w:t></w:r></w:p></w:tc>
              <w:tc><w:p><w:r><w:t>Desc 1</w:t></w:r></w:p></w:tc>
              <w:tc><w:p><w:r><w:t>Desc 2</w:t></w:r></w:p></w:tc>
              <w:tc><w:p><w:r><w:t>Desc 3</w:t></w:r></w:p></w:tc>
              <w:tc><w:p><w:r><w:t>Desc 4</w:t></w:r></w:p></w:tc>
            </w:tr>
            <w:tr>
              <w:tc><w:p><w:r><w:t>Feedback constructivo</w:t></w:r></w:p></w:tc>
              <w:tc><w:p><w:r><w:t>Desc 1</w:t></w:r></w:p></w:tc>
              <w:tc><w:p><w:r><w:t>Desc 2</w:t></w:r></w:p></w:tc>
              <w:tc><w:p><w:r><w:t>Desc 3</w:t></w:r></w:p></w:tc>
              <w:tc><w:p><w:r><w:t>Desc 4</w:t></w:r></w:p></w:tc>
            </w:tr>
          </w:tbl>
          \(openQuestionsXML)
        </w:body></w:document>
        """
        try Data(document.utf8).write(to: wordDirectory.appendingPathComponent("document.xml"))

        let archiveURL = root.appendingPathComponent("student-assessment.docx")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.currentDirectoryURL = root
        process.arguments = ["-q", "-r", archiveURL.path, "word"]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return archiveURL
    }

    private func makeMinimalDocx() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("planner-docx-\(UUID().uuidString)", isDirectory: true)
        let wordDirectory = root.appendingPathComponent("word", isDirectory: true)
        let relationshipsDirectory = wordDirectory.appendingPathComponent("_rels", isDirectory: true)
        let mediaDirectory = wordDirectory.appendingPathComponent("media", isDirectory: true)
        try FileManager.default.createDirectory(at: relationshipsDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: mediaDirectory, withIntermediateDirectories: true)

        let document = """
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">
          <w:body>
            <w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>Sesión 1 - Acogida</w:t></w:r></w:p>
            <w:p><w:r><w:t>Objetivo de la sesión.</w:t></w:r></w:p>
            <w:tbl><w:tr><w:tc><w:p><w:r><w:t>Actividad</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Tiempo</w:t></w:r></w:p></w:tc></w:tr><w:tr><w:tc><w:p><w:r><w:t>Juego cooperativo</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>20 min</w:t></w:r></w:p></w:tc></w:tr></w:tbl>
            <w:p><w:r><w:drawing><wp:inline><wp:docPr name="Picture 1" title="Rotación" descr="Esquema de rotación"/><a:graphic><a:graphicData><a:blip r:embed="rId1"/></a:graphicData></a:graphic></wp:inline></w:drawing></w:r></w:p>
            <w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>Sesión 2 - Continuidad</w:t></w:r></w:p>
            <w:p><w:r><w:t>Este contenido no debe aparecer.</w:t></w:r></w:p>
          </w:body>
        </w:document>
        """
        let relationships = """
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Target="media/image1.png" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image"/></Relationships>
        """
        try Data(document.utf8).write(to: wordDirectory.appendingPathComponent("document.xml"))
        try Data(relationships.utf8).write(to: relationshipsDirectory.appendingPathComponent("document.xml.rels"))
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: mediaDirectory.appendingPathComponent("image1.png"))

        let archiveURL = root.appendingPathComponent("session.docx")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.currentDirectoryURL = root
        process.arguments = ["-q", "-r", archiveURL.path, "word"]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return archiveURL
    }

    private func makeDocx(named prefix: String, body: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        let wordDirectory = root.appendingPathComponent("word", isDirectory: true)
        try FileManager.default.createDirectory(at: wordDirectory, withIntermediateDirectories: true)
        let document = """
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>
        \(body)
        </w:body></w:document>
        """
        try Data(document.utf8).write(to: wordDirectory.appendingPathComponent("document.xml"))
        let archiveURL = root.appendingPathComponent("session.docx")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.currentDirectoryURL = root
        process.arguments = ["-q", "-r", archiveURL.path, "word"]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return archiveURL
    }

    private func makeWeeklyDocx() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("planner-weekly-docx-\(UUID().uuidString)", isDirectory: true)
        let wordDirectory = root.appendingPathComponent("word", isDirectory: true)
        try FileManager.default.createDirectory(at: wordDirectory, withIntermediateDirectories: true)
        let document = """
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>
          <w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>WEEK 1 - Sample week</w:t></w:r></w:p>
          <w:p><w:r><w:t>LONG BLOCK | 90 effective minutes</w:t></w:r></w:p>
          <w:tbl><w:tr><w:tc><w:p><w:r><w:t>Long-only activity</w:t></w:r></w:p></w:tc></w:tr></w:tbl>
          <w:p><w:r><w:t>SHORT BLOCK | 30 effective minutes</w:t></w:r></w:p>
          <w:tbl><w:tr><w:tc><w:p><w:r><w:t>Short-only activity</w:t></w:r></w:p></w:tc></w:tr></w:tbl>
          <w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>WEEK 2 - Next week</w:t></w:r></w:p>
          <w:tbl><w:tr><w:tc><w:p><w:r><w:t>Next-week activity</w:t></w:r></w:p></w:tc></w:tr></w:tbl>
        </w:body></w:document>
        """
        try Data(document.utf8).write(to: wordDirectory.appendingPathComponent("document.xml"))
        let archiveURL = root.appendingPathComponent("session.docx")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.currentDirectoryURL = root
        process.arguments = ["-q", "-r", archiveURL.path, "word"]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return archiveURL
    }
}
