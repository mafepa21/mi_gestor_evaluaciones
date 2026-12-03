import SwiftUI
import MiGestorKit
#if canImport(UIKit)
import UIKit
#endif

struct RubricBulkEvaluationSheet: View {
    /// Referencia sin suscripción: la hoja solo se redibuja cuando cambia lo que
    /// lee del bridge (`bulkRubricEvaluationState` y `classes`), vía `bridgeWatch`.
    /// Con `@ObservedObject` cualquier cambio de la app (sync, Cuaderno) la repintaba entera.
    let bridge: KmpBridge
    @StateObject private var bridgeWatch = KmpBridgeWatch()
    /// Conversión de niveles y notas hecha una vez por estado, no en cada pintado.
    @StateObject private var snapshotMemo = BulkRubricSnapshotMemo()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.uiFeatureFlags) private var uiFeatureFlags
    @State private var levelHoverTask: Task<Void, Never>?
    @State private var focusedBulkStudentId: Int64?
    @State private var focusedBulkCriterionId: Int64?
    @State private var pendingColumnApply: BulkColumnApplyRequest?
    @State private var rightHeaderHorizontalOffset: CGFloat = 0
    @State private var localInjuryStatuses: [Int64: Bool] = [:]
    @State private var savingInjuryStudentIds: Set<Int64> = []
    @State private var activePopoverLevel: RubricLevel?
    @State private var activePopoverStudentId: Int64?
    @State private var activePopoverCriterionId: Int64?
    @State private var familyReportStudentId: Int64? = nil
    @State private var selfAssessmentSources: [KmpBridge.SelfAssessmentSourceOption] = []
    @State private var selectedSelfAssessmentColumnId: String = ""
    @State private var showingSelfAssessmentSheet = false
    @State private var isRunningSelfAssessmentAutofill = false
    @State private var autofillProgressCurrent = 0
    @State private var autofillProgressTotal = 0
    @State private var autofillOnlyPending = true
    @State private var aiSuggestionsByCell: [BulkRubricCellKey: RubricSelfAssessmentCriterionSuggestion] = [:]
    @State private var aiProvenanceLabel: String?
    @State private var aiLastSummaryMessage: String?
    @State private var previousLevelsBeforeAutofill: [BulkRubricCellKey: Int64?]? = nil
    @State private var aiOrchestrator = AppleAIOrchestrator()
    @AppStorage("notebook.groupByWorkGroupMode") private var groupByWorkGroupMode = NotebookWorkGroupPolicy.modeNone
    @State private var sortByWorkGroup = false
    @State private var didInitializeWorkGroupSort = false

    private var watchedBridge: KmpBridge {
        bridgeWatch.bridge(bridge) { [.init($0.bulkRubricEvaluationState), .init($0.classes)] }
    }

    private var state: BulkRubricEvaluationUiState? {
        watchedBridge.bulkRubricEvaluationState
    }

    /// Caché del estado actual del bridge (para acciones fuera del pintado).
    private func currentCache() -> BulkRubricEvaluationCache? {
        guard let state = bridge.bulkRubricEvaluationState,
              let rubric = state.rubricDetail else { return nil }
        return snapshotMemo.cache(for: state, rubric: rubric, bridge: bridge)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                RubricEvaluationBackdrop()

                if state?.isLoading ?? true {
                    ProgressView("Cargando evaluación masiva...")
                        .scaledSystemFont(size: 14, weight: .medium)
                        .foregroundStyle(.secondary)
                } else if let state, let rubric = state.rubricDetail {
                    GeometryReader { proxy in
                        let isWide = proxy.size.width >= 720
                        let className = className(for: state)
                        let cache = snapshotMemo.cache(for: state, rubric: rubric, bridge: bridge)

                        let hasInjured = !injuredStudents(for: state).isEmpty
                        let injuredReserve: CGFloat = hasInjured ? (320 + EvaluationDesign.sectionSpacing) : 0
                        let availableTableWidth = max(
                            0,
                            proxy.size.width
                                - (EvaluationDesign.screenPadding * 2)
                                - injuredReserve
                                - 32
                        )

                        Group {
                            if isWide {
                                // En modo ancho la cabecera y la fila de criterios quedan fijas arriba
                                // y solo hace scroll vertical el listado de alumnado.
                                VStack(alignment: .leading, spacing: EvaluationDesign.sectionSpacing) {
                                    headerSection(
                                        className: className,
                                        rubric: rubric,
                                        state: state,
                                        cache: cache
                                    )

                                    HStack(alignment: .top, spacing: EvaluationDesign.sectionSpacing) {
                                        evaluationTable(
                                            state: state,
                                            rubric: rubric,
                                            cache: cache,
                                            availableWidth: availableTableWidth
                                        )
                                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                                        if hasInjured {
                                            ScrollView(.vertical, showsIndicators: true) {
                                                injuredSidebar(state: state)
                                            }
                                            .frame(width: 320)
                                            .transition(.move(edge: .trailing).combined(with: .opacity))
                                        }
                                    }
                                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                                    .animation(.spring(response: 0.4, dampingFraction: 0.8), value: hasInjured)
                                }
                                .padding(EvaluationDesign.screenPadding)
                                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                            } else {
                                ScrollView {
                                    VStack(alignment: .leading, spacing: EvaluationDesign.sectionSpacing) {
                                        headerSection(
                                            className: className,
                                            rubric: rubric,
                                            state: state,
                                            cache: cache
                                        )

                                        VStack(spacing: EvaluationDesign.sectionSpacing) {
                                            compactEvaluationByCriterion(state: state, rubric: rubric, cache: cache)
                                            if hasInjured {
                                                injuredSidebar(state: state)
                                            }
                                        }
                                    }
                                    .padding(EvaluationDesign.screenPadding)
                                }
                            }
                        }
                        .appOnChange(of: state.isSaveSuccessful) { saved in
                            guard saved else { return }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                bridge.closeBulkRubricEvaluation()
                                dismiss()
                            }
                        }
                        .task(id: "\(state.classId)-\(state.evaluationId)-\(state.students.count)") {
                            if !didInitializeWorkGroupSort {
                                didInitializeWorkGroupSort = true
                                sortByWorkGroup = (groupByWorkGroupMode != NotebookWorkGroupPolicy.modeNone)
                                    && !workGroupSections(for: state).isEmpty
                            }
                            await refreshSelfAssessmentSources(state: state)
                        }
                        #if os(macOS)
                        .focusable()
                        .onMoveCommand { direction in
                            moveFocusedCell(direction: direction, state: state, rubric: rubric)
                        }
                        #endif
                        .overlay(alignment: .topLeading) {
                            hardwareKeyboardShortcuts(state: state, rubric: rubric)
                        }
                    }
                } else {
                    VStack(spacing: 16) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .scaledSystemFont(size: 28, weight: .bold)
                            .foregroundStyle(EvaluationDesign.danger)
                        Text("No se pudo abrir la evaluación")
                            .scaledSystemFont(size: 18, weight: .black, design: .rounded)
                        if let error = state?.error {
                            Text(error)
                                .scaledSystemFont(size: 13, weight: .medium)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 24)
                        } else {
                            Text("La evaluación seleccionada no existe o no se pudo cargar.")
                                .scaledSystemFont(size: 13, weight: .medium)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 24)
                        }
                        PrimaryActionButton(label: "Cerrar", systemImage: "xmark") {
                            bridge.closeBulkRubricEvaluation()
                            dismiss()
                        }
                        .frame(width: 160)
                    }
                    .padding()
                }
            }
            .appNavigationBarHidden(true)
            .onAppear {
                // Si existía una evaluación individual previa, la cerramos antes de mostrar la masiva.
                bridge.closeRubricEvaluation()
            }
            .onDisappear {
                levelHoverTask?.cancel()
                activePopoverLevel = nil
                activePopoverStudentId = nil
                activePopoverCriterionId = nil
            }
            .popover(item: $activePopoverLevel, arrowEdge: .bottom) { level in
                let suggestion = activePopoverSuggestion(for: level)
                RubricLevelDescriptionPopover(
                    level: level,
                    aiSuggestion: suggestion,
                    aiProvenanceLabel: aiProvenanceLabel
                )
                .padding(4)
                #if os(iOS)
                .presentationDetents([.fraction(0.38), .medium])
                .presentationDragIndicator(.visible)
                #endif
            }
            .sheet(isPresented: $showingSelfAssessmentSheet) {
                if let state, let rubric = state.rubricDetail {
                    BulkRubricSelfAssessmentAutofillSheet(
                        rubricName: rubric.rubric.name,
                        sources: selfAssessmentSources,
                        selectedSourceColumnId: $selectedSelfAssessmentColumnId,
                        onlyPendingCriteria: $autofillOnlyPending,
                        availability: aiOrchestrator.availability(),
                        onConfirm: {
                            showingSelfAssessmentSheet = false
                            Task {
                                await runBulkSelfAssessmentAutofill(state: state, rubric: rubric)
                            }
                        }
                    )
                }
            }
            .sheet(
                isPresented: Binding(
                    get: { familyReportStudentId != nil },
                    set: { if !$0 { familyReportStudentId = nil } }
                )
            ) {
                if let studentId = familyReportStudentId,
                   let state,
                   let rubric = state.rubricDetail,
                   let student = state.students.first(where: { $0.id == studentId }) {
                    let cache = snapshotMemo.cache(for: state, rubric: rubric, bridge: bridge)
                    let studentLevels = cache.levels(for: student.id)
                    let studentScore = cache.score(for: student.id) ?? 0.0
                    RubricExportFamilyPDFSheet(
                        rubricDetail: rubric,
                        selectedLevelIds: studentLevels,
                        studentName: student.firstName + " " + student.lastName,
                        className: className(for: state),
                        currentScore: studentScore
                    )
                }
            }
            .confirmationDialog(
                pendingColumnApply.map { request in
                    if let groupName = request.targetGroupName {
                        return "Poner a \(groupName): \(request.criterionTitle)"
                    }
                    return "Poner a todos: \(request.criterionTitle)"
                } ?? "",
                isPresented: Binding(
                    get: { pendingColumnApply != nil },
                    set: { if !$0 { pendingColumnApply = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let request = pendingColumnApply, let state {
                    let cache = currentCache()
                    let scopedStudents = request.targetStudentIds.map { ids in
                        state.students.filter { ids.contains($0.id) }
                    } ?? state.students
                    let totalCount = scopedStudents.count
                    let emptyCount = scopedStudents.filter { student in
                        cache?.selectedLevelId(studentId: student.id, criterionId: request.criterionId) == nil
                    }.count
                    let isGroupTarget = request.targetGroupName != nil

                    if emptyCount == totalCount {
                        Button(isGroupTarget ? "Aplicar al equipo (\(totalCount))" : "Aplicar a todos (\(totalCount))") {
                            applyLevelToColumn(request, state: state, overwrite: true)
                        }
                    } else {
                        if emptyCount > 0 {
                            Button("Solo a los vacíos (\(emptyCount))") {
                                applyLevelToColumn(request, state: state, overwrite: false)
                            }
                        }
                        Button(
                            isGroupTarget ? "Sobrescribir al equipo (\(totalCount))" : "Sobrescribir a todos (\(totalCount))",
                            role: .destructive
                        ) {
                            applyLevelToColumn(request, state: state, overwrite: true)
                        }
                    }
                    Button("Cancelar", role: .cancel) {
                        pendingColumnApply = nil
                    }
                }
            } message: {
                if let request = pendingColumnApply {
                    if let groupName = request.targetGroupName {
                        Text("Se aplicará el nivel \(request.levelPosition) («\(request.levelName)») al equipo \(groupName).")
                    } else {
                        Text("Se aplicará el nivel \(request.levelPosition) («\(request.levelName)») en esta columna.")
                    }
                }
            }
        }
    }

    private func headerSection(
        className: String,
        rubric: RubricDetail,
        state: BulkRubricEvaluationUiState,
        cache: BulkRubricEvaluationCache
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            InstrumentEvaluationChromeSurface(role: .header) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .center, spacing: 16) {
                        Button {
                            bridge.closeBulkRubricEvaluation()
                            dismiss()
                        } label: {
                            Image(systemName: "chevron.left")
                                .scaledSystemFont(size: 15, weight: .semibold)
                                .dynamicTypeSize(...DynamicTypeSize.xxxLarge) // marco fijo: crece hasta donde cabe
                                .foregroundStyle(.secondary)
                                .frame(width: 36, height: 36)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Volver")

                        VStack(alignment: .leading, spacing: 4) {
                            Text(className)
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)

                            Text(rubric.rubric.name)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 8)

                        if !dynamicTypeSize.isAccessibilitySize {
                            headerStatus(state: state, cache: cache)
                        }
                    }
                    // Con letra de accesibilidad el estado no cabe junto al título
                    // ("pendi-entes"): baja a su propia línea.
                    if dynamicTypeSize.isAccessibilitySize {
                        headerStatus(state: state, cache: cache)
                            .padding(.top, 8)
                    }
                }
            }

            let criteriaText = rubricCriteriaSummary(rubric: rubric)
            InstrumentEvaluationChromeSurface(role: .context, padding: 0) {
                AssessmentCriteriaDisclosureView(rawText: criteriaText, embedded: true)
            }

            if isRunningSelfAssessmentAutofill || aiLastSummaryMessage != nil {
                selfAssessmentStatusBanner
            }
        }
    }

    private func headerStatus(state: BulkRubricEvaluationUiState, cache: BulkRubricEvaluationCache) -> some View {
        let hasTeams = !workGroupSections(for: state).isEmpty
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                if hasTeams {
                    workGroupSortPicker
                }
                selfAssessmentHeaderControl
                pendingAndSaveStatus(state: state, cache: cache)
            }
            VStack(alignment: .trailing, spacing: 8) {
                if hasTeams {
                    workGroupSortPicker
                }
                selfAssessmentHeaderControl
                pendingAndSaveStatus(state: state, cache: cache)
            }
        }
    }

    private var workGroupSortPicker: some View {
        Picker("Orden", selection: $sortByWorkGroup) {
            Text("Alfabético").tag(false)
            Text("Por equipos").tag(true)
        }
        .pickerStyle(.segmented)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel("Agrupar alumnado por equipos")
    }

    @ViewBuilder
    private var selfAssessmentHeaderControl: some View {
        let totalRespondents = selfAssessmentSources.reduce(0) { max($0, $1.respondentCount) }
        if !selfAssessmentSources.isEmpty {
            Button {
                showingSelfAssessmentSheet = true
            } label: {
                Label(
                    totalRespondents > 0
                        ? "Autoevaluación (\(totalRespondents))"
                        : "Autoevaluación",
                    systemImage: "sparkles"
                )
                .font(.footnote.weight(.semibold))
                .lineLimit(1)
            }
            .instrumentEvaluationGlassButton(isProminent: false)
            .disabled(isRunningSelfAssessmentAutofill)
            .help("Autocompletar niveles revisables a partir de una autoevaluación de la clase")
            .accessibilityLabel("Autocompletar desde autoevaluación")
        }
    }

    private func pendingAndSaveStatus(state: BulkRubricEvaluationUiState, cache: BulkRubricEvaluationCache) -> some View {
        HStack(spacing: 16) {
            Label(
                "\(cache.totalPendingCriteria) pendientes",
                systemImage: "clock.badge.exclamationmark"
            )
            .font(.footnote.weight(.semibold))
            .foregroundStyle(cache.totalPendingCriteria == 0 ? EvaluationDesign.success : NotebookStyle.warningTint)
            .lineLimit(1)
            .layoutPriority(1)

            InstrumentEvaluationStatus(
                text: state.isSaving ? "Guardando…" : "Cambios guardados",
                tint: state.isSaving ? EvaluationDesign.accent : EvaluationDesign.success
            )
        }
    }

    private var selfAssessmentStatusBanner: some View {
        InstrumentEvaluationChromeSurface(role: .context, padding: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    bannerLeadingContent
                    Spacer(minLength: 8)
                    bannerTrailingActions
                }
                VStack(alignment: .leading, spacing: 8) {
                    bannerLeadingContent
                    bannerTrailingActions
                }
            }
        }
    }

    @ViewBuilder
    private var bannerLeadingContent: some View {
        if isRunningSelfAssessmentAutofill {
            HStack(spacing: 10) {
                ProgressView(
                    value: Double(autofillProgressCurrent),
                    total: Double(max(autofillProgressTotal, 1))
                )
                .tint(EvaluationDesign.accent)
                .frame(maxWidth: 140)

                Text("Analizando autoevaluaciones (\(autofillProgressCurrent)/\(autofillProgressTotal))…")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.primary)
            }
        } else if let summary = aiLastSummaryMessage {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(EvaluationDesign.accent)

                Text(summary)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.primary)

                if let provenance = aiProvenanceLabel {
                    Text(provenance)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(EvaluationDesign.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            Capsule(style: .continuous)
                                .fill(EvaluationDesign.accent.opacity(0.12))
                        )
                }
            }
        }
    }

    @ViewBuilder
    private var bannerTrailingActions: some View {
        if !isRunningSelfAssessmentAutofill {
            HStack(spacing: 12) {
                if previousLevelsBeforeAutofill != nil {
                    Button {
                        revertLastSelfAssessmentAutofill()
                    } label: {
                        Label("Revertir", systemImage: "arrow.uturn.backward")
                            .font(.caption.weight(.bold))
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(EvaluationDesign.danger)
                }

                Button {
                    withAnimation(uiFeatureFlags.interactionAnimation) {
                        aiLastSummaryMessage = nil
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Ocultar aviso de autocompletado")
            }
        }
    }

    private func rubricCriteriaSummary(rubric: RubricDetail) -> String {
        var parts: [String] = [rubric.rubric.name, rubric.rubric.description]
        parts.append(contentsOf: rubric.criteria.map { $0.criterion.description_ })
        return parts.joined(separator: " · ")
    }

    private func compactEvaluationByCriterion(
        state: BulkRubricEvaluationUiState,
        rubric: RubricDetail,
        cache: BulkRubricEvaluationCache
    ) -> some View {
        let cellActions = bulkCellActions
        let groupSections = sortByWorkGroup ? workGroupSections(for: state) : []
        return NotebookSurface(cornerRadius: RubricsStyle.cardRadius, fill: NotebookStyle.surface, padding: 16) {
            LazyVStack(alignment: .leading, spacing: 16, pinnedViews: [.sectionHeaders]) {
                HStack(spacing: 16) {
                    InstrumentEvaluationMetadataItem(label: "\(state.students.count) alumnos", systemImage: "person.3.fill")
                    InstrumentEvaluationMetadataItem(label: "\(rubric.criteria.count) criterios", systemImage: "checklist")
                }

                ForEach(rubric.criteria, id: \.criterion.id) { criterion in
                    Section {
                        if !groupSections.isEmpty {
                            ForEach(groupSections) { section in
                                compactTeamHeader(section: section, criterion: criterion)
                                ForEach(section.students, id: \.id) { student in
                                    compactStudentRow(
                                        student: student,
                                        rubric: rubric,
                                        criterion: criterion,
                                        cache: cache,
                                        cellActions: cellActions
                                    )
                                }
                            }
                        } else {
                            ForEach(state.students, id: \.id) { student in
                                compactStudentRow(
                                    student: student,
                                    rubric: rubric,
                                    criterion: criterion,
                                    cache: cache,
                                    cellActions: cellActions
                                )
                            }
                        }
                    } header: {
                        HStack(alignment: .center, spacing: 8) {
                            Text(criterion.criterion.description_)
                                .font(.headline)
                                .foregroundStyle(.primary)
                                .frame(maxWidth: .infinity, alignment: .leading)

                            if !state.students.isEmpty && !criterion.levels.isEmpty {
                                applyAllColumnMenu(for: criterion)
                            }
                        }
                        .padding(.vertical, 8)
                        .background(NotebookStyle.surface.opacity(0.96))
                    }
                }
            }
        }
    }

    private func compactTeamHeader(
        section: BulkRubricGroupSection,
        criterion: RubricCriterionWithLevels
    ) -> some View {
        HStack(spacing: 8) {
            Text(section.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Text("\(section.students.count)")
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.secondary.opacity(0.14), in: Capsule())
            Spacer(minLength: 4)
            if !criterion.levels.isEmpty {
                applyTeamMenu(
                    for: criterion,
                    teamName: section.title,
                    studentIds: Set(section.students.map(\.id))
                )
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(EvaluationDesign.accent.opacity(0.08))
        )
    }

    private func compactStudentRow(
        student: Student,
        rubric: RubricDetail,
        criterion: RubricCriterionWithLevels,
        cache: BulkRubricEvaluationCache,
        cellActions: BulkRubricCellActions
    ) -> some View {
        BulkRubricCompactRow(
            studentId: student.id,
            studentName: student.firstName + " " + student.lastName,
            isInjured: isStudentInjured(student, cache: cache),
            pendingCount: cache.pendingCriteriaCount(for: student.id),
            score: cache.score(for: student.id),
            rubric: rubric,
            criterion: criterion,
            selectedLevelId: cache.selectedLevelId(studentId: student.id, criterionId: criterion.criterion.id),
            aiSuggestion: aiSuggestionsByCell[BulkRubricCellKey(studentId: student.id, criterionId: criterion.criterion.id)],
            isFocused: focusedBulkStudentId == student.id && focusedBulkCriterionId == criterion.criterion.id,
            cellActions: cellActions,
            openFamilyReport: { familyReportStudentId = $0 }
        )
        .equatable()
    }

    private func evaluationTable(
        state: BulkRubricEvaluationUiState,
        rubric: RubricDetail,
        cache: BulkRubricEvaluationCache,
        availableWidth: CGFloat
    ) -> some View {
        let maxLevels = rubric.criteria.map { $0.levels.count }.max() ?? 4
        let metrics = BulkRubricTableMetrics.compute(
            availableWidth: availableWidth,
            criteriaCount: rubric.criteria.count,
            maxLevelsPerCriterion: maxLevels
        )
        let headerHeight: CGFloat = dynamicTypeSize.isAccessibilitySize ? 96 : 72
        let rowHeight: CGFloat = dynamicTypeSize.isAccessibilitySize ? 104 : 76
        let rowActions = bulkRowActions
        // Sugerencias de IA agrupadas por alumno una vez por pintado, no por fila.
        var suggestionsByStudent: [Int64: [Int64: RubricSelfAssessmentCriterionSuggestion]] = [:]
        for (key, suggestion) in aiSuggestionsByCell {
            suggestionsByStudent[key.studentId, default: [:]][key.criterionId] = suggestion
        }
        let canPaste = state.copiedAssessment != nil

        return NotebookSurface(cornerRadius: RubricsStyle.cardRadius, fill: NotebookStyle.surface, padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 16) {
                    InstrumentEvaluationMetadataItem(
                        label: "\(state.students.count) alumnos",
                        systemImage: "person.3.fill"
                    )
                    InstrumentEvaluationMetadataItem(
                        label: "\(rubric.criteria.count) criterios",
                        systemImage: "checklist"
                    )

                    if !state.injuredStudents.isEmpty {
                        InstrumentEvaluationMetadataItem(
                            label: "\(state.injuredStudents.count) lesionados",
                            systemImage: "cross.case.fill",
                            tint: EvaluationDesign.danger
                        )
                    }
                }

                // Cabecera SIEMPRE fija arriba (fuera del ScrollView vertical).
                HStack(alignment: .top, spacing: 0) {
                    studentColumnHeader(
                        width: metrics.studentWidth,
                        height: headerHeight,
                        showsTrailingDivider: metrics.needsHorizontalScroll
                    )
                    .zIndex(2)

                    if metrics.needsHorizontalScroll {
                        // `Color.clear` limita el ancho propuesto al hueco disponible; el
                        // overlay evita que la cabecera ancha expanda toda la hoja fuera
                        // de los bordes de la ventana.
                        Color.clear
                            .frame(maxWidth: .infinity, minHeight: headerHeight, maxHeight: headerHeight)
                            .overlay(alignment: .leading) {
                                rightColumnsHeader(
                                    rubric: rubric,
                                    hasStudents: !state.students.isEmpty,
                                    metrics: metrics,
                                    height: headerHeight
                                )
                                .frame(width: metrics.rightPaneContentWidth, alignment: .leading)
                                .offset(x: -rightHeaderHorizontalOffset)
                            }
                            .contentShape(Rectangle())
                            .clipped()
                    } else {
                        rightColumnsHeader(
                            rubric: rubric,
                            hasStudents: !state.students.isEmpty,
                            metrics: metrics,
                            height: headerHeight
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(EvaluationDesign.border.opacity(0.8))
                        .frame(height: 1)
                }

                // Filas de alumnado con scroll vertical; la columna izquierda de nombres
                // vive fuera del ScrollView horizontal para que nunca se oculte.
                let groupSections = sortByWorkGroup ? workGroupSections(for: state) : []
                let groupHeaderHeight: CGFloat = 38
                ScrollView(.vertical, showsIndicators: true) {
                    HStack(alignment: .top, spacing: 0) {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            if !groupSections.isEmpty {
                                ForEach(groupSections) { section in
                                    leftTeamHeaderCell(
                                        section: section,
                                        width: metrics.studentWidth,
                                        height: groupHeaderHeight,
                                        showsTrailingDivider: metrics.needsHorizontalScroll
                                    )
                                    ForEach(section.students, id: \.id) { student in
                                        BulkRubricStudentNameRow(
                                            studentId: student.id,
                                            studentName: student.firstName + " " + student.lastName,
                                            initials: initials(for: student),
                                            isInjured: isStudentInjured(student, cache: cache),
                                            pendingCount: cache.pendingCriteriaCount(for: student.id),
                                            width: metrics.studentWidth,
                                            height: rowHeight,
                                            showsTrailingDivider: metrics.needsHorizontalScroll
                                        )
                                        .equatable()
                                    }
                                }
                            } else {
                                ForEach(state.students, id: \.id) { student in
                                    BulkRubricStudentNameRow(
                                        studentId: student.id,
                                        studentName: student.firstName + " " + student.lastName,
                                        initials: initials(for: student),
                                        isInjured: isStudentInjured(student, cache: cache),
                                        pendingCount: cache.pendingCriteriaCount(for: student.id),
                                        width: metrics.studentWidth,
                                        height: rowHeight,
                                        showsTrailingDivider: metrics.needsHorizontalScroll
                                    )
                                    .equatable()
                                }
                            }
                        }
                        .frame(width: metrics.studentWidth, alignment: .leading)
                        .zIndex(2)

                        Group {
                            if metrics.needsHorizontalScroll {
                                ScrollView(.horizontal, showsIndicators: true) {
                                    ZStack(alignment: .topLeading) {
                                        GeometryReader { proxy in
                                            Color.clear.preference(
                                                key: BulkRightHorizontalOffsetKey.self,
                                                value: max(0, -proxy.frame(in: .named("BulkRightHorizontalScroll")).minX)
                                            )
                                        }
                                        .frame(width: 0, height: 0)

                                        rightColumnsRows(
                                            state: state,
                                            rubric: rubric,
                                            cache: cache,
                                            groupSections: groupSections,
                                            groupHeaderHeight: groupHeaderHeight,
                                            suggestionsByStudent: suggestionsByStudent,
                                            canPaste: canPaste,
                                            metrics: metrics,
                                            rowHeight: rowHeight,
                                            rowActions: rowActions
                                        )
                                    }
                                }
                                .coordinateSpace(name: "BulkRightHorizontalScroll")
                                .onPreferenceChange(BulkRightHorizontalOffsetKey.self) { newOffset in
                                    if abs(rightHeaderHorizontalOffset - newOffset) > 0.5 {
                                        rightHeaderHorizontalOffset = newOffset
                                    }
                                }
                            } else {
                                rightColumnsRows(
                                    state: state,
                                    rubric: rubric,
                                    cache: cache,
                                    groupSections: groupSections,
                                    groupHeaderHeight: groupHeaderHeight,
                                    suggestionsByStudent: suggestionsByStudent,
                                    canPaste: canPaste,
                                    metrics: metrics,
                                    rowHeight: rowHeight,
                                    rowActions: rowActions
                                )
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.top, 4)
                    .padding(.bottom, 8)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .appOnChange(of: metrics.needsHorizontalScroll) { needsScroll in
            if !needsScroll && rightHeaderHorizontalOffset != 0 {
                rightHeaderHorizontalOffset = 0
            }
        }
    }

    private func leftTeamHeaderCell(
        section: BulkRubricGroupSection,
        width: CGFloat,
        height: CGFloat,
        showsTrailingDivider: Bool
    ) -> some View {
        HStack(spacing: 6) {
            Text(section.title)
                .font(.footnote.weight(.bold))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 4)
            Text("\(section.students.count)")
                .font(.caption2.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.secondary.opacity(0.14), in: Capsule())
        }
        .padding(.horizontal, 12)
        .frame(width: width, height: height, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(EvaluationDesign.accent.opacity(0.08))
        )
        .overlay(alignment: .trailing) {
            if showsTrailingDivider {
                Rectangle()
                    .fill(EvaluationDesign.border.opacity(0.85))
                    .frame(width: 1)
            }
        }
    }

    private func rightColumnsRows(
        state: BulkRubricEvaluationUiState,
        rubric: RubricDetail,
        cache: BulkRubricEvaluationCache,
        groupSections: [BulkRubricGroupSection],
        groupHeaderHeight: CGFloat,
        suggestionsByStudent: [Int64: [Int64: RubricSelfAssessmentCriterionSuggestion]],
        canPaste: Bool,
        metrics: BulkRubricTableMetrics,
        rowHeight: CGFloat,
        rowActions: BulkRubricRowActions
    ) -> some View {
        LazyVStack(alignment: .leading, spacing: 8) {
            if !groupSections.isEmpty {
                ForEach(groupSections) { section in
                    rightTeamHeaderRow(
                        section: section,
                        rubric: rubric,
                        metrics: metrics,
                        height: groupHeaderHeight
                    )
                    ForEach(section.students, id: \.id) { student in
                        BulkRubricStudentValuesRow(
                            studentId: student.id,
                            rubric: rubric,
                            selectedLevels: cache.levels(for: student.id),
                            score: cache.score(for: student.id),
                            isInjured: isStudentInjured(student, cache: cache),
                            aiSuggestions: suggestionsByStudent[student.id] ?? [:],
                            focusedCriterionId: focusedBulkStudentId == student.id ? focusedBulkCriterionId : nil,
                            canPaste: canPaste,
                            isSavingInjury: savingInjuryStudentIds.contains(student.id),
                            metrics: metrics,
                            height: rowHeight,
                            actions: rowActions
                        )
                        .equatable()
                    }
                }
            } else {
                ForEach(state.students, id: \.id) { student in
                    BulkRubricStudentValuesRow(
                        studentId: student.id,
                        rubric: rubric,
                        selectedLevels: cache.levels(for: student.id),
                        score: cache.score(for: student.id),
                        isInjured: isStudentInjured(student, cache: cache),
                        aiSuggestions: suggestionsByStudent[student.id] ?? [:],
                        focusedCriterionId: focusedBulkStudentId == student.id ? focusedBulkCriterionId : nil,
                        canPaste: canPaste,
                        isSavingInjury: savingInjuryStudentIds.contains(student.id),
                        metrics: metrics,
                        height: rowHeight,
                        actions: rowActions
                    )
                    .equatable()
                }
            }
        }
        .frame(
            minWidth: metrics.needsHorizontalScroll ? metrics.rightPaneContentWidth : nil,
            maxWidth: metrics.needsHorizontalScroll ? nil : .infinity,
            alignment: .leading
        )
    }

    private func rightTeamHeaderRow(
        section: BulkRubricGroupSection,
        rubric: RubricDetail,
        metrics: BulkRubricTableMetrics,
        height: CGFloat
    ) -> some View {
        let teamStudentIds = Set(section.students.map(\.id))
        return HStack(alignment: .center, spacing: metrics.columnSpacing) {
            ForEach(rubric.criteria, id: \.criterion.id) { criterion in
                Group {
                    if !criterion.levels.isEmpty {
                        applyTeamMenu(
                            for: criterion,
                            teamName: section.title,
                            studentIds: teamStudentIds
                        )
                    } else {
                        Color.clear
                    }
                }
                .frame(width: metrics.criterionWidth, alignment: .leading)
            }
            Color.clear.frame(width: metrics.scoreWidth, height: height)
            Color.clear.frame(width: metrics.actionsWidth, height: height)
        }
        .padding(.leading, metrics.leadingRightPadding)
        .padding(.trailing, metrics.trailingPadding)
        .frame(height: height, alignment: .center)
        .frame(maxWidth: metrics.needsHorizontalScroll ? nil : .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(EvaluationDesign.accent.opacity(0.08))
        )
    }

    private func studentColumnHeader(
        width: CGFloat,
        height: CGFloat,
        showsTrailingDivider: Bool
    ) -> some View {
        Text("Estudiante")
            .scaledSystemFont(size: 11, weight: .black, design: .rounded)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .frame(width: width, height: height, alignment: .leading)
            .background(appCardBackground(for: colorScheme).opacity(0.96))
            .overlay(alignment: .trailing) {
                if showsTrailingDivider {
                    Rectangle()
                        .fill(EvaluationDesign.border.opacity(0.85))
                        .frame(width: 1)
                }
            }
    }

    private func rightColumnsHeader(
        rubric: RubricDetail,
        hasStudents: Bool,
        metrics: BulkRubricTableMetrics,
        height: CGFloat
    ) -> some View {
        HStack(alignment: .center, spacing: metrics.columnSpacing) {
            ForEach(rubric.criteria, id: \.criterion.id) { criterion in
                VStack(alignment: .leading, spacing: 4) {
                    Text(criterion.criterion.description_)
                        .scaledSystemFont(size: 11, weight: .bold, design: .rounded)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(criterion.criterion.description_)

                    if hasStudents && !criterion.levels.isEmpty {
                        applyAllColumnMenu(for: criterion)
                    }
                }
                .frame(width: metrics.criterionWidth, alignment: .leading)
            }

            Text("Nota")
                .scaledSystemFont(size: 11, weight: .black, design: .rounded)
                .foregroundStyle(.secondary)
                .frame(width: metrics.scoreWidth, alignment: .center)

            Text("Acciones")
                .scaledSystemFont(size: 11, weight: .black, design: .rounded)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(width: metrics.actionsWidth, alignment: .center)
        }
        .padding(.leading, metrics.leadingRightPadding)
        .padding(.trailing, metrics.trailingPadding)
        .frame(height: height, alignment: .center)
        .frame(maxWidth: metrics.needsHorizontalScroll ? nil : .infinity, alignment: .leading)
        .background(appCardBackground(for: colorScheme).opacity(0.96))
    }

    private func applyAllColumnMenu(for criterion: RubricCriterionWithLevels) -> some View {
        Menu {
            ForEach(Array(criterion.levels.enumerated()), id: \.element.id) { index, level in
                Button {
                    pendingColumnApply = BulkColumnApplyRequest(
                        criterionId: criterion.criterion.id,
                        criterionTitle: criterion.criterion.description_,
                        levelId: level.id,
                        levelPosition: index + 1,
                        levelName: level.name
                    )
                } label: {
                    Text("\(index + 1) · \(level.name)")
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.down.to.line.compact")
                    .font(.caption2.weight(.bold))
                Text("Para todos…")
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(EvaluationDesign.accent)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                Capsule(style: .continuous)
                    .fill(EvaluationDesign.accent.opacity(0.10))
            )
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .help("Aplicar la misma valoración a todo el grupo en este criterio")
        .accessibilityLabel("Poner a todos: \(criterion.criterion.description_)")
    }

    private func applyTeamMenu(
        for criterion: RubricCriterionWithLevels,
        teamName: String,
        studentIds: Set<Int64>
    ) -> some View {
        Menu {
            ForEach(Array(criterion.levels.enumerated()), id: \.element.id) { index, level in
                Button {
                    pendingColumnApply = BulkColumnApplyRequest(
                        criterionId: criterion.criterion.id,
                        criterionTitle: criterion.criterion.description_,
                        levelId: level.id,
                        levelPosition: index + 1,
                        levelName: level.name,
                        targetGroupName: teamName,
                        targetStudentIds: studentIds
                    )
                } label: {
                    Text("\(index + 1) · \(level.name)")
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "person.2.fill")
                    .font(.caption2.weight(.bold))
                Text("Aplicar…")
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(EvaluationDesign.accent)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                Capsule(style: .continuous)
                    .fill(EvaluationDesign.accent.opacity(0.12))
            )
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .help("Aplicar la misma valoración al equipo \(teamName) en este criterio")
        .accessibilityLabel("Aplicar al equipo \(teamName): \(criterion.criterion.description_)")
    }

    @MainActor
    private func applyLevelToColumn(
        _ request: BulkColumnApplyRequest,
        state: BulkRubricEvaluationUiState,
        overwrite: Bool
    ) {
        let cache = currentCache()
        let scopedStudents = request.targetStudentIds.map { ids in
            state.students.filter { ids.contains($0.id) }
        } ?? state.students
        var appliedCount = 0
        for student in scopedStudents {
            let existing = cache?.selectedLevelId(studentId: student.id, criterionId: request.criterionId)
            if overwrite || existing == nil {
                let cellKey = BulkRubricCellKey(studentId: student.id, criterionId: request.criterionId)
                aiSuggestionsByCell.removeValue(forKey: cellKey)
                bridge.bulkSelectLevel(
                    studentId: student.id,
                    criterionId: request.criterionId,
                    levelId: request.levelId
                )
                appliedCount += 1
            }
        }
        pendingColumnApply = nil
        if appliedCount > 0 {
            AppleInteractionFeedback.play(.success)
        }
    }

    private func workGroupSections(for state: BulkRubricEvaluationUiState) -> [BulkRubricGroupSection] {
        guard let data = bridge.notebookState as? NotebookUiStateData,
              data.sheet.classId == state.classId else {
            return []
        }
        let mode = groupByWorkGroupMode == NotebookWorkGroupPolicy.modeNone
            ? NotebookWorkGroupPolicy.modeGeneral
            : groupByWorkGroupMode
        let activeGroups = NotebookWorkGroupPolicy.activeGroups(
            groups: data.sheet.workGroups,
            members: data.sheet.workGroupMembers,
            tabs: data.sheet.tabs,
            activeTabId: state.tabId,
            mode: mode
        )
        guard !activeGroups.isEmpty else { return [] }

        var assignedIds = Set<Int64>()
        var sections: [BulkRubricGroupSection] = []
        let sortedByName: (Student, Student) -> Bool = { lhs, rhs in
            let leftName = "\(lhs.lastName) \(lhs.firstName)"
            let rightName = "\(rhs.lastName) \(rhs.firstName)"
            return leftName.localizedStandardCompare(rightName) == .orderedAscending
        }

        for group in activeGroups {
            let memberIds = NotebookWorkGroupPolicy.memberIds(
                group: group,
                members: data.sheet.workGroupMembers
            )
            let members = state.students
                .filter { memberIds.contains($0.id) && !assignedIds.contains($0.id) }
                .sorted(by: sortedByName)
            guard !members.isEmpty else { continue }
            members.forEach { assignedIds.insert($0.id) }
            sections.append(
                BulkRubricGroupSection(
                    id: "group-\(group.id)",
                    title: group.name,
                    students: members
                )
            )
        }

        guard !sections.isEmpty else { return [] }

        let ungrouped = state.students
            .filter { !assignedIds.contains($0.id) }
            .sorted(by: sortedByName)
        if !ungrouped.isEmpty {
            sections.append(
                BulkRubricGroupSection(
                    id: "ungrouped",
                    title: "Sin equipo",
                    students: ungrouped
                )
            )
        }
        return sections
    }

    /// Acciones de las celdas. Reciben ids y leen el estado al ejecutarse, así que
    /// una fila que no se redibuja (por `Equatable`) nunca actúa con datos viejos.
    private var bulkCellActions: BulkRubricCellActions {
        BulkRubricCellActions(
            selectLevel: { studentId, criterionId, levelId in
                focusedBulkStudentId = studentId
                focusedBulkCriterionId = criterionId
                bridge.bulkSelectLevel(studentId: studentId, criterionId: criterionId, levelId: levelId)
            },
            focusCell: { studentId, criterionId in
                focusedBulkStudentId = studentId
                focusedBulkCriterionId = criterionId
            },
            hoverLevel: { level, studentId, criterionId, isHovering in
                if isHovering {
                    scheduleLevelPopover(for: level, studentId: studentId, criterionId: criterionId)
                } else {
                    cancelLevelPopover(for: level)
                }
            },
            longPressLevel: { level, studentId, criterionId in
                activePopoverStudentId = studentId
                activePopoverCriterionId = criterionId
                activePopoverLevel = level
                #if canImport(UIKit)
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                #endif
            }
        )
    }

    private var bulkRowActions: BulkRubricRowActions {
        BulkRubricRowActions(
            cell: bulkCellActions,
            openFamilyReport: { familyReportStudentId = $0 },
            toggleInjury: { toggleInjury(studentId: $0) },
            copyAssessment: { bridge.bulkCopyAssessment(studentId: $0) },
            pasteAssessment: { bridge.bulkPasteAssessment(studentId: $0) }
        )
    }

    /// Lesión desde el menú de la fila: alumno, grupo y caché del estado actual.
    private func toggleInjury(studentId: Int64) {
        guard let state = bridge.bulkRubricEvaluationState,
              let student = state.students.first(where: { $0.id == studentId }),
              let cache = currentCache() else { return }
        Task { await toggleInjuryStatus(for: student, classId: state.classId, cache: cache) }
    }

    private func scheduleLevelPopover(
        for level: RubricLevel,
        studentId: Int64,
        criterionId: Int64
    ) {
        levelHoverTask?.cancel()
        levelHoverTask = Task {
            do {
                try await Task.sleep(nanoseconds: 600_000_000)
                await MainActor.run {
                    withAnimation(uiFeatureFlags.interactionAnimation) {
                        activePopoverStudentId = studentId
                        activePopoverCriterionId = criterionId
                        activePopoverLevel = level
                    }
                }
            } catch {}
        }
    }

    private func cancelLevelPopover(for level: RubricLevel) {
        levelHoverTask?.cancel()
        guard activePopoverLevel?.id == level.id else { return }
        withAnimation(uiFeatureFlags.interactionAnimation) {
            activePopoverLevel = nil
            activePopoverStudentId = nil
            activePopoverCriterionId = nil
        }
    }

    private func activePopoverSuggestion(for level: RubricLevel) -> RubricSelfAssessmentCriterionSuggestion? {
        guard let studentId = activePopoverStudentId,
              let criterionId = activePopoverCriterionId else {
            return nil
        }
        let key = BulkRubricCellKey(studentId: studentId, criterionId: criterionId)
        guard let suggestion = aiSuggestionsByCell[key],
              suggestion.suggestedLevelId == level.id else {
            return nil
        }
        return suggestion
    }

    private func rowActionButton(
        title: String,
        systemImage: String,
        tint: Color,
        isEnabled: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .scaledSystemFont(size: 13, weight: .bold)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge) // marco fijo: crece hasta donde cabe
                .foregroundStyle(isEnabled ? tint : .secondary.opacity(0.35))
                .frame(width: 34, height: 34)
                .background(
                    Circle()
                        .fill(isEnabled ? tint.opacity(0.12) : Color(.systemFill).opacity(0.25))
                )
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityLabel(title)
        .help(title)
    }

    @ViewBuilder
    private func hardwareKeyboardShortcuts(
        state: BulkRubricEvaluationUiState,
        rubric: RubricDetail
    ) -> some View {
        Group {
            Button("Guardar rúbrica masiva") {
                bridge.bulkSaveAll()
            }
            .keyboardShortcut("s", modifiers: [.command])

            Button("Cerrar rúbrica masiva") {
                bridge.closeBulkRubricEvaluation()
                dismiss()
            }
            .keyboardShortcut(.cancelAction)

            ForEach(1...5, id: \.self) { position in
                Button("Nivel \(position)") {
                    selectFocusedLevel(position: position, state: state, rubric: rubric)
                }
                .keyboardShortcut(KeyEquivalent(Character("\(position)")), modifiers: [])
            }
        }
        .frame(width: 0, height: 0)
        .opacity(0.001)
        .accessibilityHidden(true)
    }

    #if os(macOS)
    private func moveFocusedCell(
        direction: MoveCommandDirection,
        state: BulkRubricEvaluationUiState,
        rubric: RubricDetail
    ) {
        guard !state.students.isEmpty, !rubric.criteria.isEmpty else { return }
        let studentIds = state.students.map(\.id)
        let criterionIds = rubric.criteria.map { $0.criterion.id }
        let currentStudentIndex = focusedBulkStudentId.flatMap { studentIds.firstIndex(of: $0) } ?? 0
        let currentCriterionIndex = focusedBulkCriterionId.flatMap { criterionIds.firstIndex(of: $0) } ?? 0

        let nextStudentIndex: Int
        let nextCriterionIndex: Int
        switch direction {
        case .up:
            nextStudentIndex = max(0, currentStudentIndex - 1)
            nextCriterionIndex = currentCriterionIndex
        case .down:
            nextStudentIndex = min(studentIds.count - 1, currentStudentIndex + 1)
            nextCriterionIndex = currentCriterionIndex
        case .left:
            nextStudentIndex = currentStudentIndex
            nextCriterionIndex = max(0, currentCriterionIndex - 1)
        case .right:
            nextStudentIndex = currentStudentIndex
            nextCriterionIndex = min(criterionIds.count - 1, currentCriterionIndex + 1)
        @unknown default:
            nextStudentIndex = currentStudentIndex
            nextCriterionIndex = currentCriterionIndex
        }

        focusedBulkStudentId = studentIds[nextStudentIndex]
        focusedBulkCriterionId = criterionIds[nextCriterionIndex]
    }
    #endif

    private func selectFocusedLevel(
        position: Int,
        state: BulkRubricEvaluationUiState,
        rubric: RubricDetail
    ) {
        guard !state.students.isEmpty, !rubric.criteria.isEmpty else { return }
        let studentId = focusedBulkStudentId ?? state.students.first?.id
        let criterion = focusedBulkCriterionId.flatMap { criterionId in
            rubric.criteria.first { $0.criterion.id == criterionId }
        } ?? rubric.criteria.first
        guard let studentId,
              let criterion,
              criterion.levels.indices.contains(position - 1) else { return }
        focusedBulkStudentId = studentId
        focusedBulkCriterionId = criterion.criterion.id
        bridge.bulkSelectLevel(
            studentId: studentId,
            criterionId: criterion.criterion.id,
            levelId: criterion.levels[position - 1].id
        )
    }

    private func injuredSidebar(state: BulkRubricEvaluationUiState) -> some View {
        let injuredStudents = injuredStudents(for: state)
        return NotebookSurface(cornerRadius: RubricsStyle.cardRadius, fill: NotebookStyle.surface, padding: 16) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    EvaluationChip(
                        label: "Lesionados",
                        systemImage: "cross.case.fill",
                        tint: EvaluationDesign.danger,
                        isDestructive: true
                    )
                    Spacer()
                    Text("\(injuredStudents.count)")
                        .scaledSystemFont(size: 14, weight: .black, design: .rounded)
                        .foregroundStyle(EvaluationDesign.danger)
                }

                if injuredStudents.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "person.crop.circle.badge.checkmark")
                            .scaledSystemFont(size: 28, weight: .semibold)
                            .foregroundStyle(.secondary.opacity(0.4))
                        Text("No hay alumnos lesionados")
                            .scaledSystemFont(size: 14, weight: .medium)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 280)
                } else {
                    VStack(spacing: 12) {
                        ForEach(injuredStudents, id: \.id) { student in
                            HStack(spacing: 12) {
                                EvaluationAvatar(initials: initials(for: student), tint: EvaluationDesign.danger)

                                VStack(alignment: .leading, spacing: 4) {
                                    Text(student.firstName + " " + student.lastName)
                                        .scaledSystemFont(size: 15, weight: .bold, design: .rounded)
                                        .foregroundStyle(.primary)
                                    Text("Necesita revisión")
                                        .scaledSystemFont(size: 12, weight: .medium)
                                        .foregroundStyle(.secondary)
                                }

                                Spacer()
                                Button {
                                    Task {
                                        guard let cache = currentCache() else { return }
                                        await toggleInjuryStatus(for: student, classId: state.classId, cache: cache)
                                    }
                                } label: {
                                    Image(systemName: "heart.slash")
                                        .foregroundStyle(EvaluationDesign.danger)
                                }
                                .buttonStyle(.plain)
                                .disabled(savingInjuryStudentIds.contains(student.id))
                                .accessibilityLabel("Quitar de lesionados a \(student.firstName) \(student.lastName)")
                            }
                            .padding(16)
                            .background(appCardBackground(for: colorScheme), in: RoundedRectangle(cornerRadius: EvaluationDesign.innerRadius, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: EvaluationDesign.innerRadius, style: .continuous)
                                    .stroke(EvaluationDesign.danger.opacity(0.10), lineWidth: 1)
                            )
                        }
                    }
                }
            }
        }
    }

    private func isStudentInjured(_ student: Student, cache: BulkRubricEvaluationCache) -> Bool {
        localInjuryStatuses[student.id] ?? cache.injuredStudentIds.contains(student.id)
    }

    private func injuredStudents(for state: BulkRubricEvaluationUiState) -> [Student] {
        state.students.filter { student in
            localInjuryStatuses[student.id] ?? state.injuredStudents.contains { $0.id == student.id }
        }
    }

    @MainActor
    private func toggleInjuryStatus(
        for student: Student,
        classId: Int64,
        cache: BulkRubricEvaluationCache
    ) async {
        let previousValue = isStudentInjured(student, cache: cache)
        let newValue = !previousValue
        localInjuryStatuses[student.id] = newValue
        savingInjuryStudentIds.insert(student.id)
        defer { savingInjuryStudentIds.remove(student.id) }

        do {
            try await bridge.updateStudentInjuryStatus(
                studentId: student.id,
                isInjured: newValue,
                classId: classId
            )
            bridge.status = newValue ? "Alumno marcado con lesión." : "Lesión retirada."
        } catch {
            localInjuryStatuses[student.id] = previousValue
            bridge.status = "No se pudo actualizar la lesión: \(error.localizedDescription)"
        }
    }

    private func className(for state: BulkRubricEvaluationUiState) -> String {
        watchedBridge.classes.first(where: { $0.id == state.classId })?.name ?? "Clase"
    }

    private func initials(for student: Student) -> String {
        let first = student.firstName.prefix(1)
        let last = student.lastName.prefix(1)
        return String(first + last)
    }

    // MARK: - Autocompletado desde Autoevaluación (Apple Intelligence + Fallback)

    @MainActor
    private func refreshSelfAssessmentSources(state: BulkRubricEvaluationUiState) async {
        guard state.classId > 0 else { return }
        let sources = await bridge.listSelfAssessmentSourceOptions(
            classId: state.classId,
            rubricColumnId: state.columnId,
            rubricTabId: state.tabId,
            students: state.students
        )
        selfAssessmentSources = sources
        if selectedSelfAssessmentColumnId.isEmpty || !sources.contains(where: { $0.columnId == selectedSelfAssessmentColumnId }) {
            selectedSelfAssessmentColumnId = sources.first?.columnId ?? ""
        }
    }

    @MainActor
    private func runBulkSelfAssessmentAutofill(
        state: BulkRubricEvaluationUiState,
        rubric: RubricDetail
    ) async {
        guard let source = selfAssessmentSources.first(where: { $0.columnId == selectedSelfAssessmentColumnId })
                ?? selfAssessmentSources.first else {
            return
        }
        guard !isRunningSelfAssessmentAutofill else { return }

        aiOrchestrator.prewarmIfUseful(for: .studentInsight)
        let currentAssessments = currentCache()?.assessmentsByStudentId ?? [:]

        let criteriaInputs: [RubricSelfAssessmentCriterionInput] = rubric.criteria.enumerated().map { idx, item in
            let levelInputs: [RubricSelfAssessmentCriterionLevelInput] = item.levels.enumerated().map { lIdx, lvl in
                RubricSelfAssessmentCriterionLevelInput(
                    levelId: lvl.id,
                    position: lIdx + 1,
                    name: lvl.name,
                    points: Int(lvl.points),
                    descriptor: lvl.description_ ?? ""
                )
            }
            return RubricSelfAssessmentCriterionInput(
                criterionId: item.criterion.id,
                position: idx + 1,
                title: item.criterion.description_,
                weight: item.criterion.weight,
                levels: levelInputs
            )
        }

        let targetStudents = state.students.filter { student in
            guard source.respondentStudentIds.contains(student.id) else { return false }
            if autofillOnlyPending {
                let studentMap = currentAssessments[student.id] ?? [:]
                return rubric.criteria.contains { studentMap[$0.criterion.id] == nil }
            }
            return true
        }

        guard !targetStudents.isEmpty else {
            withAnimation(uiFeatureFlags.interactionAnimation) {
                aiLastSummaryMessage = "No hay alumnos con autoevaluación pendiente de aplicar en «\(source.columnTitle)»."
                aiProvenanceLabel = nil
            }
            return
        }

        isRunningSelfAssessmentAutofill = true
        autofillProgressCurrent = 0
        autofillProgressTotal = targetStudents.count
        var undoBuffer: [BulkRubricCellKey: Int64?] = [:]
        var appliedStudentsCount = 0
        var appliedCellsCount = 0
        var usedRealAIInBatch = false

        for student in targetStudents {
            let answers = await bridge.loadSelfAssessmentAnswers(
                classId: state.classId,
                studentId: student.id,
                sourceColumnId: source.columnId
            )
            guard !answers.isEmpty else {
                autofillProgressCurrent += 1
                continue
            }

            let mappingInput = RubricSelfAssessmentMappingInput(
                rubricTitle: rubric.rubric.name,
                sourceInstrumentTitle: source.columnTitle,
                studentName: "\(student.firstName) \(student.lastName)",
                criteria: criteriaInputs,
                answers: answers
            )

            do {
                let answeredEvidence = answers.compactMap { ans -> String? in
                    if let scale = ans.scaleValue {
                        return "\(ans.questionTitle): \(scale)/4"
                    }
                    if let text = ans.textResponse?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                        return "\(ans.questionTitle): \(text)"
                    }
                    return nil
                }
                let generation = try await aiOrchestrator.generateWithTrace(
                    capability: .rubricSelfAssessmentMapping,
                    input: .rubricSelfAssessment(mappingInput),
                    dataSource: source.columnTitle,
                    includedEvidence: Array(answeredEvidence.prefix(8))
                )
                if generation.metadata.audit.usedRealAI {
                    usedRealAIInBatch = true
                }
                if case let .rubricSelfAssessmentMapping(draft) = generation.result {
                    var studentChanged = false
                    let existingStudentLevels = currentCache()?.levels(for: student.id) ?? [:]
                    for suggestion in draft.suggestions {
                        let cellKey = BulkRubricCellKey(studentId: student.id, criterionId: suggestion.criterionId)
                        if autofillOnlyPending, existingStudentLevels[suggestion.criterionId] != nil {
                            continue
                        }
                        if undoBuffer[cellKey] == nil {
                            undoBuffer[cellKey] = existingStudentLevels[suggestion.criterionId]
                        }
                        aiSuggestionsByCell[cellKey] = suggestion
                        bridge.bulkSelectLevel(
                            studentId: student.id,
                            criterionId: suggestion.criterionId,
                            levelId: suggestion.suggestedLevelId
                        )
                        appliedCellsCount += 1
                        studentChanged = true
                    }
                    if studentChanged {
                        appliedStudentsCount += 1
                    }
                }
            } catch {
                aiOrchestrator.recordFailure(error)
            }

            autofillProgressCurrent += 1
        }

        isRunningSelfAssessmentAutofill = false
        if appliedCellsCount > 0 {
            previousLevelsBeforeAutofill = undoBuffer
            aiProvenanceLabel = usedRealAIInBatch ? "Apple Intelligence" : "Reglas locales"
            aiLastSummaryMessage = "Completados \(appliedCellsCount) criterios en \(appliedStudentsCount) alumnos desde «\(source.columnTitle)»."
            AppleInteractionFeedback.play(.success)
        } else {
            aiProvenanceLabel = nil
            aiLastSummaryMessage = "No se encontraron criterios pendientes para rellenar desde «\(source.columnTitle)»."
        }
    }

    @MainActor
    private func revertLastSelfAssessmentAutofill() {
        guard let undoBuffer = previousLevelsBeforeAutofill else { return }
        for (cellKey, previousLevelId) in undoBuffer {
            aiSuggestionsByCell.removeValue(forKey: cellKey)
            if let previousLevelId {
                bridge.bulkSelectLevel(
                    studentId: cellKey.studentId,
                    criterionId: cellKey.criterionId,
                    levelId: previousLevelId
                )
            }
        }
        previousLevelsBeforeAutofill = nil
        aiLastSummaryMessage = "Se han revertido las sugerencias aplicadas."
    }

    private struct BulkRightHorizontalOffsetKey: PreferenceKey {
        static var defaultValue: CGFloat = 0
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
            value = nextValue()
        }
    }
}

/// Acciones de una celda de criterio. Fuera de la comparación de las filas.
private struct BulkRubricCellActions {
    let selectLevel: (_ studentId: Int64, _ criterionId: Int64, _ levelId: Int64) -> Void
    let focusCell: (_ studentId: Int64, _ criterionId: Int64) -> Void
    let hoverLevel: (_ level: RubricLevel, _ studentId: Int64, _ criterionId: Int64, _ isHovering: Bool) -> Void
    let longPressLevel: (_ level: RubricLevel, _ studentId: Int64, _ criterionId: Int64) -> Void
}

/// Acciones del menú de la fila. Reciben el id del alumno.
private struct BulkRubricRowActions {
    let cell: BulkRubricCellActions
    let openFamilyReport: (_ studentId: Int64) -> Void
    let toggleInjury: (_ studentId: Int64) -> Void
    let copyAssessment: (_ studentId: Int64) -> Void
    let pasteAssessment: (_ studentId: Int64) -> Void
}

/// Misma rúbrica: primero por identidad (barato) y si no, igualdad Kotlin.
private func bulkSameRubric(_ lhs: RubricDetail, _ rhs: RubricDetail) -> Bool {
    lhs === rhs || lhs == rhs
}

/// Envoltorio sobre `RubricsStyle.levelColor(points:maxPoints:)` que
/// resuelve `maxPoints` a partir del criterio — la lógica de bandas (y por
/// qué no es `gradeColor`) vive en `RubricsStyle`, compartida con la
/// evaluación individual.
private func bulkRubricLevelColor(for level: RubricLevel?, in criterion: RubricCriterionWithLevels) -> Color {
    guard let level else { return EvaluationDesign.accent }
    let maxPoints = criterion.levels.map(\.points).max() ?? 0
    return RubricsStyle.levelColor(points: Double(level.points), maxPoints: Double(maxPoints))
}

private func bulkRubricStatusDotColor(isInjured: Bool, pendingCount: Int) -> Color {
    if isInjured {
        return EvaluationDesign.danger
    } else if pendingCount > 0 {
        return Color.gray.opacity(0.5)
    } else {
        return EvaluationDesign.success
    }
}

private struct BulkRubricGroupSection: Identifiable {
    let id: String
    let title: String
    let students: [Student]
}

/// Petición para aplicar un mismo nivel a todo el alumnado o a un equipo en un criterio.
private struct BulkColumnApplyRequest: Identifiable {
    let id = UUID()
    let criterionId: Int64
    let criterionTitle: String
    let levelId: Int64
    let levelPosition: Int
    let levelName: String
    let targetGroupName: String?
    let targetStudentIds: Set<Int64>?

    init(
        criterionId: Int64,
        criterionTitle: String,
        levelId: Int64,
        levelPosition: Int,
        levelName: String,
        targetGroupName: String? = nil,
        targetStudentIds: Set<Int64>? = nil
    ) {
        self.criterionId = criterionId
        self.criterionTitle = criterionTitle
        self.levelId = levelId
        self.levelPosition = levelPosition
        self.levelName = levelName
        self.targetGroupName = targetGroupName
        self.targetStudentIds = targetStudentIds
    }
}

/// Métricas adaptativas de la tabla ancha: intenta ajustar todas las columnas al ancho
/// disponible sin scroll horizontal; solo activa scroll cuando los botones bajarían del
/// ancho mínimo táctil.
private struct BulkRubricTableMetrics: Equatable {
    let studentWidth: CGFloat
    let criterionWidth: CGFloat
    let scoreWidth: CGFloat
    let actionsWidth: CGFloat
    let columnSpacing: CGFloat
    let leadingRightPadding: CGFloat
    let trailingPadding: CGFloat
    let needsHorizontalScroll: Bool
    let rightPaneContentWidth: CGFloat

    static func compute(
        availableWidth: CGFloat,
        criteriaCount: Int,
        maxLevelsPerCriterion: Int
    ) -> BulkRubricTableMetrics {
        let count = max(criteriaCount, 1)
        let levels = max(maxLevelsPerCriterion, 1)
        let columnSpacing: CGFloat = 8
        let leadingRightPadding: CGFloat = 8
        let trailingPadding: CGFloat = 12
        let scoreWidth: CGFloat = 60
        let actionsWidth: CGFloat = 52

        let minButtonWidth: CGFloat = levels <= 3 ? 36 : (levels == 4 ? 30 : 28)
        let buttonSpacing: CGFloat = 4
        let cellHorizontalPadding: CGFloat = 12
        let minCriterionWidth: CGFloat = CGFloat(levels) * minButtonWidth
            + CGFloat(max(levels - 1, 0)) * buttonSpacing
            + cellHorizontalPadding
        let maxCriterionWidth: CGFloat = 240

        let rightFixedExtras = leadingRightPadding
            + CGFloat(count + 1) * columnSpacing
            + scoreWidth
            + actionsWidth
            + trailingPadding

        let idealStudentWidth: CGFloat = 196
        let compactStudentWidth: CGFloat = 164

        let widthAtIdeal = (availableWidth - idealStudentWidth - rightFixedExtras) / CGFloat(count)
        let studentWidth: CGFloat
        let criterionWidth: CGFloat
        let needsHorizontalScroll: Bool

        if widthAtIdeal >= minCriterionWidth {
            studentWidth = idealStudentWidth
            criterionWidth = min(maxCriterionWidth, floor(widthAtIdeal))
            needsHorizontalScroll = false
        } else {
            let widthAtCompact = (availableWidth - compactStudentWidth - rightFixedExtras) / CGFloat(count)
            if widthAtCompact >= minCriterionWidth {
                studentWidth = compactStudentWidth
                criterionWidth = min(maxCriterionWidth, floor(widthAtCompact))
                needsHorizontalScroll = false
            } else {
                studentWidth = compactStudentWidth
                criterionWidth = minCriterionWidth
                needsHorizontalScroll = true
            }
        }

        let rightPaneContentWidth = leadingRightPadding
            + CGFloat(count) * criterionWidth
            + CGFloat(count + 1) * columnSpacing
            + scoreWidth
            + actionsWidth
            + trailingPadding

        return BulkRubricTableMetrics(
            studentWidth: studentWidth,
            criterionWidth: criterionWidth,
            scoreWidth: scoreWidth,
            actionsWidth: actionsWidth,
            columnSpacing: columnSpacing,
            leadingRightPadding: leadingRightPadding,
            trailingPadding: trailingPadding,
            needsHorizontalScroll: needsHorizontalScroll,
            rightPaneContentWidth: rightPaneContentWidth
        )
    }
}

/// Celda fija izquierda con el nombre del alumno. Vive fuera del scroll horizontal
/// y mantiene la misma altura que `BulkRubricStudentValuesRow`.
private struct BulkRubricStudentNameRow: View, Equatable {
    let studentId: Int64
    let studentName: String
    let initials: String
    let isInjured: Bool
    let pendingCount: Int
    let width: CGFloat
    let height: CGFloat
    let showsTrailingDivider: Bool

    @Environment(\.colorScheme) private var colorScheme

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.studentId == rhs.studentId
            && lhs.studentName == rhs.studentName
            && lhs.initials == rhs.initials
            && lhs.isInjured == rhs.isInjured
            && lhs.pendingCount == rhs.pendingCount
            && lhs.width == rhs.width
            && lhs.height == rhs.height
            && lhs.showsTrailingDivider == rhs.showsTrailingDivider
    }

    var body: some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: EvaluationDesign.innerRadius,
            bottomLeadingRadius: EvaluationDesign.innerRadius,
            bottomTrailingRadius: 0,
            topTrailingRadius: 0,
            style: .continuous
        )

        HStack(spacing: 10) {
            ZStack(alignment: .bottomTrailing) {
                EvaluationAvatar(initials: initials)

                Circle()
                    .fill(bulkRubricStatusDotColor(isInjured: isInjured, pendingCount: pendingCount))
                    .frame(width: 10, height: 10)
                    .overlay(Circle().stroke(appCardBackground(for: colorScheme), lineWidth: 1.5))
            }

            Text(studentName)
                .scaledSystemFont(size: 13, weight: .bold, design: .rounded)
                .foregroundStyle(.primary)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12)
        .frame(width: width, height: height, alignment: .leading)
        .background(shape.fill(appCardBackground(for: colorScheme)))
        .overlay(
            shape.stroke(
                isInjured ? EvaluationDesign.danger.opacity(0.14) : EvaluationDesign.border,
                lineWidth: 1
            )
        )
        .overlay(alignment: .trailing) {
            if showsTrailingDivider {
                Rectangle()
                    .fill(EvaluationDesign.border.opacity(0.9))
                    .frame(width: 1)
            }
        }
        .shadow(
            color: showsTrailingDivider ? EvaluationDesign.shadow.opacity(0.08) : .clear,
            radius: showsTrailingDivider ? 4 : 0,
            x: showsTrailingDivider ? 2 : 0,
            y: 0
        )
    }
}

/// Parte derecha de la fila de un alumno (criterios, nota y acciones). Solo se redibuja
/// si cambia algo de lo que pinta (todo está en `==`); las acciones quedan fuera.
private struct BulkRubricStudentValuesRow: View, Equatable {
    let studentId: Int64
    let rubric: RubricDetail
    let selectedLevels: [Int64: Int64]
    let score: Double?
    let isInjured: Bool
    let aiSuggestions: [Int64: RubricSelfAssessmentCriterionSuggestion]
    let focusedCriterionId: Int64?
    let canPaste: Bool
    let isSavingInjury: Bool
    let metrics: BulkRubricTableMetrics
    let height: CGFloat
    let actions: BulkRubricRowActions

    @Environment(\.colorScheme) private var colorScheme

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.studentId == rhs.studentId
            && bulkSameRubric(lhs.rubric, rhs.rubric)
            && lhs.selectedLevels == rhs.selectedLevels
            && lhs.score == rhs.score
            && lhs.isInjured == rhs.isInjured
            && lhs.aiSuggestions == rhs.aiSuggestions
            && lhs.focusedCriterionId == rhs.focusedCriterionId
            && lhs.canPaste == rhs.canPaste
            && lhs.isSavingInjury == rhs.isSavingInjury
            && lhs.metrics == rhs.metrics
            && lhs.height == rhs.height
    }

    var body: some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: 0,
            bottomLeadingRadius: 0,
            bottomTrailingRadius: EvaluationDesign.innerRadius,
            topTrailingRadius: EvaluationDesign.innerRadius,
            style: .continuous
        )

        HStack(spacing: metrics.columnSpacing) {
            ForEach(rubric.criteria, id: \.criterion.id) { criterion in
                BulkRubricCriterionCell(
                    studentId: studentId,
                    criterion: criterion,
                    width: metrics.criterionWidth,
                    selectedLevelId: selectedLevels[criterion.criterion.id],
                    aiSuggestion: aiSuggestions[criterion.criterion.id],
                    isFocused: focusedCriterionId == criterion.criterion.id,
                    actions: actions.cell
                )
            }

            BulkRubricScorePill(score: score, width: metrics.scoreWidth)

            Menu {
                Button {
                    actions.openFamilyReport(studentId)
                } label: {
                    Label("Informe familiar PDF…", systemImage: "doc.text.badge.plus")
                }

                Divider()

                Button {
                    actions.toggleInjury(studentId)
                } label: {
                    Label(
                        isInjured ? "Quitar lesión" : "Marcar lesión",
                        systemImage: isInjured ? "heart.slash" : "bandage"
                    )
                }
                .disabled(isSavingInjury)

                Button {
                    actions.copyAssessment(studentId)
                } label: {
                    Label("Copiar evaluación", systemImage: "doc.on.doc")
                }

                Button {
                    actions.pasteAssessment(studentId)
                } label: {
                    Label("Pegar evaluación", systemImage: "doc.on.clipboard")
                }
                .disabled(!canPaste)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .scaledSystemFont(size: 18, weight: .medium)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge) // marco fijo: crece hasta donde cabe
                    .foregroundStyle(.secondary)
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Acciones de la fila")
            .frame(width: metrics.actionsWidth, alignment: .center)
        }
        .padding(.leading, metrics.leadingRightPadding)
        .padding(.trailing, metrics.trailingPadding)
        .frame(height: height, alignment: .center)
        .frame(maxWidth: metrics.needsHorizontalScroll ? nil : .infinity, alignment: .leading)
        .background(
            shape
                .fill(appCardBackground(for: colorScheme))
                .overlay(
                    shape.stroke(
                        isInjured ? EvaluationDesign.danger.opacity(0.14) : EvaluationDesign.border,
                        lineWidth: 1
                    )
                )
        )
    }
}

/// Fila de un alumno para un criterio en el diseño estrecho (por criterio).
private struct BulkRubricCompactRow: View, Equatable {
    let studentId: Int64
    let studentName: String
    let isInjured: Bool
    let pendingCount: Int
    let score: Double?
    let rubric: RubricDetail
    let criterion: RubricCriterionWithLevels
    let selectedLevelId: Int64?
    let aiSuggestion: RubricSelfAssessmentCriterionSuggestion?
    let isFocused: Bool
    let cellActions: BulkRubricCellActions
    let openFamilyReport: (_ studentId: Int64) -> Void

    @Environment(\.colorScheme) private var colorScheme

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.studentId == rhs.studentId
            && lhs.studentName == rhs.studentName
            && lhs.isInjured == rhs.isInjured
            && lhs.pendingCount == rhs.pendingCount
            && lhs.score == rhs.score
            // El criterio sale de la rúbrica: misma rúbrica y mismo id, mismo criterio.
            && bulkSameRubric(lhs.rubric, rhs.rubric)
            && lhs.criterion.criterion.id == rhs.criterion.criterion.id
            && lhs.selectedLevelId == rhs.selectedLevelId
            && lhs.aiSuggestion == rhs.aiSuggestion
            && lhs.isFocused == rhs.isFocused
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            HStack(spacing: 8) {
                Circle()
                    .fill(bulkRubricStatusDotColor(isInjured: isInjured, pendingCount: pendingCount))
                    .frame(width: 8, height: 8)

                Text(studentName)
                    .font(.subheadline.weight(.bold))
                    .lineLimit(1)

                Spacer(minLength: 4)

                BulkRubricScorePill(score: score, width: 44)
                    .contextMenu {
                        Button {
                            openFamilyReport(studentId)
                        } label: {
                            Label("Informe familiar PDF…", systemImage: "doc.text.badge.plus")
                        }
                    }
            }
            .frame(width: 160, alignment: .leading)

            BulkRubricCriterionCell(
                studentId: studentId,
                criterion: criterion,
                width: 220,
                selectedLevelId: selectedLevelId,
                aiSuggestion: aiSuggestion,
                isFocused: isFocused,
                actions: cellActions
            )
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: EvaluationDesign.innerRadius, style: .continuous)
                .fill(appCardBackground(for: colorScheme))
        )
    }
}

/// Celda de un criterio (botones de nivel + nombre del nivel elegido). Vive dentro
/// de las filas `Equatable`: todo lo que pinta llega como parámetro.
private struct BulkRubricCriterionCell: View {
    let studentId: Int64
    let criterion: RubricCriterionWithLevels
    let width: CGFloat
    let selectedLevelId: Int64?
    let aiSuggestion: RubricSelfAssessmentCriterionSuggestion?
    let isFocused: Bool
    let actions: BulkRubricCellActions

    var body: some View {
        let criterionId = criterion.criterion.id
        let selectedLevel = criterion.levels.first { $0.id == selectedLevelId }
        let isAISuggestedSelection = aiSuggestion != nil && aiSuggestion?.suggestedLevelId == selectedLevelId

        VStack(spacing: 4) {
            HStack(spacing: 4) {
                ForEach(Array(criterion.levels.enumerated()), id: \.element.id) { index, level in
                    let isSelected = selectedLevelId == level.id
                    let tint = bulkRubricLevelColor(for: level, in: criterion)

                    Button {
                        actions.selectLevel(studentId, criterionId, level.id)
                    } label: {
                        HStack(spacing: 2) {
                            if isSelected {
                                Image(systemName: "checkmark")
                                    .scaledSystemFont(size: 9, weight: .black)
                            }
                            Text("\(index + 1)")
                                .font(.subheadline.weight(.bold))
                                .monospacedDigit()
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                        .foregroundStyle(isSelected ? contrastingTextColor(for: tint) : .primary)
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(isSelected ? tint : Color.clear)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(isSelected ? tint : EvaluationDesign.border, lineWidth: 1)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(criterion.criterion.description_), \(level.name), nivel \(index + 1)")
                    .accessibilityValue(isAISuggestedSelection && isSelected ? "Sugerido desde autoevaluación" : "")
                    .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                    .help(Self.levelHelpText(level, suggestion: isSelected ? aiSuggestion : nil))
                    .onHover { isHovering in
                        actions.hoverLevel(level, studentId, criterionId, isHovering)
                    }
                    .simultaneousGesture(
                        LongPressGesture(minimumDuration: 0.5)
                            .onEnded { _ in
                                actions.longPressLevel(level, studentId, criterionId)
                            }
                    )
                }
            }

            // Reserva altura constante de una línea para evitar saltos entre filas
            // y mantener la alineación exacta con la columna fija de alumnado.
            HStack(spacing: 4) {
                if isAISuggestedSelection {
                    Image(systemName: "sparkles")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(EvaluationDesign.accent)
                        .accessibilityHidden(true)
                }
                Text(selectedLevel?.name ?? " ")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(bulkRubricLevelColor(for: selectedLevel, in: criterion))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .opacity(selectedLevel == nil ? 0 : 1)
            .accessibilityHidden(selectedLevel == nil)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
        .frame(width: width)
        .contentShape(RoundedRectangle(cornerRadius: RubricsStyle.rowRadius, style: .continuous))
        .onTapGesture {
            actions.focusCell(studentId, criterionId)
        }
        .background(
            RoundedRectangle(cornerRadius: RubricsStyle.rowRadius, style: .continuous)
                .fill(selectedLevel == nil ? Color.clear : bulkRubricLevelColor(for: selectedLevel, in: criterion).opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: RubricsStyle.rowRadius, style: .continuous)
                .stroke(isFocused ? EvaluationDesign.accent.opacity(0.65) : Color.clear, lineWidth: 2)
        )
    }

    private static func levelHelpText(_ level: RubricLevel, suggestion: RubricSelfAssessmentCriterionSuggestion? = nil) -> String {
        let description = level.description_?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let base = description.isEmpty ? level.name : "\(level.name): \(description)"
        guard let suggestion else { return base }
        return "\(base)\n✨ Autoevaluación: \(suggestion.rationale)"
    }
}

/// Nota compacta con separador decimal localizado (coma en es-ES), coherente
/// con el resto de la app; `String(format: "%.1f")` forzaba siempre el punto.
private struct BulkRubricScorePill: View {
    let score: Double?
    let width: CGFloat

    private static let formatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 1
        formatter.maximumFractionDigits = 1
        return formatter
    }()

    var body: some View {
        let scoreText = score.map {
            Self.formatter.string(from: NSNumber(value: $0)) ?? String(format: "%.1f", $0)
        } ?? "—"
        let tint = score.map { RubricsStyle.gradeColor(forScoreOutOfTen: $0) }

        Text(scoreText)
            .scaledSystemFont(size: 20, weight: .black, design: .rounded)
            .foregroundStyle(tint ?? .secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .frame(width: width, alignment: .center)
    }
}

private struct BulkHoveredLevelKey: Hashable {
    let studentId: Int64
    let criterionId: Int64
    let levelId: Int64
}

private struct BulkRubricCellKey: Hashable {
    let studentId: Int64
    let criterionId: Int64
}

/// Guarda la última caché y el estado del que salió. Los estados Kotlin son
/// inmutables: mismo objeto, mismo contenido; un estado nuevo la invalida.
@MainActor
private final class BulkRubricSnapshotMemo: ObservableObject {
    private var lastState: BulkRubricEvaluationUiState?
    private var lastCache: BulkRubricEvaluationCache?

    func cache(
        for state: BulkRubricEvaluationUiState,
        rubric: RubricDetail,
        bridge: KmpBridge
    ) -> BulkRubricEvaluationCache {
        if let lastCache, lastState === state {
            return lastCache
        }
        let cache = BulkRubricEvaluationCache(
            state: state,
            rubric: rubric,
            assessments: bridge.bulkAssessmentSnapshot(from: state),
            scores: bridge.bulkScoreSnapshot(from: state)
        )
        lastState = state
        lastCache = cache
        return cache
    }
}

private struct BulkRubricEvaluationCache {
    let assessmentsByStudentId: [Int64: [Int64: Int64]]
    private let scores: [Int64: Double]
    private let criteriaCount: Int
    private let completedCriteriaCountByStudentId: [Int64: Int]
    let injuredStudentIds: Set<Int64>

    var totalPendingCriteria: Int {
        completedCriteriaCountByStudentId.keys.reduce(0) { total, studentId in
            total + pendingCriteriaCount(for: studentId)
        }
    }

    init(
        state: BulkRubricEvaluationUiState,
        rubric: RubricDetail,
        assessments: [Int64: [Int64: Int64]],
        scores: [Int64: Double]
    ) {
        criteriaCount = rubric.criteria.count
        var completedCriteriaCountByStudentId: [Int64: Int] = [:]

        for student in state.students {
            completedCriteriaCountByStudentId[student.id] = 0
        }

        for (studentId, studentMap) in assessments {
            var completedCount = completedCriteriaCountByStudentId[studentId] ?? 0
            completedCount += studentMap.count
            completedCriteriaCountByStudentId[studentId] = min(completedCount, criteriaCount)
        }

        self.assessmentsByStudentId = assessments
        self.scores = scores
        self.completedCriteriaCountByStudentId = completedCriteriaCountByStudentId
        self.injuredStudentIds = Set(state.injuredStudents.map(\.id))
    }

    func selectedLevelId(studentId: Int64, criterionId: Int64) -> Int64? {
        assessmentsByStudentId[studentId]?[criterionId]
    }

    func levels(for studentId: Int64) -> [Int64: Int64] {
        assessmentsByStudentId[studentId] ?? [:]
    }

    func score(for studentId: Int64) -> Double? {
        scores[studentId]
    }

    func pendingCriteriaCount(for studentId: Int64) -> Int {
        max(0, criteriaCount - (completedCriteriaCountByStudentId[studentId] ?? 0))
    }
}

struct RubricLevelDescriptionPopover: View {
    let level: RubricLevel
    var aiSuggestion: RubricSelfAssessmentCriterionSuggestion? = nil
    var aiProvenanceLabel: String? = nil

    private var trimmedDescription: String {
        level.description_?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "info.circle.fill")
                    .scaledSystemFont(size: 16, weight: .bold)
                    .foregroundStyle(EvaluationDesign.accent)

                Text(level.name)
                    .scaledSystemFont(size: 15, weight: .black, design: .rounded)
                    .foregroundStyle(.primary)
                    .lineLimit(2)

                Spacer(minLength: 12)

                Text(RubricsStyle.pointsText(Double(level.points)))
                    .scaledSystemFont(size: 12, weight: .black, design: .rounded)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(EvaluationDesign.accent)
                    )
            }

            Rectangle()
                .fill(NotebookGridStyle.gridLine)
                .frame(height: 1)

            if trimmedDescription.isEmpty {
                Text("Sin descripción adicional para este nivel.")
                    .scaledSystemFont(size: 13, weight: .medium, design: .rounded)
                    .foregroundStyle(.secondary)
            } else {
                Text(trimmedDescription)
                    .scaledSystemFont(size: 13, weight: .medium)
                    .foregroundStyle(.primary)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let aiSuggestion {
                Rectangle()
                    .fill(NotebookGridStyle.gridLine)
                    .frame(height: 1)

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Label("Evidencia de autoevaluación", systemImage: "sparkles")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(EvaluationDesign.accent)

                        Spacer(minLength: 4)

                        if let aiProvenanceLabel {
                            Text(aiProvenanceLabel)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                    }

                    Text(aiSuggestion.rationale)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    if !aiSuggestion.evidenceExcerpt.isEmpty {
                        Text(aiSuggestion.evidenceExcerpt)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(EvaluationDesign.accent.opacity(0.08))
                            )
                    }
                }
            }
        }
        .padding(20)
        .frame(minWidth: 280, maxWidth: 380)
    }
}

private struct BulkRubricSelfAssessmentAutofillSheet: View {
    let rubricName: String
    let sources: [KmpBridge.SelfAssessmentSourceOption]
    @Binding var selectedSourceColumnId: String
    @Binding var onlyPendingCriteria: Bool
    let availability: AppleAIAvailability
    let onConfirm: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    private var selectedSource: KmpBridge.SelfAssessmentSourceOption? {
        sources.first { $0.columnId == selectedSourceColumnId } ?? sources.first
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    AppleAIStatusBadge(
                        state: availability.generationState,
                        message: availability.isAvailable
                            ? "Apple Intelligence analizará las respuestas y sugerirá el nivel más acorde con cada descriptor."
                            : "Se aplicará emparejamiento determinista local sobre los indicadores y reflexiones."
                    )

                    VStack(alignment: .leading, spacing: 12) {
                        Text("Instrumento de origen")
                            .font(.headline)
                            .foregroundStyle(.primary)

                        Text("Elige la autoevaluación o formulario del Cuaderno cuyas respuestas quieres cruzar con «\(rubricName)».")
                            .font(.footnote)
                            .foregroundStyle(.secondary)

                        VStack(spacing: 8) {
                            ForEach(sources) { source in
                                sourceOptionRow(source)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        Text("Modo de aplicación")
                            .font(.headline)
                            .foregroundStyle(.primary)

                        Toggle(isOn: $onlyPendingCriteria) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Completar solo criterios pendientes")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text("Respeta cualquier nivel que ya hayas puntuado manualmente en la tabla.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(16)
                        .background(
                            RoundedRectangle(cornerRadius: RubricsStyle.rowRadius, style: .continuous)
                                .fill(appCardBackground(for: colorScheme))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: RubricsStyle.rowRadius, style: .continuous)
                                .stroke(EvaluationDesign.border, lineWidth: 1)
                        )
                    }
                }
                .padding(24)
            }
            .background(RubricEvaluationBackdrop())
            .navigationTitle("Autocompletar rúbrica")
            .appInlineNavigationBarTitleDisplayMode()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        onConfirm()
                    } label: {
                        Label("Aplicar sugerencias", systemImage: "sparkles")
                    }
                    .disabled(selectedSource == nil || (selectedSource?.respondentCount ?? 0) == 0)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 460)
        #else
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #endif
    }

    private func sourceOptionRow(_ source: KmpBridge.SelfAssessmentSourceOption) -> some View {
        let isSelected = (selectedSource?.columnId == source.columnId)
        return Button {
            selectedSourceColumnId = source.columnId
        } label: {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(isSelected ? EvaluationDesign.accent : .secondary.opacity(0.5))

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(source.columnTitle)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        if source.isSameContextAsRubric {
                            Text("Misma SA")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(EvaluationDesign.accent)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(EvaluationDesign.accent.opacity(0.12))
                                )
                        }
                    }

                    Text("\(source.respondentCount) con respuestas · \(source.itemCount) preguntas")
                        .font(.caption)
                        .foregroundStyle(source.respondentCount > 0 ? .secondary : EvaluationDesign.danger)
                }

                Spacer(minLength: 8)
            }
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: RubricsStyle.rowRadius, style: .continuous)
                    .fill(isSelected ? EvaluationDesign.accent.opacity(0.08) : appCardBackground(for: colorScheme))
            )
            .overlay(
                RoundedRectangle(cornerRadius: RubricsStyle.rowRadius, style: .continuous)
                    .stroke(isSelected ? EvaluationDesign.accent : EvaluationDesign.border, lineWidth: isSelected ? 1.5 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: RubricsStyle.rowRadius, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}
