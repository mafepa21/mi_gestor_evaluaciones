import Foundation
import MiGestorKit

extension KmpBridge {
    func invalidateNotebookCellValueIndexCache() {
        cachedNotebookStateIdentity = nil
        cachedNotebookCellValueIndex = nil
    }

    func scheduleEditedNotebookValueSync(classId: Int64, studentId: Int64, column: NotebookColumnDefinition, value: String) {
        if !NotebookSyncScope.sendsOnlyEditedCell(column.type) {
            scheduleGradeSnapshotSync(forClassId: classId)
            return
        }
        pendingGradeSnapshotTask?.cancel()
        pendingGradeSnapshotTask = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled else { return }
            self.enqueueEditedNotebookValue(classId: classId, studentId: studentId, column: column, value: value)
            self.persistPendingChanges()
            self.triggerAutoSyncSoon(delayNanoseconds: 900_000_000)
        }
    }

    private func enqueueEditedNotebookValue(classId: Int64, studentId: Int64, column: NotebookColumnDefinition, value: String) {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let id = "\(classId)-\(studentId)-\(column.id)"
        if column.type == .numeric {
            enqueueLocalChange(
                entity: "grade",
                id: id,
                updatedAtEpochMs: nowMs,
                payload: [
                    "classId": classId,
                    "studentId": studentId,
                    "columnId": column.id,
                    "evaluationId": column.evaluationId?.int64Value ?? 0,
                    "value": Double(value.replacingOccurrences(of: ",", with: ".")) ?? NSNull()
                ],
                shouldPersist: false,
                shouldScheduleAutoSync: false
            )
            return
        }
        var payload: [String: Any] = [
            "classId": classId,
            "studentId": studentId,
            "columnId": column.id
        ]
        switch column.type {
        case .text, .attendance:
            payload["textValue"] = value
        case .check:
            payload["boolValue"] = value == "true"
        case .icon:
            payload["iconValue"] = value
        case .ordinal:
            payload["ordinalValue"] = value
        default:
            break
        }
        enqueueLocalChange(
            entity: "notebook_cell",
            id: id,
            updatedAtEpochMs: nowMs,
            payload: payload,
            shouldPersist: false,
            shouldScheduleAutoSync: false
        )
    }

    func scheduleGradeSnapshotSync(forClassId classId: Int64) {
        pendingGradeSnapshotTask?.cancel()
        pendingGradeSnapshotTask = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: 700_000_000)
            try? await self.enqueueNotebookSnapshot(forClassId: classId)
        }
    }

    /// Envía ya el snapshot de una clase concreta. `scheduleNotebookSnapshotSync` comparte una sola
    /// tarea con espera para todas las clases: si otra clase la reprograma antes de 0,9 s, la primera
    /// no se envía. Lo usa la evaluación con rúbrica del torneo, cuya clase no es la del Cuaderno abierto.
    func syncNotebookSnapshotNow(forClassId classId: Int64) async {
        try? await enqueueNotebookSnapshot(forClassId: classId)
    }

    func scheduleNotebookSnapshotSync(forClassId classId: Int64) {
        notebookSnapshotDebounceTask?.cancel()
        notebookSnapshotDebounceTask = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: 900_000_000)
            try? await self.enqueueNotebookSnapshot(forClassId: classId)
        }
    }

    /// Sincronización ligera solo de grupos de trabajo y sus miembros, evitando volcar
    /// las 9 tablas del cuaderno y todos los instrumentos estructurados en cada movimiento.
    func scheduleWorkGroupSync(forClassId classId: Int64) {
        workGroupSyncDebounceTask?.cancel()
        workGroupSyncDebounceTask = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled else { return }
            try? await self.enqueueWorkGroupSnapshot(forClassId: classId)
        }
    }

    private func enqueueWorkGroupSnapshot(forClassId classId: Int64) async throws {
        let workGroups = try await container.notebookConfigRepository.listWorkGroups(classId: classId, tabId: nil)
        let workGroupMembers = try await container.notebookConfigRepository.listWorkGroupMembers(classId: classId, tabId: nil)

        workGroups.forEach { group in
            let groupId = "\(group.id)"
            notebookSyncCache.deviceIdByEntityId[groupId] = group.trace.deviceId ?? localDeviceId
            enqueueLocalChange(
                entity: "notebook_group",
                id: groupId,
                updatedAtEpochMs: group.trace.updatedAt.toEpochMilliseconds(),
                payload: [
                    "id": group.id,
                    "classId": classId,
                    "tabId": group.tabId,
                    "name": group.name,
                    "order": Int(group.order)
                ],
                shouldPersist: false,
                shouldScheduleAutoSync: false
            )
        }

        workGroupMembers.forEach { member in
            let memberId = "\(member.classId)|\(member.tabId)|\(member.groupId)|\(member.studentId)"
            notebookSyncCache.deviceIdByEntityId[memberId] = member.trace.deviceId ?? localDeviceId
            enqueueLocalChange(
                entity: "notebook_group_member",
                id: memberId,
                updatedAtEpochMs: member.trace.updatedAt.toEpochMilliseconds(),
                payload: [
                    "classId": member.classId,
                    "tabId": member.tabId,
                    "groupId": member.groupId,
                    "studentId": member.studentId
                ],
                shouldPersist: false,
                shouldScheduleAutoSync: false
            )
        }

        persistPendingChanges()
        triggerAutoSyncSoon()
    }

    private func enqueueNotebookSnapshot(forClassId classId: Int64) async throws {
        let students = try await container.classesRepository.listStudentsInClass(classId: classId)
        let evaluations = try await container.evaluationsRepository.listClassEvaluations(classId: classId)
        let tabs = try await container.notebookConfigRepository.listTabs(classId: classId)
        let columns = try await container.notebookConfigRepository.listColumns(classId: classId)
        let columnCategories = try await container.notebookConfigRepository.listColumnCategories(classId: classId, tabId: nil)
        let workGroups = try await container.notebookConfigRepository.listWorkGroups(classId: classId, tabId: nil)
        let workGroupMembers = try await container.notebookConfigRepository.listWorkGroupMembers(classId: classId, tabId: nil)
        let grades = try await container.gradesRepository.listGradesForClass(classId: classId)
        let cells = try await container.notebookCellsRepository.listClassCells(classId: classId)
        let rubricEvaluations = evaluations.filter { $0.rubricId?.int64Value ?? 0 > 0 }

        students.forEach { student in
            notebookSyncCache.deviceIdByEntityId["\(student.id)"] = student.trace.deviceId ?? localDeviceId
            enqueueLocalChange(
                entity: "student",
                id: "\(student.id)",
                updatedAtEpochMs: student.trace.updatedAt.toEpochMilliseconds(),
                payload: [
                    "id": student.id,
                    "firstName": student.firstName,
                    "lastName": student.lastName,
                    "email": student.email ?? NSNull(),
                    "photoPath": student.photoPath ?? NSNull(),
                    "isInjured": student.isInjured,
                    "sex": student.sex.name,
                    "sexSource": student.sexSource.name,
                    "birthDate": student.birthDate == nil ? NSNull() : student.birthDate!.description()
                ],
                shouldPersist: false,
                shouldScheduleAutoSync: false
            )
        }

        enqueueLocalChange(
            entity: "class_roster",
            id: "\(classId)",
            updatedAtEpochMs: Int64(Date().timeIntervalSince1970 * 1000),
            payload: [
                "classId": classId,
                "studentIds": students.map(\.id).sorted()
            ],
            shouldPersist: false,
            shouldScheduleAutoSync: false
        )

        evaluations.forEach { evaluation in
            notebookSyncCache.deviceIdByEntityId["\(evaluation.id)"] = evaluation.trace.deviceId ?? localDeviceId
            enqueueLocalChange(
                entity: "evaluation",
                id: "\(evaluation.id)",
                updatedAtEpochMs: evaluation.trace.updatedAt.toEpochMilliseconds(),
                payload: [
                    "id": evaluation.id,
                    "classId": evaluation.classId,
                    "code": evaluation.code,
                    "name": evaluation.name,
                    "type": evaluation.type,
                    "weight": evaluation.weight,
                    "formula": evaluation.formula ?? "",
                    "rubricId": evaluation.rubricId?.int64Value ?? 0,
                    // `description` a secas es el `description` de NSObject (el toString del
                    // objeto Kotlin, "Evaluation(id=…, code=…)"); el campo real del dominio se
                    // expone en Swift como `description_`. Enviar el primero sincronizaba ese
                    // volcado como si fuera la descripción del criterio de evaluación.
                    "description": evaluation.description_ ?? ""
                ],
                shouldPersist: false,
                shouldScheduleAutoSync: false
            )
        }

        tabs.forEach { tab in
            notebookSyncCache.deviceIdByEntityId[tab.id] = tab.trace.deviceId ?? localDeviceId
            enqueueLocalChange(
                entity: "notebook_tab",
                id: tab.id,
                updatedAtEpochMs: tab.trace.updatedAt.toEpochMilliseconds(),
                payload: [
                    "id": tab.id,
                    "classId": classId,
                    "title": tab.title,
                    "description": tab.description,
                    "order": Int(tab.order),
                    "parentTabId": tab.parentTabId ?? "",
                    // Siempre presente (nulo incluido): sin la clave, el otro lado conserva el suyo.
                    "weight": tab.weight.map { $0.doubleValue as Any } ?? NSNull()
                ],
                shouldPersist: false,
                shouldScheduleAutoSync: false
            )
        }

        workGroups.forEach { group in
            let groupId = "\(group.id)"
            notebookSyncCache.deviceIdByEntityId[groupId] = group.trace.deviceId ?? localDeviceId
            enqueueLocalChange(
                entity: "notebook_group",
                id: groupId,
                updatedAtEpochMs: group.trace.updatedAt.toEpochMilliseconds(),
                payload: [
                    "id": group.id,
                    "classId": classId,
                    "tabId": group.tabId,
                    "name": group.name,
                    "order": Int(group.order)
                ],
                shouldPersist: false,
                shouldScheduleAutoSync: false
            )
        }

        workGroupMembers.forEach { member in
            let memberId = "\(member.classId)|\(member.tabId)|\(member.groupId)|\(member.studentId)"
            notebookSyncCache.deviceIdByEntityId[memberId] = member.trace.deviceId ?? localDeviceId
            enqueueLocalChange(
                entity: "notebook_group_member",
                id: memberId,
                updatedAtEpochMs: member.trace.updatedAt.toEpochMilliseconds(),
                payload: [
                    "classId": member.classId,
                    "tabId": member.tabId,
                    "groupId": member.groupId,
                    "studentId": member.studentId
                ],
                shouldPersist: false,
                shouldScheduleAutoSync: false
            )
        }

        columnCategories.forEach { category in
            notebookSyncCache.deviceIdByEntityId[category.id] = category.trace.deviceId ?? localDeviceId
            enqueueLocalChange(
                entity: "notebook_column_category",
                id: category.id,
                updatedAtEpochMs: category.trace.updatedAt.toEpochMilliseconds(),
                payload: [
                    "id": category.id,
                    "classId": category.classId,
                    "tabId": category.tabId,
                    "name": category.name,
                    "order": Int(category.order),
                    "isCollapsed": category.isCollapsed
                ],
                shouldPersist: false,
                shouldScheduleAutoSync: false
            )
        }

        let tabTitlesById = Dictionary(
            tabs.map { ($0.id, $0.title) },
            uniquingKeysWith: { first, _ in first }
        )

        columns.forEach { column in
            notebookSyncCache.deviceIdByEntityId[column.id] = column.trace.deviceId ?? localDeviceId
            let tabTitlesCsv = column.tabIds.compactMap { tabTitlesById[$0] }.joined(separator: ",")
            enqueueLocalChange(
                entity: "notebook_column",
                id: column.id,
                updatedAtEpochMs: column.trace.updatedAt.toEpochMilliseconds(),
                payload: [
                    "id": column.id,
                    "classId": classId,
                    "title": column.title,
                    "type": column.type.name,
                    "column_type": column.type.name,
                    "evaluationId": column.evaluationId?.int64Value ?? 0,
                    "rubricId": column.rubricId?.int64Value ?? 0,
                    "formula": column.formula ?? "",
                    "weight": column.weight,
                    "tabIdsCsv": column.tabIds.joined(separator: ","),
                    "tab_ids_csv": column.tabIds.joined(separator: ","),
                    "tabTitlesCsv": tabTitlesCsv,
                    "tab_titles_csv": tabTitlesCsv,
                    "categoryId": column.categoryId ?? "",
                    "category_id": column.categoryId ?? "",
                    "sharedAcrossTabs": column.sharedAcrossTabs,
                    "shared_across_tabs": column.sharedAcrossTabs,
                    "colorHex": column.colorHex ?? "",
                    "categoryKind": column.categoryKind.name,
                    "instrumentKind": column.instrumentKind.name,
                    "inputKind": column.inputKind.name,
                    "scaleKind": column.scaleKind.name,
                    "dateEpochMs": column.dateEpochMs?.int64Value ?? 0,
                    "unitOrSituation": column.unitOrSituation ?? "",
                    "competencyCriteriaIds": column.competencyCriteriaIds.map { "\($0)" }.joined(separator: ","),
                    "iconName": column.iconName ?? "",
                    "order": Int(column.order),
                    "widthDp": column.widthDp,
                    "countsTowardAverage": column.countsTowardAverage,
                    "isPinned": column.isPinned,
                    "isHidden": column.isHidden,
                    "visibility": column.visibility.name,
                    "isLocked": column.isLocked,
                    "isTemplate": column.isTemplate
                ],
                shouldPersist: false,
                shouldScheduleAutoSync: false
            )
        }

        grades.forEach { grade in
            enqueueLocalChange(
                entity: "grade",
                id: "\(grade.classId)-\(grade.studentId)-\(grade.columnId)",
                updatedAtEpochMs: grade.trace.updatedAt.toEpochMilliseconds(),
                payload: [
                    "classId": grade.classId,
                    "studentId": grade.studentId,
                    "columnId": grade.columnId,
                    "evaluationId": grade.evaluationId?.int64Value ?? 0,
                    "value": grade.value ?? NSNull(),
                    "evidence": grade.evidence ?? NSNull(),
                    "evidencePath": grade.evidencePath ?? NSNull(),
                    "rubricSelections": grade.rubricSelections ?? NSNull()
                ],
                shouldPersist: false,
                shouldScheduleAutoSync: false
            )
        }

        cells.forEach { cell in
            let cellUpdatedAt = cell.trace.updatedAt.toEpochMilliseconds()
            enqueueLocalChange(
                entity: "notebook_cell",
                id: "\(cell.classId)-\(cell.studentId)-\(cell.columnId)",
                updatedAtEpochMs: cellUpdatedAt > 0 ? cellUpdatedAt : 1,
                payload: [
                    "classId": cell.classId,
                    "studentId": cell.studentId,
                    "columnId": cell.columnId,
                    "textValue": cell.textValue ?? NSNull(),
                    "boolValue": cell.boolValue?.boolValue ?? NSNull(),
                    "iconValue": cell.iconValue ?? NSNull(),
                    "ordinalValue": cell.ordinalValue ?? NSNull(),
                    "note": cell.annotation?.note ?? NSNull(),
                    "colorHex": cell.annotation?.colorHex ?? NSNull(),
                    "attachmentUris": cell.annotation?.attachmentUris ?? []
                ],
                shouldPersist: false,
                shouldScheduleAutoSync: false
            )
        }

        // Instrumentos estructurados (plantilla, sus ítems y las respuestas por alumno). Sin esto
        // el dispositivo donde se importa la situación de aprendizaje se queda la rejilla para sí:
        // el resto solo recibe la columna, abre la celda y ve "Sin plantilla". `KmpBridge` y
        // `SqlDelightSyncAdapter` ya sabían aplicar estas tres entidades al recibirlas, pero nadie
        // las emitía.
        for column in columns where column.inputKind.isStructuredInstrument {
            guard let detail = try? await container.notebookInstrumentsRepository.getTemplateForColumn(columnId: column.id) else {
                continue
            }
            let template = detail.template_
            enqueueLocalChange(
                entity: "notebook_instrument_template",
                id: template.id,
                updatedAtEpochMs: template.trace.updatedAt.toEpochMilliseconds(),
                payload: [
                    "id": template.id,
                    "classId": template.classId,
                    "columnId": template.columnId,
                    "evaluationId": template.evaluationId?.int64Value ?? 0,
                    "title": template.title,
                    "kind": template.kind.name,
                    "inputKind": template.inputKind.name,
                    "source": template.source ?? "",
                    "createdAtEpochMs": template.trace.createdAt.toEpochMilliseconds()
                ],
                shouldPersist: false,
                shouldScheduleAutoSync: false
            )
            detail.items.forEach { item in
                enqueueLocalChange(
                    entity: "notebook_instrument_item",
                    id: item.id,
                    updatedAtEpochMs: item.trace.updatedAt.toEpochMilliseconds(),
                    payload: [
                        "id": item.id,
                        "templateId": item.templateId,
                        "itemKey": item.key,
                        "title": item.title,
                        "itemType": item.type.name,
                        "optionsCsv": item.options.joined(separator: "|"),
                        "required": item.required,
                        "sortOrder": Int(item.order),
                        "helpText": item.helpText ?? ""
                    ],
                    shouldPersist: false,
                    shouldScheduleAutoSync: false
                )
            }
            for student in students {
                let studentResponses = (try? await container.notebookInstrumentsRepository.listResponsesForCell(
                    classId: classId,
                    studentId: student.id,
                    columnId: column.id
                )) ?? []
                studentResponses.forEach { response in
                    enqueueLocalChange(
                        entity: "notebook_instrument_response",
                        id: "\(response.classId)-\(response.studentId)-\(response.columnId)-\(response.itemId)",
                        updatedAtEpochMs: response.trace.updatedAt.toEpochMilliseconds(),
                        payload: [
                            "classId": response.classId,
                            "studentId": response.studentId,
                            "columnId": response.columnId,
                            "itemId": response.itemId,
                            "valueText": response.textValue ?? "",
                            "valueBool": response.boolValue?.boolValue ?? false,
                            "valueNumber": response.numberValue.map { plainStructuredNumberString($0.doubleValue) } ?? ""
                        ],
                        shouldPersist: false,
                        shouldScheduleAutoSync: false
                    )
                }
            }
        }

        let studentIds = students.map { KotlinLong(value: $0.id) }
        for evaluation in rubricEvaluations {
            // Todos los alumnos de la evaluación en una consulta (antes: una por alumno).
            let assessments = try await container.rubricsRepository.listRubricAssessmentsForStudents(
                studentIds: studentIds,
                evaluationId: evaluation.id
            )
            assessments.forEach { assessment in
                enqueueLocalChange(
                    entity: "rubric_assessment",
                    id: "\(assessment.studentId)-\(assessment.evaluationId)-\(assessment.criterionId)",
                    updatedAtEpochMs: assessment.trace.updatedAt.toEpochMilliseconds(),
                    payload: [
                        "studentId": assessment.studentId,
                        "evaluationId": assessment.evaluationId,
                        "criterionId": assessment.criterionId,
                        "levelId": assessment.levelId,
                        "measuredValue": assessment.measuredValue ?? NSNull()
                    ],
                    shouldPersist: false,
                    shouldScheduleAutoSync: false
                )
            }
        }

        enqueueNotebookDeletes(
            entity: "evaluation",
            classId: classId,
            currentIds: Set(evaluations.map { "\($0.id)" }),
            payloadForId: { id in ["id": Int64(id) ?? 0] }
        )
        enqueueNotebookDeletes(
            entity: "notebook_tab",
            classId: classId,
            currentIds: Set(tabs.map(\.id)),
            payloadForId: { id in ["id": id] }
        )
        enqueueNotebookDeletes(
            entity: "notebook_group",
            classId: classId,
            currentIds: Set(workGroups.map { "group-\($0.id)" }),
            payloadForId: { id in ["id": Int64(id.replacingOccurrences(of: "group-", with: "")) ?? 0] }
        )
        enqueueNotebookDeletes(
            entity: "notebook_group_member",
            classId: classId,
            currentIds: Set(workGroupMembers.map { "group-member-\($0.classId)-\($0.tabId)-\($0.groupId)-\($0.studentId)" }),
            payloadForId: { id in
                let parts = id.replacingOccurrences(of: "group-member-", with: "").split(separator: "-").map(String.init)
                return [
                    "classId": Int64(parts[safe: 0] ?? "") ?? 0,
                    "tabId": parts[safe: 1] ?? "",
                    "groupId": Int64(parts[safe: 2] ?? "") ?? 0,
                    "studentId": Int64(parts[safe: 3] ?? "") ?? 0
                ]
            }
        )
        enqueueNotebookDeletes(
            entity: "notebook_column",
            classId: classId,
            currentIds: Set(columns.map(\.id)),
            payloadForId: { id in ["id": id] }
        )
        enqueueNotebookDeletes(
            entity: "notebook_column_category",
            classId: classId,
            currentIds: Set(columnCategories.map(\.id)),
            payloadForId: { id in ["id": id, "classId": classId] }
        )
        
        // Persistencia final de todos los cambios del snapshot
        persistPendingChanges()
        triggerAutoSyncSoon(delayNanoseconds: 900_000_000)
    }

    private func enqueueNotebookDeletes(
        entity: String,
        classId: Int64,
        currentIds: Set<String>,
        payloadForId: (String) -> [String: Any]
    ) {
        let scopeKey = notebookSyncScopeKey(classId: classId, entity: entity)
        let previousIds = Set(notebookSyncCache.entityIdsByScope[scopeKey] ?? [])
        
        // SEGURIDAD: Si currentIds está vacío pero antes teníamos datos para esta clase,
        // es probable que sea un error de carga de snapshot. Evitamos borrar todo.
        if currentIds.isEmpty && !previousIds.isEmpty {
            return
        }

        let deletedIds = previousIds.subtracting(currentIds)
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)

        deletedIds.forEach { deletedId in
            // SEGURIDAD: Solo encolamos el borrado si nosotros éramos los dueños de este ID
            // O si no tenemos registro de quién lo creó (fallback conservador).
            // Esto evita que iOS mande a borrar columnas de Desktop solo porque no las ve en "algunos" snapshots.
            let ownerId = notebookSyncCache.deviceIdByEntityId[deletedId]
            if let ownerId = ownerId, ownerId != localDeviceId {
                // El dueño es otro dispositivo, no lo borramos nosotros del sync queue local.
                return
            }

            // SEGURIDAD ADICIONAL: Si el deletedId empieza por COL_ pero tenemos un eval_ equivalente en currentIds,
            // no lo mandamos a borrar como 'delete' porque es una migración local controlada por el repositorio KMP.
            if deletedId.hasPrefix("COL_") {
                // Posible ID antiguo, lo dejamos que el repositorio KMP lo gestione
                return
            }

            enqueueLocalChange(
                entity: entity,
                id: deletedId,
                updatedAtEpochMs: nowMs,
                payload: payloadForId(deletedId),
                op: "delete",
                shouldPersist: false,
                shouldScheduleAutoSync: false
            )
            
            // Limpiar el dueño ya que se ha borrado
            notebookSyncCache.deviceIdByEntityId.removeValue(forKey: deletedId)
        }

        notebookSyncCache.entityIdsByScope[scopeKey] = Array(currentIds).sorted()
        persistNotebookSyncCache()
    }

    private func notebookSyncScopeKey(classId: Int64, entity: String) -> String {
        "\(classId)|\(entity)"
    }

    private func persistNotebookSyncCache() {
        if let encoded = try? JSONEncoder().encode(notebookSyncCache) {
            UserDefaults.standard.set(encoded, forKey: "sync.notebook.cache.v1")
        }
    }
}

fileprivate extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
