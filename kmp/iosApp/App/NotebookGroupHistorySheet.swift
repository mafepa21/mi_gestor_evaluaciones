import SwiftUI
import MiGestorKit

/// Hoja del historial de agrupamientos de una clase: permite consultar agrupamientos anteriores
/// (asociados a una SA o por fecha), añadir/editar comentarios de grupo o alumno y restaurar un reparto.
struct NotebookGroupHistorySheet: View {
    @ObservedObject var bridge: KmpBridge
    let classId: Int64
    let tabId: String
    let currentGroups: [NotebookWorkGroup]
    let currentMembers: [NotebookWorkGroupMember]
    let studentsById: [Int64: Student]
    let situationTitlesById: [Int64: String]
    let onRestored: () -> Void
    let onToast: (String, NotebookToastStyle) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var snapshots: [WorkGroupHistorySnapshot] = []
    @State private var isLoading = true
    @State private var deleteTarget: WorkGroupHistorySnapshot?
    @State private var restoreTarget: WorkGroupHistorySnapshot?

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView("Cargando historial…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if snapshots.isEmpty {
                    ContentUnavailableView(
                        "Sin historial todavía",
                        systemImage: "clock.arrow.circlepath",
                        description: Text("Cuando generes grupos nuevos, los anteriores se guardarán aquí automáticamente para evitar repeticiones y conservar tus comentarios.")
                    )
                } else {
                    List {
                        Section {
                            ForEach(snapshots, id: \.id) { snapshot in
                                NavigationLink {
                                    WorkGroupHistorySnapshotDetailView(
                                        bridge: bridge,
                                        snapshot: snapshot,
                                        studentsById: studentsById,
                                        situationTitle: snapshot.learningSituationId.flatMap { situationTitlesById[$0.int64Value] },
                                        onChanged: { reload() },
                                        onRequestRestore: { restoreTarget = snapshot },
                                        onToast: onToast
                                    )
                                } label: {
                                    snapshotRow(snapshot)
                                }
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button(role: .destructive) {
                                        deleteTarget = snapshot
                                    } label: {
                                        Label("Eliminar", systemImage: "trash")
                                    }
                                    Button {
                                        restoreTarget = snapshot
                                    } label: {
                                        Label("Restaurar", systemImage: "arrow.uturn.backward")
                                    }
                                    .tint(NotebookStyle.primaryTint)
                                }
                            }
                        } header: {
                            Text("Agrupamientos guardados (\(snapshots.count))")
                        } footer: {
                            Text("La generación automática usa este historial y tus comentarios para variar parejas y equilibrar la dinámica de cada grupo.")
                        }
                    }
                    #if os(iOS)
                    .listStyle(.insetGrouped)
                    #else
                    .listStyle(.inset)
                    #endif
                }
            }
            .navigationTitle("Historial de grupos")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Listo") { dismiss() }
                }
            }
            .task { reload() }
            .onReceive(NotificationCenter.default.publisher(for: .workGroupHistoryDidChange)) { _ in
                reload()
            }
            .alert(
                "¿Eliminar del historial?",
                isPresented: Binding(
                    get: { deleteTarget != nil },
                    set: { if !$0 { deleteTarget = nil } }
                ),
                presenting: deleteTarget
            ) { target in
                Button("Eliminar", role: .destructive) {
                    deleteSnapshot(target)
                }
                Button("Cancelar", role: .cancel) {}
            } message: { target in
                Text("Se borrará «\(target.title)» y sus comentarios del historial. Los grupos actuales del tablero no cambian.")
            }
            .alert(
                "¿Restaurar estos grupos?",
                isPresented: Binding(
                    get: { restoreTarget != nil },
                    set: { if !$0 { restoreTarget = nil } }
                ),
                presenting: restoreTarget
            ) { target in
                Button("Restaurar") {
                    restoreSnapshot(target)
                }
                Button("Cancelar", role: .cancel) {}
            } message: { target in
                Text("Los grupos actuales del tablero pasarán al historial y se aplicará «\(target.title)».")
            }
        }
        #if os(iOS)
        .presentationDetents([.large])
        #else
        .frame(minWidth: 560, minHeight: 520)
        #endif
    }

    private func snapshotRow(_ snapshot: WorkGroupHistorySnapshot) -> some View {
        let memberCount = snapshot.groups.reduce(0) { $0 + $1.members.count }
        let commentCount = countFeedbackItems(in: snapshot)
        let sitTitle = snapshot.learningSituationId.flatMap { situationTitlesById[$0.int64Value] }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(snapshot.title.isEmpty ? "Agrupamiento" : snapshot.title)
                    .font(.headline)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(formattedDate(snapshot.createdAtEpochMs))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                Label("\(snapshot.groups.count) grupos", systemImage: "person.3")
                Label("\(memberCount) alumnos", systemImage: "person")
                if commentCount > 0 {
                    Label("\(commentCount)", systemImage: "text.bubble.fill")
                        .foregroundStyle(NotebookStyle.primaryTint)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            if let sitTitle, sitTitle != snapshot.title {
                Label("SA · \(sitTitle)", systemImage: "link")
                    .font(.caption)
                    .foregroundStyle(NotebookStyle.primaryTint)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 4)
    }

    private func countFeedbackItems(in snapshot: WorkGroupHistorySnapshot) -> Int {
        snapshot.groups.reduce(0) { acc, group in
            let groupHas = group.comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0 : 1
            let membersHave = group.members.filter { member in
                WorkGroupFeedbackTagUI(kotlin: member.behaviorTag) != .none ||
                    !member.comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }.count
            return acc + groupHas + membersHave
        }
    }

    private func formattedDate(_ epochMs: Int64) -> String {
        guard epochMs > 0 else { return "" }
        let date = Date(timeIntervalSince1970: TimeInterval(epochMs) / 1000.0)
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    private func reload() {
        Task {
            do {
                let loaded = try await bridge.workGroupHistorySnapshots(classId: classId)
                await MainActor.run {
                    snapshots = loaded
                    isLoading = false
                }
            } catch {
                await MainActor.run {
                    isLoading = false
                }
            }
        }
    }

    private func deleteSnapshot(_ target: WorkGroupHistorySnapshot) {
        Task {
            do {
                try await bridge.deleteWorkGroupHistorySnapshot(snapshotId: target.id)
                await MainActor.run {
                    snapshots.removeAll { $0.id == target.id }
                    onToast("Eliminado del historial", .success)
                }
            } catch {
                await MainActor.run {
                    onToast("No se pudo eliminar del historial", .warning)
                }
            }
        }
    }

    private func restoreSnapshot(_ target: WorkGroupHistorySnapshot) {
        Task {
            do {
                try await bridge.restoreWorkGroupHistorySnapshot(
                    target,
                    classId: classId,
                    tabId: tabId,
                    currentGroups: currentGroups,
                    currentMembers: currentMembers,
                    situationTitlesById: situationTitlesById
                )
                await MainActor.run {
                    onRestored()
                    onToast("Grupos restaurados", .success)
                    dismiss()
                }
            } catch {
                await MainActor.run {
                    onToast("No se pudieron restaurar los grupos", .warning)
                }
            }
        }
    }
}

/// Detalle de un snapshot del historial con edición de comentarios de grupo y alumno.
private struct WorkGroupHistorySnapshotDetailView: View {
    @ObservedObject var bridge: KmpBridge
    let snapshot: WorkGroupHistorySnapshot
    let studentsById: [Int64: Student]
    let situationTitle: String?
    let onChanged: () -> Void
    let onRequestRestore: () -> Void
    let onToast: (String, NotebookToastStyle) -> Void

    @State private var editingGroup: WorkGroupHistoryGroup?
    @State private var editingMember: (member: WorkGroupHistoryMember, studentName: String)?

    var body: some View {
        List {
            if let situationTitle {
                Section {
                    Label("SA · \(situationTitle)", systemImage: "link")
                        .font(.subheadline)
                        .foregroundStyle(NotebookStyle.primaryTint)
                }
            }

            ForEach(snapshot.groups, id: \.id) { group in
                Section {
                    // Comentario del grupo
                    Button {
                        editingGroup = group
                    } label: {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: group.comment.isEmpty ? "text.bubble" : "text.bubble.fill")
                                .foregroundStyle(group.comment.isEmpty ? .secondary : NotebookStyle.primaryTint)
                                .padding(.top, 2)
                            if group.comment.isEmpty {
                                Text("Añadir comentario al grupo…")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text(group.comment)
                                    .font(.subheadline)
                                    .foregroundStyle(.primary)
                                    .multilineTextAlignment(.leading)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    // Miembros
                    ForEach(group.members, id: \.id) { member in
                        let name = studentName(for: member.studentId)
                        let tag = WorkGroupFeedbackTagUI(kotlin: member.behaviorTag)
                        Button {
                            editingMember = (member, name)
                        } label: {
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(name)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                    if !member.comment.isEmpty {
                                        Text(member.comment)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                }
                                Spacer(minLength: 8)
                                if tag != .none {
                                    Label(tag.shortTitle, systemImage: tag.systemImage)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(tag.tint)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(tag.tint.opacity(0.12), in: Capsule())
                                } else {
                                    Image(systemName: "plus.bubble")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("\(group.groupName) · \(group.members.count)")
                }
            }
        }
        #if os(iOS)
        .listStyle(.insetGrouped)
        #else
        .listStyle(.inset)
        #endif
        .navigationTitle(snapshot.title.isEmpty ? "Agrupamiento" : snapshot.title)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    onRequestRestore()
                } label: {
                    Label("Restaurar", systemImage: "arrow.uturn.backward")
                }
            }
        }
        .sheet(item: Binding(
            get: { editingGroup.map { GroupCommentTarget(id: $0.id, groupName: $0.groupName, comment: $0.comment) } },
            set: { if $0 == nil { editingGroup = nil } }
        )) { target in
            WorkGroupFeedbackEditorSheet(
                mode: .group(groupName: target.groupName),
                initialTag: .none,
                initialComment: target.comment
            ) { _, newComment in
                Task {
                    do {
                        try await bridge.updateWorkGroupHistoryGroupComment(
                            historyGroupId: target.id,
                            comment: newComment
                        )
                        await MainActor.run {
                            onChanged()
                            onToast("Comentario guardado", .success)
                        }
                    } catch {
                        await MainActor.run {
                            onToast("No se pudo guardar el comentario", .warning)
                        }
                    }
                }
            }
        }
        .sheet(item: Binding(
            get: {
                editingMember.map {
                    MemberFeedbackTarget(
                        id: $0.member.id,
                        studentName: $0.studentName,
                        tag: WorkGroupFeedbackTagUI(kotlin: $0.member.behaviorTag),
                        comment: $0.member.comment
                    )
                }
            },
            set: { if $0 == nil { editingMember = nil } }
        )) { target in
            WorkGroupFeedbackEditorSheet(
                mode: .student(studentName: target.studentName),
                initialTag: target.tag,
                initialComment: target.comment
            ) { newTag, newComment in
                Task {
                    do {
                        try await bridge.updateWorkGroupHistoryMemberFeedback(
                            historyMemberId: target.id,
                            tag: newTag,
                            comment: newComment
                        )
                        await MainActor.run {
                            onChanged()
                            onToast("Comentario guardado", .success)
                        }
                    } catch {
                        await MainActor.run {
                            onToast("No se pudo guardar el comentario", .warning)
                        }
                    }
                }
            }
        }
    }

    private func studentName(for studentId: Int64) -> String {
        if let student = studentsById[studentId] {
            return "\(student.lastName), \(student.firstName)"
        }
        return "Alumno #\(studentId)"
    }
}

private struct GroupCommentTarget: Identifiable {
    let id: Int64
    let groupName: String
    let comment: String
}

private struct MemberFeedbackTarget: Identifiable {
    let id: Int64
    let studentName: String
    let tag: WorkGroupFeedbackTagUI
    let comment: String
}

/// Editor compacto para comentarios de grupo o de un alumno dentro del grupo.
/// Reutilizado tanto en el tablero activo como en el historial.
struct WorkGroupFeedbackEditorSheet: View {
    enum Mode {
        case group(groupName: String)
        case student(studentName: String)
    }

    let mode: Mode
    let initialTag: WorkGroupFeedbackTagUI
    let initialComment: String
    let onSave: (WorkGroupFeedbackTagUI, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedTag: WorkGroupFeedbackTagUI
    @State private var comment: String

    private static let groupSuggestions = [
        "Buena dinámica de grupo",
        "Se distraen juntos, no repetir",
        "Necesitan supervisión",
        "Muy autónomos"
    ]

    init(
        mode: Mode,
        initialTag: WorkGroupFeedbackTagUI,
        initialComment: String,
        onSave: @escaping (WorkGroupFeedbackTagUI, String) -> Void
    ) {
        self.mode = mode
        self.initialTag = initialTag
        self.initialComment = initialComment
        self.onSave = onSave
        _selectedTag = State(initialValue: initialTag)
        _comment = State(initialValue: initialComment)
    }

    private var title: String {
        switch mode {
        case .group(let groupName): return groupName
        case .student(let studentName): return studentName
        }
    }

    private var isStudentMode: Bool {
        if case .student = mode { return true }
        return false
    }

    var body: some View {
        NavigationStack {
            Form {
                if isStudentMode {
                    Section {
                        Picker("Dinámica en grupo", selection: $selectedTag) {
                            ForEach(WorkGroupFeedbackTagUI.allCases) { tag in
                                Label(tag.title, systemImage: tag.systemImage)
                                    .foregroundStyle(tag == .none ? .primary : tag.tint)
                                    .tag(tag)
                            }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    } header: {
                        Text("Comportamiento en grupo")
                    } footer: {
                        Text("La app usará esta etiqueta para separar a quienes molestan o no ayudan y equilibrar cada equipo.")
                    }
                }

                Section {
                    TextField(
                        isStudentMode
                            ? "Ej: Ayuda a organizar, distrae a sus compañeros…"
                            : "Ej: Buena dinámica, se distraen juntos…",
                        text: $comment,
                        axis: .vertical
                    )
                    .lineLimit(3...6)
                } header: {
                    Text("Comentario")
                } footer: {
                    if !isStudentMode {
                        Text("Si anotas que un grupo no funcionó o se distrae junto, la app evitará repetir esas parejas.")
                    }
                }

                if !isStudentMode {
                    Section("Sugerencias rápidas") {
                        LearningSituationFlowLayout(spacing: 8) {
                            ForEach(Self.groupSuggestions, id: \.self) { suggestion in
                                Button {
                                    comment = suggestion
                                } label: {
                                    Text(suggestion)
                                        .font(.caption.weight(.medium))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(Color.primary.opacity(0.07), in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar") {
                        onSave(selectedTag, comment.trimmingCharacters(in: .whitespacesAndNewlines))
                        dismiss()
                    }
                }
            }
        }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #else
        .frame(minWidth: 440, minHeight: isStudentMode ? 420 : 340)
        #endif
    }
}
