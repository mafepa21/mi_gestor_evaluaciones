import Foundation
import SwiftUI
import MiGestorKit
import Combine

extension KmpBridge {
    @MainActor
    func launchFirstBulkRubricEvaluationForClass(classId: Int64) async -> Bool {
        do {
            let columns = try await container.notebookConfigRepository.listColumns(classId: classId)
            guard let column = columns.first(where: { $0.rubricId != nil && $0.evaluationId != nil }),
                  let rubricId = column.rubricId?.int64Value,
                  let evaluationId = column.evaluationId?.int64Value else {
                status = "No hay una rúbrica vinculada al cuaderno de esta clase."
                return false
            }
            startBulkRubricEvaluation(
                classId: classId,
                evaluationId: evaluationId,
                rubricId: rubricId,
                columnId: column.id,
                tabId: column.tabIds.first
            )
            return true
        } catch {
            status = "No se pudo abrir la rúbrica rápida: \(error.localizedDescription)"
            return false
        }
    }


    func refreshRubrics() async throws {
        let rubrics = try await container.rubricsRepository.listRubrics()
        self.rubrics = rubrics
    }

    func refreshRubricClassLinks() async throws {
        if classes.isEmpty {
            try await refreshClasses()
        }

        let currentClasses = self.classes
        let evaluationsRepository = container.evaluationsRepository
        // Una consulta por grupo, lanzadas a la vez.
        let evaluationsByClass = try await withThrowingTaskGroup(of: (Int64, [Evaluation]).self) { group in
            for schoolClass in currentClasses {
                group.addTask { @MainActor in
                    (schoolClass.id, try await evaluationsRepository.listClassEvaluations(classId: schoolClass.id))
                }
            }
            var result: [(Int64, [Evaluation])] = []
            for try await entry in group { result.append(entry) }
            return result
        }
        var links: [Int64: Set<Int64>] = [:]
        for (classId, evaluations) in evaluationsByClass {
            for evaluation in evaluations {
                if let rubricId = evaluation.rubricId?.int64Value {
                    var classSet = links[rubricId] ?? Set<Int64>()
                    classSet.insert(classId)
                    links[rubricId] = classSet
                }
            }
        }
        self.rubricClassLinks = links
    }

    private func refreshRubricBuilderTeachingUnits(for classId: Int64?) async throws {
        rubricBuilderTeachingUnits = try await plannerTeachingUnits(for: classId)
    }


    func loadRubricUsage(rubricId: Int64) async throws -> RubricUsageSnapshot {
        if classes.isEmpty {
            try await refreshClasses()
        }

        var usages: [RubricUsageSnapshot.EvaluationUsage] = []
        for schoolClass in classes {
            let evaluations = try await container.evaluationsRepository.listClassEvaluations(classId: schoolClass.id)
            let matching = evaluations.filter { $0.rubricId?.int64Value == rubricId }
            usages.append(contentsOf: matching.map { evaluation in
                RubricUsageSnapshot.EvaluationUsage(
                    classId: schoolClass.id,
                    className: schoolClass.name,
                    evaluationId: evaluation.id,
                    evaluationName: evaluation.name,
                    evaluationType: evaluation.type,
                    weight: evaluation.weight
                )
            })
        }

        let classNames = Array(Set(usages.map(\.className))).sorted()
        return RubricUsageSnapshot(
            rubricId: rubricId,
            classCount: classNames.count,
            evaluationCount: usages.count,
            linkedClassNames: classNames,
            evaluationUsages: usages.sorted { lhs, rhs in
                if lhs.className == rhs.className {
                    return lhs.evaluationName.localizedCaseInsensitiveCompare(rhs.evaluationName) == .orderedAscending
                }
                return lhs.className.localizedCaseInsensitiveCompare(rhs.className) == .orderedAscending
            }
        )
    }


    @MainActor
    func startRubricEvaluationCoordinator(
        columnId: String,
        rubricId: Int64,
        classId: Int64,
        evaluationId: Int64,
        studentIds: [Int64],
        currentStudentId: Int64
    ) {
        rubricEvaluationCoordinator.start(
            columnId: columnId,
            rubricId: rubricId,
            classId: classId,
            evaluationId: evaluationId,
            studentIds: studentIds,
            currentStudentId: currentStudentId
        )
        isNotebookRubricAutoAdvanceActive = true
    }

    @MainActor
    func openRubricEvaluationFromNotebook(studentId: Int64, columnId: String, rubricId: Int64, evaluationId: Int64) {
        closeBulkRubricEvaluation()
        isNotebookRubricAutoAdvanceActive = true
        rubricEvaluationViewModel.loadForNotebookCell(studentId: studentId, columnId: columnId, rubricId: rubricId, evaluationId: evaluationId)
    }


    @MainActor
    func advanceRubricEvaluationToNextStudent(visibleStudentIds: [Int64]? = nil) -> RubricEvaluationAdvanceResult {
        guard let context = rubricEvaluationCoordinator.context else {
            closeRubricEvaluation()
            return .closed
        }

        if context.classId > 0 {
            scheduleNotebookSnapshotSync(forClassId: context.classId)
        }

        if let nextStudentId = rubricEvaluationCoordinator.advance(visibleStudentIds: visibleStudentIds),
           let nextContext = rubricEvaluationCoordinator.context {
            rubricEvaluationState = RubricEvaluationUiState.companion.default()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                guard let self else { return }
                self.openRubricEvaluationFromNotebook(
                    studentId: nextStudentId,
                    columnId: nextContext.columnId,
                    rubricId: nextContext.rubricId,
                    evaluationId: nextContext.evaluationId
                )
            }
            return .openedNext(
                studentId: nextStudentId,
                remainingCount: rubricEvaluationCoordinator.lastSummary?.remainingCount ?? 0
            )
        }

        let summary = rubricEvaluationCoordinator.lastSummary ?? RubricEvaluationAdvanceSummary(
            evaluatedCount: context.studentIds.count,
            remainingCount: 0
        )
        closeRubricEvaluation()
        refreshCurrentNotebook()
        return .completed(summary)
    }

    func openAgendaNavigationTarget(_ target: AgendaNavigationTarget) {
        guard let studentId = target.studentId?.int64Value,
              let classId = target.classId?.int64Value,
              let evaluationId = target.evaluationId?.int64Value,
              let rubricId = target.rubricId?.int64Value,
              let columnId = target.columnId?.nilIfEmpty else {
            status = "La agenda no pudo resolver la rúbrica seleccionada."
            return
        }

        if showingBulkRubricEvaluation {
            closeBulkRubricEvaluation()
        }
        closeRubricEvaluation()
        if notebookViewModel.currentClassId?.int64Value != classId {
            selectClass(id: classId)
        }
        rubricEvaluationViewModel.loadForNotebookCell(
            studentId: studentId,
            columnId: columnId,
            rubricId: rubricId,
            evaluationId: evaluationId
        )
    }

    func saveRubricEvaluation(
        manual: Bool = true,
        emitNotebookRefresh: Bool = true,
        onSuccess: @escaping () -> Void = {}
    ) {
        // Durante avance automático basta con RubricEvaluationBus para reflejar la nota
        // en memoria; la recarga completa del cuaderno se hace una sola vez al terminar.
        let effectiveEmitRefresh = emitNotebookRefresh && !isNotebookRubricAutoAdvanceActive
        rubricEvaluationViewModel.save(manual: manual, emitNotebookRefresh: effectiveEmitRefresh) { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                if emitNotebookRefresh {
                    self.lastNotebookAggregateSignature = nil
                    if let classId = self.notebookViewModel.currentClassId?.int64Value {
                        self.scheduleNotebookSnapshotSync(forClassId: classId)
                    }
                }
                onSuccess()
            }
        }
    }

    /// Compañeros del grupo de trabajo del alumno, para «Aplicar al equipo» del cronómetro.
    /// Se busca primero en la pestaña activa del Cuaderno y luego en las de la columna; si el
    /// alumno está en un solo grupo, vale ese. Sin grupo (o sin compañeros) devuelve nil.
    func rubricTeam(for studentId: Int64, columnId: String?) -> RubricTeam? {
        guard studentId > 0, let data = notebookState as? NotebookUiStateData else { return nil }
        let sheet = data.sheet
        let memberships = sheet.workGroupMembers.filter { $0.studentId == studentId }
        guard !memberships.isEmpty else { return nil }
        let columnTabs = columnId.flatMap { id in sheet.columns.first { $0.id == id } }?.tabIds ?? []
        let preferredTabs = ([selectedNotebookTabId].compactMap { $0 }) + columnTabs
        let membership = preferredTabs.lazy.compactMap { tab in memberships.first { $0.tabId == tab } }.first
            ?? (memberships.count == 1 ? memberships[0] : nil)
        guard let membership else { return nil }
        let names = Dictionary(sheet.rows.map { ($0.student.id, $0.student.fullName) }, uniquingKeysWith: { first, _ in first })
        let teammates = sheet.workGroupMembers
            .filter { $0.groupId == membership.groupId && $0.tabId == membership.tabId && $0.studentId != studentId }
            .compactMap { member in names[member.studentId].map { RubricTeammate(id: member.studentId, name: $0) } }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard !teammates.isEmpty else { return nil }
        let groupName = sheet.workGroups.first { $0.id == membership.groupId }?.name ?? "Equipo"
        return RubricTeam(name: groupName, teammates: teammates)
    }

    /// Tiempos ya guardados de esos alumnos en el criterio (para avisar de que se sustituyen).
    func rubricMeasuredTimes(studentIds: [Int64], evaluationId: Int64, criterionId: Int64) async -> [Int64: Double] {
        guard !studentIds.isEmpty, evaluationId > 0 else { return [:] }
        let assessments = (try? await container.rubricsRepository.listRubricAssessmentsForStudents(
            studentIds: studentIds.map { KotlinLong(value: $0) },
            evaluationId: evaluationId
        )) ?? []
        var result: [Int64: Double] = [:]
        for assessment in assessments where assessment.criterionId == criterionId {
            if let value = assessment.measuredValue?.doubleValue { result[assessment.studentId] = value }
        }
        return result
    }

    /// Actualiza los cortes de tiempo de un criterio desde la propia evaluación,
    /// los sincroniza por Sync LAN y recarga la rúbrica conservando las selecciones
    /// sin guardar (recalculando el nivel del criterio si ya tiene tiempo medido).
    @MainActor
    func updateRubricCriterionTimingLive(
        rubricId: Int64,
        criterionId: Int64,
        visualKey: String?,
        timingConfig: String
    ) async -> Bool {
        do {
            try await container.rubricsRepository.saveCriterionPresentation(
                criterionId: criterionId,
                visualKey: visualKey,
                timingConfig: timingConfig
            )
            if let detail = try await container.rubricsRepository.getRubricDetail(rubricId: rubricId) {
                let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
                let syncedCriteria: [[String: Any]] = detail.criteria.map { item in
                    let syncedLevels: [[String: Any]] = item.levels.map { level in
                        [
                            "id": level.id,
                            "name": level.name,
                            "points": Int(level.points),
                            "description": level.description_ ?? "",
                            "order": Int(level.order)
                        ]
                    }
                    return [
                        "id": item.criterion.id,
                        "description": item.criterion.description_,
                        "weight": item.criterion.weight,
                        "order": Int(item.criterion.order),
                        "levels": syncedLevels,
                        "visualKey": item.criterion.visualKey ?? NSNull(),
                        "timingConfig": item.criterion.timingConfig ?? NSNull()
                    ]
                }
                enqueueLocalChange(
                    entity: "rubric_bundle",
                    id: "\(rubricId)",
                    updatedAtEpochMs: nowMs,
                    payload: [
                        "rubricId": rubricId,
                        "editingRubricId": rubricId,
                        "name": detail.rubric.name,
                        "description": detail.rubric.description_ ?? NSNull(),
                        "classId": detail.rubric.classId ?? NSNull(),
                        "teachingUnitId": detail.rubric.teachingUnitId ?? NSNull(),
                        "criteria": syncedCriteria
                    ]
                )
                await recalculateTimedRubricGrades(
                    detail: detail,
                    criterionId: criterionId,
                    timingConfig: timingConfig
                )
            }
            try? await refreshRubrics()

            let current = rubricEvaluationState
            let savedLevels = RubricEvaluationView.levelsById(current.selectedLevels)
            var savedMeasured: [Int64: Double] = [:]
            for (rawKey, rawValue) in (current.measuredValues as NSDictionary) {
                if let key = rawKey as? NSNumber, let value = rawValue as? NSNumber {
                    savedMeasured[key.int64Value] = value.doubleValue
                }
            }
            let savedNotes = current.notes

            if let columnId = current.columnId, !columnId.isEmpty {
                rubricEvaluationViewModel.loadForNotebookCell(
                    studentId: current.studentId,
                    columnId: columnId,
                    rubricId: rubricId,
                    evaluationId: current.evaluationId
                )
            } else {
                rubricEvaluationViewModel.loadEvaluation(
                    studentId: current.studentId,
                    evaluationId: current.evaluationId,
                    rubricId: rubricId
                )
            }

            // Esperamos de forma acotada a que el ViewModel publique el nuevo timingConfig.
            for _ in 0..<80 {
                let state = rubricEvaluationState
                let updated = state.rubricDetail?.criteria.first { $0.criterion.id == criterionId }?.criterion.timingConfig
                if !state.isLoading, updated == timingConfig { break }
                try? await Task.sleep(nanoseconds: 25_000_000)
            }

            if savedNotes != rubricEvaluationState.notes {
                rubricEvaluationViewModel.updateNotes(notes: savedNotes)
            }
            for (cid, levelId) in savedLevels where cid != criterionId {
                rubricEvaluationViewModel.selectLevel(criterionId: cid, levelId: levelId)
            }
            for (cid, seconds) in savedMeasured {
                _ = rubricEvaluationViewModel.recordMeasurement(criterionId: cid, seconds: seconds)
            }
            if savedMeasured[criterionId] == nil, let levelId = savedLevels[criterionId] {
                rubricEvaluationViewModel.selectLevel(criterionId: criterionId, levelId: levelId)
            }
            return true
        } catch {
            return false
        }
    }

    /// Recalcula el nivel y la nota en el cuaderno de todos los alumnos ya cronometrados
    /// en `criterionId` (conservando siempre su `measured_value` y la evidencia escrita).
    @MainActor
    private func recalculateTimedRubricGrades(
        detail: RubricDetail,
        criterionId: Int64,
        timingConfig: String
    ) async {
        guard let timing = RubricTiming.companion.parse(raw: timingConfig),
              let criterionItem = detail.criteria.first(where: { $0.criterion.id == criterionId }),
              let usage = try? await loadRubricUsage(rubricId: detail.rubric.id) else {
            return
        }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        var updatedAny = false

        for evalUsage in usage.evaluationUsages {
            guard let students = try? await container.notebookRepository.listStudentsInClass(classId: evalUsage.classId),
                  !students.isEmpty else {
                continue
            }
            let studentIds = students.map { KotlinLong(value: $0.id) }
            guard let assessments = try? await container.rubricsRepository.listRubricAssessmentsForStudents(
                studentIds: studentIds,
                evaluationId: evalUsage.evaluationId
            ) else {
                continue
            }
            let columnId = (try? await container.notebookRepository.getColumnIdForEvaluation(evaluationId: evalUsage.evaluationId))
                ?? "eval_\(evalUsage.evaluationId)"
            let byStudent = Dictionary(grouping: assessments, by: \.studentId)

            for (studentId, rows) in byStudent {
                guard let timedRow = rows.first(where: { $0.criterionId == criterionId }),
                      let measured = timedRow.measuredValue?.doubleValue else {
                    continue
                }
                let grade = try? await container.notebookRepository.getGradeForColumn(studentId: studentId, columnId: columnId)
                var selections: [Int64: Int64] = [:]
                if let raw = grade?.rubricSelections, !raw.isEmpty {
                    for pair in raw.split(separator: ",") {
                        let parts = pair.split(separator: ":")
                        if parts.count == 2, let cId = Int64(parts[0]), let lId = Int64(parts[1]) {
                            selections[cId] = lId
                        }
                    }
                } else {
                    for row in rows {
                        selections[row.criterionId] = row.levelId
                    }
                }

                let newLevelId = timing.levelFor(value: measured, levels: criterionItem.levels)?.id ?? timedRow.levelId
                selections[criterionId] = newLevelId

                var measuredMap: [KotlinLong: KotlinDouble] = [:]
                for row in rows {
                    if let val = row.measuredValue {
                        measuredMap[KotlinLong(value: row.criterionId)] = val
                    }
                }
                let selectionMap = Dictionary(uniqueKeysWithValues: selections.map { (KotlinLong(value: $0.key), KotlinLong(value: $0.value)) })
                let newScore = (detail.calculateScore(selectedLevelIds: selectionMap, measuredValues: measuredMap) * 100.0).rounded() / 100.0
                let selectionsString = selections.map { "\($0.key):\($0.value)" }.joined(separator: ",")

                _ = try? await container.rubricsRepository.saveRubricAssessment(
                    studentId: studentId,
                    evaluationId: evalUsage.evaluationId,
                    criterionId: criterionId,
                    levelId: newLevelId,
                    updatedAtEpochMs: nowMs,
                    deviceId: localDeviceId,
                    syncVersion: 1
                )
                try? await container.rubricsRepository.saveRubricAssessmentMeasurement(
                    studentId: studentId,
                    evaluationId: evalUsage.evaluationId,
                    criterionId: criterionId,
                    measuredValue: KotlinDouble(value: measured)
                )
                try? await container.notebookRepository.upsertGrade(
                    classId: evalUsage.classId,
                    studentId: studentId,
                    columnId: columnId,
                    evaluationId: KotlinLong(value: evalUsage.evaluationId),
                    numericValue: newScore,
                    rubricSelections: selectionsString,
                    evidence: nil,
                    createdAtEpochMs: nowMs,
                    updatedAtEpochMs: nowMs,
                    deviceId: localDeviceId,
                    syncVersion: 1
                )
                updatedAny = true
            }
        }

        if updatedAny {
            NotebookRefreshBus.shared.emitRefresh()
        }
    }

    /// Pone el tiempo (y su nivel) a esos alumnos y lo guarda ya. Devuelve los que fallaron.
    func applyRubricMeasurementToTeam(criterionId: Int64, seconds: Double, studentIds: [Int64]) async -> [Int64] {
        let failed: [Int64] = await withCheckedContinuation { continuation in
            rubricEvaluationViewModel.applyMeasurementToStudents(
                criterionId: criterionId,
                seconds: seconds,
                studentIds: studentIds.map { KotlinLong(value: $0) }
            ) { failed in
                continuation.resume(returning: failed.map { $0.int64Value })
            }
        }
        await MainActor.run {
            lastNotebookAggregateSignature = nil
            refreshCurrentNotebook()
            if let classId = notebookViewModel.currentClassId?.int64Value {
                scheduleNotebookSnapshotSync(forClassId: classId)
            }
        }
        return failed
    }

    func startBulkRubricEvaluation(column: NotebookColumnDefinition) {
        guard let classId = notebookViewModel.currentClassId?.int64Value,
              let evaluationId = column.evaluationId?.int64Value,
              let rubricId = column.rubricId?.int64Value else {
            return
        }
        // Evitamos que quede una evaluación individual abierta detrás del panel masivo.
        rubricEvaluationState = RubricEvaluationUiState.companion.default()
        rubricBulkEvaluationViewModel.load(
            classId: classId,
            evaluationId: evaluationId,
            rubricId: rubricId,
            columnId: column.id,
            tabId: nil
        )
        pauseNotebookReloadForBulkSheet()
        showingBulkRubricEvaluation = true
    }

    func startBulkRubricEvaluation(
        classId: Int64,
        evaluationId: Int64,
        rubricId: Int64,
        columnId: String? = nil,
        tabId: String? = nil
    ) {
        rubricEvaluationState = RubricEvaluationUiState.companion.default()
        rubricBulkEvaluationViewModel.load(
            classId: classId,
            evaluationId: evaluationId,
            rubricId: rubricId,
            columnId: columnId,
            tabId: tabId
        )
        pauseNotebookReloadForBulkSheet()
        showingBulkRubricEvaluation = true
    }

    @MainActor
    func launchBulkRubricEvaluationFromRubric(
        rubricId: Int64,
        preferredClassId: Int64? = nil
    ) async -> Bool {
        do {
            let usage = try await loadRubricUsage(rubricId: rubricId)
            let sortedUsages = usage.evaluationUsages.sorted { lhs, rhs in
                if let preferredClassId {
                    if lhs.classId == preferredClassId && rhs.classId != preferredClassId { return true }
                    if rhs.classId == preferredClassId && lhs.classId != preferredClassId { return false }
                }
                if lhs.className == rhs.className {
                    return lhs.evaluationName.localizedCaseInsensitiveCompare(rhs.evaluationName) == .orderedAscending
                }
                return lhs.className.localizedCaseInsensitiveCompare(rhs.className) == .orderedAscending
            }

            guard let target = sortedUsages.first else {
                status = "Esta rúbrica no está vinculada a ninguna evaluación."
                return false
            }

            return await launchBulkRubricEvaluationFromUsage(
                rubricId: rubricId,
                classId: target.classId,
                evaluationId: target.evaluationId
            )
        } catch {
            status = "Error abriendo evaluación masiva: \(error.localizedDescription)"
            return false
        }
    }

    @MainActor
    func launchBulkRubricEvaluationFromUsage(
        rubricId: Int64,
        classId: Int64,
        evaluationId: Int64
    ) async -> Bool {
        do {
            let columns = try await container.notebookConfigRepository.listColumns(classId: classId)
            let column = columns.first { $0.evaluationId?.int64Value == evaluationId }

            rubricEvaluationState = RubricEvaluationUiState.companion.default()
            rubricBulkEvaluationViewModel.load(
                classId: classId,
                evaluationId: evaluationId,
                rubricId: rubricId,
                columnId: column?.id,
                tabId: column?.tabIds.first
            )
            pauseNotebookReloadForBulkSheet()
            showingBulkRubricEvaluation = true

            if column == nil {
                status = "Abriendo evaluación masiva sin columna vinculada del cuaderno."
            }
            return true
        } catch {
            status = "Error abriendo evaluación masiva: \(error.localizedDescription)"
            return false
        }
    }
    
    func closeBulkRubricEvaluation() {
        showingBulkRubricEvaluation = false
        // Sin aviso propio: la única recarga la hace `resumeNotebookReloadAfterBulkSheet`.
        rubricBulkEvaluationViewModel.onSheetClosed(emitNotebookRefresh: false)
        resumeNotebookReloadAfterBulkSheet()
        // Al cerrar la masiva, limpiamos cualquier overlay individual residual.
        rubricEvaluationState = RubricEvaluationUiState.companion.default()
    }

    /// Con la hoja masiva abierta, cada autoguardado por alumno recargaba el Cuaderno de
    /// detrás (la fila ya se actualiza por `RubricEvaluationBus`). Se pausa la recarga
    /// reactiva y se reanuda al cerrar la hoja: una sola recarga si llegó algún cambio.
    private func pauseNotebookReloadForBulkSheet() {
        notebookViewModel.setReactiveReloadPaused(paused: true)
    }

    private func resumeNotebookReloadAfterBulkSheet() {
        notebookViewModel.setReactiveReloadPaused(paused: false)
    }

    func closeRubricEvaluation() {
        rubricEvaluationState = RubricEvaluationUiState.companion.default()
        isNotebookRubricAutoAdvanceActive = false
        rubricEvaluationCoordinator.reset()
    }

    func refreshCurrentNotebook() {
        guard let classId = notebookViewModel.currentClassId?.int64Value else { return }
        let preservedTab = selectedNotebookTabId ?? restoredSelectedNotebookTab(forClassId: classId)
        notebookViewModel.setSelectedTabId(tabId: preservedTab)
        notebookViewModel.selectClass(classId: classId, force: true)
    }

    func restoredSelectedNotebookTab(forClassId classId: Int64?) -> String? {
        guard let classId else { return nil }
        return selectedNotebookTabByClassId["\(classId)"]?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    }

    func rememberSelectedNotebookTab(_ tabId: String?, forClassId classId: Int64?) {
        guard let classId else { return }
        let key = "\(classId)"
        if let tabId = tabId?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty {
            selectedNotebookTabByClassId[key] = tabId
        } else {
            selectedNotebookTabByClassId.removeValue(forKey: key)
        }
        UserDefaults.standard.set(selectedNotebookTabByClassId, forKey: "notebook.selected.tab.by.class.v1")
    }
    
    func bulkSelectLevel(studentId: Int64, criterionId: Int64, levelId: Int64) {
        rubricBulkEvaluationViewModel.selectLevel(studentId: studentId, criterionId: criterionId, levelId: levelId)
    }

    func bulkDeselectLevel(studentId: Int64, criterionId: Int64) {
        rubricBulkEvaluationViewModel.deselectLevel(studentId: studentId, criterionId: criterionId)
    }

    func bulkSelectLevelForStudents(studentIds: [Int64], criterionId: Int64, levelId: Int64) {
        rubricBulkEvaluationViewModel.selectLevelForStudents(
            studentIds: studentIds.map { KotlinLong(value: $0) },
            criterionId: criterionId,
            levelId: levelId
        )
    }
    
    func bulkSelectedLevelId(studentId: Int64, criterionId: Int64) -> Int64? {
        bulkAssessmentSnapshot()[studentId]?[criterionId]
    }
    
    func bulkScore(studentId: Int64) -> Double? {
        bulkScoreSnapshot()[studentId]
    }

    func bulkAssessmentSnapshot() -> [Int64: [Int64: Int64]] {
        bulkAssessmentSnapshot(from: bulkRubricEvaluationState)
    }

    /// Conversión de `assessments` (diccionario Kotlin) a tipos Swift para un estado dado.
    /// Recorre el diccionario entero: la hoja de grupo la memoriza por estado.
    func bulkAssessmentSnapshot(from state: BulkRubricEvaluationUiState?) -> [Int64: [Int64: Int64]] {
        guard let rawAssessments = state?.assessments as NSDictionary? else {
            return [:]
        }

        var snapshot: [Int64: [Int64: Int64]] = [:]
        for (rawStudentId, rawStudentAssessments) in rawAssessments {
            guard let studentId = int64Value(rawStudentId),
                  let rawStudentAssessments = rawStudentAssessments as? NSDictionary else {
                continue
            }

            var selections: [Int64: Int64] = [:]
            for (rawCriterionId, rawLevelId) in rawStudentAssessments {
                guard let criterionId = int64Value(rawCriterionId),
                      let levelId = int64Value(rawLevelId) else {
                    continue
                }
                selections[criterionId] = levelId
            }
            snapshot[studentId] = selections
        }

        return snapshot
    }

    func bulkScoreSnapshot() -> [Int64: Double] {
        bulkScoreSnapshot(from: bulkRubricEvaluationState)
    }

    /// Conversión de `scores` (diccionario Kotlin) a tipos Swift para un estado dado.
    func bulkScoreSnapshot(from state: BulkRubricEvaluationUiState?) -> [Int64: Double] {
        guard let rawScores = state?.scores as NSDictionary? else {
            return [:]
        }

        var snapshot: [Int64: Double] = [:]
        for (rawStudentId, rawScore) in rawScores {
            guard let studentId = int64Value(rawStudentId),
                  let score = doubleValue(rawScore) else {
                continue
            }
            snapshot[studentId] = score
        }
        return snapshot
    }
    
    func bulkSaveAllAndClose() {
        rubricBulkEvaluationViewModel.saveAll()
        showingBulkRubricEvaluation = false
        // Nunca dejar la pausa puesta. `saveAll` avisa él mismo al terminar de guardar.
        resumeNotebookReloadAfterBulkSheet()
    }

    func bulkSaveAll() {
        rubricBulkEvaluationViewModel.saveAll()
    }

    func bulkCopyAssessment(studentId: Int64) {
        rubricBulkEvaluationViewModel.doCopyAssessment(studentId: studentId)
    }

    func bulkPasteAssessment(studentId: Int64) {
        rubricBulkEvaluationViewModel.pasteAssessment(studentId: studentId)
    }

    func duplicateNotebookStructure(to targetClassId: Int64) async throws {
        guard let sourceClassId = notebookViewModel.currentClassId?.int64Value else {
            throw NSError(
                domain: "KMP",
                code: -61,
                userInfo: [NSLocalizedDescriptionKey: "No hay curso origen seleccionado"]
            )
        }

        try await container.notebookRepository.duplicateConfigToClass(
            sourceClassId: sourceClassId,
            targetClassId: targetClassId
        )

        scheduleNotebookSnapshotSync(forClassId: targetClassId)
        try await refreshRubricClassLinks()
        status = "Estructura duplicada correctamente"
    }

    func createRubric(name: String, criterion: String, level: String, points: Int32) async throws {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCriterion = criterion.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedLevel = level.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw NSError(domain: "KMP", code: -12, userInfo: [NSLocalizedDescriptionKey: "La rúbrica no puede estar vacía"])
        }
        guard !trimmedCriterion.isEmpty else {
            throw NSError(domain: "KMP", code: -13, userInfo: [NSLocalizedDescriptionKey: "El criterio no puede estar vacío"])
        }
        guard !trimmedLevel.isEmpty else {
            throw NSError(domain: "KMP", code: -14, userInfo: [NSLocalizedDescriptionKey: "El nivel no puede estar vacío"])
        }
        guard points >= 0 else {
            throw NSError(domain: "KMP", code: -15, userInfo: [NSLocalizedDescriptionKey: "Los puntos deben ser un valor positivo"])
        }

        try await container.createRubricBundle(
            name: trimmedName,
            criterion: trimmedCriterion,
            level: trimmedLevel,
            points: points
        )

        try await refreshRubrics()
        try await refreshRubricClassLinks()
    }

    // Proxy Methods for RubricsViewModel
    func resetRubricBuilder() {
        editingRubricBuilderId = nil
        selectedRubricTeachingUnitId = nil
        rubricBuilderTeachingUnits = []
        rubricsViewModel.resetBuilder()
    }

    func importRubricDraft(tsv: String) async throws {
        guard let imported = appleImportFacade.previewRubricFromTsv(text: tsv) else {
            throw NSError(domain: "KmpBridge", code: -63, userInfo: [NSLocalizedDescriptionKey: "El archivo no tiene un formato de rúbrica válido."])
        }
        editingRubricBuilderId = nil
        selectedRubricTeachingUnitId = nil
        rubricBuilderTeachingUnits = []
        rubricsViewModel.loadImportedRubric(importedState: imported)
        rubricsUiState = rubricsViewModel.uiState.value as? RubricUiState
    }

    func loadRubricForEditing(_ rubric: RubricDetail) {
        editingRubricBuilderId = rubric.rubric.id
        rubricsViewModel.loadRubric(rubricDetail: rubric)
        let classId = rubric.rubric.classId?.int64Value
        let teachingUnitId = rubric.rubric.teachingUnitId?.int64Value
        if let classId {
            selectRubricClass(classId)
            Task { @MainActor in
                try? await refreshRubricBuilderTeachingUnits(for: classId)
                selectedRubricTeachingUnitId = teachingUnitId
            }
        } else {
            selectedRubricTeachingUnitId = teachingUnitId
            rubricBuilderTeachingUnits = []
        }
    }

    func deleteRubric(id: Int64) {
        enqueueLocalChange(
            entity: "rubric_bundle",
            id: "\(id)",
            updatedAtEpochMs: Int64(Date().timeIntervalSince1970 * 1000),
            payload: ["rubricId": id],
            op: "delete"
        )
        rubricsViewModel.deleteRubric(rubricId: id)
        Task {
            try? await refreshRubrics()
            try? await refreshRubricClassLinks()
        }
    }

    func startAssignRubric(_ rubric: Rubric) {
        rubricsViewModel.startAssignRubricToClass(rubric: rubric)
    }

    func setRubricFilterClass(_ classId: Int64?) {
        let kotlinId = classId.map { KotlinLong(value: $0) }
        rubricsViewModel.setFilterClass(classId: kotlinId)
    }

    func onAssignClassSelected(_ classId: Int64) {
        rubricsViewModel.onAssignClassSelected(classId: classId)
    }

    func onAssignTabSelected(_ tabName: String) {
        rubricsViewModel.onAssignTabSelected(tabName: tabName)
    }

    func onToggleCreateNewTab(_ create: Bool) {
        rubricsViewModel.onToggleCreateNewTab(create: create)
    }

    func onNewTabNameChanged(_ name: String) {
        rubricsViewModel.onNewTabNameChanged(name: name)
    }

    func confirmAssignRubric() {
        Task { @MainActor in
            try? await confirmAssignRubricAwaitingSuccess()
        }
    }

    /// Asigna la rúbrica al cuaderno y solo cierra el diálogo si el guardado termina bien.
    /// Si falla, lanza el error para que la hoja se quede abierta con el mensaje.
    @MainActor
    func confirmAssignRubricAwaitingSuccess() async throws {
        guard let state = rubricsUiState?.assignDialogState else {
            throw NSError(
                domain: "AssignRubric",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "No hay una asignación pendiente."]
            )
        }
        guard let classId = state.selectedClassId?.int64Value else {
            throw NSError(
                domain: "AssignRubric",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Selecciona una clase."]
            )
        }

        let requestedNewTabName = state.newTabName.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackTabName = requestedNewTabName.isEmpty ? "Rúbricas" : requestedNewTabName

        let finalTabName: String
        if state.createNewTab {
            _ = try await container.notebookRepository.createTab(classId: classId, tabName: fallbackTabName)
            finalTabName = fallbackTabName
        } else if let selectedTab = state.selectedTab, !selectedTab.isEmpty {
            finalTabName = selectedTab
        } else if let firstTab = state.availableTabs.first {
            finalTabName = firstTab
        } else {
            _ = try await container.notebookRepository.createTab(classId: classId, tabName: fallbackTabName)
            finalTabName = fallbackTabName
        }

        _ = try await container.notebookRepository.addColumnToTab(
            classId: classId,
            tabName: finalTabName,
            columnName: state.rubricName,
            columnType: .rubric,
            rubricId: KotlinLong(value: state.rubricId)
        )

        NotebookRefreshBus.shared.emitRefresh()
        rubricsViewModel.dismissAssignDialog()
        try? await refreshRubricClassLinks()
        refreshCurrentNotebook()
    }

    func dismissAssignRubricDialog() {
        rubricsViewModel.dismissAssignDialog()
    }

    func updateRubricName(_ name: String) {
        rubricsViewModel.updateRubricName(name: name)
    }

    func updateRubricInstructions(_ text: String) {
        rubricsViewModel.updateInstructions(text: text)
    }

    func selectRubricClass(_ classId: Int64?) {
        let kotlinId = classId.map { KotlinLong(value: $0) }
        rubricsViewModel.selectClass(classId: kotlinId)
        selectedRubricTeachingUnitId = nil
        Task { @MainActor in
            try? await refreshRubricBuilderTeachingUnits(for: classId)
        }
    }

    func selectRubricTeachingUnit(_ teachingUnitId: Int64?) {
        selectedRubricTeachingUnitId = teachingUnitId
    }

    func applyRubricPreset(_ preset: String) {
        rubricsViewModel.applyPresetLevels(preset: preset)
    }

    func addRubricLevel() {
        rubricsViewModel.addLevel()
    }

    func removeRubricLevel(at index: Int) {
        rubricsViewModel.removeLevel(index: Int32(index))
    }

    func updateRubricLevelName(at index: Int, name: String) {
        rubricsViewModel.updateLevelName(index: Int32(index), name: name)
    }

    func updateRubricLevelPoints(at index: Int, points: Int) {
        rubricsViewModel.updateLevelPoints(index: Int32(index), points: Int32(points))
    }

    func addRubricCriterion() {
        rubricsViewModel.addCriterion()
    }

    func removeRubricCriterion(at index: Int) {
        rubricsViewModel.removeCriterion(index: Int32(index))
    }

    func updateRubricCriterionDescription(at index: Int, description: String) {
        rubricsViewModel.updateCriterionDescription(index: Int32(index), description: description)
    }

    func updateRubricCriterionWeight(at index: Int, weight: Double) {
        rubricsViewModel.updateCriterionWeight(index: Int32(index), weight: weight)
    }

    func updateRubricCriterionPresentation(at index: Int, visualKey: String?, timingConfig: String?) {
        rubricsViewModel.updateCriterionPresentation(index: Int32(index), visualKey: visualKey, timingConfig: timingConfig)
    }

    func updateRubricLevelDescription(criterionIndex: Int, levelUid: String, description: String) {
        rubricsViewModel.updateLevelDescription(criterionIndex: Int32(criterionIndex), levelUid: levelUid, description: description)
    }

    // Audit debt: this mirrors RubricsViewModel save/edit logic in Swift. Keep changes minimal
    // here and move persistence orchestration back to KMP with dedicated tests in a later pass.
    @MainActor
    func saveRubricFromBuilderReturningId() async throws -> Int64 {
        guard let state = rubricsUiState else {
            throw NSError(domain: "KmpBridge", code: -71, userInfo: [NSLocalizedDescriptionKey: "No hay una rúbrica preparada para guardar."])
        }

        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let editingRubricId = editingRubricBuilderId
        let rubricId = try await container.rubricsRepository.saveRubric(
            id: editingRubricId.map { KotlinLong(value: $0) },
            name: state.rubricName,
            description: state.instructions.nilIfBlank,
            classId: state.selectedClassId,
            teachingUnitId: selectedRubricTeachingUnitId.map { KotlinLong(value: $0) },
            createdAtEpochMs: nowMs,
            updatedAtEpochMs: nowMs,
            deviceId: localDeviceId,
            syncVersion: editingRubricId == nil ? 1 : 2
        ).int64Value

        if let editingRubricId {
            let retainedCriterionIds = Set(state.criteria.compactMap { $0.id?.int64Value })
            let existingCriteria = try await container.rubricsRepository.listCriteriaByRubric(rubricId: editingRubricId)
            for existingCriterion in existingCriteria where !retainedCriterionIds.contains(existingCriterion.id) {
                try await container.rubricsRepository.deleteCriterion(criterionId: existingCriterion.id)
            }
        }

        let retainedLevelOrders = Set(state.levels.map { Int32($0.order) })
        // El paquete de sync viaja con los ids reales: sin ellos, al aplicarlo sobre una
        // rúbrica que ya existe cada criterio se inserta de nuevo y aparece duplicado.
        var syncedCriteria: [[String: Any]] = []
        for criterion in state.criteria {
            let existingLevelsByOrder: [Int32: RubricLevel]
            if let existingCriterionId = criterion.id?.int64Value {
                let existingLevels = try await container.rubricsRepository.listLevelsByCriterion(criterionId: existingCriterionId)
                for existingLevel in existingLevels where !retainedLevelOrders.contains(Int32(existingLevel.order)) {
                    try await container.rubricsRepository.deleteLevel(levelId: existingLevel.id)
                }
                existingLevelsByOrder = Dictionary(
                    existingLevels.map { (Int32($0.order), $0) },
                    uniquingKeysWith: { first, _ in first }
                )
            } else {
                existingLevelsByOrder = [:]
            }

            let criterionId = try await container.rubricsRepository.saveCriterion(
                id: criterion.id,
                rubricId: rubricId,
                description: criterion.description_,
                weight: criterion.weight,
                order: Int32(criterion.order),
                updatedAtEpochMs: nowMs,
                deviceId: localDeviceId,
                syncVersion: criterion.id == nil ? 1 : 2
            ).int64Value
            try await container.rubricsRepository.saveCriterionPresentation(
                criterionId: criterionId,
                visualKey: criterion.visualKey,
                timingConfig: criterion.timingConfig
            )

            var syncedLevels: [[String: Any]] = []
            for level in state.levels {
                let reusableLevelId = existingLevelsByOrder[Int32(level.order)]?.id
                let levelId = try await container.rubricsRepository.saveLevel(
                    id: reusableLevelId.map { KotlinLong(value: $0) },
                    criterionId: criterionId,
                    name: level.name,
                    points: Int32(level.points),
                    description: criterion.levelDescriptions[level.uid],
                    order: Int32(level.order),
                    updatedAtEpochMs: nowMs,
                    deviceId: localDeviceId,
                    syncVersion: reusableLevelId == nil ? 1 : 2
                ).int64Value
                syncedLevels.append([
                    "id": levelId,
                    "name": level.name,
                    "points": Int(level.points),
                    "description": criterion.levelDescriptions[level.uid] ?? "",
                    "order": Int(level.order)
                ])
            }
            syncedCriteria.append([
                "id": criterionId,
                "description": criterion.description_,
                "weight": criterion.weight,
                "order": Int(criterion.order),
                "levels": syncedLevels,
                "visualKey": criterion.visualKey ?? NSNull(),
                "timingConfig": criterion.timingConfig ?? NSNull()
            ])
        }

        enqueueLocalChange(
            entity: "rubric_bundle",
            id: "\(rubricId)",
            updatedAtEpochMs: nowMs,
            payload: [
                "rubricId": rubricId,
                "editingRubricId": editingRubricId ?? NSNull(),
                "name": state.rubricName,
                "description": state.instructions.nilIfBlank ?? NSNull(),
                "classId": state.selectedClassId?.int64Value ?? NSNull(),
                "teachingUnitId": selectedRubricTeachingUnitId ?? NSNull(),
                "criteria": syncedCriteria
            ]
        )

        try? await refreshRubrics()
        try? await refreshRubricClassLinks()
        if let classId = state.selectedClassId?.int64Value {
            try? await refreshRubricBuilderTeachingUnits(for: classId)
        }
        editingRubricBuilderId = rubricId
        return rubricId
    }

    func saveRubricFromBuilder(onComplete: @escaping (Bool) -> Void) {
        Task { @MainActor in
            do {
                _ = try await saveRubricFromBuilderReturningId()
                onComplete(true)
            } catch {
                onComplete(false)
            }
        }
    }

    // MARK: - Autocompletado universal desde Autoevaluación / Formulario estructurado

    struct SelfAssessmentSourceOption: Identifiable, Hashable {
        var id: String { columnId }
        let columnId: String
        let columnTitle: String
        let templateTitle: String
        let unitOrSituation: String?
        let tabIds: [String]
        let itemCount: Int
        let respondentStudentIds: Set<Int64>
        let isSameContextAsRubric: Bool

        var respondentCount: Int { respondentStudentIds.count }
    }

    /// Descubre todas las columnas con instrumento estructurado (autoevaluación, coevaluación,
    /// formulario de reflexión) de la clase y cuenta cuántos alumnos de la lista tienen respuestas
    /// registradas, priorizando las que comparten pestaña o Situación de Aprendizaje con la rúbrica.
    func listSelfAssessmentSourceOptions(
        classId: Int64,
        rubricColumnId: String?,
        rubricTabId: String?,
        students: [Student]
    ) async -> [SelfAssessmentSourceOption] {
        guard let columns = try? await container.notebookConfigRepository.listColumns(classId: classId) else {
            return []
        }
        let rubricColumn = rubricColumnId.flatMap { id in columns.first { $0.id == id } }
        let rubricUnit = rubricColumn?.unitOrSituation?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let rubricTabs = Set(rubricColumn?.tabIds ?? (rubricTabId.map { [$0] } ?? []))

        var options: [SelfAssessmentSourceOption] = []
        for column in columns where column.id != rubricColumnId {
            guard let detail = try? await container.notebookInstrumentsRepository.getTemplateForColumn(columnId: column.id),
                  !detail.items.isEmpty else {
                continue
            }
            var respondents = Set<Int64>()
            for student in students {
                if let responses = try? await container.notebookInstrumentsRepository.listResponsesForCell(
                    classId: classId,
                    studentId: student.id,
                    columnId: column.id
                ), responses.contains(where: { Self.hasMeaningfulInstrumentResponse($0) }) {
                    respondents.insert(student.id)
                }
            }

            let colUnit = column.unitOrSituation?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            let sharesTab = !rubricTabs.isEmpty && !rubricTabs.isDisjoint(with: Set(column.tabIds))
            let sharesUnit = rubricUnit != nil && colUnit == rubricUnit
            let looksLikeSelfAssessment = column.title.localizedCaseInsensitiveContains("autoeval")
                || detail.template_.title.localizedCaseInsensitiveContains("autoeval")
                || detail.items.contains { $0.key.hasPrefix("rub_") || $0.key.hasPrefix("open_") }

            options.append(
                SelfAssessmentSourceOption(
                    columnId: column.id,
                    columnTitle: column.title,
                    templateTitle: detail.template_.title,
                    unitOrSituation: colUnit,
                    tabIds: column.tabIds,
                    itemCount: detail.items.count,
                    respondentStudentIds: respondents,
                    isSameContextAsRubric: (sharesTab || sharesUnit) && looksLikeSelfAssessment
                )
            )
        }

        return options.sorted { lhs, rhs in
            if lhs.isSameContextAsRubric != rhs.isSameContextAsRubric {
                return lhs.isSameContextAsRubric && !rhs.isSameContextAsRubric
            }
            if lhs.respondentCount != rhs.respondentCount {
                return lhs.respondentCount > rhs.respondentCount
            }
            return lhs.columnTitle.localizedCaseInsensitiveCompare(rhs.columnTitle) == .orderedAscending
        }
    }

    func loadSelfAssessmentAnswers(
        classId: Int64,
        studentId: Int64,
        sourceColumnId: String
    ) async -> [RubricSelfAssessmentAnswerInput] {
        guard let detail = try? await container.notebookInstrumentsRepository.getTemplateForColumn(columnId: sourceColumnId),
              let responses = try? await container.notebookInstrumentsRepository.listResponsesForCell(
                classId: classId,
                studentId: studentId,
                columnId: sourceColumnId
              ),
              responses.contains(where: { Self.hasMeaningfulInstrumentResponse($0) }) else {
            return []
        }
        let responseByItemId = Dictionary(uniqueKeysWithValues: responses.map { ($0.itemId, $0) })
        // Devolvemos todos los ítems de la plantilla (incluidas las preguntas de reflexión
        // abiertas que el alumno haya dejado en blanco) para que tanto Apple Intelligence como
        // el motor determinista valoren también las omisiones de evidencia frente a la nota
        // que el alumno se autopone en los indicadores 1-4.
        return detail.items
            .sorted { $0.order < $1.order }
            .map { item in
                let response = responseByItemId[item.id]
                let scaleVal = response?.numberValue.map { Int(round($0.doubleValue)) }
                let textVal = response?.textValue?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                let boolVal = response?.boolValue?.boolValue
                return RubricSelfAssessmentAnswerInput(
                    itemKey: item.key,
                    questionTitle: item.title,
                    helpText: item.helpText,
                    scaleValue: scaleVal,
                    textResponse: textVal,
                    boolResponse: boolVal
                )
            }
    }

    private static func hasMeaningfulInstrumentResponse(_ response: NotebookInstrumentResponse) -> Bool {
        if response.numberValue != nil { return true }
        if let text = response.textValue?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            return true
        }
        if response.boolValue?.boolValue == true { return true }
        return false
    }

}
