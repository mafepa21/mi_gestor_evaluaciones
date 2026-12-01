package com.migestor.shared.usecase

import com.migestor.shared.workgroup.WorkGroupFeedbackTag
import com.migestor.shared.workgroup.WorkGroupHistoryAnalyzer
import com.migestor.shared.workgroup.WorkGroupHistoryGroup
import com.migestor.shared.workgroup.WorkGroupHistoryGroupDraft
import com.migestor.shared.workgroup.WorkGroupHistoryMember
import com.migestor.shared.workgroup.WorkGroupHistoryMemberDraft
import com.migestor.shared.workgroup.WorkGroupHistorySnapshot
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class ComposeWorkGroupsHistoryAndFeedbackTest {
    private val useCase = ComposeWorkGroupsUseCase()

    @Test
    fun `evita repetir parejas del agrupamiento anterior`() {
        val students = (1L..8L).map { id ->
            WorkGroupStudentInput(studentId = id, average = 7.0)
        }
        val previousSnapshot = WorkGroupHistorySnapshot(
            id = 1L,
            classId = 10L,
            title = "SA Voleibol",
            groups = listOf(
                WorkGroupHistoryGroup(
                    id = 1L,
                    snapshotId = 1L,
                    groupName = "Grupo 1",
                    members = listOf(1L, 2L, 3L, 4L).map { WorkGroupHistoryMember(it, 1L, it) },
                ),
                WorkGroupHistoryGroup(
                    id = 2L,
                    snapshotId = 1L,
                    groupName = "Grupo 2",
                    members = listOf(5L, 6L, 7L, 8L).map { WorkGroupHistoryMember(it, 2L, it) },
                ),
            ),
        )

        val historyInput = WorkGroupHistoryAnalyzer.buildComposeInput(
            snapshots = listOf(previousSnapshot),
            avoidRepeatedGroups = true,
            useFeedbackComments = true,
        )
        val penalties = historyInput.pairPenalties.associate { (it.studentA to it.studentB) to it.weight }

        val composed = useCase.compose(
            students = students,
            options = WorkGroupComposeOptions(
                groupCount = 2,
                strategy = WorkGroupComposeStrategy.HETEROGENEOUS_GRADE,
                avoidRepeatedGroups = true,
                pairPenalties = penalties,
            ),
        )

        assertEquals(2, composed.size)
        val group1 = composed[0].studentIds.toSet()
        val group2 = composed[1].studentIds.toSet()
        // Con 2 grupos de 4 y 1 historial de {1,2,3,4} y {5,6,7,8}, el óptimo mete 2 de cada grupo viejo en cada nuevo.
        val fromOld1InNew1 = group1.count { it in 1L..4L }
        val fromOld2InNew1 = group1.count { it in 5L..8L }
        assertEquals(2, fromOld1InNew1, "Cada grupo nuevo debería mezclar 2 alumnos de cada grupo anterior")
        assertEquals(2, fromOld2InNew1)
        assertEquals(4, group2.size)
    }

    @Test
    fun `reparte alumnos con etiqueta molesta y no ayuda en grupos distintos`() {
        val students = (1L..9L).map { id ->
            WorkGroupStudentInput(
                studentId = id,
                average = 6.5,
                disruptiveWeight = if (id in setOf(1L, 2L, 3L)) 1 else 0,
                passiveWeight = if (id in setOf(4L, 5L, 6L)) 1 else 0,
                cooperativeWeight = if (id in setOf(7L, 8L, 9L)) 1 else 0,
            )
        }

        val composed = useCase.compose(
            students = students,
            options = WorkGroupComposeOptions(
                groupCount = 3,
                strategy = WorkGroupComposeStrategy.HETEROGENEOUS_GRADE,
                useFeedbackComments = true,
            ),
        )

        assertEquals(3, composed.size)
        for (group in composed) {
            val ids = group.studentIds.toSet()
            assertEquals(1, ids.count { it in setOf(1L, 2L, 3L) }, "Un alumno 'molesta' por grupo")
            assertEquals(1, ids.count { it in setOf(4L, 5L, 6L) }, "Un alumno 'no ayuda' por grupo")
            assertEquals(1, ids.count { it in setOf(7L, 8L, 9L) }, "Un alumno 'trabaja bien' por grupo")
        }
    }

    @Test
    fun `analizador detecta señales desde texto libre y comentarios negativos de grupo`() {
        val activeGroups = listOf(
            WorkGroupHistoryGroupDraft(
                groupName = "Grupo 1",
                comment = "Se distraen mucho juntos, no repetir",
                members = listOf(
                    WorkGroupHistoryMemberDraft(1L, WorkGroupFeedbackTag.NONE, "Molesta bastante al resto"),
                    WorkGroupHistoryMemberDraft(2L, WorkGroupFeedbackTag.NONE, "No ayuda en las tareas"),
                    WorkGroupHistoryMemberDraft(3L, WorkGroupFeedbackTag.NONE, "Trabaja bien y organiza al equipo"),
                ),
            ),
        )

        val input = WorkGroupHistoryAnalyzer.buildComposeInput(
            snapshots = emptyList(),
            activeGroups = activeGroups,
            avoidRepeatedGroups = true,
            useFeedbackComments = true,
        )

        val byStudent = input.studentSignals.associateBy { it.studentId }
        assertTrue((byStudent[1L]?.disruptiveCount ?: 0) >= 1)
        assertTrue((byStudent[2L]?.passiveCount ?: 0) >= 1)
        assertTrue((byStudent[3L]?.cooperativeCount ?: 0) >= 1)

        // Pareja (1,2) tiene peso reciente (2) + bonus comentario negativo de grupo (2) = 4.
        val pair12 = input.pairPenalties.firstOrNull { it.studentA == 1L && it.studentB == 2L }
        assertEquals(4, pair12?.weight)
    }
}
