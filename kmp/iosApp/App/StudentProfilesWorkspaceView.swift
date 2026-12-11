import SwiftUI
import MiGestorKit

enum StudentListSearch {
    static let debounceNanoseconds: UInt64 = 200_000_000

    /// El campo puede ir por delante. La lista solo filtra con el texto ya asentado.
    static func queryForList(liveText: String, settledText: String) -> String {
        settledText.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Filtro de seguimiento
private enum StudentTrackingFilter: String, CaseIterable {
    case todos = "Todos"
    case sinCurso = "Sin curso"
    case seguimiento = "Seguimiento"
    case lesionados = "Lesionados"
    /// «Alumnos invisibles»: sin ningún registro en 14 días lectivos en su grupo.
    case sinMirar = "Sin mirar"
}

struct StudentProfilesWorkspaceView: View {
    let bridge: KmpBridge
    @ObservedObject var studentsBridgeStore: StudentsBridgeStore
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.uiFeatureFlags) private var uiFeatureFlags
    @Binding var selectedClassId: Int64?
    @Binding var selectedStudentId: Int64?
    let onOpenModule: (AppWorkspaceModule, Int64?, Int64?) -> Void

    init(
        bridge: KmpBridge,
        studentsBridgeStore: StudentsBridgeStore,
        selectedClassId: Binding<Int64?>,
        selectedStudentId: Binding<Int64?>,
        onOpenModule: @escaping (AppWorkspaceModule, Int64?, Int64?) -> Void
    ) {
        self.bridge = bridge
        self.studentsBridgeStore = studentsBridgeStore
        self._selectedClassId = selectedClassId
        self._selectedStudentId = selectedStudentId
        self.onOpenModule = onOpenModule
    }

    @State private var searchText = ""
    @State private var debouncedSearchText = ""
    @State private var searchDebounceTask: Task<Void, Never>?
    @State private var trackingFilter: StudentTrackingFilter = .todos
    /// Alumnado «Sin mirar» del grupo elegido (o de todos los grupos sin elegir ninguno).
    @State private var unseenStudentIds: Set<Int64> = []
    /// «Calculando…» o el aviso de error del filtro «Sin mirar».
    @State private var unseenFilterNote: String?
    @ObservedObject private var unseenStore = UnseenStudentsStore.shared
    @State private var profile: KmpBridge.StudentProfileSnapshot?
    @State private var isLoadingProfile = false
    @State private var showFollowUpConfirm = false
    @State private var showIncidentsSheet = false
    @State private var updatingStudentIds: Set<Int64> = []
    @State private var unassignedStudentIds: Set<Int64> = []
    @State private var assigningStudent: Student?
    @State private var loadedProfileStudentId: Int64?
    @State private var supportMeasures: [SupportMeasureRow] = []
    @State private var tutoringSessions: [TutoringSessionRow] = []
    @State private var showSupportMeasureSheet = false
    @State private var showTutoringSheet = false
    @State private var editingTutoringSession: TutoringSessionRow?
    @State private var pendingDeleteTutoringSession: TutoringSessionRow?
    @State private var showBulkImportSheet = false
    @State private var showGroupOverviewSheet = false
    @State private var showWeeklyEmailSheet = false
    @State private var showSexInferenceSheet = false
    @State private var showingEmailFileImporter = false
    @State private var studentEmailImportPreview: AppleStudentEmailImportPreview?
    @State private var emailImportErrorMessage: String?
    @State private var selectedEmailStudent: Student?
    @State private var pendingDeleteStudent: Student?
    @State private var pendingDeleteSupportMeasure: SupportMeasureRow?
    @State private var editingStudent: Student?
    @State private var editingSupportMeasure: SupportMeasureRow?
    @State private var isMultiSelectActive = false
    @State private var selectedStudentIds: Set<Int64> = []
    @State private var assigningMultipleStudents: [Student]?
    @State private var pendingDeleteMultipleStudents: [Student]?

    // MARK: - Computed

    private var filteredStudents: [Student] {
        let query = StudentListSearch.queryForList(liveText: searchText, settledText: debouncedSearchText)
        let base: [Student] = {
            if let _ = selectedClassId {
                return studentsBridgeStore.studentsInClass
            } else {
                return studentsBridgeStore.allStudents
            }
        }()

        let tracked: [Student]
        switch trackingFilter {
        case .todos:
            tracked = base
        case .sinCurso:
            tracked = studentsBridgeStore.allStudents.filter { unassignedStudentIds.contains($0.id) }
        case .seguimiento:
            tracked = base.filter { _ in true } // isFollowUp not on Student model — show all for now
        case .lesionados:
            tracked = base.filter { $0.isInjured }
        case .sinMirar:
            tracked = base.filter { unseenStudentIds.contains($0.id) }
        }

        guard !query.isEmpty else { return tracked }
        return tracked.filter {
            "\($0.firstName) \($0.lastName)".localizedCaseInsensitiveContains(query)
        }
    }

    /// Ids «Sin mirar» del grupo elegido, o de todos los grupos si no hay ninguno elegido.
    /// `nil` si la tarea se canceló (cambio de grupo o de filtro): no se pinta un resultado a medias.
    private func loadUnseenStudentIds() async -> (ids: Set<Int64>, failedGroups: Int)? {
        let classIds = selectedClassId.map { [$0] } ?? studentsBridgeStore.classes.map(\.id)
        var ids = Set<Int64>()
        var failed = 0
        for classId in classIds {
            do {
                ids.formUnion(try await bridge.unseenStudents(classId: classId).unseen.map(\.studentId))
            } catch {
                failed += 1
            }
            if Task.isCancelled { return nil }
        }
        return (ids, failed)
    }

    private func scheduleSearchDebounce() {
        searchDebounceTask?.cancel()
        searchDebounceTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: StudentListSearch.debounceNanoseconds)
            guard !Task.isCancelled else { return }
            debouncedSearchText = searchText
        }
    }

    // MARK: - Body

    var body: some View {
        studentWorkspaceContent
            .reloadOnLanSync(.dashboard) { await reloadProfile() }
            .task {
                await bridge.ensureClassesLoaded()
                await bridge.selectStudentsClass(classId: selectedClassId)
                if selectedStudentId == nil {
                    selectedStudentId = studentsBridgeStore.studentsInClass.first?.id ?? studentsBridgeStore.allStudents.first?.id
                }
                await reloadProfile()
            }
            .appOnChange(of: selectedClassId) { _ in
                selectedStudentIds.removeAll()
                isMultiSelectActive = false
                Task {
                    await bridge.selectStudentsClass(classId: selectedClassId)
                    if selectedStudentId == nil {
                        selectedStudentId = studentsBridgeStore.studentsInClass.first?.id
                    }
                    await reloadProfile()
                }
            }
            .appOnChange(of: selectedStudentId) { _ in
                Task { await reloadProfile() }
            }
            .sheet(isPresented: $showTutoringSheet) {
                if let studentId = selectedStudentId {
                    TutoringSessionFormSheet(studentId: studentId) {
                        Task { await reloadProfile() }
                    }
                    .kmpBridgeEnvironment(bridge)
                }
            }
            .sheet(
                isPresented: Binding(
                    get: { editingTutoringSession != nil },
                    set: { if !$0 { editingTutoringSession = nil } }
                )
            ) {
                if let studentId = selectedStudentId, let editingTutoringSession {
                    TutoringSessionFormSheet(studentId: studentId, existingSession: editingTutoringSession) {
                        Task { await reloadProfile() }
                    }
                    .kmpBridgeEnvironment(bridge)
                }
            }
            .sheet(isPresented: $showSupportMeasureSheet) {
                if let studentId = selectedStudentId {
                    SupportMeasureFormSheet(studentId: studentId) {
                        Task { await reloadProfile() }
                    }
                    .kmpBridgeEnvironment(bridge)
                }
            }
            .sheet(
                isPresented: Binding(
                    get: { editingSupportMeasure != nil },
                    set: { if !$0 { editingSupportMeasure = nil } }
                )
            ) {
                if let studentId = selectedStudentId, let editingSupportMeasure {
                    SupportMeasureFormSheet(studentId: studentId, existingMeasure: editingSupportMeasure) {
                        Task { await reloadProfile() }
                    }
                    .kmpBridgeEnvironment(bridge)
                }
            }
            .sheet(item: $assigningStudent) { student in
                AssignStudentToClassSheet(
                    student: student,
                    availableClasses: studentsBridgeStore.classes
                ) { targetClassId in
                    try await assignStudent(student, toClassId: targetClassId)
                }
            }
            .sheet(
                isPresented: Binding(
                    get: { assigningMultipleStudents != nil },
                    set: { if !$0 { assigningMultipleStudents = nil } }
                )
            ) {
                if let students = assigningMultipleStudents {
                    AssignStudentToClassSheet(
                        students: students,
                        availableClasses: studentsBridgeStore.classes
                    ) { targetClassId in
                        try await assignMultipleStudents(students, toClassId: targetClassId)
                    }
                }
            }
            .sheet(
                isPresented: Binding(
                    get: { editingStudent != nil },
                    set: { if !$0 { editingStudent = nil } }
                )
            ) {
                if let student = editingStudent {
                    StudentEditorSheet(student: student) { firstName, lastName, email, isInjured, sex, birthDate in
                        try await updateStudent(
                            student,
                            firstName: firstName,
                            lastName: lastName,
                            email: email,
                            isInjured: isInjured,
                            sex: sex,
                            birthDate: birthDate
                        )
                    }
                }
            }
            .confirmationDialog(
                "Eliminar alumno",
                isPresented: Binding(
                    get: { pendingDeleteStudent != nil },
                    set: { if !$0 { pendingDeleteStudent = nil } }
                ),
                presenting: pendingDeleteStudent
            ) { student in
                if selectedClassId != nil {
                    Button("Quitar del grupo", role: .destructive) {
                        Task { await removeStudentFromClass(student) }
                    }
                }
                Button("Eliminar de toda la app", role: .destructive) {
                    Task { await deleteStudentEverywhere(student) }
                }
                Button("Cancelar", role: .cancel) {
                    pendingDeleteStudent = nil
                }
            } message: { student in
                if selectedClassId != nil {
                    Text("\(student.firstName) \(student.lastName) tiene evaluaciones, asistencia y medidas vinculadas. Elige si quieres quitarlo solo de este grupo o eliminarlo por completo de la aplicación.")
                } else {
                    Text("Se eliminará a \(student.firstName) \(student.lastName) y todos sus datos vinculados de forma definitiva en toda la app.")
                }
            }
            .confirmationDialog(
                "Eliminar alumnos seleccionados",
                isPresented: Binding(
                    get: { pendingDeleteMultipleStudents != nil },
                    set: { if !$0 { pendingDeleteMultipleStudents = nil } }
                ),
                presenting: pendingDeleteMultipleStudents
            ) { students in
                if selectedClassId != nil {
                    Button("Quitar \(students.count) alumnos del grupo", role: .destructive) {
                        Task { await removeMultipleStudentsFromClass(students) }
                    }
                }
                Button("Eliminar \(students.count) de toda la app", role: .destructive) {
                    Task { await deleteMultipleStudentsEverywhere(students) }
                }
                Button("Cancelar", role: .cancel) {
                    pendingDeleteMultipleStudents = nil
                }
            } message: { students in
                if selectedClassId != nil {
                    Text("Se han seleccionado \(students.count) alumnos. Elige si deseas quitarlos solo de este grupo o eliminarlos definitivamente de la aplicación.")
                } else {
                    Text("Se eliminarán \(students.count) alumnos y todos sus datos asociados permanentemente de toda la app.")
                }
            }
            .confirmationDialog(
                "Eliminar tutoría",
                isPresented: Binding(
                    get: { pendingDeleteTutoringSession != nil },
                    set: { if !$0 { pendingDeleteTutoringSession = nil } }
                ),
                presenting: pendingDeleteTutoringSession
            ) { session in
                Button("Eliminar la tutoría del \(session.dateDisplay)", role: .destructive) {
                    Task { await deleteTutoringSession(session) }
                }
                Button("Cancelar", role: .cancel) {
                    pendingDeleteTutoringSession = nil
                }
            } message: { _ in
                Text("El acta de la entrevista se elimina de forma permanente.")
            }
            .confirmationDialog(
                "Eliminar medida de apoyo",
                isPresented: Binding(
                    get: { pendingDeleteSupportMeasure != nil },
                    set: { if !$0 { pendingDeleteSupportMeasure = nil } }
                ),
                presenting: pendingDeleteSupportMeasure
            ) { measure in
                Button("Eliminar \(measure.level.displayName) · \(measure.measureType.displayName)", role: .destructive) {
                    Task { await deleteSupportMeasure(measure) }
                }
                Button("Cancelar", role: .cancel) {
                    pendingDeleteSupportMeasure = nil
                }
            } message: { _ in
                Text("Se eliminará este registro por completo. Si solo quieres cerrarla, usa \"Retirar\".")
            }
    }

    @ViewBuilder
    private var studentWorkspaceContent: some View {
        ViewThatFits(in: .horizontal) {
            regularStudentWorkspace
            compactStudentWorkspace
        }
    }

    private var regularStudentWorkspace: some View {
        HStack(spacing: 0) {
            leftColumn
                .frame(minWidth: 290, maxWidth: 330)

            Divider().opacity(0.2)

            rightColumn
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 760)
    }

    private var compactStudentWorkspace: some View {
        VStack(spacing: 16) {
            leftColumn
                .frame(maxWidth: .infinity)
                .frame(minHeight: 360, maxHeight: 520)

            rightColumn
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(16)
        .background(appPageBackground(for: colorScheme))
    }

    // MARK: - Left Column

    private var leftColumn: some View {
        VStack(spacing: 0) {
            // Class picker
            classPickerHeader

            Divider().opacity(0.15)

            // Filters
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    IOSSearchField(text: $searchText, placeholder: "Buscar alumno…")
                        .appOnChange(of: searchText) { _ in
                            scheduleSearchDebounce()
                        }

                    Button(isMultiSelectActive ? "Listo" : "Seleccionar") {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isMultiSelectActive.toggle()
                            if !isMultiSelectActive {
                                selectedStudentIds.removeAll()
                            }
                        }
                    }
                    .font(IOSAppStyle.captionText.weight(.semibold))
                    .buttonStyle(.bordered)
                    .tint(isMultiSelectActive ? IOSAppStyle.info : .secondary)
                    .controlSize(.small)
                }

                Picker("Filtro", selection: $trackingFilter) {
                    ForEach(StudentTrackingFilter.allCases, id: \.self) { filter in
                        Text(filter.rawValue).tag(filter)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .task(id: "\(trackingFilter.rawValue)|\(selectedClassId ?? -1)|\(unseenStore.version)") {
                    guard trackingFilter == .sinMirar else { unseenFilterNote = nil; return }
                    unseenFilterNote = "Calculando…"
                    guard let result = await loadUnseenStudentIds() else { return }
                    unseenStudentIds = result.ids
                    unseenFilterNote = result.failedGroups > 0
                        ? "No se pudo calcular \(result.failedGroups) grupo(s). Vuelve a elegir el filtro para reintentar."
                        : nil
                }
                if let unseenFilterNote {
                    Text(unseenFilterNote)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            if isMultiSelectActive {
                HStack(spacing: 12) {
                    Button(selectedStudentIds.count == filteredStudents.count ? "Deseleccionar todos" : "Todos (\(filteredStudents.count))") {
                        if selectedStudentIds.count == filteredStudents.count {
                            selectedStudentIds.removeAll()
                        } else {
                            selectedStudentIds = Set(filteredStudents.map(\.id))
                        }
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(IOSAppStyle.info)

                    Spacer()

                    Text("\(selectedStudentIds.count) seleccionados")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Color.secondary.opacity(0.08))

                Divider().opacity(0.15)
            } else {
                Divider().opacity(0.15)
            }

            // Student list
            if filteredStudents.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "person.slash")
                        .font(.system(size: 32, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text("Sin alumnos")
                        .font(IOSAppStyle.captionText)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            } else {
                List(filteredStudents, id: \.id) { student in
                    StudentListRow(
                        student: student,
                        isSelected: selectedStudentId == student.id,
                        isUnassigned: unassignedStudentIds.contains(student.id),
                        isMultiSelectActive: isMultiSelectActive,
                        isChecked: selectedStudentIds.contains(student.id),
                        onToggleCheck: {
                            if selectedStudentIds.contains(student.id) {
                                selectedStudentIds.remove(student.id)
                            } else {
                                selectedStudentIds.insert(student.id)
                            }
                        }
                    )
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if isMultiSelectActive {
                            if selectedStudentIds.contains(student.id) {
                                selectedStudentIds.remove(student.id)
                            } else {
                                selectedStudentIds.insert(student.id)
                            }
                            AppleInteractionFeedback.play(.selection)
                        } else {
                            withAnimation(uiFeatureFlags.interactionAnimation) {
                                selectedStudentId = student.id
                            }
                            AppleInteractionFeedback.play(.selection)
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button("Eliminar", role: .destructive) {
                            pendingDeleteStudent = student
                        }
                        .tint(IOSAppStyle.danger)

                        Button(student.isInjured ? "Quitar lesión" : "Lesión") {
                            Task { await toggleInjuryStatus(for: student) }
                        }
                        .tint(.orange)

                        Button("Incidencia") {
                            Task { await registerIncident(for: student) }
                        }
                        .tint(IOSAppStyle.danger)
                    }
                    .swipeActions(edge: .leading, allowsFullSwipe: false) {
                        Button("Editar") {
                            editingStudent = student
                        }
                        .tint(.blue)

                        Button("Asignar curso") {
                            assigningStudent = student
                        }
                        .tint(IOSAppStyle.info)
                    }
                    .contextMenu {
                        Button {
                            editingStudent = student
                        } label: {
                            Label("Editar alumno", systemImage: "pencil")
                        }
                        Button {
                            assigningStudent = student
                        } label: {
                            Label("Asignar a curso...", systemImage: "person.badge.plus")
                        }
                        Divider()
                        Button(role: .destructive) {
                            pendingDeleteStudent = student
                        } label: {
                            Label("Eliminar alumno", systemImage: "trash")
                        }
                    }
                    .disabled(updatingStudentIds.contains(student.id))
                    .listRowInsets(EdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10))
                    .listRowBackground(
                        RoundedRectangle(cornerRadius: IOSAppStyle.innerRadius, style: .continuous)
                            .fill((selectedStudentId == student.id && !isMultiSelectActive)
                                  ? IOSAppStyle.info.opacity(0.10)
                                  : (selectedStudentIds.contains(student.id) && isMultiSelectActive)
                                  ? IOSAppStyle.info.opacity(0.08)
                                  : Color.clear)
                            .padding(.horizontal, 4)
                    )
                    .listRowSeparator(.hidden)
                }
                .listStyle(.plain)
            }

            Divider().opacity(0.15)

            // Batch action bar or footer count
            if isMultiSelectActive && !selectedStudentIds.isEmpty {
                HStack(spacing: 8) {
                    Button {
                        let selected = filteredStudents.filter { selectedStudentIds.contains($0.id) }
                        assigningMultipleStudents = selected
                    } label: {
                        Label("Asignar curso", systemImage: "person.badge.plus")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(IOSAppStyle.info)
                    .controlSize(.small)

                    Spacer()

                    Button(role: .destructive) {
                        let selected = filteredStudents.filter { selectedStudentIds.contains($0.id) }
                        pendingDeleteMultipleStudents = selected
                    } label: {
                        Label("Eliminar", systemImage: "trash")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .tint(IOSAppStyle.danger)
                    .controlSize(.small)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(IOSAppStyle.cardBackground)
            } else {
                Text("\(filteredStudents.count) alumno\(filteredStudents.count == 1 ? "" : "s")")
                    .font(IOSAppStyle.captionText)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 8)
            }
        }
        .background(IOSAppStyle.cardBackground)
    }

    private var classPickerHeader: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("GRUPO")
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .tracking(0.8)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Picker("Grupo", selection: $selectedClassId) {
                    Text("Todos los grupos").tag(Optional<Int64>.none)
                    ForEach(studentsBridgeStore.classes, id: \.id) { schoolClass in
                        Text(schoolClass.name).tag(Optional(schoolClass.id))
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .tint(IOSAppStyle.info)

                if selectedClassId != nil {
                    Button {
                        showBulkImportSheet = true
                    } label: {
                        Image(systemName: "tablecells.badge.ellipsis")
                    }
                    .help("Importar medidas Nivel III desde Excel")

                    Button {
                        showGroupOverviewSheet = true
                    } label: {
                        Image(systemName: "list.bullet.clipboard")
                    }
                    .help("Ver medidas del grupo")

                    Button {
                        showWeeklyEmailSheet = true
                    } label: {
                        Image(systemName: "envelope.sparkles")
                    }
                    .help("Generar correos semanales de evaluación")

                    Button {
                        showSexInferenceSheet = true
                    } label: {
                        Image(systemName: "person.2.badge.gearshape")
                    }
                    .help("Sugerir sexo por nombre")
                }

                Button {
                    showingEmailFileImporter = true
                } label: {
                    Image(systemName: "envelope.badge.shield.half.filled")
                }
                .help("Importar correos corporativos desde Excel")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .fileImporter(
            isPresented: $showingEmailFileImporter,
            allowedContentTypes: [.xlsx, .commaSeparatedText],
            allowsMultipleSelection: false
        ) { result in
            Task { await handleStudentEmailImportFile(result) }
        }
        .sheet(item: $studentEmailImportPreview) { preview in
            StudentEmailImportSheet(preview: preview)
                .kmpBridgeEnvironment(bridge)
                .onDisappear {
                    Task {
                        try? await bridge.refreshStudentsDirectory()
                        await reloadProfile()
                    }
                }
        }
        .alert("No se pudo importar correos", isPresented: Binding(
            get: { emailImportErrorMessage != nil },
            set: { if !$0 { emailImportErrorMessage = nil } }
        )) {
            Button("Aceptar", role: .cancel) {}
        } message: {
            Text(emailImportErrorMessage ?? "")
        }
        .sheet(isPresented: $showBulkImportSheet) {
            if let selectedClassId {
                SupportMeasureBulkImportSheet(
                    classId: selectedClassId,
                    roster: studentsBridgeStore.studentsInClass
                ) {
                    Task { await reloadProfile() }
                }
                .kmpBridgeEnvironment(bridge)
            }
        }
        .sheet(isPresented: $showGroupOverviewSheet) {
            SupportMeasureGroupOverviewSheet(
                className: studentsBridgeStore.classes.first(where: { $0.id == selectedClassId })?.name ?? "",
                roster: studentsBridgeStore.studentsInClass
            )
            .kmpBridgeEnvironment(bridge)
        }
        .sheet(isPresented: $showWeeklyEmailSheet) {
            WeeklyStudentEmailWorkspaceView(classId: selectedClassId)
                .kmpBridgeEnvironment(bridge)
        }
        .sheet(isPresented: $showSexInferenceSheet) {
            StudentSexInferenceSheet(students: studentsBridgeStore.studentsInClass) { assignments in
                Task { await applyStudentSexInference(assignments) }
            }
        }
    }

    // MARK: - Right Column

    @ViewBuilder
    private var rightColumn: some View {
        if let profile {
            VStack(spacing: 0) {
                // Quick action bar — fijo arriba
                quickActionBar(for: profile)
                    .padding(.horizontal, IOSAppStyle.pagePadding)
                    .padding(.vertical, 12)
                    .background(IOSAppStyle.cardBackground.opacity(0.9))
                    .background(.ultraThinMaterial)
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(IOSAppStyle.cardBorder).frame(height: 1)
                    }

                // Scrollable detail
                profileDetail(profile)
            }
        } else if isLoadingProfile {
            loadingState
        } else {
            emptyState
        }
    }

    // MARK: - Quick Action Bar

    private func quickActionBar(for profile: KmpBridge.StudentProfileSnapshot) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                PrimaryActionButton(
                    label: "Cuaderno",
                    systemImage: "book.closed.fill",
                    tint: IOSAppStyle.info,
                    fullWidth: false
                ) {
                    onOpenModule(.notebook, selectedClassId, profile.student.id)
                }

                quickActionChip(label: "Asistencia", systemImage: "checklist.checked", tint: IOSAppStyle.success) {
                    onOpenModule(.attendance, selectedClassId, profile.student.id)
                }

                quickActionChip(label: "Diario", systemImage: "doc.text.fill", tint: .indigo) {
                    onOpenModule(.diary, selectedClassId, profile.student.id)
                }

                quickActionChip(label: "Informes", systemImage: "doc.richtext.fill", tint: .purple) {
                    onOpenModule(.reports, selectedClassId, profile.student.id)
                }

                Divider()
                    .frame(height: 28)
                    .padding(.horizontal, 2)

                quickActionChip(
                    label: profile.student.isInjured ? "Lesión activa" : "Seguimiento",
                    systemImage: profile.student.isInjured ? "bandage.fill" : "arrow.triangle.branch",
                    tint: profile.student.isInjured ? IOSAppStyle.warning : .secondary,
                    filled: false
                ) {
                    showFollowUpConfirm = true
                }

                if profile.incidentCount > 0 {
                    quickActionChip(
                        label: "\(profile.incidentCount) incidencia\(profile.incidentCount == 1 ? "" : "s")",
                        systemImage: "exclamationmark.bubble.fill",
                        tint: IOSAppStyle.danger,
                        filled: false
                    ) { }
                }

                Divider()
                    .frame(height: 28)
                    .padding(.horizontal, 2)

                quickActionChip(
                    label: "Editar datos",
                    systemImage: "pencil",
                    tint: IOSAppStyle.info,
                    filled: false
                ) {
                    editingStudent = profile.student
                }

                if unassignedStudentIds.contains(profile.student.id) || profile.schoolClass == nil {
                    quickActionChip(
                        label: "Asignar curso",
                        systemImage: "person.badge.plus",
                        tint: .orange,
                        filled: true
                    ) {
                        assigningStudent = profile.student
                    }
                }

                quickActionChip(
                    label: "Eliminar",
                    systemImage: "trash",
                    tint: IOSAppStyle.danger,
                    filled: false
                ) {
                    pendingDeleteStudent = profile.student
                }
            }
        }
    }

    private func quickActionChip(
        label: String,
        systemImage: String,
        tint: Color,
        filled: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.system(size: 13, weight: .semibold))
                Text(label)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
            }
            .foregroundStyle(filled ? tint : tint.opacity(0.85))
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: IOSAppStyle.controlRadius, style: .continuous)
                    .fill(filled ? tint.opacity(0.12) : IOSAppStyle.subtleFill)
                    .overlay(
                        RoundedRectangle(cornerRadius: IOSAppStyle.controlRadius, style: .continuous)
                            .stroke(tint.opacity(filled ? 0.22 : 0.1), lineWidth: 1)
                    )
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Profile Detail

    private func profileDetail(_ profile: KmpBridge.StudentProfileSnapshot) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: IOSAppStyle.sectionSpacing) {
                // Hero
                WorkspaceInspectorHero(
                    title: "\(profile.student.firstName) \(profile.student.lastName)",
                    subtitle: profile.schoolClass?.name ?? "Sin grupo activo"
                )

                // Status chips row
                HStack(spacing: 8) {
                    IOSStatusPill(
                        label: profile.student.isInjured ? "Lesionado" : "Disponible",
                        isActive: profile.student.isInjured,
                        tint: profile.student.isInjured ? IOSAppStyle.warning : IOSAppStyle.success
                    )
                    IOSStatusPill(
                        label: profile.latestAttendanceStatus ?? "Sin registros",
                        isActive: !(profile.latestAttendanceStatus?.uppercased().contains("AUS") ?? false),
                        tint: profile.latestAttendanceStatus?.uppercased().contains("AUS") == true
                            ? IOSAppStyle.danger : IOSAppStyle.success
                    )
                    IOSStatusPill(
                        label: "\(profile.incidentCount) incid.",
                        isActive: profile.incidentCount > 0,
                        tint: IOSAppStyle.danger
                    )
                    if let activeLevel = supportMeasures.first(where: \.isActive)?.level {
                        IOSStatusPill(
                            label: "Medida \(activeLevel.shortLabel)",
                            isActive: true,
                            tint: .indigo
                        )
                    }
                    Spacer()
                }

                if unassignedStudentIds.contains(profile.student.id) || profile.schoolClass == nil {
                    PremiumCard.section(title: "Matrícula y curso", systemImage: "graduationcap.fill") {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Alumno sin curso asignado")
                                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                                    .foregroundStyle(.orange)
                                Text("Este alumno no pertenece a ningún grupo en el curso activo.")
                                    .font(IOSAppStyle.captionText)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button {
                                assigningStudent = profile.student
                            } label: {
                                Label("Asignar a curso", systemImage: "person.badge.plus")
                                    .font(.system(size: 13, weight: .semibold))
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(IOSAppStyle.info)
                        }
                    }
                }

                // Metric grid
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 160), spacing: 12)],
                    spacing: 12
                ) {
                    IOSMetricCard(title: "Asistencia", value: "\(profile.attendanceRate)%", systemImage: "checklist.checked", tint: IOSAppStyle.success)
                    IOSMetricCard(title: "Media", value: IosFormatting.decimal(from: profile.averageScore), systemImage: "sum", tint: IOSAppStyle.info)
                    IOSMetricCard(title: "Incidencias", value: "\(profile.incidentCount)", systemImage: "exclamationmark.bubble.fill", tint: IOSAppStyle.danger)
                    IOSMetricCard(title: "Seguimiento", value: "\(profile.followUpCount)", systemImage: "arrow.triangle.branch", tint: IOSAppStyle.warning)
                    IOSMetricCard(title: "Instrumentos", value: "\(profile.instrumentsCount)", systemImage: "chart.bar.doc.horizontal")
                    IOSMetricCard(title: "Evidencias", value: "\(profile.evidenceCount)", systemImage: "paperclip")
                    IOSMetricCard(title: "Sesiones diario", value: "\(profile.journalSessionCount)", systemImage: "doc.text.fill")
                    IOSMetricCard(title: "Familias", value: "\(profile.familyCommunicationCount)", systemImage: "person.2.fill", tint: .indigo)
                }

                // Asistencia reciente
                if !profile.recentAttendance.isEmpty {
                    let recent = Array(profile.recentAttendance.prefix(4))
                    PremiumCard.section(title: "Asistencia reciente", systemImage: "checklist.checked") {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(recent, id: \.id) { attendance in
                                recentAttendanceRow(attendance)
                            }
                        }
                    }
                }

                // Incidencias
                if !profile.incidents.isEmpty {
                    PremiumCard.section(title: "Incidencias destacadas", systemImage: "exclamationmark.bubble.fill") {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(profile.incidents.prefix(3), id: \.id) { incident in
                                incidentRow(incident)
                            }
                        }
                    }
                }

                // Instrumentos vinculados
                if !profile.evaluationTitles.isEmpty {
                    PremiumCard.section(title: "Instrumentos vinculados", systemImage: "checklist") {
                        WorkspaceFlowLayout(spacing: 8) {
                            ForEach(Array(profile.evaluationTitles.enumerated()), id: \.offset) { _, title in
                                WorkspaceTag(text: title, systemImage: "checklist")
                            }
                        }
                    }
                }

                // Resumen docente
                PremiumCard.section(title: "Resumen docente", systemImage: "doc.text.magnifyingglass") {
                    VStack(alignment: .leading, spacing: 8) {
                        ProfileSummaryLine(title: "Grupo activo", value: profile.schoolClass?.name ?? "Sin grupo filtrado")
                        ProfileSummaryLine(title: "Seguimientos abiertos", value: "\(profile.followUpCount)")
                        ProfileSummaryLine(title: "Registros con evidencia", value: "\(profile.evidenceCount)")
                        ProfileSummaryLine(title: "Instrumentos evaluativos", value: "\(profile.instrumentsCount)")
                        ProfileSummaryLine(title: "Sesiones con seguimiento", value: "\(profile.journalSessionCount)")
                    }
                }

                // Medidas de apoyo (Nivel III/IV, Decreto 104/2018 + Orden 20/2019 CV)
                PremiumCard.section(title: "Medidas de apoyo", systemImage: "person.text.rectangle.fill") {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if supportMeasures.isEmpty {
                            Text("Sin medidas registradas.")
                                .font(IOSAppStyle.bodyText)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(supportMeasures) { measure in
                                supportMeasureRow(measure)
                            }
                        }
                        Button {
                            showSupportMeasureSheet = true
                        } label: {
                            Label("Añadir medida", systemImage: "plus.circle.fill")
                        }
                        .buttonStyle(.borderless)
                    }
                }

                // Tutorías con familias: acta documental de cada entrevista.
                PremiumCard.section(title: "Tutorías con familias", systemImage: "person.2.wave.2.fill") {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if tutoringSessions.isEmpty {
                            Text("Sin entrevistas registradas.")
                                .font(IOSAppStyle.bodyText)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(tutoringSessions) { session in
                                tutoringSessionRow(session)
                            }
                        }
                        Button {
                            showTutoringSheet = true
                        } label: {
                            Label("Registrar tutoría", systemImage: "plus.circle.fill")
                        }
                        .buttonStyle(.borderless)
                    }
                }

                // Contexto pedagógico
                if profile.adaptationsSummary != nil || profile.familyCommunicationSummary != nil {
                    PremiumCard.section(title: "Contexto pedagógico", systemImage: "person.text.rectangle") {
                        VStack(alignment: .leading, spacing: 12) {
                            if let adaptations = profile.adaptationsSummary {
                                WorkspaceDetailBlock(title: "Adaptaciones recientes", content: adaptations)
                            }
                            if let comms = profile.familyCommunicationSummary {
                                WorkspaceDetailBlock(title: "Comunicación con familias", content: comms)
                            }
                        }
                    }
                }

                // Timeline
                PremiumCard.section(title: "Timeline docente", systemImage: "clock.arrow.circlepath") {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        if profile.timeline.isEmpty {
                            Text("Todavía no hay registros vinculados.")
                                .font(IOSAppStyle.bodyText)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(profile.timeline) { entry in
                                timelineRow(entry)
                            }
                        }
                    }
                }
            }
            .padding(IOSAppStyle.pagePadding)
        }
        .background(IOSAppStyle.pageBackground)
    }

    // MARK: - Sub-rows

    private func recentAttendanceRow(_ att: KmpBridge.AttendanceRecordSnapshot) -> some View {
        let note = att.note.isEmpty ? "Registro diario" : att.note
        return HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(att.status)
                    .font(.subheadline.weight(.bold))
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(att.date.formatted(date: .abbreviated, time: .omitted))
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)
        }
        .padding(10)
        .background(IOSAppStyle.subtleFill, in: RoundedRectangle(cornerRadius: IOSAppStyle.innerRadius, style: .continuous))
    }

    private func tutoringSessionRow(_ session: TutoringSessionRow) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Image(systemName: session.channel.systemImage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(session.dateDisplay)
                        .font(.subheadline.weight(.bold))
                    if session.isClosed {
                        Text("Cerrada")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                    }
                }
                if !session.attendees.isEmpty {
                    Text(session.attendees)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !session.agreements.isEmpty {
                    Text(session.agreements)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                switch session.reviewStatus {
                case .overdue:
                    Text("Revisión vencida\(session.reviewDueDisplay.map { " · \($0)" } ?? "")")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(IOSAppStyle.danger)
                case .dueSoon:
                    Text("Revisión próxima\(session.reviewDueDisplay.map { " · \($0)" } ?? "")")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(IOSAppStyle.warning)
                case .none:
                    EmptyView()
                }
            }
            Spacer()
            Button("Editar") {
                editingTutoringSession = session
            }
            .font(.caption.weight(.bold))
            .buttonStyle(.borderless)

            Button(role: .destructive) {
                pendingDeleteTutoringSession = session
            } label: {
                Image(systemName: "trash")
            }
            .font(.caption.weight(.bold))
            .buttonStyle(.borderless)
        }
        .padding(10)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func supportMeasureRow(_ measure: SupportMeasureRow) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("\(measure.level.displayName) · \(measure.measureType.displayName)")
                        .font(.subheadline.weight(.bold))
                    if !measure.isActive {
                        Text("Retirada")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                    }
                }
                if let responsible = measure.responsible, !responsible.isEmpty {
                    Text(responsible)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                switch measure.reviewStatus {
                case .overdue:
                    Text("Revisión vencida")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(IOSAppStyle.danger)
                case .dueSoon:
                    Text("Revisión próxima")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(IOSAppStyle.warning)
                case .none:
                    EmptyView()
                }
            }
            Spacer()
            if measure.isActive {
                Button("Editar") {
                    editingSupportMeasure = measure
                }
                .font(.caption.weight(.bold))
                .buttonStyle(.borderless)

                Button("Retirar") {
                    Task { await retireSupportMeasure(measure) }
                }
                .font(.caption.weight(.bold))
                .buttonStyle(.borderless)
            }
        }
        .padding(10)
        .background(IOSAppStyle.subtleFill, in: RoundedRectangle(cornerRadius: IOSAppStyle.innerRadius, style: .continuous))
        .contextMenu {
            if measure.isActive {
                Button {
                    editingSupportMeasure = measure
                } label: {
                    Label("Editar medida", systemImage: "pencil")
                }
            }
            Button(role: .destructive) {
                pendingDeleteSupportMeasure = measure
            } label: {
                Label("Eliminar medida", systemImage: "trash")
            }
        }
    }

    private func incidentRow(_ incident: Incident) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(incident.title)
                    .font(.subheadline.weight(.bold))
                Spacer()
                Text(incident.severity.capitalized)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
            }
            Text(incident.detail ?? "Sin detalle")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(10)
        .background(IOSAppStyle.subtleFill, in: RoundedRectangle(cornerRadius: IOSAppStyle.innerRadius, style: .continuous))
    }

    private func timelineRow(_ entry: KmpBridge.StudentTimelineEntry) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(entry.title)
                .font(.subheadline.weight(.bold))
            Text(entry.subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(entry.date.formatted(date: .abbreviated, time: .omitted))
                .font(.caption2.weight(.bold))
                .foregroundStyle(.tertiary)
        }
        .padding(10)
        .background(IOSAppStyle.subtleFill, in: RoundedRectangle(cornerRadius: IOSAppStyle.innerRadius, style: .continuous))
    }

    // MARK: - States

    private var loadingState: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
            Text("Cargando ficha…")
                .font(IOSAppStyle.bodyText)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(IOSAppStyle.pageBackground)
    }

    private var emptyState: some View {
        IOSEmptyState(
            title: "Selecciona un alumno",
            subtitle: "La ficha reúne asistencia, evolución, incidencias y evidencias en un mismo flujo.",
            systemImage: "person.text.rectangle"
        )
        .background(IOSAppStyle.pageBackground)
    }

    // MARK: - Data

    @MainActor
    private func reloadProfile() async {
        unassignedStudentIds = (try? await bridge.unassignedStudentIds()) ?? []
        guard let studentId = selectedStudentId else {
            profile = nil
            supportMeasures = []
            tutoringSessions = []
            return
        }
        isLoadingProfile = true
        let requestedId = studentId
        let samePerson = loadedProfileStudentId == requestedId
        let loadedProfile = try? await bridge.loadStudentProfile(studentId: requestedId, classId: selectedClassId)
        let loadedMeasures = try? await bridge.supportMeasures(for: requestedId)
        let loadedTutoring = try? await bridge.tutoringSessions(for: requestedId)
        guard selectedStudentId == requestedId else {
            isLoadingProfile = false
            return
        }
        if loadedProfile == nil || loadedMeasures == nil || loadedTutoring == nil {
            bridge.status = ProfileReloadKeep.failureMessage
        }
        profile = ProfileReloadKeep.snapshot(loaded: loadedProfile, previous: profile, samePerson: samePerson)
        supportMeasures = ProfileReloadKeep.list(loaded: loadedMeasures?.map(\.asRow), previous: supportMeasures, samePerson: samePerson)
        tutoringSessions = ProfileReloadKeep.list(loaded: loadedTutoring?.map(\.asRow), previous: tutoringSessions, samePerson: samePerson)
        if loadedProfile != nil || loadedMeasures != nil || loadedTutoring != nil {
            loadedProfileStudentId = requestedId
        }
        isLoadingProfile = false
    }

    @MainActor
    private func toggleInjuryStatus(for student: Student) async {
        guard !updatingStudentIds.contains(student.id) else { return }
        updatingStudentIds.insert(student.id)
        defer { updatingStudentIds.remove(student.id) }

        do {
            try await bridge.updateStudentInjuryStatus(
                studentId: student.id,
                isInjured: !student.isInjured,
                classId: selectedClassId
            )
            await bridge.selectStudentsClass(classId: selectedClassId)
            selectedStudentId = student.id
            await reloadProfile()
            bridge.status = student.isInjured ? "Lesión retirada." : "Alumno marcado con lesión."
            AppleInteractionFeedback.play(.success)
        } catch {
            bridge.status = "No se pudo actualizar la lesión: \(error.localizedDescription)"
            AppleInteractionFeedback.play(.error)
        }
    }

    @MainActor
    private func retireSupportMeasure(_ measure: SupportMeasureRow) async {
        do {
            try await bridge.retireSupportMeasure(
                id: measure.id,
                endDateIso: AppDateTimeSupport.isoDateFormatter.string(from: Date())
            )
            await reloadProfile()
            bridge.status = "Medida retirada."
            AppleInteractionFeedback.play(.success)
        } catch {
            bridge.status = "No se pudo retirar la medida: \(error.localizedDescription)"
            AppleInteractionFeedback.play(.error)
        }
    }

    @MainActor
    private func deleteTutoringSession(_ session: TutoringSessionRow) async {
        pendingDeleteTutoringSession = nil
        do {
            try await bridge.deleteTutoringSession(id: session.id)
            await reloadProfile()
            bridge.status = "Tutoría eliminada."
            AppleInteractionFeedback.play(.success)
        } catch {
            bridge.status = "No se pudo eliminar la tutoría: \(error.localizedDescription)"
            AppleInteractionFeedback.play(.error)
        }
    }

    private func deleteSupportMeasure(_ measure: SupportMeasureRow) async {
        pendingDeleteSupportMeasure = nil
        do {
            try await bridge.deleteSupportMeasure(id: measure.id)
            await reloadProfile()
            bridge.status = "Medida eliminada."
            AppleInteractionFeedback.play(.success)
        } catch {
            bridge.status = "No se pudo eliminar la medida: \(error.localizedDescription)"
            AppleInteractionFeedback.play(.error)
        }
    }

    @MainActor
    private func removeStudentFromClass(_ student: Student) async {
        pendingDeleteStudent = nil
        guard !updatingStudentIds.contains(student.id) else { return }
        updatingStudentIds.insert(student.id)
        defer { updatingStudentIds.remove(student.id) }

        do {
            try await bridge.removeStudentFromSelectedClass(studentId: student.id)
            if selectedStudentId == student.id {
                selectedStudentId = studentsBridgeStore.studentsInClass.first?.id
            }
            await reloadProfile()
            bridge.status = "\(student.firstName) \(student.lastName) se ha quitado del grupo."
            AppleInteractionFeedback.play(.success)
        } catch {
            bridge.status = "No se pudo quitar al alumno del grupo: \(error.localizedDescription)"
            AppleInteractionFeedback.play(.error)
        }
    }

    @MainActor
    private func deleteStudentEverywhere(_ student: Student) async {
        pendingDeleteStudent = nil
        guard !updatingStudentIds.contains(student.id) else { return }
        updatingStudentIds.insert(student.id)
        defer { updatingStudentIds.remove(student.id) }

        do {
            try await bridge.deleteStudentEverywhere(studentId: student.id)
            if selectedStudentId == student.id {
                selectedStudentId = studentsBridgeStore.studentsInClass.first?.id ?? studentsBridgeStore.allStudents.first?.id
            }
            await reloadProfile()
            bridge.status = "\(student.firstName) \(student.lastName) se ha eliminado."
            AppleInteractionFeedback.play(.success)
        } catch {
            bridge.status = "No se pudo eliminar al alumno: \(error.localizedDescription)"
            AppleInteractionFeedback.play(.error)
        }
    }

    @MainActor
    private func assignStudent(_ student: Student, toClassId classId: Int64) async throws {
        guard !updatingStudentIds.contains(student.id) else {
            throw NSError(
                domain: "StudentEnrollment",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Ya se está matriculando este alumno."]
            )
        }
        updatingStudentIds.insert(student.id)
        defer { updatingStudentIds.remove(student.id) }

        try await bridge.assignStudentToClass(studentId: student.id, classId: classId)
        unassignedStudentIds.remove(student.id)
        if bridge.selectedStudentsClassId != selectedClassId {
            await bridge.selectStudentsClass(classId: selectedClassId)
        }
        await reloadProfile()
        let className = studentsBridgeStore.classes.first(where: { $0.id == classId })?.name ?? "el curso"
        bridge.status = "\(student.firstName) \(student.lastName) se ha asignado a \(className)."
        AppleInteractionFeedback.play(.success)
    }

    @MainActor
    private func assignMultipleStudents(_ students: [Student], toClassId classId: Int64) async throws {
        let ids = students.map(\.id)
        updatingStudentIds.formUnion(ids)
        defer { ids.forEach { updatingStudentIds.remove($0) } }

        try await bridge.assignStudentsToClass(studentIds: ids, classId: classId)
        for id in ids { unassignedStudentIds.remove(id) }
        selectedStudentIds.removeAll()
        isMultiSelectActive = false
        if bridge.selectedStudentsClassId != selectedClassId {
            await bridge.selectStudentsClass(classId: selectedClassId)
        }
        await reloadProfile()
        let className = studentsBridgeStore.classes.first(where: { $0.id == classId })?.name ?? "el curso"
        bridge.status = "\(students.count) alumnos asignados a \(className)."
        AppleInteractionFeedback.play(.success)
    }

    @MainActor
    private func removeMultipleStudentsFromClass(_ students: [Student]) async {
        pendingDeleteMultipleStudents = nil
        guard let classId = selectedClassId else { return }
        let ids = students.map(\.id)
        updatingStudentIds.formUnion(ids)
        defer {
            ids.forEach { updatingStudentIds.remove($0) }
            selectedStudentIds.removeAll()
            isMultiSelectActive = false
        }

        do {
            try await bridge.removeStudentsFromClass(studentIds: ids, classId: classId)
            if let currentSelected = selectedStudentId, ids.contains(currentSelected) {
                selectedStudentId = studentsBridgeStore.studentsInClass.first(where: { !ids.contains($0.id) })?.id
            }
            await reloadProfile()
            bridge.status = "Se han quitado \(students.count) alumnos del grupo."
            AppleInteractionFeedback.play(.success)
        } catch {
            bridge.status = "No se pudieron quitar los alumnos: \(error.localizedDescription)"
            AppleInteractionFeedback.play(.error)
        }
    }

    @MainActor
    private func deleteMultipleStudentsEverywhere(_ students: [Student]) async {
        pendingDeleteMultipleStudents = nil
        let ids = students.map(\.id)
        updatingStudentIds.formUnion(ids)
        defer {
            ids.forEach { updatingStudentIds.remove($0) }
            selectedStudentIds.removeAll()
            isMultiSelectActive = false
        }

        do {
            try await bridge.deleteStudentsEverywhere(studentIds: ids)
            if let currentSelected = selectedStudentId, ids.contains(currentSelected) {
                selectedStudentId = studentsBridgeStore.allStudents.first(where: { !ids.contains($0.id) })?.id
            }
            await reloadProfile()
            bridge.status = "Se han eliminado \(students.count) alumnos de toda la app."
            AppleInteractionFeedback.play(.success)
        } catch {
            bridge.status = "No se pudieron eliminar los alumnos: \(error.localizedDescription)"
            AppleInteractionFeedback.play(.error)
        }
    }

    @MainActor
    private func updateStudent(
        _ student: Student,
        firstName: String,
        lastName: String,
        email: String,
        isInjured: Bool,
        sex: StudentSex,
        birthDate: LocalDate?
    ) async throws {
        try await bridge.updateStudentFull(
            student: student,
            firstName: firstName,
            lastName: lastName,
            email: email,
            isInjured: isInjured,
            sex: sex,
            birthDate: birthDate
        )
        await reloadProfile()
        bridge.status = "Alumno actualizado."
        AppleInteractionFeedback.play(.success)
    }

    @MainActor
    private func applyStudentSexInference(_ assignments: [StudentSexInferenceAssignment]) async {
        guard !assignments.isEmpty else { return }
        updatingStudentIds.formUnion(assignments.map(\.student.id))
        defer { assignments.forEach { updatingStudentIds.remove($0.student.id) } }

        do {
            try await bridge.applyStudentSexInference(assignments)
            await bridge.selectStudentsClass(classId: selectedClassId)
            await reloadProfile()
            bridge.status = "Se han asignado \(assignments.count) alumnos por nombre. Revisa los casos ambiguos."
            AppleInteractionFeedback.play(.success)
        } catch {
            bridge.status = "No se pudo aplicar la sugerencia: \(error.localizedDescription)"
            AppleInteractionFeedback.play(.error)
        }
    }

    @MainActor
    private func handleStudentEmailImportFile(_ result: Result<[URL], Error>) async {
        do {
            guard let url = try result.get().first else { return }
            let rows = try AppleSpreadsheetReader.readRows(from: url)
            studentEmailImportPreview = try await bridge.previewStudentEmailImport(rows: rows)
        } catch {
            emailImportErrorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func registerIncident(for student: Student) async {
        guard let selectedClassId, !updatingStudentIds.contains(student.id) else { return }
        updatingStudentIds.insert(student.id)
        defer { updatingStudentIds.remove(student.id) }

        do {
            _ = try await bridge.createIncident(
                classId: selectedClassId,
                studentId: student.id,
                title: "Incidencia desde alumnado",
                detail: "Registrada mediante acción rápida en la ficha del alumno."
            )
            selectedStudentId = student.id
            await reloadProfile()
            bridge.status = "Incidencia registrada."
            AppleInteractionFeedback.play(.success)
        } catch {
            bridge.status = "No se pudo registrar la incidencia: \(error.localizedDescription)"
            AppleInteractionFeedback.play(.error)
        }
    }
}

// MARK: - StudentListRow

private struct StudentListRow: View {
    let student: Student
    let isSelected: Bool
    var isUnassigned: Bool = false
    var isMultiSelectActive: Bool = false
    var isChecked: Bool = false
    var onToggleCheck: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 11) {
            if isMultiSelectActive {
                Button {
                    onToggleCheck?()
                } label: {
                    Image(systemName: isChecked ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 20))
                        .foregroundStyle(isChecked ? IOSAppStyle.info : Color.secondary.opacity(0.6))
                }
                .buttonStyle(.plain)
            }

            // Avatar
            ZStack {
                Circle()
                    .fill(avatarColor.opacity(0.15))
                    .frame(width: 38, height: 38)
                Text(initials)
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .foregroundStyle(avatarColor)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text("\(student.firstName) \(student.lastName)")
                    .font(.system(size: 14, weight: isSelected ? .bold : .medium, design: .rounded))
                    .foregroundStyle(isSelected ? IOSAppStyle.info : .primary)
                    .lineLimit(1)

                HStack(spacing: 5) {
                    if student.isInjured {
                        Label("Lesión", systemImage: "bandage.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(IOSAppStyle.warning)
                    } else {
                        Text("Alumno")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.tertiary)
                    }

                    if isUnassigned {
                        Text("Sin curso")
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.12))
                            .clipShape(Capsule())
                    }
                }
            }

            Spacer(minLength: 4)

            if isSelected && !isMultiSelectActive {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(IOSAppStyle.info.opacity(0.7))
            }
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 4)
        .contentShape(Rectangle())
    }

    private var initials: String {
        let f = student.firstName.first.map(String.init) ?? ""
        let l = student.lastName.first.map(String.init) ?? ""
        return "\(f)\(l)"
    }

    private var avatarColor: Color {
        student.isInjured ? IOSAppStyle.warning : IOSAppStyle.info
    }
}

// MARK: - StudentEditorSaveGate

/// Regla de cierre tras guardar la ficha: solo cierra si el bridge confirma éxito.
enum StudentEditorSaveGate {
    static let saveFailureMessage =
        "No se pudo guardar los datos del alumno. Los cambios siguen en esta pantalla."

    static func shouldDismiss(succeeded: Bool) -> Bool { succeeded }

    static func failureMessage(detail: String) -> String {
        let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return saveFailureMessage }
        return "\(saveFailureMessage) \(trimmed)"
    }
}

// MARK: - StudentEditorSheet

private struct StudentEditorSheet: View {
    let student: Student
    let onSave: (String, String, String, Bool, StudentSex, LocalDate?) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var firstName: String
    @State private var lastName: String
    @State private var email: String
    @State private var isInjured: Bool
    @State private var sex: StudentSex
    @State private var hasBirthDate: Bool
    @State private var birthDate: Date
    @State private var errorMessage: String?
    @State private var isSaving = false

    init(
        student: Student,
        onSave: @escaping (String, String, String, Bool, StudentSex, LocalDate?) async throws -> Void
    ) {
        self.student = student
        self.onSave = onSave
        _firstName = State(initialValue: student.firstName)
        _lastName = State(initialValue: student.lastName)
        _email = State(initialValue: student.email ?? "")
        _isInjured = State(initialValue: student.isInjured)
        _sex = State(initialValue: student.sex)
        if let bd = student.birthDate {
            _hasBirthDate = State(initialValue: true)
            var c = DateComponents()
            c.year = Int(bd.year)
            c.month = Int(bd.monthNumber)
            c.day = Int(bd.dayOfMonth)
            _birthDate = State(initialValue: Calendar.current.date(from: c) ?? Date())
        } else {
            _hasBirthDate = State(initialValue: false)
            _birthDate = State(initialValue: Date())
        }
    }

    private var localBirthDate: LocalDate? {
        guard hasBirthDate else { return nil }
        let c = Calendar.current.dateComponents([.year, .month, .day], from: birthDate)
        return LocalDate(
            year: Int32(c.year ?? 2010),
            monthNumber: Int32(c.month ?? 1),
            dayOfMonth: Int32(c.day ?? 1)
        )
    }

    private var canSave: Bool {
        !firstName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !lastName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Datos del alumno") {
                    TextField("Nombre", text: $firstName)
                    TextField("Apellidos", text: $lastName)
                    TextField("Email", text: $email)
                        #if os(iOS)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        #endif
                }

                Section("Perfil y condición física") {
                    Picker("Sexo", selection: $sex) {
                        Text("Sin especificar").tag(StudentSex.unspecified)
                        Text("Masculino").tag(StudentSex.male)
                        Text("Femenino").tag(StudentSex.female)
                    }

                    Toggle("Incluir fecha de nacimiento", isOn: $hasBirthDate)
                    if hasBirthDate {
                        DatePicker("Fecha de nacimiento", selection: $birthDate, displayedComponents: .date)
                    }

                    Toggle("Lesión activa", isOn: $isInjured)
                }
            }
            .navigationTitle("Editar alumno")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar") {
                        Task { await persistEdits() }
                    }
                    .disabled(!canSave || isSaving)
                }
            }
            .alert("No se pudo guardar", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("Aceptar", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(isSaving)
    }

    @MainActor
    private func persistEdits() async {
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            try await onSave(
                firstName.trimmingCharacters(in: .whitespacesAndNewlines),
                lastName.trimmingCharacters(in: .whitespacesAndNewlines),
                email.trimmingCharacters(in: .whitespacesAndNewlines),
                isInjured,
                sex,
                localBirthDate
            )
            if StudentEditorSaveGate.shouldDismiss(succeeded: true) {
                dismiss()
            }
        } catch {
            AppleInteractionFeedback.play(.error)
            errorMessage = StudentEditorSaveGate.failureMessage(detail: error.localizedDescription)
        }
    }
}

