package com.migestor.shared.workgroup

/**
 * Etiqueta de comportamiento/dinámica de un alumno dentro de un grupo de trabajo.
 * Se usa junto con los comentarios libres para orientar futuros agrupamientos.
 */
enum class WorkGroupFeedbackTag {
    NONE,
    WORKS_WELL,
    DISRUPTS,
    DOES_NOT_HELP;

    companion object {
        /** Un valor desconocido cuenta como sin etiqueta para compatibilidad hacia delante. */
        fun fromStorage(raw: String?): WorkGroupFeedbackTag =
            entries.firstOrNull { it.name == raw } ?: NONE
    }
}

/** Miembro archivado dentro de un grupo histórico, con su etiqueta y comentario. */
data class WorkGroupHistoryMember(
    val id: Long,
    val historyGroupId: Long,
    val studentId: Long,
    val behaviorTag: WorkGroupFeedbackTag = WorkGroupFeedbackTag.NONE,
    val comment: String = "",
)

/** Grupo archivado dentro de un snapshot histórico, con su comentario de grupo. */
data class WorkGroupHistoryGroup(
    val id: Long,
    val snapshotId: Long,
    val groupName: String,
    val order: Int = 0,
    val comment: String = "",
    val members: List<WorkGroupHistoryMember> = emptyList(),
)

/** Agrupamiento completo archivado en el historial de una clase. */
data class WorkGroupHistorySnapshot(
    val id: Long,
    val classId: Long,
    val tabId: String = "",
    val learningSituationId: Long? = null,
    val title: String = "",
    val strategy: String = "",
    val createdAtEpochMs: Long = 0L,
    val groups: List<WorkGroupHistoryGroup> = emptyList(),
)

/** Borrador de miembro para guardar un nuevo snapshot de historial. */
data class WorkGroupHistoryMemberDraft(
    val studentId: Long,
    val behaviorTag: WorkGroupFeedbackTag = WorkGroupFeedbackTag.NONE,
    val comment: String = "",
)

/** Borrador de grupo para guardar un nuevo snapshot de historial. */
data class WorkGroupHistoryGroupDraft(
    val groupName: String,
    val order: Int = 0,
    val comment: String = "",
    val members: List<WorkGroupHistoryMemberDraft> = emptyList(),
)

/**
 * Comentario/etiqueta sobre un grupo activo del tablero (`studentId == 0`) o sobre
 * un alumno concreto dentro de ese grupo activo (`studentId > 0`).
 */
data class WorkGroupActiveFeedback(
    val classId: Long,
    val groupId: Long,
    val studentId: Long = GROUP_LEVEL_STUDENT_ID,
    val behaviorTag: WorkGroupFeedbackTag = WorkGroupFeedbackTag.NONE,
    val comment: String = "",
    val updatedAtEpochMs: Long = 0L,
) {
    val isGroupLevel: Boolean get() = studentId == GROUP_LEVEL_STUDENT_ID

    companion object {
        const val GROUP_LEVEL_STUDENT_ID: Long = 0L
    }
}

/** Penalización entre una pareja de alumnos derivada del historial (Swift-friendly). */
data class WorkGroupPairPenalty(
    val studentA: Long,
    val studentB: Long,
    val weight: Int,
)

/** Señales de dinámica grupal acumuladas para un alumno a partir de etiquetas y comentarios. */
data class WorkGroupStudentFeedbackSignal(
    val studentId: Long,
    val disruptiveCount: Int = 0,
    val passiveCount: Int = 0,
    val cooperativeCount: Int = 0,
) {
    val hasAnySignal: Boolean get() = disruptiveCount > 0 || passiveCount > 0 || cooperativeCount > 0
}

/** Entrada de historial y comentarios para [com.migestor.shared.viewmodel.NotebookViewModel.autoComposeWorkGroups]. */
data class WorkGroupComposeHistoryInput(
    val avoidRepeatedGroups: Boolean = true,
    val useFeedbackComments: Boolean = true,
    val pairPenalties: List<WorkGroupPairPenalty> = emptyList(),
    val studentSignals: List<WorkGroupStudentFeedbackSignal> = emptyList(),
)
