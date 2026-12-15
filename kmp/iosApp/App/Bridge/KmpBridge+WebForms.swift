import Foundation
import MiGestorKit
import CryptoKit
import os

enum WebPeerPublishGuard {
    static let groupsFailure = "No se pudieron leer los grupos. No se ha publicado la coevaluación para no dejarla sin equipos."
}

extension KmpBridge {
    /// Registro de diagnóstico de Entregas web: solo cuentas, estados y los 8
    /// primeros caracteres del formulario. Nunca nombres ni respuestas.
    /// Se lee con `log show --predicate 'subsystem == "com.migestor.entregas-web"'`.
    static let registroEntregas = Logger(subsystem: "com.migestor.entregas-web", category: "importar")

    // MARK: - Publicación de formularios web

    /// Columnas del grupo que tienen una plantilla de instrumento y por tanto se
    /// pueden publicar. Se hace una consulta por columna, y está bien: son unas
    /// pocas decenas y esto corre una vez al abrir la pantalla, no por celda.
    func listPublishableWebForms(classId: Int64) async -> [WebPublishableInstrument] {
        guard let columnas = try? await container.notebookRepository
            .listNotebookVisibleColumns(classId: classId, tabId: nil) else { return [] }

        let publicados = (try? await container.webSubmissionsRepository
            .listFormInstancesForClass(classId: classId)) ?? []

        // El resumen de columnas no dice si cuentan para la media; la definición
        // completa sí. Hace falta para avisar cuando una coevaluación solo
        // informativa va a entrar en la nota.
        let definiciones = (try? await container.notebookRepository
            .loadNotebookSnapshot(classId: classId))?.columns ?? []
        let cuentaEnMedia = Dictionary(
            definiciones.map { ($0.id, $0.countsTowardAverage) },
            uniquingKeysWith: { primero, _ in primero }
        )

        var salida: [WebPublishableInstrument] = []
        for columna in columnas {
            guard let detalle = try? await container.notebookInstrumentsRepository
                .getTemplateForColumn(columnId: columna.id),
                  !detalle.items.isEmpty else { continue }
            // Una pregunta de elección sin opciones no se puede responder, así que
            // el formulario entero sería inservible. Se detecta aquí para avisarlo
            // en la lista y no al pulsar Publicar.
            let sinOpciones = detalle.items.first {
                $0.type == .choice && $0.options.count < 2
            }
            let problema = sinOpciones.map {
                "«\($0.title)» es de elección y no tiene opciones. Edita el instrumento y añádelas."
            }
            let paradas = WebPassportSections.split(
                titles: detalle.items.sorted { $0.order < $1.order }.map(\.title),
                fallbackTitle: detalle.template_.title
            ).stops.map { "\($0.title) · \($0.itemIndexes.count) \($0.itemIndexes.count == 1 ? "pregunta" : "preguntas")" }

            salida.append(
                WebPublishableInstrument(
                    columnId: columna.id,
                    columnTitle: columna.title,
                    templateTitle: detalle.template_.title,
                    itemCount: detalle.items.count,
                    alreadyPublished: publicados.contains {
                        $0.columnId == columna.id && !$0.revoked
                    },
                    blockingIssue: problema,
                    passportStops: paradas,
                    scaleItems: detalle.items
                        .sorted { $0.order < $1.order }
                        .filter { $0.type == .scale14 }
                        .map { WebPublishableScaleItem(id: $0.id, title: $0.title) },
                    countsTowardAverage: cuentaEnMedia[columna.id] ?? true
                )
            )
        }
        return salida
    }

    /// Formularios publicados de un grupo, del más reciente al más antiguo.
    func listWebFormInstances(classId: Int64) async throws -> [WebFormInstance] {
        try await container.webSubmissionsRepository.listFormInstancesForClass(classId: classId)
    }

    /// Resumen global para la bandeja de Entregas web del Mac.
    /// La tabla de correspondencias sigue siendo local; solo se agregan sus
    /// metadatos para presentar grupo, estado y actividad de importación.
    func listWebSubmissionTasks() async -> [WebSubmissionTaskInfo] {
        guard let instancias = try? await container.webSubmissionsRepository
            .listAllFormInstances() else { return [] }

        var titlesByColumnId: [String: String] = [:]
        for classId in Set(instancias.map(\.classId)) {
            let columnas = (try? await container.notebookRepository
                .listNotebookVisibleColumns(classId: classId, tabId: nil)) ?? []
            for columna in columnas {
                titlesByColumnId[columna.id] = columna.title
            }
        }

        let ahora = Int64(Date().timeIntervalSince1970 * 1000)
        var resultado: [WebSubmissionTaskInfo] = []
        for instancia in instancias {
            let ledger = (try? await container.webSubmissionsRepository
                .listLedgerForForm(formInstanceId: instancia.formInstanceId)) ?? []
            let aliases = (try? await container.webSubmissionsRepository
                .listAliases(formInstanceId: instancia.formInstanceId)) ?? []
            let importadas = ledger.filter { $0.status == "IMPORTED" }
            let uniqueSubmittedStudentIds = Set(importadas.compactMap { $0.studentId?.int64Value })
                    let estado: WebSubmissionTaskStatus
                    if instancia.revoked {
                        estado = .revoked
            } else if instancia.expiresAtEpochMs <= ahora {
                estado = .expired
            } else {
                estado = .active
            }

            let nombreGrupo = classes.first(where: { $0.id == instancia.classId })?.name
                ?? "Grupo \(instancia.classId)"
            // Solo se comprueba lo que aún puede recibir entregas.
            let desfasada = estado == .active && !instancia.archived
                ? !(await webFormInstrumentMatches(formInstanceId: instancia.formInstanceId, columnId: instancia.columnId))
                : false
            resultado.append(
                WebSubmissionTaskInfo(
                    formInstanceId: instancia.formInstanceId,
                    classId: instancia.classId,
                    groupName: nombreGrupo,
                    title: instancia.title,
                    columnTitle: titlesByColumnId[instancia.columnId] ?? instancia.columnId,
                    status: estado,
                    isArchived: instancia.archived,
                    expiresAtEpochMs: instancia.expiresAtEpochMs,
                    importedCount: importadas.count,
                    lastImportedAtEpochMs: importadas.map(\.importedAtEpochMs).max(),
                    mode: instancia.mode,
                    instrumentOutdated: desfasada,
                    totalStudents: aliases.count,
                    submittedStudentCount: uniqueSubmittedStudentIds.count
                )
            )
        }

        let orden: [WebSubmissionTaskStatus: Int] = [.active: 0, .expired: 1, .revoked: 2]
        return resultado.sorted {
            if $0.isArchived != $1.isArchived {
                return !$0.isArchived
            }
            if $0.status != $1.status {
                return (orden[$0.status] ?? 9) < (orden[$1.status] ?? 9)
            }
            return $0.expiresAtEpochMs > $1.expiresAtEpochMs
        }
    }

    /// Marca una tarea como revocada sin borrar su historial ni sus entregas.
    ///
    /// La revocación es local a este Mac: el manifiesto público ya desplegado
    /// no puede cambiarse desde la app porque su firma pertenece al formulario
    /// publicado. La bandeja deja de considerarlo activo y conserva la clave,
    /// alias y ledger para poder importar archivos válidos recibidos antes.
    func revokeWebForm(formInstanceId: String) async throws {
        guard let instance = try await container.webSubmissionsRepository
            .getFormInstance(formInstanceId: formInstanceId) else {
            throw NSError(
                domain: "WebSubmissions",
                code: 404,
                userInfo: [NSLocalizedDescriptionKey: "No se encontró la tarea web que se quiere revocar."]
            )
        }
        guard !instance.revoked else { return }
        try await container.webSubmissionsRepository.revokeFormInstance(
            formInstanceId: formInstanceId,
            updatedAtEpochMs: Int64(Date().timeIntervalSince1970 * 1000)
        )
        notifyWebSubmissionsSyncNeeded()
    }

    /// Revoca varias tareas en una transacción del repositorio y conserva la
    /// información privada necesaria para importar entregas ya recibidas.
    func revokeWebForms(formInstanceIds: [String]) async throws {
        guard !formInstanceIds.isEmpty else { return }
        try await container.webSubmissionsRepository.revokeFormInstances(
            formInstanceIds: formInstanceIds,
            updatedAtEpochMs: Int64(Date().timeIntervalSince1970 * 1000)
        )
        notifyWebSubmissionsSyncNeeded()
    }

    /// Archiva tareas solo en la bandeja local. No revoca el formulario web.
    func archiveWebForms(formInstanceIds: [String]) async throws {
        guard !formInstanceIds.isEmpty else { return }
        try await container.webSubmissionsRepository.archiveFormInstances(
            formInstanceIds: formInstanceIds,
            updatedAtEpochMs: Int64(Date().timeIntervalSince1970 * 1000)
        )
        notifyWebSubmissionsSyncNeeded()
    }

    func restoreArchivedWebForms(formInstanceIds: [String]) async throws {
        guard !formInstanceIds.isEmpty else { return }
        try await container.webSubmissionsRepository.restoreArchivedFormInstances(
            formInstanceIds: formInstanceIds,
            updatedAtEpochMs: Int64(Date().timeIntervalSince1970 * 1000)
        )
        notifyWebSubmissionsSyncNeeded()
    }

    /// Reabre una tarea caducada o revocada ampliando su fecha límite sin cambiar
    /// claves ni enlaces: si tiene buzón, actualiza `expiresAt` en `buzon.php` con
    /// la misma clave de lectura y depósito, y luego hace UPDATE seguro en local.
    func reopenWebForm(
        formInstanceId: String,
        newExpiresAt: Date,
        baseURL: String
    ) async throws {
        let now = Date()
        guard newExpiresAt > now.addingTimeInterval(60) else {
            throw NSError(
                domain: "WebSubmissions",
                code: 400,
                userInfo: [NSLocalizedDescriptionKey: "La nueva fecha límite debe ser posterior al momento actual."]
            )
        }
        let maxExpiry = now.addingTimeInterval(364 * 86_400)
        let clampedExpiry = min(newExpiresAt, maxExpiry)

        guard (try await container.webSubmissionsRepository.getFormInstance(formInstanceId: formInstanceId)) != nil else {
            throw NSError(
                domain: "WebSubmissions",
                code: 404,
                userInfo: [NSLocalizedDescriptionKey: "No se encontró la tarea web que se quiere reabrir."]
            )
        }

        if let readToken = WebSubmissionInbox.readToken(formInstanceId: formInstanceId), !baseURL.isEmpty {
            guard let accountKey = WebSubmissionInbox.accountKey else {
                throw WebSubmissionInbox.InboxError.noAccountKey
            }
            guard let depositToken = WebSubmissionPrivateLinksStore.readDepositToken(formInstanceId: formInstanceId) else {
                throw NSError(
                    domain: "WebSubmissions",
                    code: 404,
                    userInfo: [NSLocalizedDescriptionKey: "No se encontró la hoja privada de enlaces en este dispositivo para reactivar el buzón. Reabre desde el Mac donde se publicó o vuelve a publicar la tarea."]
                )
            }
            let aliases = try await container.webSubmissionsRepository
                .listAliases(formInstanceId: formInstanceId)
                .map(\.alias)
            guard !aliases.isEmpty else {
                throw NSError(
                    domain: "WebSubmissions",
                    code: 404,
                    userInfo: [NSLocalizedDescriptionKey: "Esta tarea no tiene enlaces de alumnado registrados."]
                )
            }
            try await WebSubmissionInboxClient(url: WebSubmissionInbox.url(baseURL: baseURL)).register(
                formInstanceId: formInstanceId,
                accountKey: accountKey,
                depositToken: depositToken,
                readToken: readToken,
                expiresAt: clampedExpiry,
                aliases: aliases
            )
        }

        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        let newExpiresMs = Int64(clampedExpiry.timeIntervalSince1970 * 1000)
        try await container.webSubmissionsRepository.extendFormInstanceDeadline(
            formInstanceId: formInstanceId,
            newExpiresAtEpochMs: newExpiresMs,
            updatedAtEpochMs: nowMs
        )
        schedulePortalRepublish(formInstanceIds: [formInstanceId])
        notifyWebSubmissionsSyncNeeded()
    }

    func notifyWebSubmissionsSyncNeeded() {
        #if os(iOS)
        triggerAutoSyncSoon(delayNanoseconds: 250_000_000)
        #endif
        Task { await self.syncWebSubmissionAssetsIfPaired() }
    }

    struct WebPeerGroupInfo: Identifiable, Hashable {
        var id: Int64 { groupId }
        let groupId: Int64
        let groupName: String
        let studentIds: [Int64]
    }

    struct WebPeerDetectionResult: Hashable {
        let learningSituationId: Int64?
        let learningSituationTitle: String?
        let groups: [WebPeerGroupInfo]
        let assignedStudentCount: Int
        let unassignedStudentCount: Int
        let totalStudents: Int
        var loadFailed: Bool = false
    }

    /// Detecta la Situación de Aprendizaje vinculada a una columna y los grupos de trabajo asociados a ella.
    func detectPeerGroupsForColumn(classId: Int64, columnId: String) async -> WebPeerDetectionResult {
        let alumnado: [Student]
        do {
            alumnado = try await container.classesRepository.listStudentsInClass(classId: classId)
        } catch {
            return WebPeerDetectionResult(
                learningSituationId: nil,
                learningSituationTitle: nil,
                groups: [],
                assignedStudentCount: 0,
                unassignedStudentCount: 0,
                totalStudents: 0,
                loadFailed: true
            )
        }
        let totalStudents = alumnado.count
        guard totalStudents > 0 else {
            return WebPeerDetectionResult(
                learningSituationId: nil,
                learningSituationTitle: nil,
                groups: [],
                assignedStudentCount: 0,
                unassignedStudentCount: 0,
                totalStudents: 0
            )
        }

        let snapshot = try? await container.notebookRepository.loadNotebookSnapshot(classId: classId)
        let colDef = snapshot?.columns.first(where: { $0.id == columnId })
        let tabs = snapshot?.tabs ?? []

        // 1. Buscar si hay una Situación de Aprendizaje asociada a la columna
        let situaciones = (try? await container.learningSituationsRepository.listSituations()) ?? []
        var detectedSituationId: Int64?
        var detectedSituationTitle: String?

        for sit in situaciones {
            let recursos = (try? await container.learningSituationsRepository.listLinkedResources(learningSituationId: sit.id)) ?? []
            if recursos.contains(where: { $0.resourceId == columnId }) {
                detectedSituationId = sit.id
                detectedSituationTitle = sit.title
                break
            }
        }

        // Si no se encontró por recurso enlazado, comprobar si coincide por el título de la unidad/situación en la columna
        if detectedSituationId == nil, let unit = colDef?.unitOrSituation?.trimmingCharacters(in: .whitespacesAndNewlines), !unit.isEmpty {
            if let coincidencia = situaciones.first(where: { $0.title.localizedCaseInsensitiveCompare(unit) == .orderedSame }) {
                detectedSituationId = coincidencia.id
                detectedSituationTitle = coincidencia.title
            }
        }

        // 2. Cargar grupos y miembros de la clase
        let allGroups: [NotebookWorkGroup]
        let allMembers: [NotebookWorkGroupMember]
        do {
            allGroups = try await container.notebookConfigRepository.listWorkGroups(classId: classId, tabId: nil)
            allMembers = try await container.notebookConfigRepository.listWorkGroupMembers(classId: classId, tabId: nil)
        } catch {
            return WebPeerDetectionResult(
                learningSituationId: nil,
                learningSituationTitle: nil,
                groups: [],
                assignedStudentCount: 0,
                unassignedStudentCount: 0,
                totalStudents: totalStudents,
                loadFailed: true
            )
        }

        // 3. Resolución inclusiva de grupos:
        //    a) Grupos asignados a la SA vinculada
        //    b) Fallback: grupos de la pestaña de la columna (o familia de pestañas)
        //    c) Fallback: grupos generales de la clase
        var candidateGroups: [NotebookWorkGroup] = []
        if let situationId = detectedSituationId {
            let saGroups = allGroups.filter { $0.learningSituationId?.int64Value == situationId }
            if !saGroups.isEmpty {
                candidateGroups = saGroups
            }
        }

        if candidateGroups.isEmpty {
            let colTabIds = Set(colDef?.tabIds ?? [])
            let tabFamilies: Set<String> = Set(colTabIds.flatMap { tabId in
                NotebookWorkGroupPolicy.tabFamilyIds(tabs: tabs, activeTabId: tabId)
            })
            let relevantTabIds = tabFamilies.isEmpty ? colTabIds : tabFamilies

            let tabGroups = allGroups.filter { relevantTabIds.contains($0.tabId) }
            if !tabGroups.isEmpty {
                candidateGroups = tabGroups
            } else {
                candidateGroups = allGroups
            }
        }

        var detectedGroups: [WebPeerGroupInfo] = []
        var assignedStudentIds = Set<Int64>()

        for g in candidateGroups.sorted(by: { $0.order < $1.order }) {
            let memberIds = allMembers.filter { $0.groupId == g.id }.map { $0.studentId }
            if !memberIds.isEmpty {
                detectedGroups.append(WebPeerGroupInfo(groupId: g.id, groupName: g.name, studentIds: memberIds))
                for sId in memberIds {
                    assignedStudentIds.insert(sId)
                }
            }
        }

        let assignedCount = assignedStudentIds.count
        let unassignedCount = max(0, totalStudents - assignedCount)

        let titleToDisplay: String?
        if let detectedTitle = detectedSituationTitle {
            titleToDisplay = detectedTitle
        } else if let unit = colDef?.unitOrSituation?.trimmingCharacters(in: .whitespacesAndNewlines), !unit.isEmpty {
            titleToDisplay = unit
        } else if let firstTabId = colDef?.tabIds.first, let tabTitle = tabs.first(where: { $0.id == firstTabId })?.title {
            titleToDisplay = "Grupos de «\(tabTitle)»"
        } else {
            titleToDisplay = "Grupos de trabajo del Cuaderno"
        }

        return WebPeerDetectionResult(
            learningSituationId: detectedSituationId,
            learningSituationTitle: titleToDisplay,
            groups: detectedGroups,
            assignedStudentCount: assignedCount,
            unassignedStudentCount: unassignedCount,
            totalStudents: totalStudents
        )
    }

    /// Publica un formulario: genera claves, construye y firma el manifiesto, lo
    /// guarda con sus alias y su mapa de ítems, mete la clave privada en el llavero
    /// y escribe los dos ficheros que necesita el docente.
    ///
    /// Si algo falla a mitad no se queda un formulario cojo: las escrituras de
    /// alias e ítems van en transacción, y la clave se guarda **antes** de anunciar
    /// el éxito, porque un formulario registrado sin clave en el llavero sería
    /// imposible de importar después.
    func publishWebForm(
        classId: Int64,
        columnId: String,
        baseURL: String,
        deliveryEmail: String?,
        expiresAt: Date,
        mode: String = "self",
        /// Idioma de la web del alumnado («es» o «en»).
        locale: String = "es",
        /// Dibujo de cada apartado de escala 1-4 (id del apartado → clave de
        /// `WebRubricVisual`). Los que no aparecen se ven como rúbrica normal.
        visuals: [String: String] = [:],
        /// Coevaluación: cada alumno elige en cada partido a quién evalúa, de toda
        /// la clase, en vez de evaluar a su grupo de la SA.
        peerPick: Bool = false,
        /// Coevaluación: cada alumno recibe también su autoevaluación.
        includeSelf: Bool = true,
        /// Coevaluación: crea una columna aparte para la autoevaluación y deja la
        /// columna original solo para las evaluaciones de compañeros.
        splitSelfAndPeerColumns: Bool = false
    ) async throws -> WebPublishResult {
        guard let detalle = try await container.notebookInstrumentsRepository
            .getTemplateForColumn(columnId: columnId) else {
            throw NSError(
                domain: "WebSubmissions",
                code: 404,
                userInfo: [NSLocalizedDescriptionKey: "Esa columna no tiene un instrumento con apartados."]
            )
        }

        let alumnado = try await container.classesRepository.listStudentsInClass(classId: classId)
        guard !alumnado.isEmpty else {
            throw NSError(
                domain: "WebSubmissions",
                code: 404,
                userInfo: [NSLocalizedDescriptionKey: "El grupo no tiene alumnado al que dar enlaces."]
            )
        }

        let ordenados = detalle.items.sorted { $0.order < $1.order }
        // Pasaporte: cada parada es una sección, sale del prefijo del título y nada
        // es obligatorio (se envía por partes).
        let pasaporte = mode == "passport"
        let paradas = pasaporte
            ? WebPassportSections.split(titles: ordenados.map(\.title), fallbackTitle: detalle.template_.title)
            : nil
        var seccionPorIndice: [Int: String] = [:]
        for parada in paradas?.stops ?? [] {
            for indice in parada.itemIndexes { seccionPorIndice[indice] = parada.sectionId }
        }
        let items: [WebSubmissionPublisher.ItemToPublish] = ordenados.enumerated().map { indice, item in
            WebSubmissionPublisher.ItemToPublish(
                itemId: item.id,
                title: paradas?.itemTitles[indice] ?? item.title,
                type: Self.webItemType(from: item.type),
                required: pasaporte ? false : item.required,
                options: item.options,
                helpText: item.helpText,
                // La plantilla del Cuaderno no guarda etiquetas por nivel; la
                // PWA cae a 1-2-3-4, que es lo que se ve en el instrumento.
                scaleLabels: nil,
                sectionId: seccionPorIndice[indice],
                visual: item.type == .scale14 ? visuals[item.id] : nil
            )
        }
        let secciones = (paradas?.stops ?? []).map {
            WebSubmissionPublisher.SectionToPublish(sectionId: $0.sectionId, title: WebPassportSections.webTitle($0.title), help: nil)
        }

        var peerTargetsToPublish: [WebSubmissionPublisher.PeerTargetToPublish] = []
        if mode == "peer" {
            let studentNameMap = Dictionary(uniqueKeysWithValues: alumnado.map {
                ($0.id, "\($0.firstName) \($0.lastName)".trimmingCharacters(in: .whitespaces))
            })
            // A quién puede evaluar cada alumno: con pareja elegida, a toda la clase
            // (elige en cada partido); si no, a su grupo de trabajo de la SA.
            var evaluables: [(evaluatorId: Int64, targetIds: [Int64])] = []
            if peerPick {
                let ids = alumnado.map(\.id)
                evaluables = ids.map { id in (id, ids.filter { $0 != id }) }
            } else {
                let detection = await detectPeerGroupsForColumn(classId: classId, columnId: columnId)
                if detection.loadFailed {
                    throw NSError(
                        domain: "WebSubmissions",
                        code: 423,
                        userInfo: [NSLocalizedDescriptionKey: WebPeerPublishGuard.groupsFailure]
                    )
                }
                for group in detection.groups {
                    for evaluatorId in group.studentIds {
                        evaluables.append((evaluatorId, group.studentIds.filter { $0 != evaluatorId }))
                    }
                }
            }
            for (evaluatorId, targetIds) in evaluables {
                // 1. Autoevaluación propia del alumno, si el docente la quiere
                if includeSelf {
                    peerTargetsToPublish.append(
                        WebSubmissionPublisher.PeerTargetToPublish(
                            evaluatorStudentId: evaluatorId,
                            targetStudentId: evaluatorId,
                            targetName: "Mi autoevaluación"
                        )
                    )
                }
                // 2. Coevaluación de sus compañeros
                for targetId in targetIds {
                    peerTargetsToPublish.append(
                        WebSubmissionPublisher.PeerTargetToPublish(
                            evaluatorStudentId: evaluatorId,
                            targetStudentId: targetId,
                            targetName: studentNameMap[targetId] ?? "Compañero"
                        )
                    )
                }
            }
        }

        let buzon = WebSubmissionInbox.prepareRegistration(baseURL: baseURL)
        let publicado = try WebSubmissionPublisher.publish(
            title: detalle.template_.title,
            subtitle: nil,
            locale: locale,
            sections: secciones,
            items: items,
            students: alumnado.map {
                WebSubmissionPublisher.StudentToPublish(
                    id: $0.id,
                    name: "\($0.firstName) \($0.lastName)".trimmingCharacters(in: .whitespaces)
                )
            },
            baseURL: baseURL,
            deliveryEmail: deliveryEmail,
            expiresAtEpochMs: Int64(expiresAt.timeIntervalSince1970 * 1000),
            mode: mode,
            peerTargets: peerTargetsToPublish,
            peerPick: mode == "peer" && peerPick,
            inboxPath: buzon == nil ? nil : WebSubmissionInbox.path,
            depositToken: buzon?.depositToken
        )

        // Con buzón, el registro va antes que nada: si falla no se publica, porque
        // los enlaces apuntarían a un buzón que no conoce el formulario.
        try await buzon?.register(
            formInstanceId: publicado.formInstanceId,
            expiresAt: expiresAt,
            aliases: publicado.aliases.map(\.alias)
        )

        // La clave primero: un formulario registrado sin clave en el llavero no se
        // podría importar nunca, y eso no se ve hasta que llega la primera entrega.
        guard WebSubmissionKeychain.save(
            privateKey: publicado.recipientPrivateKey,
            reference: WebSubmissionKeychain.reference(for: publicado.formInstanceId)
        ) else {
            throw NSError(
                domain: "WebSubmissions",
                code: 500,
                userInfo: [NSLocalizedDescriptionKey: "No se pudo guardar la clave en el llavero. No se ha publicado nada."]
            )
        }

        let ahora = Int64(Date().timeIntervalSince1970 * 1000)
        try await container.webSubmissionsRepository.saveFormInstance(
            instance: WebFormInstance(
                formInstanceId: publicado.formInstanceId,
                classId: classId,
                columnId: columnId,
                templateId: detalle.template_.id,
                title: detalle.template_.title,
                recipientPublicKey: publicado.recipientPublicKey,
                privateKeyRef: WebSubmissionKeychain.reference(for: publicado.formInstanceId),
                publisherPublicKey: publicado.publisherPublicKey,
                expiresAtEpochMs: publicado.expiresAtEpochMs,
                revoked: false,
                archived: false,
                manifestJson: publicado.manifestJSON,
                mode: publicado.mode,
                createdAtEpochMs: ahora,
                updatedAtEpochMs: ahora
            )
        )
        try await container.webSubmissionsRepository.saveItemMap(
            formInstanceId: publicado.formInstanceId,
            entries: publicado.itemMap.map {
                WebItemMapEntry(webItemId: $0.webItemId, itemId: $0.itemId, itemType: $0.itemType.rawValue)
            }
        )
        try await container.webSubmissionsRepository.saveAliases(
            formInstanceId: publicado.formInstanceId,
            entries: publicado.aliases.map {
                WebAliasEntry(alias: $0.alias, studentId: $0.studentId, createdAtEpochMs: ahora)
            }
        )
        if !publicado.peerTargets.isEmpty {
            try await container.webSubmissionsRepository.savePeerTargets(
                formInstanceId: publicado.formInstanceId,
                entries: publicado.peerTargets.map { pt in
                    WebPeerTargetEntry(
                        evaluatorAlias: pt.evaluatorAlias,
                        targetAlias: pt.targetAlias,
                        targetStudentId: pt.targetStudentId,
                        targetDisplayName: pt.targetName,
                        createdAtEpochMs: ahora
                    )
                }
            )
        }

        let carpeta = try Self.writePublishedFiles(publicado, title: detalle.template_.title)
        if mode == "peer" && includeSelf && splitSelfAndPeerColumns {
            try await createSelfEvaluationSplitColumnIfNeeded(
                classId: classId,
                sourceColumnId: columnId,
                sourceTemplate: detalle.template_,
                sourceItems: detalle.items,
                formInstanceId: publicado.formInstanceId,
                itemPairs: publicado.itemMap.map { ($0.webItemId, $0.itemId) },
                nowEpochMs: ahora
            )
            refreshCurrentNotebook()
        }
        // Portal del alumnado: el formulario nuevo entra en el tablón de quien tenga cuenta.
        schedulePortalRepublish(formInstanceIds: [publicado.formInstanceId])
        notifyWebSubmissionsSyncNeeded()

        return WebPublishResult(
            formInstanceId: publicado.formInstanceId,
            title: detalle.template_.title,
            manifestPath: carpeta.manifest.path,
            linksPath: carpeta.links.path,
            folderPath: carpeta.folder.path,
            links: publicado.links.map {
                WebPublishedLink(studentId: $0.studentId, studentName: $0.studentName, url: $0.url)
            },
            linksText: WebSubmissionPublisher.linksText(for: publicado, title: detalle.template_.title),
            isSelfContained: publicado.isSelfContained
        )
    }

    /// Escribe el manifiesto y la hoja de enlaces en Documentos.
    ///
    /// Dos ficheros separados porque tienen destinos y sensibilidad distintos: el
    /// manifiesto se sube a un sitio público, la hoja de enlaces **no** se sube a
    /// ninguna parte y se reparte en privado, uno a uno.
    private static func writePublishedFiles(
        _ form: WebSubmissionPublisher.PublishedForm,
        title: String
    ) throws -> (folder: URL, manifest: URL, links: URL) {
        let documentos = try FileManager.default.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let carpeta = documentos
            .appendingPathComponent("EntregasWeb", isDirectory: true)
            .appendingPathComponent(form.formInstanceId, isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)

        // El fichero se llama como el formulario porque así es como lo busca la
        // web: `/manifiestos/<formInstanceId>.json`. Copiarlo tal cual a
        // `public/manifiestos/` es todo lo que hay que hacer, y así pueden convivir
        // varios formularios publicados sin pisarse.
        let manifiesto = carpeta.appendingPathComponent("\(form.formInstanceId).json")
        try Data(form.manifestJSON.utf8).write(to: manifiesto)

        let enlaces = carpeta.appendingPathComponent("enlaces-alumnado.txt")
        try Data(WebSubmissionPublisher.linksText(for: form, title: title).utf8)
            .write(to: enlaces, options: [.atomic])
        // La hoja de enlaces sí relaciona nombre y código: se deja solo para el
        // dueño del dispositivo.
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: enlaces.path)

        return (folder: carpeta, manifest: manifiesto, links: enlaces)
    }

    private static func webItemType(from tipo: NotebookInstrumentItemType) -> WebManifestItemType {
        switch tipo {
        case .check: return .check
        case .text: return .text
        case .number: return .number
        case .scale14: return .scale1To4
        case .choice: return .choice
        default: return .text
        }
    }

    // MARK: - Entregas del alumnado hechas desde la web

    /// Carga de una vez todo lo que hace falta para examinar un lote de entregas.
    ///
    /// Se carga en bloque y no consulta a consulta a propósito: la alternativa era
    /// un resolutor asíncrono, que obligaría a que `examine` fuese `async` y a una
    /// consulta por entrega. Los datos son pocos (un alias por alumno, un ítem por
    /// pregunta), así que caben en memoria y el examen se queda síncrono y probable.
    ///
    /// Devuelve `nil` si el formulario no está registrado en este dispositivo, que
    /// es lo que pasa cuando el docente lo publicó desde otro Mac: la tabla de
    /// correspondencias no viaja por Sync LAN, y es deliberado.
    func loadWebSubmissionSnapshot(formInstanceId: String) async -> WebSubmissionSnapshot? {
        guard let instancia = try? await container.webSubmissionsRepository
            .getFormInstance(formInstanceId: formInstanceId) else { return nil }

        let alias = (try? await container.webSubmissionsRepository
            .listAliases(formInstanceId: formInstanceId)) ?? []
        let items = (try? await container.webSubmissionsRepository
            .listItemMap(formInstanceId: formInstanceId)) ?? []
        let registro = (try? await container.webSubmissionsRepository
            .listLedgerForForm(formInstanceId: formInstanceId)) ?? []
        let alumnado = (try? await container.classesRepository
            .listStudentsInClass(classId: instancia.classId)) ?? []
        let peerTargets = (try? await container.webSubmissionsRepository
            .listPeerTargets(formInstanceId: formInstanceId)) ?? []

        var studentIdByAlias: [String: Int64] = [:]
        for entrada in alias { studentIdByAlias[entrada.alias] = entrada.studentId }

        var itemIdByWebItemId: [String: String] = [:]
        for entrada in items { itemIdByWebItemId[entrada.webItemId] = entrada.itemId }

        var peerTargetMap: [String: Int64] = [:]
        for pt in peerTargets {
            peerTargetMap["\(pt.evaluatorAlias)|\(pt.targetAlias)"] = pt.targetStudentId
        }

        // Solo cuenta como duplicado lo que se importó de verdad. Una entrega
        // registrada como rechazada debe poder reintentarse: si el motivo era un
        // alias que faltaba, y el docente lo arregla, tiene que poder volver.
        var importedAt: [String: Int64] = [:]
        var submissionsByStudentId: [Int64: WebStudentSubmissionRecord] = [:]
        for entrada in registro where entrada.status == "IMPORTED" {
            importedAt[entrada.submissionId] = entrada.importedAtEpochMs
            if let studentId = entrada.studentId?.int64Value {
                let candidateTime = entrada.clientSubmittedAtEpochMs > 0
                    ? entrada.clientSubmittedAtEpochMs
                    : entrada.importedAtEpochMs
                if let existing = submissionsByStudentId[studentId] {
                    let isNewer = candidateTime >= existing.effectiveSubmittedAtEpochMs
                    submissionsByStudentId[studentId] = WebStudentSubmissionRecord(
                        studentId: studentId,
                        clientSubmittedAtEpochMs: isNewer ? entrada.clientSubmittedAtEpochMs : existing.clientSubmittedAtEpochMs,
                        importedAtEpochMs: max(existing.importedAtEpochMs, entrada.importedAtEpochMs),
                        submissionCount: existing.submissionCount + 1
                    )
                } else {
                    submissionsByStudentId[studentId] = WebStudentSubmissionRecord(
                        studentId: studentId,
                        clientSubmittedAtEpochMs: entrada.clientSubmittedAtEpochMs,
                        importedAtEpochMs: entrada.importedAtEpochMs,
                        submissionCount: 1
                    )
                }
            }
        }

        var nombres: [Int64: String] = [:]
        var roster: [WebRosterEntry] = []
        for alumno in alumnado {
            let nombre = "\(alumno.firstName) \(alumno.lastName)"
                .trimmingCharacters(in: .whitespaces)
            nombres[alumno.id] = nombre
            roster.append(WebRosterEntry(id: alumno.id, name: nombre))
        }
        roster.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        return WebSubmissionSnapshot(
            formInstanceId: instancia.formInstanceId,
            classId: instancia.classId,
            columnId: instancia.columnId,
            privateKeyRef: instancia.privateKeyRef,
            revoked: instancia.revoked,
            expiresAtEpochMs: instancia.expiresAtEpochMs,
            title: instancia.title,
            studentIdByAlias: studentIdByAlias,
            itemIdByWebItemId: itemIdByWebItemId,
            studentNames: nombres,
            importedAtBySubmissionId: importedAt,
            roster: roster,
            mode: instancia.mode,
            peerTargetStudentIdByEvaluatorTarget: peerTargetMap,
            submissionsByStudentId: submissionsByStudentId
        )
    }

    /// Escribe las entregas aceptadas en el Cuaderno.
    ///
    /// **Pasa por `saveResponses`, nunca por SQL directo.** Es quien resume el
    /// estado de la celda (`0/7`, `Completo`), escribe `display_value`, deriva y
    /// guarda la nota, invalida el caché de la hoja y avisa a la interfaz. Un
    /// `INSERT` en `notebook_instrument_responses` dejaría la respuesta guardada
    /// pero sin nota y sin refrescar el Cuaderno.
    ///
    /// Para coevaluación con múltiples evaluaciones por alumno, agrupa las
    /// respuestas recibidas por celda e ítem y calcula la media aritmética simple
    /// de los valores numéricos/escalas antes de consolidar.
    func importWebSubmissions(
        _ decisions: [WebSubmissionImportDecision]
    ) async -> WebSubmissionImportOutcome {
        var resultado = WebSubmissionImportOutcome()
        let ahora = Int64(Date().timeIntervalSince1970 * 1000)
        let instant = Instant.companion.fromEpochMilliseconds(epochMilliseconds: ahora)
        let iso8601 = ISO8601DateFormatter()
        iso8601.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        struct TargetCellKey: Hashable {
            let classId: Int64
            let columnId: String
            let studentId: Int64
        }

        var decisionsByCell: [TargetCellKey: [WebSubmissionImportDecision]] = [:]
        var peerStores: [String: WebPeerEvaluationStore] = [:]
        var peerSplits: [String: WebPeerColumnSplit?] = [:]
        var aliasMaps: [String: [String: Int64]] = [:]
        var passportStores: [String: WebPassportStore] = [:]
        var passportSections: [String: [String: String]] = [:]
        for decision in decisions {
            let key = TargetCellKey(
                classId: decision.draft.classId,
                columnId: decision.draft.columnId,
                studentId: decision.studentId
            )
            decisionsByCell[key, default: []].append(decision)
        }

        // Apartados actuales de cada columna. Si la columna perdió el instrumento con
        // el que se publicó (se borró o se volvió a importar), `saveResponses` no
        // guardaría nada y aun así el envío contaría como importado y se borraría
        // del buzón: se para antes y se avisa.
        var apartadosPorColumna: [String: Set<String>] = [:]
        var columnasConsultadas: Set<String> = []

        for (cellKey, cellDecisions) in decisionsByCell {
            let primerBorrador = cellDecisions[0].draft
            let nombre = primerBorrador.studentName ?? "código \(primerBorrador.alias.prefix(6))"
            let formCorto = String(primerBorrador.formInstanceId.prefix(8))

            if !columnasConsultadas.contains(cellKey.columnId) {
                columnasConsultadas.insert(cellKey.columnId)
                if let detalle = try? await container.notebookInstrumentsRepository
                    .getTemplateForColumn(columnId: cellKey.columnId) {
                    apartadosPorColumna[cellKey.columnId] = Set(detalle.items.map(\.id))
                }
            }
            let recibidos = cellDecisions.flatMap { $0.draft.answers.map(\.itemId) }
            guard WebSubmissionTaskInfo.instrumentStillMatches(
                publishedItemIds: recibidos,
                currentItemIds: apartadosPorColumna[cellKey.columnId]
            ) else {
                Self.registroEntregas.error(
                    "Importar \(formCorto, privacy: .public): la columna ya no tiene el instrumento publicado (\(cellDecisions.count, privacy: .public) envíos sin guardar)"
                )
                resultado.failures.append((studentName: nombre, reason: WebSubmissionTaskInfo.outdatedInstrumentMessage))
                continue
            }

            // Coevaluación: se guarda cada evaluación y la celda se recalcula con
            // todas las recibidas hasta ahora, no solo con las de esta importación.
            // Si el formulario separa Auto y Co en dos columnas, cada parte va a su columna.
            var answerSets: [[WebResolvedAnswer]] = cellDecisions.map(\.draft.answers)
            var splitWrites: [(columnId: String, sets: [[WebResolvedAnswer]])]? = nil
            if primerBorrador.isPeerEvaluation,
               var almacen = peerStores[primerBorrador.formInstanceId] ?? WebPeerEvaluationStore.forForm(primerBorrador.formInstanceId) {
                for dec in cellDecisions {
                    almacen.record(
                        evaluatorAlias: dec.draft.alias,
                        targetStudentId: cellKey.studentId,
                        round: dec.draft.round,
                        clientSubmittedAt: dec.draft.clientSubmittedAt,
                        answers: dec.draft.answers
                    )
                }
                // Se guarda antes que la celda: si falla, el envío no cuenta como
                // importado y se queda en el buzón para el siguiente intento.
                do {
                    try almacen.save()
                } catch {
                    Self.registroEntregas.error("Importar \(formCorto, privacy: .public): no se pudo guardar coevaluaciones.json: \(error.localizedDescription, privacy: .public)")
                    resultado.failures.append((studentName: nombre, reason: "No se pudo guardar la coevaluación en este Mac (\(error.localizedDescription))."))
                    continue
                }
                peerStores[primerBorrador.formInstanceId] = almacen
                let studentEvaluations = almacen.evaluations(for: cellKey.studentId)

                let splitConfig: WebPeerColumnSplit?
                if let cached = peerSplits[primerBorrador.formInstanceId] {
                    splitConfig = cached
                } else {
                    let loaded = WebPeerColumnSplit.load(forForm: primerBorrador.formInstanceId)
                    peerSplits[primerBorrador.formInstanceId] = loaded
                    splitConfig = loaded
                }

                if let splitConfig {
                    let studentIdByAlias: [String: Int64]
                    if let cached = aliasMaps[primerBorrador.formInstanceId] {
                        studentIdByAlias = cached
                    } else {
                        let aliases = (try? await container.webSubmissionsRepository
                            .listAliases(formInstanceId: primerBorrador.formInstanceId)) ?? []
                        let built = Dictionary(aliases.map { ($0.alias, $0.studentId) }, uniquingKeysWith: { a, _ in a })
                        aliasMaps[primerBorrador.formInstanceId] = built
                        studentIdByAlias = built
                    }
                    let partition = WebPeerSplitRouter.partition(
                        evaluations: studentEvaluations,
                        targetStudentId: cellKey.studentId,
                        studentIdByAlias: studentIdByAlias,
                        split: splitConfig
                    )
                    var targets: [(columnId: String, sets: [[WebResolvedAnswer]])] = []
                    if !partition.peerAnswerSets.isEmpty {
                        targets.append((columnId: cellKey.columnId, sets: partition.peerAnswerSets))
                    }
                    if !partition.selfAnswerSets.isEmpty {
                        targets.append((columnId: splitConfig.selfColumnId, sets: partition.selfAnswerSets))
                    }
                    splitWrites = targets
                } else {
                    answerSets = studentEvaluations.map(\.answers)
                }
            }

            // Pasaporte: cada envío se junta con lo ya recibido y la celda se guarda
            // con TODO, para que su resumen cuente todas las paradas, no solo la última.
            if primerBorrador.isPassport {
                let formId = primerBorrador.formInstanceId
                if passportStores[formId] == nil {
                    passportStores[formId] = WebPassportStore.forForm(formId)
                    passportSections[formId] = await passportSectionMap(formInstanceId: formId)
                }
                if var almacen = passportStores[formId] {
                    for dec in cellDecisions.sorted(by: { $0.draft.clientSubmittedAt < $1.draft.clientSubmittedAt }) {
                        almacen.merge(
                            studentId: cellKey.studentId,
                            clientSubmittedAt: dec.draft.clientSubmittedAt,
                            answers: dec.draft.answers,
                            sectionIdByWebItemId: passportSections[formId] ?? [:]
                        )
                    }
                    // Igual que la coevaluación: primero el pasaporte, después la celda.
                    do {
                        try almacen.save()
                    } catch {
                        Self.registroEntregas.error("Importar \(formCorto, privacy: .public): no se pudo guardar pasaporte.json: \(error.localizedDescription, privacy: .public)")
                        resultado.failures.append((studentName: nombre, reason: "No se pudo guardar el pasaporte en este Mac (\(error.localizedDescription))."))
                        continue
                    }
                    passportStores[formId] = almacen
                    answerSets = [almacen.mergedAnswers(for: cellKey.studentId)]
                    Self.registroEntregas.notice(
                        "Importar \(formCorto, privacy: .public): pasaporte guardado, \(cellDecisions.count, privacy: .public) envíos, \(answerSets[0].count, privacy: .public) respuestas en la celda"
                    )
                } else {
                    // Sin carpeta privada no se puede juntar: se guarda solo el envío más reciente.
                    answerSets = cellDecisions
                        .max(by: { $0.draft.clientSubmittedAt < $1.draft.clientSubmittedAt })
                        .map { [$0.draft.answers] } ?? []
                }
            }

            let writesToSave: [(columnId: String, sets: [[WebResolvedAnswer]])] =
                splitWrites ?? [(columnId: cellKey.columnId, sets: answerSets)]

            do {
                for write in writesToSave {
                    let responses = Self.buildNotebookInstrumentResponses(
                        classId: cellKey.classId,
                        studentId: cellKey.studentId,
                        columnId: write.columnId,
                        answerSets: write.sets,
                        instant: instant
                    )
                    guard !responses.isEmpty else { continue }
                    _ = try await container.notebookInstrumentsRepository.saveResponses(
                        classId: cellKey.classId,
                        studentId: cellKey.studentId,
                        columnId: write.columnId,
                        responses: responses,
                        updatedAtEpochMs: ahora,
                        deviceId: nil,
                        syncVersion: 1
                    )
                }

                // Registrar en el ledger cada una de las entregas que contribuyeron a esta celda
                for dec in cellDecisions {
                    let borrador = dec.draft
                    let clientEpoch = iso8601.date(from: borrador.clientSubmittedAt)
                        .map { Int64($0.timeIntervalSince1970 * 1000) } ?? ahora
                    try? await container.webSubmissionsRepository.recordLedgerEntry(
                        entry: WebLedgerEntry(
                            submissionId: borrador.submissionId,
                            formInstanceId: borrador.formInstanceId,
                            alias: borrador.alias,
                            studentId: KotlinLong(value: cellKey.studentId),
                            status: "IMPORTED",
                            rejectReason: nil,
                            answerCount: Int64(borrador.answers.count),
                            clientSubmittedAtEpochMs: clientEpoch,
                            importedAtEpochMs: ahora
                        )
                    )
                }
                resultado.imported += cellDecisions.count
            } catch {
                resultado.failures.append(
                    (studentName: nombre, reason: error.localizedDescription)
                )
            }
        }

        if resultado.imported > 0 {
            refreshCurrentNotebook()
            // Portal del alumnado: lo importado pasa a «Hecho» en el tablón.
            schedulePortalRepublish(formInstanceIds: Set(decisions.map(\.draft.formInstanceId)))
            notifyWebSubmissionsSyncNeeded()
        }

        return resultado
    }

    // MARK: - Pasaporte por paradas

    /// `webItemId` -> parada, sacado del manifiesto publicado.
    private func passportSectionMap(formInstanceId: String) async -> [String: String] {
        guard let manifiesto = await publishedManifest(formInstanceId: formInstanceId) else { return [:] }
        var mapa: [String: String] = [:]
        for item in manifiesto.items {
            if let seccion = item.sectionId { mapa[item.webItemId] = seccion }
        }
        return mapa
    }

    /// ¿Tiene la columna todavía los apartados con los que se publicó el formulario?
    func webFormInstrumentMatches(formInstanceId: String, columnId: String) async -> Bool {
        let publicados = ((try? await container.webSubmissionsRepository
            .listItemMap(formInstanceId: formInstanceId)) ?? []).map(\.itemId)
        let actuales = (try? await container.notebookInstrumentsRepository
            .getTemplateForColumn(columnId: columnId)).map { Set($0.items.map(\.id)) }
        return WebSubmissionTaskInfo.instrumentStillMatches(publishedItemIds: publicados, currentItemIds: actuales)
    }

    private func publishedManifest(formInstanceId: String) async -> WebFormManifest? {
        guard let instancia = try? await container.webSubmissionsRepository
            .getFormInstance(formInstanceId: formInstanceId) else { return nil }
        return try? JSONDecoder().decode(WebFormManifest.self, from: Data(instancia.manifestJson.utf8))
    }

    /// Progreso de un pasaporte: qué paradas ha enviado cada alumno y sus respuestas.
    /// Lee lo recibido de `pasaporte.json` (local, como la hoja de enlaces).
    func loadWebPassportProgress(formInstanceId: String) async -> WebPassportProgress? {
        guard let instancia = try? await container.webSubmissionsRepository
            .getFormInstance(formInstanceId: formInstanceId),
              let manifiesto = try? JSONDecoder().decode(WebFormManifest.self, from: Data(instancia.manifestJson.utf8))
        else { return nil }
        let alumnado = (try? await container.classesRepository.listStudentsInClass(classId: instancia.classId)) ?? []
        let roster = alumnado
            .map { WebRosterEntry(id: $0.id, name: "\($0.lastName), \($0.firstName)".trimmingCharacters(in: CharacterSet(charactersIn: ", "))) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let grupo = classes.first(where: { $0.id == instancia.classId })?.name ?? "Grupo \(instancia.classId)"
        return WebPassportProgress.build(
            formInstanceId: formInstanceId,
            title: instancia.title,
            groupName: grupo,
            manifest: manifiesto,
            roster: roster,
            store: WebPassportStore.forForm(formInstanceId)
        )
    }

    /// Resumen de una auto + coevaluación: separa la autoevaluación de las
    /// evaluaciones de compañeros, mantiene la media combinada y las parejas que no casan.
    func loadWebPeerResults(formInstanceId: String) async -> WebPeerResults? {
        guard let instancia = try? await container.webSubmissionsRepository
            .getFormInstance(formInstanceId: formInstanceId),
              let manifiesto = try? JSONDecoder().decode(WebFormManifest.self, from: Data(instancia.manifestJson.utf8))
        else { return nil }
        let alumnado = (try? await container.classesRepository.listStudentsInClass(classId: instancia.classId)) ?? []
        let roster = alumnado
            .map {
                WebPeerResults.RosterEntry(
                    id: $0.id,
                    name: "\($0.firstName) \($0.lastName)".trimmingCharacters(in: .whitespaces),
                    email: $0.email
                )
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let alias = (try? await container.webSubmissionsRepository.listAliases(formInstanceId: formInstanceId)) ?? []
        let studentIdByAlias = Dictionary(alias.map { ($0.alias, $0.studentId) }, uniquingKeysWith: { primero, _ in primero })
        let peerTargets = (try? await container.webSubmissionsRepository.listPeerTargets(formInstanceId: formInstanceId)) ?? []
        let includesSelf = peerTargets.contains { target in
            studentIdByAlias[target.evaluatorAlias] == target.targetStudentId
        }
        let grupo = classes.first(where: { $0.id == instancia.classId })?.name ?? "Grupo \(instancia.classId)"
        return WebPeerResults.build(
            title: instancia.title,
            groupName: grupo,
            manifest: manifiesto,
            roster: roster,
            evaluations: WebPeerEvaluationStore.forForm(formInstanceId)?.allEvaluations ?? [],
            studentIdByAlias: studentIdByAlias,
            includesSelf: includesSelf,
            isSplitInNotebook: WebPeerColumnSplit.load(forForm: formInstanceId) != nil
        )
    }

    /// Separa retroactivamente un formulario Auto + Coevaluación ya publicado en
    /// dos columnas del Cuaderno (`… · Auto` para la autoevaluación y la columna
    /// original solo para las coevaluaciones) y recalcula ambas con las
    /// evaluaciones guardadas en `coevaluaciones.json`.
    func splitExistingPeerFormIntoTwoColumns(formInstanceId: String) async throws -> String {
        guard let instancia = try await container.webSubmissionsRepository
            .getFormInstance(formInstanceId: formInstanceId) else {
            throw NSError(
                domain: "WebSubmissions",
                code: 404,
                userInfo: [NSLocalizedDescriptionKey: "No se encontró el formulario publicado."]
            )
        }
        guard let detalle = try await container.notebookInstrumentsRepository
            .getTemplateForColumn(columnId: instancia.columnId) else {
            throw NSError(
                domain: "WebSubmissions",
                code: 404,
                userInfo: [NSLocalizedDescriptionKey: "La columna original ya no tiene instrumento estructurado."]
            )
        }

        let ahora = Int64(Date().timeIntervalSince1970 * 1000)
        let instant = Instant.companion.fromEpochMilliseconds(epochMilliseconds: ahora)
        let itemMapEntries = (try? await container.webSubmissionsRepository.listItemMap(formInstanceId: formInstanceId)) ?? []
        let aliases = (try? await container.webSubmissionsRepository.listAliases(formInstanceId: formInstanceId)) ?? []
        let studentIdByAlias = Dictionary(aliases.map { ($0.alias, $0.studentId) }, uniquingKeysWith: { a, _ in a })

        let split: WebPeerColumnSplit
        if let existing = WebPeerColumnSplit.load(forForm: formInstanceId) {
            split = existing
        } else {
            try await createSelfEvaluationSplitColumnIfNeeded(
                classId: instancia.classId,
                sourceColumnId: instancia.columnId,
                sourceTemplate: detalle.template_,
                sourceItems: detalle.items,
                formInstanceId: formInstanceId,
                itemPairs: itemMapEntries.map { ($0.webItemId, $0.itemId) },
                nowEpochMs: ahora
            )
            guard let created = WebPeerColumnSplit.load(forForm: formInstanceId) else {
                throw NSError(
                    domain: "WebSubmissions",
                    code: 500,
                    userInfo: [NSLocalizedDescriptionKey: "No se pudo crear la columna de autoevaluación."]
                )
            }
            split = created
        }

        let evaluations = WebPeerEvaluationStore.forForm(formInstanceId)?.allEvaluations ?? []
        let targetStudentIds = Set(evaluations.map(\.targetStudentId))
        var selfCount = 0
        var peerCount = 0

        for studentId in targetStudentIds {
            let partition = WebPeerSplitRouter.partition(
                evaluations: evaluations,
                targetStudentId: studentId,
                studentIdByAlias: studentIdByAlias,
                split: split
            )

            if !partition.selfAnswerSets.isEmpty {
                let responses = Self.buildNotebookInstrumentResponses(
                    classId: instancia.classId,
                    studentId: studentId,
                    columnId: split.selfColumnId,
                    answerSets: partition.selfAnswerSets,
                    instant: instant
                )
                if !responses.isEmpty {
                    _ = try await container.notebookInstrumentsRepository.saveResponses(
                        classId: instancia.classId,
                        studentId: studentId,
                        columnId: split.selfColumnId,
                        responses: responses,
                        updatedAtEpochMs: ahora,
                        deviceId: localDeviceId,
                        syncVersion: 1
                    )
                    selfCount += 1
                }
            }

            if !partition.peerAnswerSets.isEmpty {
                let responses = Self.buildNotebookInstrumentResponses(
                    classId: instancia.classId,
                    studentId: studentId,
                    columnId: instancia.columnId,
                    answerSets: partition.peerAnswerSets,
                    instant: instant
                )
                if !responses.isEmpty {
                    _ = try await container.notebookInstrumentsRepository.saveResponses(
                        classId: instancia.classId,
                        studentId: studentId,
                        columnId: instancia.columnId,
                        responses: responses,
                        updatedAtEpochMs: ahora,
                        deviceId: localDeviceId,
                        syncVersion: 1
                    )
                    peerCount += 1
                }
            } else {
                // Este alumno solo tenía autoevaluación en la columna original: limpiarla
                // para que la columna de coevaluación no conserve su autoevaluación.
                let cleared = detalle.items.map { item in
                    NotebookInstrumentResponse(
                        classId: instancia.classId,
                        studentId: studentId,
                        columnId: instancia.columnId,
                        itemId: item.id,
                        textValue: nil,
                        boolValue: nil,
                        numberValue: nil,
                        trace: AuditTrace(
                            authorUserId: nil,
                            createdAt: instant,
                            updatedAt: instant,
                            associatedGroupId: nil,
                            deviceId: localDeviceId,
                            syncVersion: 1
                        )
                    )
                }
                _ = try await container.notebookInstrumentsRepository.saveResponses(
                    classId: instancia.classId,
                    studentId: studentId,
                    columnId: instancia.columnId,
                    responses: cleared,
                    updatedAtEpochMs: ahora,
                    deviceId: localDeviceId,
                    syncVersion: 1
                )
                _ = try? await container.notebookRepository.saveGrade(
                    classId: instancia.classId,
                    studentId: studentId,
                    columnId: instancia.columnId,
                    evaluationId: nil,
                    value: nil
                )
            }
        }

        refreshCurrentNotebook()
        notifyWebSubmissionsSyncNeeded()
        return "Separado en «\(split.selfColumnTitle)» (\(selfCount) auto) y la columna de coevaluación (\(peerCount) co)."
    }

    /// Desglose Auto vs. Coevaluación para todas las columnas con formulario `peer`
    /// de una clase. Se carga una vez por clase (nunca por celda) para alimentar
    /// el inspector del Cuaderno y el aviso discreto de celdas incompletas.
    func loadWebPeerCellBreakdowns(classId: Int64) async -> [String: [Int64: WebPeerCellBreakdown]] {
        let instancias = (try? await container.webSubmissionsRepository
            .listFormInstancesForClass(classId: classId)) ?? []
        let peerInstancias = instancias
            .filter { $0.mode == "peer" }
            .sorted { $0.createdAtEpochMs > $1.createdAtEpochMs }

        var vistaPorColumna: Set<String> = []
        var resultado: [String: [Int64: WebPeerCellBreakdown]] = [:]

        for instancia in peerInstancias {
            guard !vistaPorColumna.contains(instancia.columnId) else { continue }
            guard let evaluations = WebPeerEvaluationStore.forForm(instancia.formInstanceId)?.allEvaluations,
                  !evaluations.isEmpty else { continue }
            vistaPorColumna.insert(instancia.columnId)

            let alias = (try? await container.webSubmissionsRepository.listAliases(formInstanceId: instancia.formInstanceId)) ?? []
            let studentIdByAlias = Dictionary(alias.map { ($0.alias, $0.studentId) }, uniquingKeysWith: { primero, _ in primero })
            let peerTargets = (try? await container.webSubmissionsRepository.listPeerTargets(formInstanceId: instancia.formInstanceId)) ?? []
            let includesSelf = peerTargets.contains { target in
                studentIdByAlias[target.evaluatorAlias] == target.targetStudentId
            }

            let split = WebPeerColumnSplit.load(forForm: instancia.formInstanceId)
            let porAlumno = WebPeerResults.buildCellBreakdowns(
                formTitle: instancia.title,
                evaluations: evaluations,
                studentIdByAlias: studentIdByAlias,
                includesSelf: includesSelf,
                isSplitColumn: split != nil
            )
            if !porAlumno.isEmpty {
                resultado[instancia.columnId] = porAlumno
                if let split {
                    resultado[split.selfColumnId] = porAlumno
                }
            }
        }

        return resultado
    }

    private static func buildNotebookInstrumentResponses(
        classId: Int64,
        studentId: Int64,
        columnId: String,
        answerSets: [[WebResolvedAnswer]],
        instant: Instant
    ) -> [NotebookInstrumentResponse] {
        var answersByItemId: [String: [WebResolvedAnswer]] = [:]
        for set in answerSets {
            for ans in set {
                answersByItemId[ans.itemId, default: []].append(ans)
            }
        }
        var responses: [NotebookInstrumentResponse] = []
        for (itemId, answers) in answersByItemId {
            guard let combinada = WebAnswerCombiner.combine(answers) else { continue }
            responses.append(
                NotebookInstrumentResponse(
                    classId: classId,
                    studentId: studentId,
                    columnId: columnId,
                    itemId: itemId,
                    textValue: combinada.text,
                    boolValue: combinada.bool.map { KotlinBoolean(value: $0) },
                    numberValue: combinada.number.map { KotlinDouble(value: $0) },
                    trace: AuditTrace(
                        authorUserId: nil,
                        createdAt: instant,
                        updatedAt: instant,
                        associatedGroupId: nil,
                        deviceId: nil,
                        syncVersion: 1
                    )
                )
            )
        }
        return responses
    }

    /// Crea la columna gemela de autoevaluación en el Cuaderno (con su propia copia
    /// del instrumento estructurado) y guarda el mapa en `peer-split.json`.
    private func createSelfEvaluationSplitColumnIfNeeded(
        classId: Int64,
        sourceColumnId: String,
        sourceTemplate: NotebookInstrumentTemplate,
        sourceItems: [NotebookInstrumentItem],
        formInstanceId: String,
        itemPairs: [(webItemId: String, itemId: String)],
        nowEpochMs: Int64
    ) async throws {
        let snapshot = try? await container.notebookRepository.loadNotebookSnapshot(classId: classId)
        guard let sourceColumn = snapshot?.columns.first(where: { $0.id == sourceColumnId }) else {
            return
        }

        let suffix = String(formInstanceId.prefix(8)).lowercased()
        let selfColumnId = "auto_\(suffix)"
        let selfTitle = "\(sourceColumn.title) · Auto"
        let instant = Instant.companion.fromEpochMilliseconds(epochMilliseconds: nowEpochMs)
        let trace = AuditTrace(
            authorUserId: nil,
            createdAt: instant,
            updatedAt: instant,
            associatedGroupId: KotlinLong(value: classId),
            deviceId: localDeviceId,
            syncVersion: 1
        )

        let selfColumn = NotebookColumnDefinition(
            id: selfColumnId,
            title: selfTitle,
            type: sourceColumn.type,
            categoryKind: sourceColumn.categoryKind,
            instrumentKind: sourceColumn.instrumentKind,
            inputKind: sourceColumn.inputKind,
            evaluationId: nil,
            rubricId: nil,
            formula: nil,
            weight: sourceColumn.weight,
            dateEpochMs: sourceColumn.dateEpochMs,
            unitOrSituation: sourceColumn.unitOrSituation,
            competencyCriteriaIds: sourceColumn.competencyCriteriaIds,
            scaleKind: sourceColumn.scaleKind,
            tabIds: sourceColumn.tabIds,
            sessions: sourceColumn.sessions,
            sharedAcrossTabs: sourceColumn.sharedAcrossTabs,
            colorHex: sourceColumn.colorHex,
            iconName: sourceColumn.iconName,
            order: sourceColumn.order + 1,
            widthDp: sourceColumn.widthDp,
            categoryId: sourceColumn.categoryId,
            ordinalLevels: sourceColumn.ordinalLevels,
            availableIcons: sourceColumn.availableIcons,
            countsTowardAverage: sourceColumn.countsTowardAverage,
            isPinned: sourceColumn.isPinned,
            isHidden: false,
            visibility: .visible,
            isLocked: false,
            isTemplate: false,
            emptyCellPolicy: sourceColumn.emptyCellPolicy,
            trace: trace
        )
        try await container.notebookRepository.saveColumn(classId: classId, column: selfColumn)

        let selfTemplateId = "template_\(selfColumnId)"
        var selfItemIdByOriginalItemId: [String: String] = [:]
        let clonedItems: [NotebookInstrumentItem] = sourceItems
            .sorted { $0.order < $1.order }
            .map { item in
                let newId = "item_\(selfColumnId)_\(item.id)"
                selfItemIdByOriginalItemId[item.id] = newId
                return NotebookInstrumentItem(
                    id: newId,
                    templateId: selfTemplateId,
                    key: item.key,
                    title: item.title,
                    type: item.type,
                    options: item.options,
                    required: item.required,
                    order: item.order,
                    helpText: item.helpText,
                    trace: trace
                )
            }

        let clonedTemplate = NotebookInstrumentTemplate(
            id: selfTemplateId,
            classId: classId,
            columnId: selfColumnId,
            evaluationId: nil,
            title: selfTitle,
            kind: sourceTemplate.kind,
            inputKind: sourceTemplate.inputKind,
            source: sourceTemplate.source,
            trace: trace
        )
        try await container.notebookInstrumentsRepository.saveTemplate(
            template: clonedTemplate,
            items: clonedItems
        )

        var selfItemIdByWebItemId: [String: String] = [:]
        for entry in itemPairs {
            if let mapped = selfItemIdByOriginalItemId[entry.itemId] {
                selfItemIdByWebItemId[entry.webItemId] = mapped
            }
        }

        let split = WebPeerColumnSplit(
            selfColumnId: selfColumnId,
            selfColumnTitle: selfTitle,
            selfItemIdByWebItemId: selfItemIdByWebItemId
        )
        try split.save(forForm: formInstanceId)
    }

    /// El docente ha abierto la ficha: sus paradas dejan de marcarse como nuevas.
    func markWebPassportSeen(formInstanceId: String, studentId: Int64) {
        guard var almacen = WebPassportStore.forForm(formInstanceId) else { return }
        almacen.markSeen(studentId: studentId)
        try? almacen.save()
    }

#if DEBUG
    /// Monta a mano un formulario de prueba: columna con instrumento, plantilla con
    /// sus ítems, registro del formulario, mapa de ítems y un alias asignado.
    ///
    /// **Solo DEBUG y solo hasta que exista la publicación de formularios.** Sin
    /// esto el circuito no se puede ver funcionando, porque nada crea todavía un
    /// `formInstanceId` ni una fila de alias. Cuando la app sepa publicar, este
    /// método y `WebSubmissionTestBenchView` se borran juntos.
    func prepareWebSubmissionTestForm(
        formInstanceId: String,
        title: String,
        recipientPublicKey: String,
        publisherPublicKey: String?,
        manifestJson: String,
        items: [(webItemId: String, title: String, type: WebManifestItemType, options: [String])],
        alias: String
    ) async throws -> WebSubmissionTestFormResult {
        if classes.isEmpty { try await refreshClasses() }
        guard let clase = classes.first else {
            throw NSError(
                domain: "WebSubmissions",
                code: 404,
                userInfo: [NSLocalizedDescriptionKey: "Crea primero un grupo con alumnado."]
            )
        }
        let classId = clase.id

        let alumnado = try await container.classesRepository.listStudentsInClass(classId: classId)
        guard let primero = alumnado.first else {
            throw NSError(
                domain: "WebSubmissions",
                code: 404,
                userInfo: [NSLocalizedDescriptionKey: "El grupo \(clase.name) no tiene alumnado."]
            )
        }

        let ahora = Int64(Date().timeIntervalSince1970 * 1000)
        let instant = Instant.companion.fromEpochMilliseconds(epochMilliseconds: ahora)
        let trace = AuditTrace(
            authorUserId: nil,
            createdAt: instant,
            updatedAt: instant,
            associatedGroupId: KotlinLong(value: classId),
            deviceId: localDeviceId,
            syncVersion: 0
        )

        // Columna estable por formulario: repetir la preparación no crea columnas
        // nuevas, y así se puede pulsar el botón varias veces sin ensuciar el
        // Cuaderno.
        let columnId = "COL_WEB_\(formInstanceId.prefix(8))"
        let tabs = try await container.notebookConfigRepository.listTabs(classId: classId)
        let tabIds = selectedNotebookTabId.map { [$0] } ?? tabs.first.map { [$0.id] } ?? []

        let column = NotebookColumnDefinition(
            id: columnId,
            title: "Entregas web (prueba)",
            type: .text,
            categoryKind: .evaluation,
            instrumentKind: .learningSituation,
            inputKind: .text,
            evaluationId: nil,
            rubricId: nil,
            formula: nil,
            weight: 0,
            dateEpochMs: KotlinLong(value: ahora),
            unitOrSituation: title,
            competencyCriteriaIds: [],
            scaleKind: .custom,
            tabIds: tabIds,
            sessions: [],
            sharedAcrossTabs: false,
            colorHex: "0F766E",
            iconName: "tray.and.arrow.down",
            order: -1,
            widthDp: 160,
            categoryId: nil,
            ordinalLevels: [],
            availableIcons: [],
            countsTowardAverage: false,
            isPinned: false,
            isHidden: false,
            visibility: .visible,
            isLocked: false,
            isTemplate: false,
            emptyCellPolicy: .excludeFromAverage,
            trace: trace
        )
        try await container.notebookRepository.saveColumn(classId: classId, column: column)

        let templateId = "template_\(columnId)"
        let plantillaItems: [NotebookInstrumentItem] = items.enumerated().map { indice, item in
            NotebookInstrumentItem(
                id: "item_\(columnId)_\(item.webItemId)",
                templateId: templateId,
                key: item.webItemId,
                title: item.title,
                type: Self.instrumentItemType(from: item.type),
                // Sin esto, una pregunta de elección se guardaba sin opciones y
                // luego el publicador la rechazaba con razón: no se puede elegir
                // entre nada.
                options: item.options,
                required: true,
                order: Int32(indice),
                helpText: nil,
                trace: trace
            )
        }
        try await container.notebookInstrumentsRepository.saveTemplate(
            template: NotebookInstrumentTemplate(
                id: templateId,
                classId: classId,
                columnId: columnId,
                evaluationId: nil,
                title: title,
                kind: .form,
                inputKind: .text,
                source: "WEB_TEST_BENCH",
                trace: trace
            ),
            items: plantillaItems
        )

        try await container.webSubmissionsRepository.saveFormInstance(
            instance: WebFormInstance(
                formInstanceId: formInstanceId,
                classId: classId,
                columnId: columnId,
                templateId: templateId,
                title: title,
                recipientPublicKey: recipientPublicKey,
                privateKeyRef: WebSubmissionKeychain.reference(for: formInstanceId),
                publisherPublicKey: publisherPublicKey,
                expiresAtEpochMs: ahora + 365 * 24 * 60 * 60 * 1000,
                revoked: false,
                archived: false,
                manifestJson: manifestJson,
                mode: "self",
                createdAtEpochMs: ahora,
                updatedAtEpochMs: ahora
            )
        )

        try await container.webSubmissionsRepository.saveItemMap(
            formInstanceId: formInstanceId,
            entries: items.map { item in
                WebItemMapEntry(
                    webItemId: item.webItemId,
                    itemId: "item_\(columnId)_\(item.webItemId)",
                    itemType: item.type.rawValue
                )
            }
        )

        try await container.webSubmissionsRepository.saveAliases(
            formInstanceId: formInstanceId,
            entries: [
                WebAliasEntry(alias: alias, studentId: primero.id, createdAtEpochMs: ahora)
            ]
        )

        refreshCurrentNotebook()

        return WebSubmissionTestFormResult(
            classId: classId,
            columnId: columnId,
            studentName: "\(primero.firstName) \(primero.lastName)".trimmingCharacters(in: .whitespaces)
        )
    }

    private static func instrumentItemType(from tipo: WebManifestItemType) -> NotebookInstrumentItemType {
        switch tipo {
        case .check: return .check
        case .text: return .text
        case .number: return .number
        case .scale1To4: return .scale14
        case .choice: return .choice
        }
    }
#endif

}
