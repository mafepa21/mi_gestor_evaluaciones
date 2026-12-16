import Foundation
import MiGestorKit

extension KmpBridge {
    private func shouldApplyIncomingLanChange(
        _ change: LanSyncChange,
        existingUpdatedAtEpochMs: Int64?,
        existingDeviceId: String?,
        alternatePendingIds: [String] = []
    ) -> Bool {
        let candidateIds = Set([change.id] + alternatePendingIds)
        for pending in pendingOutboundChanges where pending.entity == change.entity && candidateIds.contains(pending.id) {
            if pending.updatedAtEpochMs > change.updatedAtEpochMs {
                return false
            }
            if pending.updatedAtEpochMs == change.updatedAtEpochMs && pending.deviceId > change.deviceId {
                return false
            }
        }
        guard let existing = existingUpdatedAtEpochMs, existing > 0 else {
            return true
        }
        if change.updatedAtEpochMs > existing {
            return true
        }
        if change.updatedAtEpochMs < existing {
            return false
        }
        return change.deviceId >= (existingDeviceId ?? "")
    }

    func applyPulledChanges(_ changes: [LanSyncChange]) async throws {
        // Reuniones, acuerdos, medidas de apoyo, tutorías y asignaturas las aplica el
        // mismo código Kotlin que el Mac (`SchoolRecordsSync`). Antes caían en el
        // `default: continue` de abajo y nunca llegaban a este dispositivo.
        let schoolRecordChanges = changes.filter {
            SchoolRecordsSync.companion.handles(entity: $0.entity) && $0.deviceId != localDeviceId
        }
        // Plan semanal, Manual de Inclusión y pruebas físicas: igual, con `ModuleRecordsSync`.
        // `web_form_bundle` depende de clases, alumnos, columnas e ítems: se aplica después de `orderedChanges`.
        let moduleRecordChanges = changes.filter {
            ModuleRecordsSync.companion.handles(entity: $0.entity) && $0.deviceId != localDeviceId
        }
        let webFormBundleChanges = moduleRecordChanges.filter {
            $0.entity == ModuleRecordsSync.companion.WEB_FORM_BUNDLE
        }
        let preModuleChanges = moduleRecordChanges.filter {
            $0.entity != ModuleRecordsSync.companion.WEB_FORM_BUNDLE
        }
        var failedCount = 0
        if !schoolRecordChanges.isEmpty {
            let ack = try await SchoolRecordsSync(container: container, localDeviceId: localDeviceId)
                .applyAll(changes: schoolRecordChanges.map(\.kotlinSyncChange))
            failedCount += Int(ack.failed)
        }
        if !preModuleChanges.isEmpty {
            let ack = try await ModuleRecordsSync(container: container, localDeviceId: localDeviceId)
                .applyAll(changes: preModuleChanges.map(\.kotlinSyncChange))
            failedCount += Int(ack.failed)
        }
        let orderedChanges = orderedPulledChanges(
            changes.filter {
                !SchoolRecordsSync.companion.handles(entity: $0.entity)
                    && !ModuleRecordsSync.companion.handles(entity: $0.entity)
            }
        )
        let applyTotal = orderedChanges.count + schoolRecordChanges.count + moduleRecordChanges.count
        // Parseo JSON fuera de MainActor; las suspend de KMP siguen en MainActor.
        let payloadStrings = orderedChanges.map(\.payload)
        let parsedPayloads = await Task.detached(priority: .utility) {
            payloadStrings.map { LanSyncPayloadParser.dictionary(from: $0) }
        }.value
        // Los borrados conocidos se leen una vez (antes: una consulta por cada
        // cambio entrante, miles en una descarga completa).
        var tombstoneDeletedAt: [String: Int64] = [:]
        if let tombstones = try? await container.syncTombstoneRepository.listTombstones() {
            for tombstone in tombstones {
                tombstoneDeletedAt["\(tombstone.entity)|\(tombstone.entityId)"] = tombstone.deletedAtEpochMs
            }
        }
        for (index, change) in orderedChanges.enumerated() {
            let hechos = index + 1
            if SyncLanApplyProgressCopy.shouldPublishProgress(hechos: hechos, total: applyTotal) {
                publishSyncState {
                    $0.syncStatusMessage = SyncLanApplyProgressCopy.statusMessage(
                        hechos: hechos,
                        total: applyTotal
                    )
                }
            }
            if index.isMultiple(of: 25) {
                await Task.yield()
            }
            // El servidor ya filtra los cambios propios del dispositivo que pide el
            // pull (ver /sync/pull en LocalSyncServer.kt), pero mantenemos esta
            // comprobación como red de seguridad por si el peer aún no tiene ese
            // filtro (versión anterior del Mac) — reaplicar nuestro propio cambio
            // es, en el mejor caso, trabajo desperdiciado y, en el peor, un pull
            // completo periódico reprocesando toda la base de datos local.
            if change.deviceId == localDeviceId {
                continue
            }
            do {
            let payloadObject = parsedPayloads[index]

            if change.op == "delete" {
                let deleted = try await applyDeletedChange(change: change, payloadObject: payloadObject)
                guard deleted else { continue }
                // Deja un tombstone: si el otro dispositivo empuja más tarde un upsert
                // fechado ANTES de este borrado, no debe resucitar la entidad (ver el
                // chequeo simétrico justo antes del switch de abajo).
                try? await container.syncTombstoneRepository.recordTombstone(
                    entity: change.entity,
                    entityId: change.id,
                    deletedAtEpochMs: change.updatedAtEpochMs,
                    deviceId: change.deviceId
                )
                tombstoneDeletedAt["\(change.entity)|\(change.id)"] = change.updatedAtEpochMs
                continue
            }

            // Un upsert fechado antes (o igual) que el último borrado conocido de esta
            // misma entidad no debe resucitarla: el borrado es más reciente y gana LWW.
            let isBlockedByTombstone = tombstoneDeletedAt["\(change.entity)|\(change.id)"]
                .map { $0 >= change.updatedAtEpochMs } ?? false
            if isBlockedByTombstone {
                continue
            }

            switch change.entity {
            case "academic_year":
                guard
                    let yearId = int64Value(payloadObject["id"]),
                    let name = payloadObject["name"] as? String
                else { continue }
                let existing: AcademicYear?
                do {
                    existing = try await container.academicYearsRepository.listAcademicYears()
                        .first { $0.id == yearId }
                } catch {
                    continue
                }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId
                ) else { continue }
                let startKeyPresent = payloadObject.keys.contains("startEpochMs")
                let endKeyPresent = payloadObject.keys.contains("endEpochMs")
                let centerKeyPresent = payloadObject.keys.contains("centerId")
                let statusKeyPresent = payloadObject.keys.contains("status")
                let isActiveKeyPresent = payloadObject.keys.contains("isActive")
                let archivedKeyPresent = payloadObject.keys.contains("archivedAtEpochMs")
                let needsPrevious =
                    !startKeyPresent || !endKeyPresent || !centerKeyPresent
                    || !statusKeyPresent || !isActiveKeyPresent || !archivedKeyPresent
                // Sin lectura local no se inventan isActive/status/centro/fechas.
                if needsPrevious, existing == nil {
                    continue
                }
                let startEpochMs = AcademicYearSyncMerge.epochMs(
                    previous: existing?.startAt.toEpochMilliseconds() ?? 0,
                    incoming: int64Value(payloadObject["startEpochMs"]),
                    keyPresent: startKeyPresent
                )
                let endEpochMs = AcademicYearSyncMerge.epochMs(
                    previous: existing?.endAt.toEpochMilliseconds() ?? 0,
                    incoming: int64Value(payloadObject["endEpochMs"]),
                    keyPresent: endKeyPresent
                )
                guard startEpochMs > 0, endEpochMs > 0 else { continue }
                let centerId = AcademicYearSyncMerge.centerId(
                    previous: existing?.centerId ?? 1,
                    incoming: int64Value(payloadObject["centerId"]),
                    keyPresent: centerKeyPresent
                )
                let status = AcademicYearSyncMerge.status(
                    previous: existing?.status.name ?? "ACTIVE",
                    incoming: payloadObject["status"] as? String,
                    keyPresent: statusKeyPresent
                )
                let isActive = AcademicYearSyncMerge.flag(
                    previous: existing?.isActive ?? false,
                    incoming: payloadObject["isActive"] as? Bool,
                    keyPresent: isActiveKeyPresent
                )
                let archivedAtEpochMs = AcademicYearSyncMerge.optionalEpochMs(
                    previous: existing?.archivedAt?.toEpochMilliseconds(),
                    incoming: positiveInt64Value(payloadObject["archivedAtEpochMs"]),
                    keyPresent: archivedKeyPresent
                )
                _ = try await container.academicYearsRepository.upsertAcademicYear(
                    id: yearId,
                    centerId: centerId,
                    name: name,
                    startEpochMs: startEpochMs,
                    endEpochMs: endEpochMs,
                    status: status,
                    isActive: isActive,
                    archivedAtEpochMs: kotlinLong(archivedAtEpochMs),
                    updatedAtEpochMs: change.updatedAtEpochMs,
                    deviceId: change.deviceId,
                    syncVersion: 1
                )

            case "class":
                guard
                    let name = payloadObject["name"] as? String,
                    let course = payloadObject["course"] as? Int
                else { continue }
                let classId = int64Value(payloadObject["id"]) ?? 0
                let existing: SchoolClass?
                if classId > 0 {
                    do {
                        existing = try await container.classesRepository.listClasses()
                            .first { $0.id == classId }
                    } catch {
                        continue
                    }
                } else {
                    existing = nil
                }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId
                ) else { continue }
                let descriptionKeyPresent = payloadObject.keys.contains("description")
                let centerKeyPresent = payloadObject.keys.contains("centerId")
                let academicYearKeyPresent = payloadObject.keys.contains("academicYearId")
                let stageCycleKeyPresent = payloadObject.keys.contains("stageCycleId")
                let subjectKeyPresent = payloadObject.keys.contains("subjectId")
                let needsPrevious =
                    !descriptionKeyPresent || !centerKeyPresent || !academicYearKeyPresent
                    || !stageCycleKeyPresent || !subjectKeyPresent
                // Sin lectura local no se inventan description/centro/año/ciclo/materia.
                if needsPrevious, existing == nil {
                    continue
                }
                let description = ClassSyncMerge.optionalText(
                    previous: existing?.description_,
                    incoming: payloadObject["description"] as? String,
                    keyPresent: descriptionKeyPresent
                )
                let centerId = ClassSyncMerge.optionalLong(
                    previous: existing?.centerId?.int64Value,
                    incoming: positiveInt64Value(payloadObject["centerId"]),
                    keyPresent: centerKeyPresent
                )
                let academicYearId = ClassSyncMerge.optionalLong(
                    previous: existing?.academicYearId?.int64Value,
                    incoming: positiveInt64Value(payloadObject["academicYearId"]),
                    keyPresent: academicYearKeyPresent
                )
                let stageCycleId = ClassSyncMerge.optionalLong(
                    previous: existing?.stageCycleId?.int64Value,
                    incoming: positiveInt64Value(payloadObject["stageCycleId"]),
                    keyPresent: stageCycleKeyPresent
                )
                let subjectId = ClassSyncMerge.optionalLong(
                    previous: existing?.subjectId?.int64Value,
                    incoming: positiveInt64Value(payloadObject["subjectId"]),
                    keyPresent: subjectKeyPresent
                )
                _ = try await container.classesRepository.saveClass(
                    id: kotlinLong(classId > 0 ? classId : nil),
                    name: name,
                    course: Int32(course),
                    description: description,
                    centerId: kotlinLong(centerId),
                    academicYearId: kotlinLong(academicYearId),
                    stageCycleId: kotlinLong(stageCycleId),
                    subjectId: kotlinLong(subjectId),
                    updatedAtEpochMs: change.updatedAtEpochMs,
                    deviceId: change.deviceId,
                    syncVersion: 1
                )

            case "student":
                guard
                    let firstName = payloadObject["firstName"] as? String,
                    let lastName = payloadObject["lastName"] as? String
                else { continue }
                let studentId = int64Value(payloadObject["id"]) ?? 0
                let existing: Student?
                do {
                    if studentId > 0 {
                        existing = try await container.studentsRepository.getStudent(studentId: studentId)
                    } else {
                        existing = nil
                    }
                } catch {
                    continue
                }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId
                ) else { continue }
                let email = StudentSyncMerge.optionalText(
                    previous: existing?.email,
                    incoming: payloadObject["email"] as? String,
                    keyPresent: payloadObject.keys.contains("email")
                )
                let photoPath = StudentSyncMerge.optionalText(
                    previous: existing?.photoPath,
                    incoming: payloadObject["photoPath"] as? String,
                    keyPresent: payloadObject.keys.contains("photoPath")
                )
                let isInjured = StudentSyncMerge.flag(
                    previous: existing?.isInjured ?? false,
                    incoming: payloadObject["isInjured"] as? Bool,
                    keyPresent: payloadObject.keys.contains("isInjured")
                )
                let sex = StudentSyncMerge.value(
                    previous: existing?.sex ?? .unspecified,
                    incoming: studentSex(from: payloadObject["sex"]),
                    keyPresent: payloadObject.keys.contains("sex")
                )
                let sexSource = StudentSyncMerge.value(
                    previous: existing?.sexSource ?? .unknown,
                    incoming: studentSexSource(from: payloadObject["sexSource"]),
                    keyPresent: payloadObject.keys.contains("sexSource")
                )
                let birthDate = StudentSyncMerge.optionalValue(
                    previous: existing?.birthDate,
                    incoming: localDate(from: payloadObject["birthDate"]),
                    keyPresent: payloadObject.keys.contains("birthDate")
                )
                _ = try await container.studentsRepository.saveStudent(
                    id: kotlinLong(studentId > 0 ? studentId : nil),
                    firstName: firstName,
                    lastName: lastName,
                    email: email,
                    photoPath: photoPath,
                    isInjured: isInjured,
                    sex: sex,
                    sexSource: sexSource,
                    birthDate: birthDate,
                    updatedAtEpochMs: change.updatedAtEpochMs,
                    deviceId: change.deviceId,
                    syncVersion: 1
                )

            case "student_deleted":
                let studentId = int64Value(payloadObject["id"]) ?? 0
                if studentId > 0 {
                    let existing = try? await container.studentsRepository.getStudent(studentId: studentId)
                    guard shouldApplyIncomingLanChange(
                        change,
                        existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                        existingDeviceId: existing?.trace.deviceId,
                        alternatePendingIds: ["\(studentId)"]
                    ) else { continue }
                    try await container.studentsRepository.deleteStudent(studentId: studentId)
                }

            case "class_roster":
                let classId = int64Value(payloadObject["classId"]) ?? 0
                guard classId > 0 else { continue }
                let rawStudentIds = payloadObject["studentIds"] as? [Any] ?? []
                let remoteIds = Set(rawStudentIds.compactMap { int64Value($0) })
                let localIds = Set(try await container.classesRepository.listStudentsInClass(classId: classId).map { $0.id })
                for id in remoteIds.subtracting(localIds) {
                    // Añadir siempre es seguro (ver razonamiento equivalente en
                    // SqlDelightSyncAdapter.applyIncomingChangesLww, misma entidad).
                    try await container.classesRepository.addStudentToClass(classId: classId, studentId: id)
                }
                for id in localIds.subtracting(remoteIds) {
                    // Solo dar de baja si este snapshot es al menos tan reciente como
                    // la última alta/baja local conocida para ESTE alumno: evita que un
                    // snapshot de roster desactualizado borre a alguien recién añadido.
                    let localEnrollmentAt = (try await container.classesRepository.latestEnrollmentUpdatedAt(classId: classId, studentId: id))?.int64Value
                    if localEnrollmentAt == nil || change.updatedAtEpochMs >= localEnrollmentAt! {
                        try await container.classesRepository.removeStudentFromClass(classId: classId, studentId: id)
                    }
                }

            case "evaluation":
                guard
                    let classId = int64Value(payloadObject["classId"]),
                    let code = payloadObject["code"] as? String,
                    let name = payloadObject["name"] as? String,
                    let type = payloadObject["type"] as? String
                else { continue }
                let evaluationId = int64Value(payloadObject["id"]) ?? 0
                let existing: Evaluation?
                if evaluationId > 0 {
                    do {
                        existing = try await container.evaluationsRepository.getEvaluation(evaluationId: evaluationId)
                    } catch {
                        continue
                    }
                } else {
                    existing = nil
                }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: evaluationId > 0 ? ["\(evaluationId)"] : []
                ) else { continue }
                let weightKeyPresent = payloadObject.keys.contains("weight")
                let formulaKeyPresent = payloadObject.keys.contains("formula")
                let rubricKeyPresent = payloadObject.keys.contains("rubricId")
                let descriptionKeyPresent = payloadObject.keys.contains("description")
                let needsPrevious =
                    !weightKeyPresent || !formulaKeyPresent || !rubricKeyPresent || !descriptionKeyPresent
                // Sin lectura local no se puede conservar weight/formula/rubricId/description.
                if needsPrevious, existing == nil {
                    continue
                }
                let weight = EvaluationSyncMerge.weight(
                    previous: existing?.weight ?? 1.0,
                    incoming: doubleValue(payloadObject["weight"]),
                    keyPresent: weightKeyPresent
                )
                let formula = EvaluationSyncMerge.optionalText(
                    previous: existing?.formula,
                    incoming: payloadObject["formula"] as? String,
                    keyPresent: formulaKeyPresent
                )
                let rubricId = EvaluationSyncMerge.optionalLong(
                    previous: existing?.rubricId?.int64Value,
                    incoming: int64Value(payloadObject["rubricId"]).flatMap { $0 > 0 ? $0 : nil },
                    keyPresent: rubricKeyPresent
                )
                let description = EvaluationSyncMerge.optionalText(
                    previous: existing?.description_,
                    incoming: payloadObject["description"] as? String,
                    keyPresent: descriptionKeyPresent
                )
                _ = try await container.evaluationsRepository.saveEvaluation(
                    id: kotlinLong(evaluationId > 0 ? evaluationId : nil),
                    classId: classId,
                    code: code,
                    name: name,
                    type: type,
                    weight: weight,
                    formula: formula,
                    rubricId: kotlinLong(rubricId),
                    description: description,
                    authorUserId: nil,
                    createdAtEpochMs: change.updatedAtEpochMs,
                    updatedAtEpochMs: change.updatedAtEpochMs,
                    associatedGroupId: nil,
                    deviceId: change.deviceId,
                    syncVersion: 1
                )

            case "grade":
                let classId = int64Value(payloadObject["classId"]) ?? 0
                let studentId = int64Value(payloadObject["studentId"]) ?? 0
                let receivedColumnId = payloadObject["columnId"] as? String
                let evaluationIdValue = int64Value(payloadObject["evaluationId"])
                
                // Forzar ID estandarizado si tiene evaluación
                let columnId: String
                if let evalId = evaluationIdValue, evalId > 0 {
                    columnId = "eval_\(evalId)"
                } else if let col = receivedColumnId, !col.isEmpty {
                    columnId = col
                } else {
                    columnId = "eval_0"
                }

                if classId > 0, studentId > 0 {
                    let existing: Grade?
                    do {
                        existing = try await container.gradesRepository
                            .listGradesForStudentInClass(studentId: studentId, classId: classId)
                            .first(where: { $0.columnId == columnId })
                    } catch {
                        continue
                    }
                    guard shouldApplyIncomingLanChange(
                        change,
                        existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                        existingDeviceId: existing?.trace.deviceId,
                        alternatePendingIds: ["\(classId)-\(studentId)-\(columnId)"]
                    ) else { continue }
                    let value = GradeSyncMerge.optionalDouble(
                        previous: existing?.value?.doubleValue,
                        incoming: doubleValue(payloadObject["value"]),
                        keyPresent: payloadObject.keys.contains("value")
                    )
                    let evidence = GradeSyncMerge.optionalText(
                        previous: existing?.evidence,
                        incoming: payloadObject["evidence"] as? String,
                        keyPresent: payloadObject.keys.contains("evidence")
                    )
                    let evidencePath = GradeSyncMerge.optionalText(
                        previous: existing?.evidencePath,
                        incoming: payloadObject["evidencePath"] as? String,
                        keyPresent: payloadObject.keys.contains("evidencePath")
                    )
                    let rubricSelections = GradeSyncMerge.optionalText(
                        previous: existing?.rubricSelections,
                        incoming: payloadObject["rubricSelections"] as? String,
                        keyPresent: payloadObject.keys.contains("rubricSelections")
                    )
                    try await container.gradesRepository.upsertGrade(
                        classId: classId,
                        studentId: studentId,
                        columnId: columnId,
                        evaluationId: kotlinLong(evaluationIdValue),
                        value: value.map { KotlinDouble(value: $0) },
                        evidence: evidence,
                        evidencePath: evidencePath,
                        rubricSelections: rubricSelections,
                        updatedAtEpochMs: change.updatedAtEpochMs,
                        deviceId: change.deviceId,
                        syncVersion: 1
                    )
                }

            case "weekly_slot":
                guard
                    let classId = int64Value(payloadObject["schoolClassId"] ?? payloadObject["classId"]),
                    let dayOfWeek = int64Value(payloadObject["dayOfWeek"]).map(Int.init),
                    let startTime = payloadObject["startTime"] as? String,
                    let endTime = payloadObject["endTime"] as? String
                else { continue }
                let incomingId = int64Value(payloadObject["id"]) ?? 0
                let existingSlots = container.weeklyTemplateRepository
                    .getSlotsForClass(schoolClassId: classId)
                    .map {
                        WeeklySlotSyncMerge.ExistingSlot(
                            id: $0.id,
                            dayOfWeek: Int($0.dayOfWeek),
                            startTime: $0.startTime,
                            endTime: $0.endTime
                        )
                    }
                let matchedId = WeeklySlotSyncMerge.matchedId(
                    incomingId: incomingId,
                    dayOfWeek: dayOfWeek,
                    startTime: startTime,
                    endTime: endTime,
                    existing: existingSlots
                )
                let resolvedId = WeeklySlotSyncMerge.keptId(incoming: incomingId, matched: matchedId)
                // Sin id remoto ni franja local (grupo/día/horas), no inventar una copia.
                guard resolvedId > 0 else { continue }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: nil,
                    existingDeviceId: nil,
                    alternatePendingIds: ["\(resolvedId)"]
                ) else { continue }
                _ = try await container.weeklyTemplateRepository.insert(
                    slot: WeeklySlotTemplate(
                        id: resolvedId,
                        schoolClassId: classId,
                        dayOfWeek: Int32(dayOfWeek),
                        startTime: startTime,
                        endTime: endTime
                    )
                )

            case "notebook_tab":
                guard
                    let classId = int64Value(payloadObject["classId"]),
                    let tabId = payloadObject["id"] as? String,
                    let title = payloadObject["title"] as? String
                else { continue }
                let existing: NotebookTab?
                do {
                    existing = try await container.notebookConfigRepository.listTabs(classId: classId)
                        .first { $0.id == tabId }
                } catch {
                    continue
                }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: [tabId]
                ) else { continue }
                let orderKeyPresent = payloadObject.keys.contains("order")
                let parentKeyPresent = payloadObject.keys.contains("parentTabId")
                let descriptionKeyPresent = payloadObject.keys.contains("description")
                let needsPrevious = !orderKeyPresent || !parentKeyPresent || !descriptionKeyPresent
                // Sin lectura local no se inventan order/parentTabId/description.
                if needsPrevious, existing == nil {
                    continue
                }
                let incomingOrder = (payloadObject["order"] as? Int)
                    ?? (int64Value(payloadObject["order"]).map { Int($0) })
                let incomingParent = (payloadObject["parentTabId"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .nilIfEmpty
                let incomingDescription = (payloadObject["description"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .nilIfEmpty
                let order = NotebookTabSyncMerge.order(
                    previous: existing?.order ?? 0,
                    incoming: incomingOrder,
                    keyPresent: orderKeyPresent
                )
                let parentTabId = NotebookTabSyncMerge.optionalText(
                    previous: existing?.parentTabId,
                    incoming: incomingParent,
                    keyPresent: parentKeyPresent
                )
                let description = NotebookTabSyncMerge.optionalText(
                    previous: existing?.description,
                    incoming: incomingDescription,
                    keyPresent: descriptionKeyPresent
                )
                // Peso de bloque: sin la clave (dispositivo antiguo) se conserva el local.
                // No entra en needsPrevious para no descartar pestañas de un dispositivo antiguo.
                let weight: KotlinDouble? = payloadObject.keys.contains("weight")
                    ? NotebookTabSyncMerge.weight(payloadObject["weight"])
                    : existing?.weight
                let updatedAt = Instant.companion.fromEpochMilliseconds(epochMilliseconds: change.updatedAtEpochMs)
                let trace = AuditTrace(
                    authorUserId: nil,
                    createdAt: updatedAt,
                    updatedAt: updatedAt,
                    associatedGroupId: nil,
                    deviceId: change.deviceId,
                    syncVersion: 1
                )
                try await container.notebookRepository.saveTab(
                    classId: classId,
                    tab: NotebookTab(
                        id: tabId,
                        title: title,
                        description: description,
                        order: order,
                        parentTabId: parentTabId,
                        fixedColumnWidth: existing?.fixedColumnWidth,
                        trace: trace,
                        weight: weight
                    )
                )

            case "notebook_group":
                guard
                    let classId = int64Value(payloadObject["classId"]) ?? int64Value(payloadObject["class_id"]),
                    let tabId = (payloadObject["tabId"] as? String) ?? (payloadObject["tab_id"] as? String),
                    let name = payloadObject["name"] as? String
                else { continue }
                let groupId = int64Value(payloadObject["id"]) ?? int64Value(payloadObject["group_id"]) ?? 0
                let existing: NotebookWorkGroup?
                do {
                    existing = try await container.notebookConfigRepository.listWorkGroups(classId: classId, tabId: nil)
                        .first { $0.id == groupId }
                } catch {
                    continue
                }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: ["\(groupId)", "group-\(groupId)"]
                ) else { continue }
                let orderKeyPresent = payloadObject.keys.contains("order")
                let situationKeyPresent = payloadObject.keys.contains("learningSituationId")
                    || payloadObject.keys.contains("learning_situation_id")
                let needsPrevious = !orderKeyPresent || !situationKeyPresent
                // Sin lectura local no se inventan order/learningSituationId.
                if needsPrevious, existing == nil {
                    continue
                }
                let incomingOrder = (payloadObject["order"] as? Int)
                    ?? (int64Value(payloadObject["order"]).map { Int($0) })
                let incomingSituation = int64Value(payloadObject["learningSituationId"])
                    ?? int64Value(payloadObject["learning_situation_id"])
                let order = NotebookGroupSyncMerge.order(
                    previous: existing?.order ?? 0,
                    incoming: incomingOrder,
                    keyPresent: orderKeyPresent
                )
                let learningSituationId = NotebookGroupSyncMerge.optionalLong(
                    previous: existing?.learningSituationId?.int64Value,
                    incoming: incomingSituation,
                    keyPresent: situationKeyPresent
                )
                let updatedAt = Instant.companion.fromEpochMilliseconds(epochMilliseconds: change.updatedAtEpochMs)
                let trace = AuditTrace(
                    authorUserId: nil,
                    createdAt: updatedAt,
                    updatedAt: updatedAt,
                    associatedGroupId: nil,
                    deviceId: change.deviceId,
                    syncVersion: 1,
                )
                _ = try await container.notebookRepository.saveWorkGroup(
                    classId: classId,
                    workGroup: NotebookWorkGroup(
                        id: groupId,
                        classId: classId,
                        tabId: tabId,
                        name: name,
                        order: order,
                        learningSituationId: learningSituationId.map { KotlinLong(value: $0) },
                        trace: trace
                    )
                )

            case "notebook_group_member":
                guard
                    let classId = int64Value(payloadObject["classId"]) ?? int64Value(payloadObject["class_id"]),
                    let tabId = (payloadObject["tabId"] as? String) ?? (payloadObject["tab_id"] as? String),
                    let groupId = int64Value(payloadObject["groupId"]) ?? int64Value(payloadObject["group_id"]),
                    let studentId = int64Value(payloadObject["studentId"]) ?? int64Value(payloadObject["student_id"])
                else { continue }
                let existingMember = try? await container.notebookConfigRepository
                    .listWorkGroupMembers(classId: classId, tabId: tabId)
                    .first { $0.studentId == studentId }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existingMember?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existingMember?.trace.deviceId,
                    alternatePendingIds: [
                        "\(classId)|\(tabId)|\(groupId)|\(studentId)",
                        "group-member-\(classId)-\(tabId)-\(groupId)-\(studentId)"
                    ]
                ) else { continue }
                try await container.notebookConfigRepository.assignStudentsToWorkGroup(
                    classId: classId,
                    tabId: tabId,
                    groupId: groupId,
                    studentIds: [KotlinLong(value: studentId)]
                )

            case "notebook_column_category":
                guard
                    let classId = int64Value(payloadObject["classId"]),
                    let id = payloadObject["id"] as? String,
                    let tabId = payloadObject["tabId"] as? String,
                    let name = payloadObject["name"] as? String
                else { continue }
                let existingCategory = try? await container.notebookConfigRepository
                    .listColumnCategories(classId: classId, tabId: nil)
                    .first { $0.id == id }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existingCategory?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existingCategory?.trace.deviceId,
                    alternatePendingIds: [id]
                ) else { continue }
                let updatedAt = Instant.companion.fromEpochMilliseconds(epochMilliseconds: change.updatedAtEpochMs)
                let trace = AuditTrace(
                    authorUserId: nil,
                    createdAt: updatedAt,
                    updatedAt: updatedAt,
                    associatedGroupId: nil,
                    deviceId: change.deviceId,
                    syncVersion: 1
                )
                try await container.notebookRepository.saveColumnCategory(
                    classId: classId,
                    category: NotebookColumnCategory(
                        id: id,
                        classId: classId,
                        tabId: tabId,
                        name: name,
                        order: Int32(payloadObject["order"] as? Int ?? 0),
                        isCollapsed: boolValue(payloadObject["isCollapsed"] ?? payloadObject["is_collapsed"]) ?? false,
                        trace: trace
                    )
                )

            case "notebook_column":
                guard
                    let classId = int64Value(payloadObject["classId"]),
                    let _ = payloadObject["id"] as? String,
                    let title = payloadObject["title"] as? String
                else { continue }

                let evaluationIdValue = int64Value(payloadObject["evaluationId"]).flatMap { $0 > 0 ? $0 : nil }
                let rubricId = int64Value(payloadObject["rubricId"]).flatMap { $0 > 0 ? $0 : nil }

                let resolvedColumnId: String = {
                    if let evalId = evaluationIdValue, evalId > 0 { return "eval_\(evalId)" }
                    return payloadObject["id"] as? String ?? UUID().uuidString
                }()

                let existing: NotebookColumnDefinition?
                do {
                    existing = try await container.notebookConfigRepository.listColumns(classId: classId)
                        .first { $0.id == resolvedColumnId }
                } catch {
                    continue
                }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: [resolvedColumnId]
                ) else { continue }

                let typeKeyPresent = payloadObject.keys.contains("type") || payloadObject.keys.contains("column_type")
                let incomingTypeRaw = (payloadObject["type"] as? String) ?? (payloadObject["column_type"] as? String)
                let type = NotebookColumnSyncMerge.typeValue(
                    previous: existing?.type ?? .numeric,
                    incoming: incomingTypeRaw.map { notebookColumnType(from: $0) },
                    keyPresent: typeKeyPresent
                )

                let tabKeysPresent = payloadObject.keys.contains("tabIdsCsv")
                    || payloadObject.keys.contains("tab_ids_csv")
                    || payloadObject.keys.contains("tabIds")
                    || payloadObject.keys.contains("tab_ids")
                let sharedKeyPresent = payloadObject.keys.contains("sharedAcrossTabs")
                    || payloadObject.keys.contains("shared_across_tabs")

                let rawTabIds: [String] = {
                    if let csv = payloadObject["tabIdsCsv"] as? String {
                        return csv.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    } else if let csv = payloadObject["tab_ids_csv"] as? String {
                        return csv.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    } else if let arr = (payloadObject["tabIdsCsv"] ?? payloadObject["tabIds"]) as? [String] {
                        return arr
                    } else if let arr = (payloadObject["tab_ids_csv"] ?? payloadObject["tab_ids"]) as? [String] {
                        return arr
                    } else {
                        return []
                    }
                }()

                let existingTabs = try await container.notebookConfigRepository.listTabs(classId: classId)
                let incomingTitles = parseDelimitedStringList(payloadObject["tabTitlesCsv"] ?? payloadObject["tab_titles_csv"])
                let resolvedTabIds = resolveNotebookColumnTabIds(
                    rawTabIds: rawTabIds,
                    incomingTitles: incomingTitles,
                    existingTabs: existingTabs
                )

                let sharedAcrossTabs = NotebookColumnSyncMerge.flag(
                    previous: existing?.sharedAcrossTabs ?? false,
                    incoming: boolValue(payloadObject["sharedAcrossTabs"] ?? payloadObject["shared_across_tabs"]),
                    keyPresent: sharedKeyPresent
                )
                let finalTabIds: [String] = {
                    if sharedAcrossTabs { return existingTabs.map { $0.id } }
                    if tabKeysPresent { return resolvedTabIds }
                    return existing?.tabIds ?? resolvedTabIds
                }()
                let colorHex = NotebookColumnSyncMerge.optionalText(
                    previous: existing?.colorHex,
                    incoming: normalizeHexColor(payloadObject["colorHex"] as? String),
                    keyPresent: payloadObject.keys.contains("colorHex")
                )
                let formula = NotebookColumnSyncMerge.optionalText(
                    previous: existing?.formula,
                    incoming: payloadObject["formula"] as? String,
                    keyPresent: payloadObject.keys.contains("formula")
                )
                let categoryIdRaw = (payloadObject["categoryId"] as? String) ?? (payloadObject["category_id"] as? String)
                let categoryIdIncoming = categoryIdRaw?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? categoryIdRaw : nil
                let categoryId = NotebookColumnSyncMerge.optionalText(
                    previous: existing?.categoryId,
                    incoming: categoryIdIncoming,
                    keyPresent: payloadObject.keys.contains("categoryId") || payloadObject.keys.contains("category_id")
                )

                let updatedAt = Instant.companion.fromEpochMilliseconds(epochMilliseconds: change.updatedAtEpochMs)
                let trace = AuditTrace(
                    authorUserId: nil,
                    createdAt: updatedAt,
                    updatedAt: updatedAt,
                    associatedGroupId: nil,
                    deviceId: change.deviceId,
                    syncVersion: 1
                )

                // Evita perder columnas sincronizadas por FK cuando la evaluación aún no
                // ha llegado en este pull (desfase de cursores u orden de cambios).
                if let evalId = evaluationIdValue {
                    let existingEval = try await container.evaluationsRepository.getEvaluation(evaluationId: evalId)
                    if existingEval == nil {
                        let payloadType = (payloadObject["type"] as? String) ?? (payloadObject["column_type"] as? String) ?? "Evaluación"
                        _ = try await container.evaluationsRepository.saveEvaluation(
                            id: KotlinLong(value: evalId),
                            classId: classId,
                            code: "SYNC_\(evalId)",
                            name: title,
                            type: payloadType,
                            weight: NotebookColumnSyncMerge.weight(
                                previous: existing?.weight ?? 1.0,
                                incoming: doubleValue(payloadObject["weight"]),
                                keyPresent: payloadObject.keys.contains("weight")
                            ),
                            formula: formula,
                            rubricId: kotlinLong(rubricId),
                            description: nil,
                            authorUserId: nil,
                            createdAtEpochMs: change.updatedAtEpochMs,
                            updatedAtEpochMs: change.updatedAtEpochMs,
                            associatedGroupId: nil,
                            deviceId: change.deviceId,
                            syncVersion: 1
                        )
                    }
                }

                let mergedEvaluationId = NotebookColumnSyncMerge.optionalLong(
                    previous: existing?.evaluationId?.int64Value,
                    incoming: evaluationIdValue,
                    keyPresent: payloadObject.keys.contains("evaluationId")
                )
                let mergedRubricId = NotebookColumnSyncMerge.optionalLong(
                    previous: existing?.rubricId?.int64Value,
                    incoming: rubricId,
                    keyPresent: payloadObject.keys.contains("rubricId")
                )

                try await container.notebookRepository.saveColumn(
                    classId: classId,
                    column: NotebookColumnDefinition(
                        id: resolvedColumnId,
                        title: title,
                        type: type,
                        categoryKind: NotebookColumnSyncMerge.typeValue(
                            previous: existing?.categoryKind ?? .custom,
                            incoming: payloadObject.keys.contains("categoryKind")
                                ? notebookCategoryKind(payloadObject["categoryKind"] as? String)
                                : nil,
                            keyPresent: payloadObject.keys.contains("categoryKind")
                        ),
                        instrumentKind: NotebookColumnSyncMerge.typeValue(
                            previous: existing?.instrumentKind ?? .custom,
                            incoming: payloadObject.keys.contains("instrumentKind")
                                ? notebookInstrumentKind(payloadObject["instrumentKind"] as? String)
                                : nil,
                            keyPresent: payloadObject.keys.contains("instrumentKind")
                        ),
                        inputKind: NotebookColumnSyncMerge.typeValue(
                            previous: existing?.inputKind ?? .text,
                            incoming: payloadObject.keys.contains("inputKind")
                                ? notebookInputKind(payloadObject["inputKind"] as? String)
                                : nil,
                            keyPresent: payloadObject.keys.contains("inputKind")
                        ),
                        evaluationId: kotlinLong(mergedEvaluationId),
                        rubricId: kotlinLong(mergedRubricId),
                        formula: formula,
                        weight: NotebookColumnSyncMerge.weight(
                            previous: existing?.weight ?? 1.0,
                            incoming: doubleValue(payloadObject["weight"]),
                            keyPresent: payloadObject.keys.contains("weight")
                        ),
                        dateEpochMs: kotlinLong(
                            NotebookColumnSyncMerge.optionalLong(
                                previous: existing?.dateEpochMs?.int64Value,
                                incoming: int64Value(payloadObject["dateEpochMs"] ?? payloadObject["date_epoch_ms"]),
                                keyPresent: payloadObject.keys.contains("dateEpochMs") || payloadObject.keys.contains("date_epoch_ms")
                            )
                        ),
                        unitOrSituation: NotebookColumnSyncMerge.optionalText(
                            previous: existing?.unitOrSituation,
                            incoming: (payloadObject["unitOrSituation"] as? String) ?? (payloadObject["unit_name"] as? String),
                            keyPresent: payloadObject.keys.contains("unitOrSituation") || payloadObject.keys.contains("unit_name")
                        ),
                        competencyCriteriaIds: payloadObject.keys.contains("competencyCriteriaIds") || payloadObject.keys.contains("competency_criteria_ids_csv")
                            ? longList(payloadObject["competencyCriteriaIds"] ?? payloadObject["competency_criteria_ids_csv"])
                            : (existing?.competencyCriteriaIds ?? []),
                        scaleKind: NotebookColumnSyncMerge.typeValue(
                            previous: existing?.scaleKind ?? .custom,
                            incoming: payloadObject.keys.contains("scaleKind")
                                ? notebookScaleKind(payloadObject["scaleKind"] as? String)
                                : nil,
                            keyPresent: payloadObject.keys.contains("scaleKind")
                        ),
                        tabIds: finalTabIds,
                        sessions: existing?.sessions ?? [],
                        sharedAcrossTabs: sharedAcrossTabs,
                        colorHex: colorHex,
                        iconName: NotebookColumnSyncMerge.optionalText(
                            previous: existing?.iconName,
                            incoming: (payloadObject["iconName"] as? String) ?? (payloadObject["icon_name"] as? String),
                            keyPresent: payloadObject.keys.contains("iconName") || payloadObject.keys.contains("icon_name")
                        ),
                        order: NotebookColumnSyncMerge.order(
                            previous: existing?.order ?? -1,
                            incoming: payloadObject["order"] as? Int,
                            keyPresent: payloadObject.keys.contains("order")
                        ),
                        widthDp: NotebookColumnSyncMerge.weight(
                            previous: existing?.widthDp ?? 0.0,
                            incoming: doubleValue(payloadObject["widthDp"] ?? payloadObject["width_dp"]),
                            keyPresent: payloadObject.keys.contains("widthDp") || payloadObject.keys.contains("width_dp")
                        ),
                        categoryId: categoryId,
                        ordinalLevels: existing?.ordinalLevels ?? [],
                        availableIcons: existing?.availableIcons ?? [],
                        countsTowardAverage: NotebookColumnSyncMerge.flag(
                            previous: existing?.countsTowardAverage ?? true,
                            incoming: boolValue(payloadObject["countsTowardAverage"] ?? payloadObject["counts_toward_average"]),
                            keyPresent: payloadObject.keys.contains("countsTowardAverage") || payloadObject.keys.contains("counts_toward_average")
                        ),
                        isPinned: NotebookColumnSyncMerge.flag(
                            previous: existing?.isPinned ?? false,
                            incoming: boolValue(payloadObject["isPinned"] ?? payloadObject["is_pinned"]),
                            keyPresent: payloadObject.keys.contains("isPinned") || payloadObject.keys.contains("is_pinned")
                        ),
                        isHidden: NotebookColumnSyncMerge.flag(
                            previous: existing?.isHidden ?? false,
                            incoming: boolValue(payloadObject["isHidden"] ?? payloadObject["is_hidden"]),
                            keyPresent: payloadObject.keys.contains("isHidden") || payloadObject.keys.contains("is_hidden")
                        ),
                        visibility: NotebookColumnSyncMerge.typeValue(
                            previous: existing?.visibility ?? .visible,
                            incoming: payloadObject.keys.contains("visibility")
                                ? notebookColumnVisibility(payloadObject["visibility"] as? String)
                                : nil,
                            keyPresent: payloadObject.keys.contains("visibility")
                        ),
                        isLocked: NotebookColumnSyncMerge.flag(
                            previous: existing?.isLocked ?? false,
                            incoming: boolValue(payloadObject["isLocked"] ?? payloadObject["is_locked"]),
                            keyPresent: payloadObject.keys.contains("isLocked") || payloadObject.keys.contains("is_locked")
                        ),
                        isTemplate: NotebookColumnSyncMerge.flag(
                            previous: existing?.isTemplate ?? false,
                            incoming: boolValue(payloadObject["isTemplate"] ?? payloadObject["is_template"]),
                            keyPresent: payloadObject.keys.contains("isTemplate") || payloadObject.keys.contains("is_template")
                        ),
                        emptyCellPolicy: existing?.emptyCellPolicy ?? .excludeFromAverage,
                        trace: trace
                    )
                )

            case "notebook_cell":
                guard
                    let classId = int64Value(payloadObject["classId"]),
                    let studentId = int64Value(payloadObject["studentId"]),
                    let columnId = payloadObject["columnId"] as? String
                else { continue }

                let existing: PersistedNotebookCell?
                do {
                    existing = try await container.notebookCellsRepository.listClassCells(classId: classId)
                        .first { $0.studentId == studentId && $0.columnId == columnId }
                } catch {
                    continue
                }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: ["\(classId)-\(studentId)-\(columnId)"]
                ) else { continue }

                let textValue = NotebookCellSyncMerge.optionalText(
                    previous: existing?.textValue,
                    incoming: payloadObject["textValue"] as? String,
                    keyPresent: payloadObject.keys.contains("textValue")
                )
                let boolValue = NotebookCellSyncMerge.optionalBool(
                    previous: existing?.boolValue?.boolValue,
                    incoming: payloadObject["boolValue"] as? Bool,
                    keyPresent: payloadObject.keys.contains("boolValue")
                )
                let iconValue = NotebookCellSyncMerge.optionalText(
                    previous: existing?.iconValue,
                    incoming: payloadObject["iconValue"] as? String,
                    keyPresent: payloadObject.keys.contains("iconValue")
                )
                let ordinalValue = NotebookCellSyncMerge.optionalText(
                    previous: existing?.ordinalValue,
                    incoming: payloadObject["ordinalValue"] as? String,
                    keyPresent: payloadObject.keys.contains("ordinalValue")
                )
                let note = NotebookCellSyncMerge.optionalText(
                    previous: existing?.annotation?.note,
                    incoming: payloadObject["note"] as? String,
                    keyPresent: payloadObject.keys.contains("note")
                )
                let colorHex = NotebookCellSyncMerge.optionalText(
                    previous: existing?.annotation?.colorHex,
                    incoming: normalizeHexColor(payloadObject["colorHex"] as? String),
                    keyPresent: payloadObject.keys.contains("colorHex")
                )
                let attachmentUris = NotebookCellSyncMerge.attachmentUris(
                    previous: existing?.annotation?.attachmentUris ?? [],
                    incoming: payloadObject["attachmentUris"] as? [String],
                    keyPresent: payloadObject.keys.contains("attachmentUris")
                )

                try await container.notebookCellsRepository.saveCell(
                    classId: classId,
                    studentId: studentId,
                    columnId: columnId,
                    textValue: textValue,
                    boolValue: boolValue.map { KotlinBoolean(value: $0) },
                    iconValue: iconValue,
                    ordinalValue: ordinalValue,
                    note: note,
                    colorHex: colorHex,
                    attachmentUris: attachmentUris,
                    authorUserId: nil,
                    associatedGroupId: nil,
                    updatedAtEpochMs: change.updatedAtEpochMs,
                    deviceId: change.deviceId,
                    syncVersion: 1
                )

            case "notebook_instrument_template":
                guard
                    let id = payloadObject["id"] as? String,
                    let classId = int64Value(payloadObject["classId"]),
                    let columnId = payloadObject["columnId"] as? String,
                    let title = payloadObject["title"] as? String
                else { continue }

                let kindStr = (payloadObject["kind"] as? String) ?? "observation"
                let inputKindStr = (payloadObject["inputKind"] as? String) ?? "structuredObservation"
                let kind = notebookInstrumentTemplateKind(kindStr)
                let inputKind = notebookInputKind(inputKindStr)
                let evaluationId = int64Value(payloadObject["evaluationId"]).flatMap { $0 > 0 ? KotlinLong(value: $0) : nil }
                let source = payloadObject["source"] as? String
                let createdAtMs = int64Value(payloadObject["createdAtEpochMs"]) ?? change.updatedAtEpochMs
                let createdAt = Instant.companion.fromEpochMilliseconds(epochMilliseconds: createdAtMs)
                let updatedAt = Instant.companion.fromEpochMilliseconds(epochMilliseconds: change.updatedAtEpochMs)

                let template = NotebookInstrumentTemplate(
                    id: id,
                    classId: classId,
                    columnId: columnId,
                    evaluationId: evaluationId,
                    title: title,
                    kind: kind,
                    inputKind: inputKind,
                    source: source,
                    trace: AuditTrace(
                        authorUserId: nil,
                        createdAt: createdAt,
                        updatedAt: updatedAt,
                        associatedGroupId: KotlinLong(value: classId),
                        deviceId: change.deviceId,
                        syncVersion: 1
                    )
                )
                let existingDetail: NotebookInstrumentDetail?
                do {
                    existingDetail = try await container.notebookInstrumentsRepository.getTemplateForColumn(columnId: columnId)
                } catch {
                    continue
                }
                let existingTemplate = existingDetail?.template_
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existingTemplate?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existingTemplate?.trace.deviceId,
                    alternatePendingIds: [id]
                ) else { continue }
                let existingItems = existingDetail?.items ?? []
                try await container.notebookInstrumentsRepository.saveTemplate(template: template, items: existingItems)

            case "notebook_instrument_item":
                guard
                    let id = payloadObject["id"] as? String,
                    let templateId = payloadObject["templateId"] as? String,
                    let itemKey = payloadObject["itemKey"] as? String,
                    let title = payloadObject["title"] as? String
                else { continue }

                let updatedAt = Instant.companion.fromEpochMilliseconds(epochMilliseconds: change.updatedAtEpochMs)
                let targetColId = templateId.hasPrefix("template_") ? String(templateId.dropFirst(9)) : templateId
                let detail: NotebookInstrumentDetail
                do {
                    guard let loaded = try await container.notebookInstrumentsRepository.getTemplateForColumn(columnId: targetColId) else {
                        continue
                    }
                    detail = loaded
                } catch {
                    continue
                }
                let previous = detail.items.first { $0.id == id }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: previous?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: previous?.trace.deviceId,
                    alternatePendingIds: [id]
                ) else { continue }
                let itemType = payloadObject.keys.contains("itemType")
                    ? notebookInstrumentItemType((payloadObject["itemType"] as? String) ?? "scale14")
                    : (previous?.type ?? notebookInstrumentItemType("scale14"))
                let options = InstrumentItemMerge.options(
                    previous: previous?.options ?? [],
                    incoming: payloadObject.keys.contains("optionsCsv")
                        ? ((payloadObject["optionsCsv"] as? String) ?? "").split(separator: "|").map(String.init).filter { !$0.isEmpty }
                        : nil
                )
                let required = InstrumentItemMerge.flag(
                    previous: previous?.required ?? true,
                    incoming: payloadObject.keys.contains("required") ? boolValue(payloadObject["required"]) : nil
                )
                let sortOrder = InstrumentItemMerge.order(
                    previous: Int(previous?.order ?? 0),
                    incoming: payloadObject.keys.contains("sortOrder") ? int64Value(payloadObject["sortOrder"]).map(Int.init) : nil
                )
                let helpText = payloadObject.keys.contains("helpText")
                    ? payloadObject["helpText"] as? String
                    : previous?.helpText

                let item = NotebookInstrumentItem(
                    id: id,
                    templateId: templateId,
                    key: itemKey,
                    title: title,
                    type: itemType,
                    options: options,
                    required: required,
                    order: Int32(sortOrder),
                    helpText: helpText?.isEmpty == true ? nil : helpText,
                    trace: AuditTrace(
                        authorUserId: nil,
                        createdAt: updatedAt,
                        updatedAt: updatedAt,
                        associatedGroupId: nil,
                        deviceId: change.deviceId,
                        syncVersion: 1
                    )
                )
                var items = detail.items.filter { $0.id != id }
                items.append(item)
                items.sort { $0.order < $1.order }
                try await container.notebookInstrumentsRepository.saveTemplate(template: detail.template_, items: items)

            case "notebook_instrument_response":
                guard
                    let classId = int64Value(payloadObject["classId"]),
                    let studentId = int64Value(payloadObject["studentId"]),
                    let columnId = payloadObject["columnId"] as? String,
                    let itemId = payloadObject["itemId"] as? String
                else { continue }

                let loadedResponses: [NotebookInstrumentResponse]
                do {
                    loadedResponses = try await container.notebookInstrumentsRepository.listResponsesForCell(
                        classId: classId,
                        studentId: studentId,
                        columnId: columnId
                    )
                } catch {
                    continue
                }
                let previous = loadedResponses.first { $0.itemId == itemId }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: previous?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: previous?.trace.deviceId,
                    alternatePendingIds: ["\(classId)-\(studentId)-\(columnId)-\(itemId)"]
                ) else { continue }
                let textValue = payloadObject.keys.contains("valueText")
                    ? (payloadObject["valueText"] as? String ?? "")
                    : (previous?.textValue ?? "")
                let boolVal = payloadObject.keys.contains("valueBool")
                    ? boolValue(payloadObject["valueBool"])
                    : previous?.boolValue?.boolValue
                let numValue = payloadObject.keys.contains("valueNumber")
                    ? ((payloadObject["valueNumber"] as? String) ?? "")
                    : (previous?.numberValue?.doubleValue).map { String($0) } ?? ""

                guard let responses = InstrumentResponseMerge.replacing(
                    existing: loadedResponses,
                    removeWhere: { $0.itemId == itemId },
                    incoming: NotebookInstrumentResponse(
                    classId: classId,
                    studentId: studentId,
                    columnId: columnId,
                    itemId: itemId,
                    textValue: textValue,
                    boolValue: boolVal.map { KotlinBoolean(value: $0) },
                    numberValue: numValue.isEmpty ? nil : KotlinDouble(value: Double(numValue) ?? 0.0),
                    trace: AuditTrace(
                        authorUserId: nil,
                        createdAt: Instant.companion.fromEpochMilliseconds(epochMilliseconds: change.updatedAtEpochMs),
                        updatedAt: Instant.companion.fromEpochMilliseconds(epochMilliseconds: change.updatedAtEpochMs),
                        associatedGroupId: nil,
                        deviceId: change.deviceId,
                        syncVersion: 1
                    )
                )
                ) else { continue }
                _ = try await container.notebookInstrumentsRepository.saveResponses(
                    classId: classId,
                    studentId: studentId,
                    columnId: columnId,
                    responses: responses,
                    updatedAtEpochMs: change.updatedAtEpochMs,
                    deviceId: change.deviceId,
                    syncVersion: 1
                )

            case "teaching_unit":
                guard let name = payloadObject["name"] as? String else { continue }
                let incomingId = int64Value(payloadObject["id"]) ?? 0
                let existingUnits: [TeachingUnit]
                do {
                    existingUnits = try await container.plannerRepository.listAllTeachingUnits()
                } catch {
                    continue
                }
                let existing = existingUnits.first { $0.id == incomingId }
                let existingUnitRow = incomingId > 0
                    ? container.database.plannerQueries.selectAllTeachingUnits().executeAsList().first(where: { $0.id == incomingId })
                    : nil
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existingUnitRow?.updated_at_epoch_ms,
                    existingDeviceId: existingUnitRow?.device_id,
                    alternatePendingIds: incomingId > 0 ? ["\(incomingId)"] : []
                ) else { continue }
                let unit = TeachingUnit(
                    id: incomingId,
                    name: name,
                    description: TeachingUnitSyncMerge.text(
                        previous: existing?.description_ ?? "",
                        incoming: payloadObject["description"] as? String,
                        keyPresent: payloadObject.keys.contains("description")
                    ),
                    colorHex: payloadObject.keys.contains("colorHex")
                        ? (normalizeHexColor(payloadObject["colorHex"] as? String) ?? existing?.colorHex ?? "#4A90D9")
                        : (existing?.colorHex ?? "#4A90D9"),
                    groupId: payloadObject.keys.contains("groupId")
                        ? kotlinLong(int64Value(payloadObject["groupId"]))
                        : existing?.groupId,
                    schoolClassId: payloadObject.keys.contains("schoolClassId")
                        ? kotlinLong(int64Value(payloadObject["schoolClassId"]))
                        : existing?.schoolClassId,
                    startDate: payloadObject.keys.contains("startDate")
                        ? localDate(from: payloadObject["startDate"])
                        : existing?.startDate,
                    endDate: payloadObject.keys.contains("endDate")
                        ? localDate(from: payloadObject["endDate"])
                        : existing?.endDate
                )
                let savedUnitId = try await container.plannerRepository.upsertTeachingUnit(unit: unit)
                if savedUnitId.int64Value > 0 {
                    container.database.plannerQueries.upsertTeachingUnit(
                        id: savedUnitId,
                        group_id: unit.groupId,
                        school_class_id: unit.schoolClassId,
                        name: unit.name,
                        description: unit.description_,
                        color_hex: unit.colorHex,
                        start_date: unit.startDate?.description(),
                        end_date: unit.endDate?.description(),
                        updated_at_epoch_ms: change.updatedAtEpochMs,
                        device_id: change.deviceId,
                        sync_version: 1
                    )
                }

            case "learning_situation":
                let updatedAt = Instant.companion.fromEpochMilliseconds(epochMilliseconds: change.updatedAtEpochMs)
                let incomingId = int64Value(payloadObject["id"]) ?? 0
                let existing: LearningSituation?
                if incomingId > 0 {
                    do {
                        existing = try await container.learningSituationsRepository.getSituation(id: incomingId)
                    } catch {
                        continue
                    }
                } else {
                    existing = nil
                }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: incomingId > 0 ? ["\(incomingId)"] : []
                ) else { continue }
                func kept(_ key: String, previous: String) -> String {
                    TeachingUnitSyncMerge.text(
                        previous: previous,
                        incoming: payloadObject[key] as? String,
                        keyPresent: payloadObject.keys.contains(key)
                    )
                }
                let sessionCount = payloadObject.keys.contains("sessionCount")
                    ? Int32(int64Value(payloadObject["sessionCount"]) ?? Int64(existing?.sessionCount ?? 0))
                    : (existing?.sessionCount ?? 0)
                let isDraft = LearningSituationSyncMerge.staysDraft(
                    previousIsDraft: existing?.status == .draft,
                    incoming: payloadObject["status"] as? String,
                    keyPresent: payloadObject.keys.contains("status")
                )
                _ = try await container.learningSituationsRepository.saveSituation(
                    situation: LearningSituation(
                        id: incomingId,
                        title: kept("title", previous: existing?.title ?? "Situación"),
                        stageLabel: kept("stageLabel", previous: existing?.stageLabel ?? ""),
                        courseLabel: kept("courseLabel", previous: existing?.courseLabel ?? ""),
                        subjectLabel: kept("subjectLabel", previous: existing?.subjectLabel ?? ""),
                        termLabel: kept("termLabel", previous: existing?.termLabel ?? ""),
                        centerLabel: kept("centerLabel", previous: existing?.centerLabel ?? ""),
                        sessionCount: sessionCount,
                        challenge: kept("challenge", previous: existing?.challenge ?? ""),
                        finalProduct: kept("finalProduct", previous: existing?.finalProduct ?? ""),
                        payloadJson: kept("payloadJson", previous: existing?.payloadJson ?? "{}"),
                        status: isDraft ? .draft : .active,
                        trace: AuditTrace(
                            authorUserId: nil, createdAt: updatedAt, updatedAt: updatedAt,
                            associatedGroupId: nil, deviceId: change.deviceId, syncVersion: 1
                        )
                    )
                )

            case "learning_situation_version":
                guard let situationId = int64Value(payloadObject["learningSituationId"]),
                      let hash = payloadObject["sha256"] as? String else { continue }
                let existingVersions: [LearningSituationVersion]
                do {
                    existingVersions = try await container.learningSituationsRepository.listVersions(learningSituationId: situationId)
                } catch {
                    continue
                }
                let incomingVersionId = int64Value(payloadObject["id"]) ?? 0
                let existing = existingVersions.first { $0.id == incomingVersionId && incomingVersionId > 0 }
                    ?? existingVersions.first { $0.sha256 == hash }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: incomingVersionId > 0 ? ["\(incomingVersionId)"] : []
                ) else { continue }
                let downloadedPath = await downloadLearningSituationDocumentIfNeeded(sha256: hash)
                let updatedAt = Instant.companion.fromEpochMilliseconds(epochMilliseconds: change.updatedAtEpochMs)
                _ = try await container.learningSituationsRepository.saveVersion(
                    version: LearningSituationVersion(
                        id: SituationVersionSyncMerge.keptId(incoming: incomingVersionId, matched: existing?.id),
                        learningSituationId: situationId,
                        versionNumber: SituationVersionSyncMerge.number(
                            previous: existing?.versionNumber ?? 0,
                            incoming: int64Value(payloadObject["versionNumber"]).map(Int32.init),
                            keyPresent: payloadObject.keys.contains("versionNumber")
                        ),
                        originalFileName: TeachingUnitSyncMerge.text(
                            previous: existing?.originalFileName ?? "\(hash).docx",
                            incoming: payloadObject["originalFileName"] as? String,
                            keyPresent: payloadObject.keys.contains("originalFileName")
                        ),
                        sha256: hash,
                        localPath: (downloadedPath?.isEmpty == false) ? downloadedPath : existing?.localPath,
                        sizeBytes: payloadObject.keys.contains("sizeBytes")
                            ? (int64Value(payloadObject["sizeBytes"]) ?? existing?.sizeBytes ?? 0)
                            : (existing?.sizeBytes ?? 0),
                        payloadJson: TeachingUnitSyncMerge.text(
                            previous: existing?.payloadJson ?? "{}",
                            incoming: payloadObject["payloadJson"] as? String,
                            keyPresent: payloadObject.keys.contains("payloadJson")
                        ),
                        warningsJson: TeachingUnitSyncMerge.text(
                            previous: existing?.warningsJson ?? "[]",
                            incoming: payloadObject["warningsJson"] as? String,
                            keyPresent: payloadObject.keys.contains("warningsJson")
                        ),
                        trace: AuditTrace(
                            authorUserId: nil, createdAt: updatedAt, updatedAt: updatedAt,
                            associatedGroupId: nil, deviceId: change.deviceId, syncVersion: 1
                        )
                    )
                )

            case "learning_situation_sequence_version":
                guard let situationId = int64Value(payloadObject["learningSituationId"]),
                      let hash = payloadObject["sha256"] as? String else { continue }
                let existingVersions: [LearningSituationSessionSequenceVersion]
                do {
                    existingVersions = try await container.learningSituationsRepository.listSessionSequenceVersions(learningSituationId: situationId)
                } catch {
                    continue
                }
                let incomingVersionId = int64Value(payloadObject["id"]) ?? 0
                let existing = existingVersions.first { $0.id == incomingVersionId && incomingVersionId > 0 }
                    ?? existingVersions.first { $0.sha256 == hash }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: incomingVersionId > 0 ? ["\(incomingVersionId)"] : []
                ) else { continue }
                let downloadedPath = await downloadLearningSituationDocumentIfNeeded(sha256: hash)
                let updatedAt = Instant.companion.fromEpochMilliseconds(epochMilliseconds: change.updatedAtEpochMs)
                _ = try await container.learningSituationsRepository.saveSessionSequenceVersion(
                    version: LearningSituationSessionSequenceVersion(
                        id: SituationVersionSyncMerge.keptId(incoming: incomingVersionId, matched: existing?.id),
                        learningSituationId: situationId,
                        versionNumber: SituationVersionSyncMerge.number(
                            previous: existing?.versionNumber ?? 0,
                            incoming: int64Value(payloadObject["versionNumber"]).map(Int32.init),
                            keyPresent: payloadObject.keys.contains("versionNumber")
                        ),
                        originalFileName: TeachingUnitSyncMerge.text(
                            previous: existing?.originalFileName ?? "\(hash).docx",
                            incoming: payloadObject["originalFileName"] as? String,
                            keyPresent: payloadObject.keys.contains("originalFileName")
                        ),
                        sha256: hash,
                        localPath: (downloadedPath?.isEmpty == false) ? downloadedPath : existing?.localPath,
                        sizeBytes: payloadObject.keys.contains("sizeBytes")
                            ? (int64Value(payloadObject["sizeBytes"]) ?? existing?.sizeBytes ?? 0)
                            : (existing?.sizeBytes ?? 0),
                        payloadJson: TeachingUnitSyncMerge.text(
                            previous: existing?.payloadJson ?? "{}",
                            incoming: payloadObject["payloadJson"] as? String,
                            keyPresent: payloadObject.keys.contains("payloadJson")
                        ),
                        warningsJson: TeachingUnitSyncMerge.text(
                            previous: existing?.warningsJson ?? "[]",
                            incoming: payloadObject["warningsJson"] as? String,
                            keyPresent: payloadObject.keys.contains("warningsJson")
                        ),
                        trace: AuditTrace(
                            authorUserId: nil, createdAt: updatedAt, updatedAt: updatedAt,
                            associatedGroupId: nil, deviceId: change.deviceId, syncVersion: 1
                        )
                    )
                )

            case "learning_situation_session_plan":
                guard let situationId = int64Value(payloadObject["learningSituationId"]),
                      let sequenceVersionId = int64Value(payloadObject["sequenceVersionId"]),
                      let title = payloadObject["title"] as? String else { continue }
                let incomingId = int64Value(payloadObject["id"]) ?? 0
                let existing: LearningSituationSessionPlan?
                if incomingId > 0 {
                    do {
                        existing = try await container.learningSituationsRepository.getSessionPlan(id: incomingId)
                    } catch {
                        continue
                    }
                } else {
                    existing = nil
                }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: incomingId > 0 ? ["\(incomingId)"] : []
                ) else { continue }
                let updatedAt = Instant.companion.fromEpochMilliseconds(epochMilliseconds: change.updatedAtEpochMs)
                _ = try await container.learningSituationsRepository.saveSessionPlan(
                    plan: LearningSituationSessionPlan(
                        id: incomingId,
                        learningSituationId: situationId,
                        sequenceVersionId: sequenceVersionId,
                        sessionNumber: SituationVersionSyncMerge.number(
                            previous: existing?.sessionNumber ?? 0,
                            incoming: int64Value(payloadObject["sessionNumber"]).map(Int32.init),
                            keyPresent: payloadObject.keys.contains("sessionNumber")
                        ),
                        sourceLabel: TeachingUnitSyncMerge.text(
                            previous: existing?.sourceLabel ?? "",
                            incoming: payloadObject["sourceLabel"] as? String,
                            keyPresent: payloadObject.keys.contains("sourceLabel")
                        ),
                        title: title,
                        sessionType: TeachingUnitSyncMerge.text(
                            previous: existing?.sessionType ?? "",
                            incoming: payloadObject["sessionType"] as? String,
                            keyPresent: payloadObject.keys.contains("sessionType")
                        ),
                        effectiveMinutes: SituationVersionSyncMerge.number(
                            previous: existing?.effectiveMinutes ?? 0,
                            incoming: int64Value(payloadObject["effectiveMinutes"]).map(Int32.init),
                            keyPresent: payloadObject.keys.contains("effectiveMinutes")
                        ),
                        objective: TeachingUnitSyncMerge.text(
                            previous: existing?.objective ?? "",
                            incoming: payloadObject["objective"] as? String,
                            keyPresent: payloadObject.keys.contains("objective")
                        ),
                        criteriaJson: TeachingUnitSyncMerge.text(
                            previous: existing?.criteriaJson ?? "[]",
                            incoming: payloadObject["criteriaJson"] as? String,
                            keyPresent: payloadObject.keys.contains("criteriaJson")
                        ),
                        material: TeachingUnitSyncMerge.text(
                            previous: existing?.material ?? "",
                            incoming: payloadObject["material"] as? String,
                            keyPresent: payloadObject.keys.contains("material")
                        ),
                        developmentJson: TeachingUnitSyncMerge.text(
                            previous: existing?.developmentJson ?? "[]",
                            incoming: payloadObject["developmentJson"] as? String,
                            keyPresent: payloadObject.keys.contains("developmentJson")
                        ),
                        adaptationsJson: TeachingUnitSyncMerge.text(
                            previous: existing?.adaptationsJson ?? "[]",
                            incoming: payloadObject["adaptationsJson"] as? String,
                            keyPresent: payloadObject.keys.contains("adaptationsJson")
                        ),
                        trace: AuditTrace(
                            authorUserId: nil, createdAt: updatedAt, updatedAt: updatedAt,
                            associatedGroupId: nil, deviceId: change.deviceId, syncVersion: 1
                        )
                    )
                )

            case "learning_situation_tournament":
                guard let tournamentId = (payloadObject["id"] as? String) ?? (change.id.isEmpty ? nil : change.id),
                      let classId = int64Value(payloadObject["classId"]),
                      let name = payloadObject["name"] as? String,
                      let format = payloadObject["format"] as? String else { continue }
                // learningSituationId nulo = torneo solo de curso (válido).
                let situationId = int64Value(payloadObject["learningSituationId"])
                let existing: LearningSituationTournament?
                do {
                    existing = try await container.learningSituationsRepository.getTournament(id: tournamentId)
                } catch {
                    continue
                }
                // Última escritura gana: un cambio más antiguo que lo local no pisa el torneo.
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: [tournamentId]
                ) else { continue }
                let updatedAt = Instant.companion.fromEpochMilliseconds(epochMilliseconds: change.updatedAtEpochMs)
                try await container.learningSituationsRepository.saveTournamentFromSync(
                    tournament: LearningSituationTournament(
                        id: tournamentId,
                        learningSituationId: situationId.map { KotlinLong(value: $0) },
                        classId: classId,
                        tabId: payloadObject.keys.contains("tabId") ? (payloadObject["tabId"] as? String) : existing?.tabId,
                        name: name,
                        format: format,
                        status: TeachingUnitSyncMerge.text(
                            previous: existing?.status ?? "draft",
                            incoming: payloadObject["status"] as? String,
                            keyPresent: payloadObject.keys.contains("status")
                        ),
                        configJson: TeachingUnitSyncMerge.text(
                            previous: existing?.configJson ?? "{}",
                            incoming: payloadObject["configJson"] as? String,
                            keyPresent: payloadObject.keys.contains("configJson")
                        ),
                        teamSnapshotJson: TeachingUnitSyncMerge.text(
                            previous: existing?.teamSnapshotJson ?? "[]",
                            incoming: payloadObject["teamSnapshotJson"] as? String,
                            keyPresent: payloadObject.keys.contains("teamSnapshotJson")
                        ),
                        scheduleJson: TeachingUnitSyncMerge.text(
                            previous: existing?.scheduleJson ?? "[]",
                            incoming: payloadObject["scheduleJson"] as? String,
                            keyPresent: payloadObject.keys.contains("scheduleJson")
                        ),
                        resultsJson: TeachingUnitSyncMerge.text(
                            previous: existing?.resultsJson ?? "{}",
                            incoming: payloadObject["resultsJson"] as? String,
                            keyPresent: payloadObject.keys.contains("resultsJson")
                        ),
                        knockoutResultsJson: TeachingUnitSyncMerge.text(
                            previous: existing?.knockoutResultsJson ?? "{}",
                            incoming: payloadObject["knockoutResultsJson"] as? String,
                            keyPresent: payloadObject.keys.contains("knockoutResultsJson")
                        ),
                        trace: AuditTrace(
                            authorUserId: nil, createdAt: updatedAt, updatedAt: updatedAt,
                            associatedGroupId: nil, deviceId: change.deviceId, syncVersion: 1
                        )
                    )
                )

            case "learning_situation_class_link":
                guard let situationId = int64Value(payloadObject["learningSituationId"]),
                      let classId = int64Value(payloadObject["classId"]) else { continue }
                let current = try await container.learningSituationsRepository.listClassLinks(learningSituationId: situationId)
                let classIds = Set(current.map(\.classId) + [classId])
                try await container.learningSituationsRepository.replaceClassLinks(
                    learningSituationId: situationId,
                    classIds: Array(classIds).map { KotlinLong(value: $0) }
                )

            case "learning_situation_link":
                guard let situationId = int64Value(payloadObject["learningSituationId"]),
                      let resourceId = payloadObject["resourceId"] as? String else { continue }
                let existing: LearningSituationLinkedResource?
                do {
                    existing = try await container.learningSituationsRepository
                        .listLinkedResources(learningSituationId: situationId)
                        .first(where: { $0.resourceId == resourceId })
                } catch {
                    continue
                }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: existing.map { ["\($0.id)"] } ?? []
                ) else { continue }
                let kind: LearningSituationResourceKind
                if payloadObject.keys.contains("kind"), let kindName = payloadObject["kind"] as? String {
                    switch kindName {
                    case "TEACHING_UNIT": kind = .teachingUnit
                    case "PLANNING_SESSION": kind = .planningSession
                    case "EVALUATION": kind = .evaluation
                    case "RUBRIC": kind = .rubric
                    default: kind = .notebookColumn
                    }
                } else if let previous = existing?.kind {
                    kind = previous
                } else {
                    continue
                }
                let classId: KotlinLong?
                if payloadObject.keys.contains("classId") {
                    classId = int64Value(payloadObject["classId"]).map { KotlinLong(value: $0) }
                } else {
                    classId = existing?.classId
                }
                let updatedAt = Instant.companion.fromEpochMilliseconds(epochMilliseconds: change.updatedAtEpochMs)
                _ = try await container.learningSituationsRepository.saveLinkedResource(
                    resource: LearningSituationLinkedResource(
                        id: LearningSituationLinkSyncMerge.keptId(
                            incoming: int64Value(payloadObject["id"]) ?? 0,
                            matched: existing?.id
                        ),
                        learningSituationId: situationId,
                        kind: kind,
                        resourceId: resourceId,
                        classId: classId,
                        label: LearningSituationLinkSyncMerge.label(
                            previous: existing?.label ?? "",
                            incoming: payloadObject["label"] as? String,
                            keyPresent: payloadObject.keys.contains("label")
                        ),
                        trace: AuditTrace(
                            authorUserId: nil, createdAt: updatedAt, updatedAt: updatedAt,
                            associatedGroupId: nil, deviceId: change.deviceId, syncVersion: 1
                        )
                    )
                )

            case "planning_session":
                let sessionId = int64Value(payloadObject["id"]) ?? 0
                let existingSession: PlanningSession?
                if sessionId > 0 {
                    do {
                        existingSession = try await container.plannerRepository.getSession(id: sessionId)
                    } catch {
                        continue
                    }
                } else {
                    existingSession = nil
                }
                let existingSessionRow = sessionId > 0
                    ? container.database.plannerQueries.selectSessionById(id: sessionId).executeAsOneOrNull()
                    : nil
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existingSessionRow?.updated_at_epoch_ms,
                    existingDeviceId: existingSessionRow?.device_id,
                    alternatePendingIds: sessionId > 0 ? ["\(sessionId)"] : []
                ) else { continue }
                let teachingUnitId = payloadObject.keys.contains("teachingUnitId")
                    ? (int64Value(payloadObject["teachingUnitId"]) ?? existingSession?.teachingUnitId ?? 0)
                    : (existingSession?.teachingUnitId ?? 0)
                let dayOfWeek = PlanningSessionSyncMerge.placement(
                    previous: existingSession?.dayOfWeek ?? 1,
                    incoming: int64Value(payloadObject["dayOfWeek"]),
                    keyPresent: payloadObject.keys.contains("dayOfWeek")
                )
                let period = PlanningSessionSyncMerge.placement(
                    previous: existingSession?.period ?? 1,
                    incoming: int64Value(payloadObject["period"]),
                    keyPresent: payloadObject.keys.contains("period")
                )
                let weekNumber = PlanningSessionSyncMerge.placement(
                    previous: existingSession?.weekNumber ?? 1,
                    incoming: int64Value(payloadObject["weekNumber"]),
                    keyPresent: payloadObject.keys.contains("weekNumber")
                )
                let year = PlanningSessionSyncMerge.placement(
                    previous: existingSession?.year ?? 2026,
                    incoming: int64Value(payloadObject["year"]),
                    keyPresent: payloadObject.keys.contains("year")
                )
                let status: SessionStatus
                if payloadObject.keys.contains("status"), let statusRaw = payloadObject["status"] as? String {
                    switch statusRaw.uppercased() {
                    case "IN_PROGRESS":
                        status = .inProgress
                    case "COMPLETED":
                        status = .completed
                    case "CANCELLED":
                        status = .cancelled
                    default:
                        status = .planned
                    }
                } else {
                    status = existingSession?.status ?? .planned
                }
                func keptString(_ key: String, current: String) -> String {
                    guard payloadObject.keys.contains(key) else { return current }
                    return payloadObject[key] as? String ?? ""
                }
                func keptOptionalString(_ key: String, current: String?) -> String? {
                    guard payloadObject.keys.contains(key) else { return current }
                    return payloadObject[key] as? String
                }
                func keptOptionalLong(_ key: String, current: KotlinLong?) -> KotlinLong? {
                    guard payloadObject.keys.contains(key) else { return current }
                    guard let value = int64Value(payloadObject[key]), value > 0 else { return nil }
                    return KotlinLong(value: value)
                }
                let session = PlanningSession(
                    id: sessionId,
                    teachingUnitId: teachingUnitId,
                    teachingUnitName: payloadObject["teachingUnitName"] as? String ?? existingSession?.teachingUnitName ?? "Unidad",
                    teachingUnitColor: payloadObject["teachingUnitColor"] as? String ?? existingSession?.teachingUnitColor ?? "#4A90D9",
                    groupId: int64Value(payloadObject["groupId"]) ?? existingSession?.groupId ?? 0,
                    groupName: payloadObject["groupName"] as? String ?? existingSession?.groupName ?? "",
                    dayOfWeek: Int32(dayOfWeek),
                    period: Int32(period),
                    weekNumber: Int32(weekNumber),
                    year: Int32(year),
                    objectives: keptString("objectives", current: existingSession?.objectives ?? ""),
                    activities: keptString("activities", current: existingSession?.activities ?? ""),
                    evaluation: keptString("evaluation", current: existingSession?.evaluation ?? ""),
                    linkedAssessmentIdsCsv: keptString("linkedAssessmentIdsCsv", current: existingSession?.linkedAssessmentIdsCsv ?? ""),
                    teacherScheduleSlotId: keptOptionalLong("teacherScheduleSlotId", current: existingSession?.teacherScheduleSlotId),
                    startTime: keptOptionalString("startTime", current: existingSession?.startTime),
                    endTime: keptOptionalString("endTime", current: existingSession?.endTime),
                    learningSituationSessionPlanId: keptOptionalLong(
                        "learningSituationSessionPlanId",
                        current: existingSession?.learningSituationSessionPlanId
                    ),
                    status: status
                )
                do {
                    let savedSessionId = try await container.plannerRepository.upsertSession(session: session)
                    if let savedRow = container.database.plannerQueries.selectSessionById(id: savedSessionId.int64Value).executeAsOneOrNull() {
                        container.database.plannerQueries.updateSessionById(
                            date: savedRow.date,
                            group_id: savedRow.group_id,
                            period: savedRow.period,
                            unit_id: savedRow.unit_id,
                            objectives: savedRow.objectives,
                            activities: savedRow.activities,
                            evaluation: savedRow.evaluation,
                            linked_assessment_ids_csv: savedRow.linked_assessment_ids_csv,
                            teacher_schedule_slot_id: savedRow.teacher_schedule_slot_id,
                            start_time: savedRow.start_time,
                            end_time: savedRow.end_time,
                            learning_situation_session_plan_id: savedRow.learning_situation_session_plan_id,
                            status: savedRow.status,
                            updated_at_epoch_ms: change.updatedAtEpochMs,
                            device_id: change.deviceId,
                            sync_version: 1,
                            id: savedRow.id
                        )
                    }
                } catch {
                    print("LAN Sync: upsertSession failed for planning_session \(change.id): \(error)")
                    continue
                }

            case "teacher_schedule":
                let updatedAt = Instant.companion.fromEpochMilliseconds(epochMilliseconds: change.updatedAtEpochMs)
                let incomingId = int64Value(payloadObject["id"]) ?? 0
                let existing: TeacherSchedule?
                if incomingId > 0 {
                    do {
                        let primary = try await container.teacherScheduleRepository.getOrCreatePrimarySchedule()
                        existing = primary.id == incomingId ? primary : nil
                    } catch {
                        continue
                    }
                } else {
                    existing = nil
                }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: incomingId > 0 ? ["\(incomingId)"] : []
                ) else { continue }
                let schedule = TeacherSchedule(
                    id: incomingId,
                    ownerUserId: TeacherScheduleSyncMerge.longId(
                        previous: existing?.ownerUserId ?? 1,
                        incoming: int64Value(payloadObject["ownerUserId"]),
                        keyPresent: payloadObject.keys.contains("ownerUserId")
                    ),
                    academicYearId: TeacherScheduleSyncMerge.longId(
                        previous: existing?.academicYearId ?? 1,
                        incoming: int64Value(payloadObject["academicYearId"]),
                        keyPresent: payloadObject.keys.contains("academicYearId")
                    ),
                    name: TeacherScheduleSyncMerge.text(
                        previous: existing?.name ?? "Agenda docente",
                        incoming: payloadObject["name"] as? String,
                        keyPresent: payloadObject.keys.contains("name")
                    ),
                    startDateIso: TeacherScheduleSyncMerge.dates(
                        previous: existing?.startDateIso ?? "",
                        incoming: payloadObject["startDateIso"] as? String,
                        keyPresent: payloadObject.keys.contains("startDateIso")
                    ),
                    endDateIso: TeacherScheduleSyncMerge.dates(
                        previous: existing?.endDateIso ?? "",
                        incoming: payloadObject["endDateIso"] as? String,
                        keyPresent: payloadObject.keys.contains("endDateIso")
                    ),
                    activeWeekdaysCsv: TeacherScheduleSyncMerge.text(
                        previous: existing?.activeWeekdaysCsv ?? "1,2,3,4,5",
                        incoming: payloadObject["activeWeekdaysCsv"] as? String,
                        keyPresent: payloadObject.keys.contains("activeWeekdaysCsv")
                    ),
                    trace: AuditTrace(
                        authorUserId: payloadObject.keys.contains("authorUserId")
                            ? kotlinLong(int64Value(payloadObject["authorUserId"]))
                            : existing?.trace.authorUserId,
                        createdAt: Instant.companion.fromEpochMilliseconds(
                            epochMilliseconds: payloadObject.keys.contains("createdAtEpochMs")
                                ? (int64Value(payloadObject["createdAtEpochMs"]) ?? change.updatedAtEpochMs)
                                : (existing?.trace.createdAt.toEpochMilliseconds() ?? change.updatedAtEpochMs)
                        ),
                        updatedAt: updatedAt,
                        associatedGroupId: payloadObject.keys.contains("associatedGroupId")
                            ? kotlinLong(int64Value(payloadObject["associatedGroupId"]))
                            : existing?.trace.associatedGroupId,
                        deviceId: change.deviceId,
                        syncVersion: 1
                    )
                )
                do {
                    _ = try await container.teacherScheduleRepository.saveSchedule(schedule: schedule)
                } catch {
                    print("LAN Sync: saveSchedule failed for teacher_schedule \(change.id): \(error)")
                    continue
                }

            case "teacher_schedule_slot":
                guard let teacherScheduleId = int64Value(payloadObject["teacherScheduleId"]) else { continue }
                let incomingId = int64Value(payloadObject["id"]) ?? 0
                let existing: TeacherScheduleSlot?
                if incomingId > 0 {
                    do {
                        existing = try await container.teacherScheduleRepository.getScheduleSlot(slotId: incomingId)
                    } catch {
                        continue
                    }
                    if existing == nil {
                        let canCreateFromPayload =
                            payloadObject.keys.contains("schoolClassId")
                            && payloadObject.keys.contains("dayOfWeek")
                            && payloadObject.keys.contains("subjectLabel")
                            && payloadObject.keys.contains("startTime")
                            && payloadObject.keys.contains("endTime")
                        if !canCreateFromPayload { continue }
                    }
                } else {
                    existing = nil
                }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: nil,
                    existingDeviceId: nil,
                    alternatePendingIds: incomingId > 0 ? ["\(incomingId)"] : []
                ) else { continue }
                let startTime: String
                if payloadObject.keys.contains("startTime") {
                    guard let incomingStart = payloadObject["startTime"] as? String else { continue }
                    startTime = incomingStart
                } else if let previousStart = existing?.startTime {
                    startTime = previousStart
                } else {
                    continue
                }
                let endTime: String
                if payloadObject.keys.contains("endTime") {
                    guard let incomingEnd = payloadObject["endTime"] as? String else { continue }
                    endTime = incomingEnd
                } else if let previousEnd = existing?.endTime {
                    endTime = previousEnd
                } else {
                    continue
                }
                let schoolClassId = TeacherScheduleSlotSyncMerge.longId(
                    previous: existing?.schoolClassId ?? 0,
                    incoming: int64Value(payloadObject["schoolClassId"]),
                    keyPresent: payloadObject.keys.contains("schoolClassId")
                )
                guard schoolClassId > 0 else { continue }
                _ = try await container.teacherScheduleRepository.saveScheduleSlot(
                    slot: TeacherScheduleSlot(
                        id: incomingId,
                        teacherScheduleId: teacherScheduleId,
                        schoolClassId: schoolClassId,
                        subjectLabel: TeacherScheduleSlotSyncMerge.text(
                            previous: existing?.subjectLabel ?? "",
                            incoming: payloadObject["subjectLabel"] as? String,
                            keyPresent: payloadObject.keys.contains("subjectLabel")
                        ),
                        unitLabel: TeacherScheduleSlotSyncMerge.optionalText(
                            previous: existing?.unitLabel,
                            incoming: payloadObject["unitLabel"] as? String,
                            keyPresent: payloadObject.keys.contains("unitLabel")
                        ),
                        dayOfWeek: TeacherScheduleSlotSyncMerge.dayOfWeek(
                            previous: existing?.dayOfWeek ?? 1,
                            incoming: int64Value(payloadObject["dayOfWeek"]),
                            keyPresent: payloadObject.keys.contains("dayOfWeek")
                        ),
                        startTime: startTime,
                        endTime: endTime,
                        weeklyTemplateId: kotlinLong(
                            TeacherScheduleSlotSyncMerge.optionalLongId(
                                previous: existing?.weeklyTemplateId?.int64Value,
                                incoming: int64Value(payloadObject["weeklyTemplateId"]),
                                keyPresent: payloadObject.keys.contains("weeklyTemplateId")
                            )
                        )
                    )
                )

            case "planner_evaluation_period":
                guard
                    let teacherScheduleId = int64Value(payloadObject["teacherScheduleId"])
                else { continue }
                let incomingId = int64Value(payloadObject["id"]) ?? 0
                let existing: PlannerEvaluationPeriod?
                if incomingId > 0 {
                    do {
                        existing = try await container.teacherScheduleRepository
                            .listEvaluationPeriods(scheduleId: teacherScheduleId)
                            .first(where: { $0.id == incomingId })
                    } catch {
                        continue
                    }
                } else {
                    existing = nil
                }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: nil,
                    existingDeviceId: nil,
                    alternatePendingIds: incomingId > 0 ? ["\(incomingId)"] : []
                ) else { continue }
                _ = try await container.teacherScheduleRepository.saveEvaluationPeriod(
                    period: PlannerEvaluationPeriod(
                        id: incomingId,
                        teacherScheduleId: teacherScheduleId,
                        name: PlannerEvaluationPeriodSyncMerge.text(
                            previous: existing?.name ?? "",
                            incoming: payloadObject["name"] as? String,
                            keyPresent: payloadObject.keys.contains("name")
                        ),
                        startDateIso: PlannerEvaluationPeriodSyncMerge.dates(
                            previous: existing?.startDateIso ?? "",
                            incoming: payloadObject["startDateIso"] as? String,
                            keyPresent: payloadObject.keys.contains("startDateIso")
                        ),
                        endDateIso: PlannerEvaluationPeriodSyncMerge.dates(
                            previous: existing?.endDateIso ?? "",
                            incoming: payloadObject["endDateIso"] as? String,
                            keyPresent: payloadObject.keys.contains("endDateIso")
                        ),
                        sortOrder: PlannerEvaluationPeriodSyncMerge.sortOrder(
                            previous: existing?.sortOrder ?? 0,
                            incoming: int64Value(payloadObject["sortOrder"]),
                            keyPresent: payloadObject.keys.contains("sortOrder")
                        )
                    )
                )

            case "rubric_bundle":
                guard let rubricName = payloadObject["name"] as? String else { continue }
                let rubricId = int64Value(payloadObject["rubricId"]).flatMap { $0 > 0 ? $0 : nil }
                let descriptionKeyPresent = payloadObject.keys.contains("description")
                let classIdKeyPresent = payloadObject.keys.contains("classId")
                let teachingUnitIdKeyPresent = payloadObject.keys.contains("teachingUnitId")
                let criteria = payloadObject["criteria"] as? [[String: Any]] ?? []
                let criteriaNeedPrevious = criteria.contains { criterion in
                    !criterion.keys.contains("weight")
                        || !criterion.keys.contains("description")
                        || !criterion.keys.contains("order")
                        || {
                            let levels = criterion["levels"] as? [[String: Any]] ?? []
                            return levels.contains { level in
                                !level.keys.contains("points")
                                    || !level.keys.contains("description")
                                    || !level.keys.contains("order")
                            }
                        }()
                }
                let existingDetail: RubricDetail?
                if let rubricId {
                    do {
                        existingDetail = try await container.rubricsRepository.getRubricDetail(rubricId: rubricId)
                    } catch {
                        continue
                    }
                } else {
                    existingDetail = nil
                }
                // Una rúbrica nueva no tiene nada que conservar: sin descripción, clase o
                // unidad se guarda igual (un Mac antiguo no manda clase ni unidad). Solo se
                // descarta si faltan peso, orden o puntos, que no se pueden inventar.
                if RubricBundleSyncMerge.shouldSkipBundle(
                    existingFound: existingDetail != nil,
                    criteriaNeedPrevious: criteriaNeedPrevious
                ) {
                    continue
                }
                let existing = existingDetail?.rubric
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: rubricId.map { ["\($0)"] } ?? []
                ) else { continue }
                let description = RubricBundleSyncMerge.optionalText(
                    previous: existing?.description_,
                    incoming: payloadObject["description"] as? String,
                    keyPresent: descriptionKeyPresent
                )
                let classId = RubricBundleSyncMerge.optionalLong(
                    previous: existing?.classId?.int64Value,
                    incoming: int64Value(payloadObject["classId"]).flatMap { $0 > 0 ? $0 : nil },
                    keyPresent: classIdKeyPresent
                )
                let teachingUnitId = RubricBundleSyncMerge.optionalLong(
                    previous: existing?.teachingUnitId?.int64Value,
                    incoming: int64Value(payloadObject["teachingUnitId"]).flatMap { $0 > 0 ? $0 : nil },
                    keyPresent: teachingUnitIdKeyPresent
                )
                let savedRubricId = try await container.rubricsRepository.saveRubric(
                    id: kotlinLong(rubricId),
                    name: rubricName,
                    description: description,
                    classId: classId.map { KotlinLong(value: $0) },
                    teachingUnitId: teachingUnitId.map { KotlinLong(value: $0) },
                    createdAtEpochMs: change.updatedAtEpochMs,
                    updatedAtEpochMs: change.updatedAtEpochMs,
                    deviceId: change.deviceId,
                    syncVersion: 1
                )
                for criterion in criteria {
                    // Paquetes antiguos llegan sin id de criterio: se reutiliza el criterio
                    // existente con mismo texto y orden en vez de insertar un duplicado.
                    let criterionId = int64Value(criterion["id"]).flatMap { $0 > 0 ? $0 : nil }
                        ?? existingDetail?.criteria.first { existing in
                            existing.criterion.description_ == (criterion["description"] as? String)
                                && Int64(existing.criterion.order) == int64Value(criterion["order"])
                        }?.criterion.id
                    let existingCriterion = existingDetail?.criteria
                        .first { $0.criterion.id == criterionId }?
                        .criterion
                    let criterionDescriptionKeyPresent = criterion.keys.contains("description")
                    let weightKeyPresent = criterion.keys.contains("weight")
                    let orderKeyPresent = criterion.keys.contains("order")
                    if !criterionDescriptionKeyPresent, existingCriterion == nil {
                        continue
                    }
                    let criterionDescription = RubricBundleSyncMerge.text(
                        previous: existingCriterion?.description_ ?? "",
                        incoming: criterion["description"] as? String,
                        keyPresent: criterionDescriptionKeyPresent
                    )
                    let incomingOrder: Int? = {
                        if let value = criterion["order"] as? Int { return value }
                        if let value = criterion["order"] as? Int32 { return Int(value) }
                        return nil
                    }()
                    let savedCriterionId = try await container.rubricsRepository.saveCriterion(
                        id: kotlinLong(criterionId),
                        rubricId: savedRubricId.int64Value,
                        description: criterionDescription,
                        weight: RubricBundleSyncMerge.weight(
                            previous: existingCriterion?.weight ?? 1.0,
                            incoming: doubleValue(criterion["weight"]),
                            keyPresent: weightKeyPresent
                        ),
                        order: RubricBundleSyncMerge.order(
                            previous: existingCriterion.map { Int32($0.order) } ?? 0,
                            incoming: incomingOrder,
                            keyPresent: orderKeyPresent
                        ),
                        updatedAtEpochMs: change.updatedAtEpochMs,
                        deviceId: change.deviceId,
                        syncVersion: 1
                    )
                    // Un equipo sin rúbricas visuales no manda las claves: se conserva lo que hay.
                    if criterion.keys.contains("visualKey") || criterion.keys.contains("timingConfig") {
                        try await container.rubricsRepository.saveCriterionPresentation(
                            criterionId: savedCriterionId.int64Value,
                            visualKey: criterion.keys.contains("visualKey") ? criterion["visualKey"] as? String : existingCriterion?.visualKey,
                            timingConfig: criterion.keys.contains("timingConfig") ? criterion["timingConfig"] as? String : existingCriterion?.timingConfig
                        )
                    }
                    let levels = criterion["levels"] as? [[String: Any]] ?? []
                    let existingLevels = existingDetail?.criteria
                        .first { $0.criterion.id == criterionId }?
                        .levels ?? []
                    for level in levels {
                        guard let levelName = level["name"] as? String else { continue }
                        let levelId = int64Value(level["id"]).flatMap { $0 > 0 ? $0 : nil }
                            ?? existingLevels.first { Int64($0.order) == int64Value(level["order"]) }?.id
                        let existingLevel = existingLevels.first { $0.id == levelId }
                        let pointsKeyPresent = level.keys.contains("points")
                        let levelDescriptionKeyPresent = level.keys.contains("description")
                        let levelOrderKeyPresent = level.keys.contains("order")
                        if (!pointsKeyPresent || !levelDescriptionKeyPresent || !levelOrderKeyPresent),
                           existingLevel == nil {
                            continue
                        }
                        let incomingPoints: Int? = {
                            if let value = level["points"] as? Int { return value }
                            if let value = level["points"] as? Int32 { return Int(value) }
                            return nil
                        }()
                        let incomingLevelOrder: Int? = {
                            if let value = level["order"] as? Int { return value }
                            if let value = level["order"] as? Int32 { return Int(value) }
                            return nil
                        }()
                        _ = try await container.rubricsRepository.saveLevel(
                            id: kotlinLong(levelId),
                            criterionId: savedCriterionId.int64Value,
                            name: levelName,
                            points: RubricBundleSyncMerge.points(
                                previous: existingLevel.map { Int32($0.points) } ?? 0,
                                incoming: incomingPoints,
                                keyPresent: pointsKeyPresent
                            ),
                            description: RubricBundleSyncMerge.optionalText(
                                previous: existingLevel?.description_,
                                incoming: level["description"] as? String,
                                keyPresent: levelDescriptionKeyPresent
                            ),
                            order: RubricBundleSyncMerge.order(
                                previous: existingLevel.map { Int32($0.order) } ?? 0,
                                incoming: incomingLevelOrder,
                                keyPresent: levelOrderKeyPresent
                            ),
                            updatedAtEpochMs: change.updatedAtEpochMs,
                            deviceId: change.deviceId,
                            syncVersion: 1
                        )
                    }
                }

            case "attendance":
                guard
                    let studentId = int64Value(payloadObject["studentId"]),
                    let classId = int64Value(payloadObject["classId"]),
                    let dateEpochMs = int64Value(payloadObject["dateEpochMs"]),
                    let status = payloadObject["status"] as? String
                else { continue }
                let sessionIdValue = int64Value(payloadObject["sessionId"]).flatMap { $0 > 0 ? $0 : nil }
                let existing: Attendance_?
                do {
                    let records = try await container.attendanceRepository.listAttendanceByDate(
                        classId: classId,
                        dateEpochMs: dateEpochMs
                    )
                    existing = records.first { record in
                        record.studentId == studentId && record.sessionId?.int64Value == sessionIdValue
                    } ?? records.first { record in
                        record.studentId == studentId
                    }
                } catch {
                    continue
                }
                let attendanceNaturalKey = sessionIdValue.map {
                    "\(classId)-\(studentId)-\(dateEpochMs)-\($0)"
                } ?? "\(classId)-\(studentId)-\(dateEpochMs)"
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: [
                        attendanceNaturalKey,
                        "\(classId)-\(studentId)-\(dateEpochMs)",
                        existing.map { "\($0.id)" } ?? ""
                    ].filter { !$0.isEmpty }
                ) else { continue }
                let note = AttendanceSyncMerge.text(
                    previous: existing?.note ?? "",
                    incoming: payloadObject["note"] as? String,
                    keyPresent: payloadObject.keys.contains("note")
                )
                let hasIncident = AttendanceSyncMerge.flag(
                    previous: existing?.hasIncident ?? false,
                    incoming: payloadObject["hasIncident"] as? Bool,
                    keyPresent: payloadObject.keys.contains("hasIncident")
                )
                let followUpRequired = AttendanceSyncMerge.flag(
                    previous: existing?.followUpRequired ?? false,
                    incoming: payloadObject["followUpRequired"] as? Bool,
                    keyPresent: payloadObject.keys.contains("followUpRequired")
                )
                _ = try await container.attendanceRepository.saveAttendance(
                    id: kotlinLong(int64Value(payloadObject["id"]).flatMap { $0 > 0 ? $0 : nil }),
                    studentId: studentId,
                    classId: classId,
                    dateEpochMs: dateEpochMs,
                    status: status,
                    note: note,
                    hasIncident: hasIncident,
                    followUpRequired: followUpRequired,
                    sessionId: kotlinLong(sessionIdValue),
                    updatedAtEpochMs: change.updatedAtEpochMs,
                    deviceId: change.deviceId,
                    syncVersion: 1
                )

            case "incident":
                guard
                    let classId = int64Value(payloadObject["classId"]),
                    let title = payloadObject["title"] as? String,
                    let dateEpochMs = int64Value(payloadObject["dateEpochMs"])
                else { continue }
                let incomingId = int64Value(payloadObject["id"]).flatMap { $0 > 0 ? $0 : nil }
                let existing: Incident?
                do {
                    if let incomingId {
                        existing = try await container.incidentsRepository.listIncidents(classId: classId)
                            .first { $0.id == incomingId }
                    } else {
                        existing = nil
                    }
                } catch {
                    continue
                }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: incomingId.map { ["\($0)"] } ?? []
                ) else { continue }
                let detail = IncidentSyncMerge.optionalText(
                    previous: existing?.detail,
                    incoming: payloadObject["detail"] as? String,
                    keyPresent: payloadObject.keys.contains("detail")
                )
                let severity = IncidentSyncMerge.severity(
                    previous: existing?.severity,
                    incoming: payloadObject["severity"] as? String,
                    keyPresent: payloadObject.keys.contains("severity")
                )
                _ = try await container.incidentsRepository.saveIncident(
                    id: kotlinLong(incomingId),
                    classId: classId,
                    studentId: kotlinLong(int64Value(payloadObject["studentId"]).flatMap { $0 > 0 ? $0 : nil }),
                    title: title,
                    detail: detail,
                    severity: severity,
                    dateEpochMs: dateEpochMs,
                    authorUserId: nil,
                    updatedAtEpochMs: change.updatedAtEpochMs,
                    deviceId: change.deviceId,
                    syncVersion: 1
                )

            case "calendar_event":
                guard
                    let title = payloadObject["title"] as? String,
                    let startEpochMs = int64Value(payloadObject["startEpochMs"]),
                    let endEpochMs = int64Value(payloadObject["endEpochMs"])
                else { continue }
                let incomingId = int64Value(payloadObject["id"]).flatMap { $0 > 0 ? $0 : nil }
                let existing: CalendarEvent?
                do {
                    if let incomingId {
                        existing = try await container.calendarRepository.listEvents(classId: nil)
                            .first { $0.id == incomingId }
                    } else {
                        existing = nil
                    }
                } catch {
                    continue
                }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: incomingId.map { ["\($0)"] } ?? []
                ) else { continue }
                let description = CalendarEventSyncMerge.optionalText(
                    previous: existing?.description_,
                    incoming: payloadObject["description"] as? String,
                    keyPresent: payloadObject.keys.contains("description")
                )
                let classId = CalendarEventSyncMerge.optionalClassId(
                    previous: existing?.classId?.int64Value,
                    incoming: int64Value(payloadObject["classId"]),
                    keyPresent: payloadObject.keys.contains("classId")
                )
                _ = try await container.calendarRepository.saveEvent(
                    id: kotlinLong(incomingId),
                    classId: kotlinLong(classId),
                    title: title,
                    description: description,
                    startEpochMs: startEpochMs,
                    endEpochMs: endEpochMs,
                    externalProvider: payloadObject["externalProvider"] as? String,
                    externalId: payloadObject["externalId"] as? String,
                    authorUserId: nil,
                    updatedAtEpochMs: change.updatedAtEpochMs,
                    deviceId: change.deviceId,
                    syncVersion: 1
                )

            case "rubric_assessment":
                guard
                    let studentId = int64Value(payloadObject["studentId"]),
                    let evaluationId = int64Value(payloadObject["evaluationId"]),
                    let criterionId = int64Value(payloadObject["criterionId"]),
                    let levelId = int64Value(payloadObject["levelId"])
                else { continue }
                let existingAssessment = try? await container.rubricsRepository.listRubricAssessments(
                    studentId: studentId,
                    evaluationId: evaluationId
                ).first { $0.criterionId == criterionId }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existingAssessment?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existingAssessment?.trace.deviceId,
                    alternatePendingIds: ["\(studentId)-\(evaluationId)-\(criterionId)"]
                ) else { continue }
                let resolvedScore = try await container.rubricsRepository.saveRubricAssessment(
                    studentId: studentId,
                    evaluationId: evaluationId,
                    criterionId: criterionId,
                    levelId: levelId,
                    updatedAtEpochMs: change.updatedAtEpochMs,
                    deviceId: change.deviceId,
                    syncVersion: 1
                )
                // Tiempo del cronómetro: solo si el cambio entrante ganó (la fila quedó con su fecha).
                if payloadObject.keys.contains("measuredValue") {
                    let stored = try await container.rubricsRepository.listRubricAssessments(
                        studentId: studentId,
                        evaluationId: evaluationId
                    ).first { $0.criterionId == criterionId }
                    if stored?.trace.updatedAt.toEpochMilliseconds() == change.updatedAtEpochMs {
                        try await container.rubricsRepository.saveRubricAssessmentMeasurement(
                            studentId: studentId,
                            evaluationId: evaluationId,
                            criterionId: criterionId,
                            measuredValue: doubleValue(payloadObject["measuredValue"]).map { KotlinDouble(value: $0) }
                        )
                    }
                }
                if let evaluation = try await container.evaluationsRepository.getEvaluation(evaluationId: evaluationId),
                   let classId = int64Value(evaluation.classId),
                   classId > 0 {
                    let columnId = try await container.notebookRepository.getColumnIdForEvaluation(evaluationId: evaluationId) ?? "eval_\(evaluationId)"
                    let allAssessments = try await container.rubricsRepository.listRubricAssessments(
                        studentId: studentId,
                        evaluationId: evaluationId
                    )
                    let selections = allAssessments
                        .map { "\($0.criterionId):\($0.levelId)" }
                        .sorted()
                        .joined(separator: ",")
                    try await container.notebookRepository.upsertGrade(
                        classId: classId,
                        studentId: studentId,
                        columnId: columnId,
                        evaluationId: kotlinLong(evaluationId),
                        numericValue: resolvedScore?.doubleValue ?? 0.0,
                        rubricSelections: selections.isEmpty ? nil : selections,
                        evidence: nil,
                        createdAtEpochMs: change.updatedAtEpochMs,
                        updatedAtEpochMs: change.updatedAtEpochMs,
                        deviceId: change.deviceId,
                        syncVersion: 1
                    )
                }

            case "session_journal":
                guard let planningSessionId = SessionJournalSyncCodec.shared.planningSessionId(payload: change.payload)?.int64Value,
                      planningSessionId > 0 else { continue }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: nil,
                    existingDeviceId: nil,
                    alternatePendingIds: ["\(planningSessionId)"]
                ) else { continue }
                let existingJournal = try await container.sessionJournalRepository.getJournalForSession(
                    planningSessionId: planningSessionId
                )
                // Sin existing, un payload parcial vaciaría textos/puntuaciones del diario.
                guard let toSave = SessionJournalSyncCodec.shared.forLocalUpsert(
                    payload: change.payload,
                    localJournalId: existingJournal?.journal.id ?? 0,
                    existing: existingJournal
                ) else { continue }
                _ = try await container.sessionJournalRepository.saveJournalAggregate(aggregate: toSave)

            default:
                continue
            }
            // Si llegamos aquí, el upsert se aplicó (o quedó fuera antes de tiempo por
            // un guard interno). Retirar el tombstone es seguro/idempotente en ambos
            // casos: ya no bloquea futuros upserts legítimos de esta misma entidad.
            // Solo se escribe si había tombstone (antes: un DELETE por cada cambio).
            if tombstoneDeletedAt.removeValue(forKey: "\(change.entity)|\(change.id)") != nil {
                try? await container.syncTombstoneRepository.clearTombstone(entity: change.entity, entityId: change.id)
            }
            } catch {
                // No abortar el pull completo por un único cambio defectuoso
                // (p.ej. entidad fuera de orden o payload parcial).
                failedCount += 1
                continue
            }
        }
        // Lesiones con fecha: la marca «lesionado hoy» se recalcula aquí, al final del
        // lote y sin esperar al refresco en segundo plano (que se cancela si llega otro
        // sync): los registros `student` aplicados arriba traen su propia marca.
        if changes.contains(where: {
            $0.entity == SchoolRecordsSync.companion.STUDENT_INJURIES || $0.entity == "student"
        }) {
            _ = try? await container.studentInjuries.reconcileFlags()
        }
        if !webFormBundleChanges.isEmpty {
            let ack = try await ModuleRecordsSync(container: container, localDeviceId: localDeviceId)
                .applyAll(changes: webFormBundleChanges.map(\.kotlinSyncChange))
            failedCount += Int(ack.failed)
            #if os(iOS)
            ModuleRecordsOutbound.recordRemoteWebFormTimestamps(webFormBundleChanges)
            #endif
        }
        guard SyncLanApplyCloseCopy.isSuccessfulClose(failedCount: failedCount) else {
            let message = SyncLanApplyCloseCopy.failureStatusMessage(
                failedCount: failedCount,
                total: applyTotal
            )
            publishSyncState {
                $0.syncStatusMessage = message
            }
            throw NSError(
                domain: "Sync",
                code: -42,
                userInfo: [NSLocalizedDescriptionKey: message]
            )
        }
    }

    private func applyDeletedChange(change: LanSyncChange, payloadObject: [String: Any]) async throws -> Bool {
        switch change.entity {
        case "academic_year":
            let yearId = int64Value(payloadObject["id"]) ?? Int64(change.id) ?? 0
            if yearId > 0 {
                let existing = try? await container.academicYearsRepository.listAcademicYears().first { $0.id == yearId }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: ["\(yearId)"]
                ) else { return false }
                try? await container.academicYearsRepository.deleteArchivedAcademicYear(academicYearId: yearId)
                return true
            }
            return false
        case "student_deleted", "student":
            let studentId = int64Value(payloadObject["id"]) ?? Int64(change.id) ?? 0
            if studentId > 0 {
                let existing = try? await container.studentsRepository.getStudent(studentId: studentId)
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: ["\(studentId)"]
                ) else { return false }
                try await container.studentsRepository.deleteStudent(studentId: studentId)
                return true
            }
            return false
        case "evaluation":
            let evaluationId = int64Value(payloadObject["id"]) ?? Int64(change.id) ?? 0
            if evaluationId > 0 {
                let existing = try? await container.evaluationsRepository.getEvaluation(evaluationId: evaluationId)
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: ["\(evaluationId)"]
                ) else { return false }
                try await container.evaluationsRepository.deleteEvaluation(evaluationId: evaluationId)
                return true
            }
            return false
        case "weekly_slot":
            let slotId = int64Value(payloadObject["id"]) ?? Int64(change.id) ?? 0
            if slotId > 0 {
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: nil,
                    existingDeviceId: nil,
                    alternatePendingIds: ["\(slotId)"]
                ) else { return false }
                try await container.weeklyTemplateRepository.delete(slotId: slotId)
                return true
            }
            return false
        case "notebook_tab":
            let tabId = (payloadObject["id"] as? String) ?? change.id
            if !tabId.isEmpty {
                let classId = int64Value(payloadObject["classId"]) ?? notebookViewModel.currentClassId?.int64Value ?? 0
                let existing = classId > 0
                    ? (try? await container.notebookConfigRepository.listTabs(classId: classId).first { $0.id == tabId })
                    : nil
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: [tabId]
                ) else { return false }
                try await container.notebookRepository.deleteTab(tabId: tabId)
                return true
            }
            return false
        case "learning_situation_tournament":
            let tournamentId = (payloadObject["id"] as? String) ?? change.id
            if !tournamentId.isEmpty {
                let existing = try? await container.learningSituationsRepository.getTournament(id: tournamentId)
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: [tournamentId]
                ) else { return false }
                try await container.learningSituationsRepository.deleteTournament(id: tournamentId)
                return true
            }
            return false
        case "notebook_group":
            let groupId = int64Value(payloadObject["id"]) ?? Int64(change.id.replacingOccurrences(of: "group-", with: "")) ?? 0
            if groupId > 0 {
                let classId = int64Value(payloadObject["classId"]) ?? notebookViewModel.currentClassId?.int64Value ?? 0
                let existing = classId > 0
                    ? (try? await container.notebookConfigRepository.listWorkGroups(classId: classId, tabId: nil).first { $0.id == groupId })
                    : nil
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: ["\(groupId)", "group-\(groupId)"]
                ) else { return false }
                try await container.notebookRepository.deleteWorkGroup(groupId: groupId)
                return true
            }
            return false
        case "notebook_group_member":
            // Formato "classId|tabId|groupId|studentId" o tombstone "group-member-classId-tabId-groupId-studentId".
            let rawId = change.id.hasPrefix("group-member-")
                ? String(change.id.dropFirst("group-member-".count))
                : change.id
            let idParts: [String] = rawId.contains("|")
                ? rawId.split(separator: "|").map(String.init)
                : rawId.split(separator: "-").map(String.init)
            guard
                let classId = int64Value(payloadObject["classId"]) ?? int64Value(payloadObject["class_id"]) ?? idParts[safe: 0].flatMap(Int64.init),
                let tabId = (payloadObject["tabId"] as? String) ?? (payloadObject["tab_id"] as? String) ?? idParts[safe: 1],
                let studentId = int64Value(payloadObject["studentId"]) ?? int64Value(payloadObject["student_id"]) ?? idParts[safe: 3].flatMap(Int64.init)
            else { return false }
            let existing = try? await container.notebookConfigRepository
                .listWorkGroupMembers(classId: classId, tabId: tabId)
                .first { $0.studentId == studentId }
            guard shouldApplyIncomingLanChange(
                change,
                existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                existingDeviceId: existing?.trace.deviceId,
                alternatePendingIds: [change.id]
            ) else { return false }
            try await container.notebookConfigRepository.clearStudentsFromWorkGroup(
                classId: classId,
                tabId: tabId,
                studentIds: [KotlinLong(value: studentId)]
            )
            return true
        case "notebook_column":
            let columnId = (payloadObject["id"] as? String) ?? change.id
            if !columnId.isEmpty {
                let classId = int64Value(payloadObject["classId"]) ?? notebookViewModel.currentClassId?.int64Value ?? 0
                let existing = classId > 0
                    ? (try? await container.notebookConfigRepository.listColumns(classId: classId).first { $0.id == columnId })
                    : nil
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: [columnId]
                ) else { return false }
                try await container.notebookRepository.deleteColumn(columnId: columnId)
                return true
            }
            return false
        case "notebook_instrument_template":
            let templateId = (payloadObject["id"] as? String) ?? change.id
            let columnId = templateId.hasPrefix("template_") ? String(templateId.dropFirst(9)) : templateId
            if let detail = try? await container.notebookInstrumentsRepository.getTemplateForColumn(columnId: columnId) {
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: detail.template_.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: detail.template_.trace.deviceId,
                    alternatePendingIds: [templateId]
                ) else { return false }
                try await container.notebookInstrumentsRepository.saveTemplate(template: detail.template_, items: [])
                return true
            }
            return false
        case "notebook_instrument_response":
            if let classId = int64Value(payloadObject["classId"]),
               let studentId = int64Value(payloadObject["studentId"]),
               let columnId = payloadObject["columnId"] as? String,
               let itemId = payloadObject["itemId"] as? String {
                let loadedResponses: [NotebookInstrumentResponse]
                do {
                    loadedResponses = try await container.notebookInstrumentsRepository.listResponsesForCell(
                        classId: classId,
                        studentId: studentId,
                        columnId: columnId
                    )
                } catch {
                    return false
                }
                let previous = loadedResponses.first { $0.itemId == itemId }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: previous?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: previous?.trace.deviceId,
                    alternatePendingIds: ["\(classId)-\(studentId)-\(columnId)-\(itemId)"]
                ) else { return false }
                guard let responses = InstrumentResponseMerge.removing(
                    existing: loadedResponses,
                    removeWhere: { $0.itemId == itemId }
                ) else { return false }
                _ = try await container.notebookInstrumentsRepository.saveResponses(
                    classId: classId,
                    studentId: studentId,
                    columnId: columnId,
                    responses: responses,
                    updatedAtEpochMs: change.updatedAtEpochMs,
                    deviceId: change.deviceId,
                    syncVersion: 1
                )
                return true
            }
            return false
        case "notebook_column_category":
            let categoryId = (payloadObject["id"] as? String) ?? change.id
            let classId = int64Value(payloadObject["classId"]) ?? notebookViewModel.currentClassId?.int64Value ?? 0
            if classId > 0 && !categoryId.isEmpty {
                let existing = try? await container.notebookConfigRepository
                    .listColumnCategories(classId: classId, tabId: nil)
                    .first { $0.id == categoryId }
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: [categoryId]
                ) else { return false }
                let preserveColumns = (payloadObject["preserveColumns"] as? Bool) ?? true
                try await container.notebookRepository.deleteColumnCategory(classId: classId, categoryId: categoryId, preserveColumns: preserveColumns)
                return true
            }
            return false
        case "rubric_bundle":
            let rubricId = int64Value(payloadObject["rubricId"]) ?? Int64(change.id) ?? 0
            if rubricId > 0 {
                let existing = try? await container.rubricsRepository.getRubricDetail(rubricId: rubricId)?.rubric
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existing?.trace.updatedAt.toEpochMilliseconds(),
                    existingDeviceId: existing?.trace.deviceId,
                    alternatePendingIds: ["\(rubricId)"]
                ) else { return false }
                try await container.rubricsRepository.deleteRubric(rubricId: rubricId)
                return true
            }
            return false
        case "planning_session":
            let sessionId = int64Value(payloadObject["id"]) ?? Int64(change.id) ?? 0
            if sessionId > 0 {
                let existingRow = container.database.plannerQueries.selectSessionById(id: sessionId).executeAsOneOrNull()
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existingRow?.updated_at_epoch_ms,
                    existingDeviceId: existingRow?.device_id,
                    alternatePendingIds: ["\(sessionId)"]
                ) else { return false }
                try await container.plannerRepository.deleteSession(sessionId: sessionId)
                return true
            }
            return false
        case "session_journal":
            let planningSessionId = int64Value(payloadObject["planningSessionId"]) ?? Int64(change.id) ?? 0
            if planningSessionId > 0 {
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: nil,
                    existingDeviceId: nil,
                    alternatePendingIds: ["\(planningSessionId)"]
                ) else { return false }
                try await container.sessionJournalRepository.deleteJournalForSession(planningSessionId: planningSessionId)
                return true
            }
            return false
        case "teaching_unit":
            let unitId = int64Value(payloadObject["id"]) ?? Int64(change.id) ?? 0
            if unitId > 0 {
                let existingRow = container.database.plannerQueries.selectAllTeachingUnits().executeAsList().first(where: { $0.id == unitId })
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: existingRow?.updated_at_epoch_ms,
                    existingDeviceId: existingRow?.device_id,
                    alternatePendingIds: ["\(unitId)"]
                ) else { return false }
                _ = try await container.plannerRepository.deleteTeachingUnit(unitId: unitId)
                return true
            }
            return false
        case "teacher_schedule_slot":
            let slotId = int64Value(payloadObject["id"]) ?? Int64(change.id) ?? 0
            if slotId > 0 {
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: nil,
                    existingDeviceId: nil,
                    alternatePendingIds: ["\(slotId)"]
                ) else { return false }
                try await container.teacherScheduleRepository.deleteScheduleSlot(slotId: slotId)
                return true
            }
            return false
        case "planner_evaluation_period":
            let periodId = int64Value(payloadObject["id"]) ?? Int64(change.id) ?? 0
            if periodId > 0 {
                guard shouldApplyIncomingLanChange(
                    change,
                    existingUpdatedAtEpochMs: nil,
                    existingDeviceId: nil,
                    alternatePendingIds: ["\(periodId)"]
                ) else { return false }
                try await container.teacherScheduleRepository.deleteEvaluationPeriod(periodId: periodId)
                return true
            }
            return false
        default:
            return false
        }
    }

    private func orderedPulledChanges(_ changes: [LanSyncChange]) -> [LanSyncChange] {
        changes.sorted { lhs, rhs in
            let lhsPriority = syncApplyPriority(for: lhs.entity)
            let rhsPriority = syncApplyPriority(for: rhs.entity)
            if lhsPriority != rhsPriority {
                return lhsPriority < rhsPriority
            }
            if lhs.updatedAtEpochMs != rhs.updatedAtEpochMs {
                return lhs.updatedAtEpochMs < rhs.updatedAtEpochMs
            }
            return lhs.id < rhs.id
        }
    }

    private func resolveNotebookColumnTabIds(
        rawTabIds: [String],
        incomingTitles: [String],
        existingTabs: [NotebookTab]
    ) -> [String] {
        guard !existingTabs.isEmpty else { return [] }

        let tabsById = Dictionary(
            existingTabs.map { ($0.id.lowercased(), $0.id) },
            uniquingKeysWith: { first, _ in first }
        )
        var tabsByTitle: [String: String] = [:]
        for tab in existingTabs {
            let key = tab.title.lowercased()
            if tabsByTitle[key] == nil {
                tabsByTitle[key] = tab.id
            }
        }
        let candidateCount = max(rawTabIds.count, incomingTitles.count)
        var resolvedTabIds: [String] = []

        for index in 0..<candidateCount {
            if index < rawTabIds.count,
               let exactId = tabsById[rawTabIds[index].lowercased()] {
                appendResolvedTabId(exactId, into: &resolvedTabIds)
                continue
            }

            guard index < incomingTitles.count else { continue }
            if let matchingTabId = tabsByTitle[incomingTitles[index].lowercased()] {
                appendResolvedTabId(matchingTabId, into: &resolvedTabIds)
            }
        }

        return resolvedTabIds
    }

    private func appendResolvedTabId(_ tabId: String, into resolvedTabIds: inout [String]) {
        guard !resolvedTabIds.contains(tabId) else { return }
        resolvedTabIds.append(tabId)
    }

    private func parseDelimitedStringList(_ value: Any?) -> [String] {
        if let csv = value as? String {
            return csv
                .split(separator: ",")
                .map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        } else if let arr = value as? [String] {
            return arr
        } else {
            return []
        }
    }

    private func syncApplyPriority(for entity: String) -> Int {
        switch entity {
        case "academic_year":
            return 0
        case "class", "student", "rubric_bundle", "teaching_unit", "calendar_event", "teacher_schedule", "learning_situation":
            return 1
        case "evaluation", "weekly_slot", "teacher_schedule_slot", "planner_evaluation_period", "notebook_tab", "notebook_column", "notebook_column_category", "notebook_group", "notebook_group_member", "learning_situation_version", "learning_situation_class_link", "learning_situation_link", "notebook_instrument_template":
            return 2
        case "class_roster", "attendance", "incident", "notebook_instrument_item":
            return 3
        case "grade", "notebook_cell", "rubric_assessment", "planning_session", "notebook_instrument_response":
            return 4
        case "session_journal":
            return 5
        case "student_deleted":
            return 5
        default:
            return 5
        }
    }
}

fileprivate extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
