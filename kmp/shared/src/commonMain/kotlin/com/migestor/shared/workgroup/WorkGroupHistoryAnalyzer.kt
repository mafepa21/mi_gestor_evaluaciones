package com.migestor.shared.workgroup

/**
 * Analiza el historial de agrupamientos y los comentarios activos/históricos para
 * construir las penalizaciones de pareja y las señales de dinámica de cada alumno.
 */
object WorkGroupHistoryAnalyzer {
    private const val RECENT_SNAPSHOT_WEIGHT = 2
    private const val OLDER_SNAPSHOT_WEIGHT = 1
    private const val NEGATIVE_GROUP_COMMENT_BONUS = 2

    private val disruptiveKeywords = listOf(
        "molesta",
        "distrae",
        "interrumpe",
        "conflicto",
        "discute",
        "pelea",
        "mal comportamiento",
        "no respeta",
        "incordia",
        "habla demasiado",
        "habla mucho",
    )

    private val passiveKeywords = listOf(
        "no ayuda",
        "no participa",
        "no trabaja",
        "no colabora",
        "pasivo",
        "pasiva",
        "se escaquea",
        "poco implicado",
        "poca implicacion",
        "desconectado",
        "desconectada",
        "no aporta",
    )

    private val cooperativeKeywords = listOf(
        "trabaja bien",
        "buen companero",
        "buena companera",
        "colabora",
        "ayuda mucho",
        "ayuda al grupo",
        "ayuda a sus",
        "buena dinamica",
        "organiza",
        "lidera",
        "muy participativo",
        "muy participativa",
        "cooperativo",
        "cooperativa",
    )

    private val negativeGroupKeywords = listOf(
        "no funciona",
        "no funciono",
        "no funcionaron",
        "mal ambiente",
        "se distraen",
        "molestan",
        "conflicto",
        "no trabajan",
        "separar",
        "no repetir",
        "mala dinamica",
        "discuten",
    )

    /**
     * Construye la entrada lista para [com.migestor.shared.viewmodel.NotebookViewModel.autoComposeWorkGroups]
     * a partir de los snapshots guardados (ordenados de más reciente a más antiguo) y,
     * opcionalmente, de los grupos activos actuales del tablero.
     */
    fun buildComposeInput(
        snapshots: List<WorkGroupHistorySnapshot>,
        activeGroups: List<WorkGroupHistoryGroupDraft> = emptyList(),
        avoidRepeatedGroups: Boolean = true,
        useFeedbackComments: Boolean = true,
    ): WorkGroupComposeHistoryInput {
        val pairWeights = mutableMapOf<Pair<Long, Long>, Int>()
        val disruptive = mutableMapOf<Long, Int>()
        val passive = mutableMapOf<Long, Int>()
        val cooperative = mutableMapOf<Long, Int>()

        fun registerGroup(
            memberIds: List<Long>,
            groupComment: String,
            basePairWeight: Int,
            memberFeedbacks: List<Triple<Long, WorkGroupFeedbackTag, String>>,
        ) {
            val distinctIds = memberIds.distinct().sorted()
            val extraNegative = if (useFeedbackComments && isNegativeGroupComment(groupComment)) {
                NEGATIVE_GROUP_COMMENT_BONUS
            } else {
                0
            }
            val pairWeight = (if (avoidRepeatedGroups) basePairWeight else 0) + extraNegative
            if (pairWeight > 0 && distinctIds.size >= 2) {
                for (i in distinctIds.indices) {
                    for (j in i + 1 until distinctIds.size) {
                        val key = distinctIds[i] to distinctIds[j]
                        pairWeights[key] = (pairWeights[key] ?: 0) + pairWeight
                    }
                }
            }
            if (useFeedbackComments) {
                for ((studentId, tag, comment) in memberFeedbacks) {
                    val signal = classifyMemberFeedback(tag, comment)
                    if (signal.disruptive) disruptive[studentId] = (disruptive[studentId] ?: 0) + 1
                    if (signal.passive) passive[studentId] = (passive[studentId] ?: 0) + 1
                    if (signal.cooperative) cooperative[studentId] = (cooperative[studentId] ?: 0) + 1
                }
            }
        }

        // Los grupos activos actuales cuentan como el agrupamiento más reciente si aún no se han archivado.
        var hasMostRecent = false
        if (activeGroups.any { it.members.isNotEmpty() }) {
            hasMostRecent = true
            for (group in activeGroups) {
                registerGroup(
                    memberIds = group.members.map { it.studentId },
                    groupComment = group.comment,
                    basePairWeight = RECENT_SNAPSHOT_WEIGHT,
                    memberFeedbacks = group.members.map { Triple(it.studentId, it.behaviorTag, it.comment) },
                )
            }
        }

        snapshots.forEachIndexed { index, snapshot ->
            val weight = if (!hasMostRecent && index == 0) RECENT_SNAPSHOT_WEIGHT else OLDER_SNAPSHOT_WEIGHT
            for (group in snapshot.groups) {
                registerGroup(
                    memberIds = group.members.map { it.studentId },
                    groupComment = group.comment,
                    basePairWeight = weight,
                    memberFeedbacks = group.members.map { Triple(it.studentId, it.behaviorTag, it.comment) },
                )
            }
        }

        val allStudentIds = (disruptive.keys + passive.keys + cooperative.keys).sorted()
        val signals = allStudentIds.map { id ->
            WorkGroupStudentFeedbackSignal(
                studentId = id,
                disruptiveCount = disruptive[id] ?: 0,
                passiveCount = passive[id] ?: 0,
                cooperativeCount = cooperative[id] ?: 0,
            )
        }
        val penalties = pairWeights.entries
            .sortedWith(compareBy<Map.Entry<Pair<Long, Long>, Int>> { it.key.first }.thenBy { it.key.second })
            .map { (pair, weight) -> WorkGroupPairPenalty(pair.first, pair.second, weight) }

        return WorkGroupComposeHistoryInput(
            avoidRepeatedGroups = avoidRepeatedGroups,
            useFeedbackComments = useFeedbackComments,
            pairPenalties = penalties,
            studentSignals = signals,
        )
    }

    internal data class MemberSignalClassification(
        val disruptive: Boolean,
        val passive: Boolean,
        val cooperative: Boolean,
    )

    internal fun classifyMemberFeedback(
        tag: WorkGroupFeedbackTag,
        comment: String,
    ): MemberSignalClassification {
        val norm = normalizeText(comment)
        val hasDisruptiveText = norm.isNotEmpty() && disruptiveKeywords.any { norm.contains(it) }
        val hasPassiveText = norm.isNotEmpty() && passiveKeywords.any { norm.contains(it) }
        val hasCooperativeText = norm.isNotEmpty() &&
            !hasDisruptiveText &&
            !hasPassiveText &&
            cooperativeKeywords.any { norm.contains(it) }

        return MemberSignalClassification(
            disruptive = tag == WorkGroupFeedbackTag.DISRUPTS || hasDisruptiveText,
            passive = tag == WorkGroupFeedbackTag.DOES_NOT_HELP || hasPassiveText,
            cooperative = tag == WorkGroupFeedbackTag.WORKS_WELL || hasCooperativeText,
        )
    }

    internal fun isNegativeGroupComment(comment: String): Boolean {
        val norm = normalizeText(comment)
        if (norm.isEmpty()) return false
        return negativeGroupKeywords.any { norm.contains(it) }
    }

    private fun normalizeText(text: String): String {
        if (text.isBlank()) return ""
        return text
            .lowercase()
            .replace('á', 'a')
            .replace('é', 'e')
            .replace('í', 'i')
            .replace('ó', 'o')
            .replace('ú', 'u')
            .replace('ü', 'u')
            .replace('ñ', 'n')
            .trim()
    }
}
