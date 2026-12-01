package com.migestor.shared.usecase

import com.migestor.shared.domain.StudentSex
import com.migestor.shared.workgroup.WorkGroupMark
import kotlin.math.ceil
import kotlin.random.Random

enum class WorkGroupComposeStrategy {
    HETEROGENEOUS_GRADE,
    HOMOGENEOUS_GRADE,
    RANDOM_BALANCED,

    /**
     * Por nivel técnico: un líder por grupo, comportamiento bajo repartido y el resto
     * equilibrado por la nota de técnica (o la media si no la hay). Las marcas
     * «Fuerte» / «Necesita apoyo» del docente cuentan como nivel alto / bajo.
     */
    SKILL_LEVEL,
}

data class WorkGroupStudentInput(
    val studentId: Long,
    val average: Double? = null,
    val sex: StudentSex = StudentSex.UNSPECIFIED,
    val isInjured: Boolean = false,
    /** Nota de 0 a 10 de los instrumentos de técnica elegidos. `null` si no tiene. */
    val technique: Double? = null,
    /** Nota de 0 a 10 de los instrumentos de comportamiento elegidos. */
    val behaviour: Double? = null,
    /** Nota de 0 a 10 de los instrumentos de liderazgo elegidos. */
    val leadership: Double? = null,
    val mark: WorkGroupMark = WorkGroupMark.NONE,
    /** Veces que el alumno tiene etiqueta o comentario de que molesta/distrae. */
    val disruptiveWeight: Int = 0,
    /** Veces que el alumno tiene etiqueta o comentario de que no ayuda/participa poco. */
    val passiveWeight: Int = 0,
    /** Veces que el alumno tiene etiqueta o comentario de que trabaja bien en grupo. */
    val cooperativeWeight: Int = 0,
) {
    /**
     * Nivel con el que se reparte en [WorkGroupComposeStrategy.SKILL_LEVEL]: técnica,
     * si no la media, si no un nivel neutro. La marca del docente manda sobre la nota:
     * «Fuerte» sube al menos a [STRONG_FLOOR] y «Necesita apoyo» baja como mucho a
     * [SUPPORT_CEILING].
     */
    val skillLevel: Double
        get() {
            val base = technique ?: average ?: NEUTRAL_LEVEL
            return when (mark) {
                WorkGroupMark.STRONG -> maxOf(base, STRONG_FLOOR)
                WorkGroupMark.SUPPORT -> minOf(base, SUPPORT_CEILING)
                WorkGroupMark.NONE -> base
            }
        }

    companion object {
        const val NEUTRAL_LEVEL = 5.0
        const val STRONG_FLOOR = 8.5
        const val SUPPORT_CEILING = 3.5
    }
}

data class WorkGroupComposeOptions(
    val groupCount: Int,
    val strategy: WorkGroupComposeStrategy = WorkGroupComposeStrategy.HETEROGENEOUS_GRADE,
    val mixSex: Boolean = false,
    val spreadInjured: Boolean = true,
    /** Solo [WorkGroupComposeStrategy.SKILL_LEVEL]: un líder (mejor nota de liderazgo) en cada grupo. */
    val oneLeaderPerGroup: Boolean = true,
    /** Solo [WorkGroupComposeStrategy.SKILL_LEVEL]: reparte a quien tiene comportamiento bajo. */
    val spreadLowBehaviour: Boolean = true,
    /** Por debajo de esta nota de comportamiento se considera «bajo». */
    val lowBehaviourThreshold: Double = 5.0,
    /** Si es true y hay [pairPenalties], intenta no repetir parejas de grupos anteriores. */
    val avoidRepeatedGroups: Boolean = true,
    /** Peso de co-ocurrencia por pareja ordenada (minId to maxId) procedente del historial. */
    val pairPenalties: Map<Pair<Long, Long>, Int> = emptyMap(),
    /** Si es true, reparte alumnos con comentarios «molesta»/«no ayuda» y equilibra con «trabaja bien». */
    val useFeedbackComments: Boolean = true,
    val random: Random = Random.Default,
)

data class ComposedWorkGroup(
    val name: String,
    val studentIds: List<Long>,
)

class ComposeWorkGroupsUseCase {
    fun compose(
        students: List<WorkGroupStudentInput>,
        options: WorkGroupComposeOptions,
    ): List<ComposedWorkGroup> {
        if (students.isEmpty()) return emptyList()
        val groupCount = options.groupCount.coerceIn(1, students.size)
        val buckets = List(groupCount) { mutableListOf<WorkGroupStudentInput>() }
        if (options.strategy == WorkGroupComposeStrategy.SKILL_LEVEL) {
            composeBySkill(students, buckets, options)
            return buckets.toComposed()
        }
        val remaining = students.toMutableList()

        if (options.spreadInjured) {
            val injured = remaining.filter { it.isInjured }.shuffled(options.random)
            remaining.removeAll { it.isInjured }
            injured.forEachIndexed { index, student ->
                buckets[index % groupCount].add(student)
            }
        }

        val ordered = orderStudents(remaining, options)
        distribute(ordered, buckets, options.strategy)

        if (options.mixSex) {
            rebalanceSex(buckets)
        }
        equalizeSizes(buckets)
        refineBucketsForHistoryAndFeedback(buckets, options, locked = emptySet())

        return buckets.toComposed()
    }

    private fun List<List<WorkGroupStudentInput>>.toComposed(): List<ComposedWorkGroup> =
        mapIndexed { index, members ->
            ComposedWorkGroup(
                name = "Grupo ${index + 1}",
                studentIds = members.map { it.studentId },
            )
        }

    /**
     * Reparto por nivel técnico, en este orden:
     * 1. un líder por grupo: los de mejor nota de liderazgo (lesionados incluidos);
     * 2. lesionados repartidos (si se pide): cada uno al grupo con menos lesionados;
     * 3. comportamiento bajo repartido: cada uno al grupo que menos tenga;
     * 4. el resto, de más a menos nivel, al grupo más pequeño y, a igualdad, al de menos
     *    nivel acumulado. Así los tamaños quedan iguales y los niveles parecidos;
     * 5. chicos y chicas mezclados (si se pide) e igualación final de tamaños.
     * Determinista: los empates se resuelven por id de alumno y por orden de grupo.
     */
    private fun composeBySkill(
        students: List<WorkGroupStudentInput>,
        buckets: List<MutableList<WorkGroupStudentInput>>,
        options: WorkGroupComposeOptions,
    ) {
        val remaining = students.sortedBy { it.studentId }.toMutableList()
        val hasLeader = BooleanArray(buckets.size)
        val leaderIds = mutableSetOf<Long>()
        val lowBehaviourCount = IntArray(buckets.size)
        val passiveCount = IntArray(buckets.size)
        val injuredCount = IntArray(buckets.size)

        fun level(bucket: List<WorkGroupStudentInput>) = bucket.sumOf { it.skillLevel }
        fun isLowBehaviour(student: WorkGroupStudentInput) =
            student.behaviour?.let { it < options.lowBehaviourThreshold } == true ||
                (options.useFeedbackComments && student.disruptiveWeight > 0)
        fun isPassive(student: WorkGroupStudentInput) =
            options.useFeedbackComments && student.passiveWeight > 0

        fun place(student: WorkGroupStudentInput, index: Int) {
            buckets[index].add(student)
            if (isLowBehaviour(student)) lowBehaviourCount[index]++
            if (isPassive(student)) passiveCount[index]++
            if (student.isInjured) injuredCount[index]++
            remaining.remove(student)
        }

        /** Grupo con menos [priority] (si se da), luego el más pequeño, menos repetición y menos nivel. */
        fun bestBucket(
            candidates: List<Int>,
            student: WorkGroupStudentInput? = null,
            priority: (Int) -> Int = { 0 },
        ): Int =
            candidates.minWith(
                compareBy<Int> { priority(it) }
                    .thenBy { buckets[it].size }
                    .thenBy { idx ->
                        if (student != null && options.avoidRepeatedGroups && options.pairPenalties.isNotEmpty()) {
                            coOccurrenceCost(student.studentId, buckets[idx], options.pairPenalties)
                        } else {
                            0
                        }
                    }
                    .thenBy { level(buckets[it]) }
                    .thenBy { it },
            )

        if (options.oneLeaderPerGroup) {
            remaining.filter { it.leadership != null }
                .sortedWith(compareByDescending<WorkGroupStudentInput> { it.leadership }.thenBy { it.studentId })
                .take(buckets.size)
                .forEach { leader ->
                    val index = bestBucket(buckets.indices.filter { !hasLeader[it] }, leader)
                    place(leader, index)
                    hasLeader[index] = true
                    leaderIds += leader.studentId
                }
        }

        // Los lesionados van después de los líderes: un líder lesionado sigue contando
        // como el líder de su grupo y no deja otro grupo sin líder.
        if (options.spreadInjured) {
            remaining.filter { it.isInjured }.forEach { student ->
                place(student, bestBucket(buckets.indices.toList(), student) { injuredCount[it] })
            }
        }

        if (options.spreadLowBehaviour) {
            remaining.filter(::isLowBehaviour)
                .sortedWith(
                    compareByDescending<WorkGroupStudentInput> { if (options.useFeedbackComments) it.disruptiveWeight else 0 }
                        .thenBy { it.behaviour ?: Double.POSITIVE_INFINITY }
                        .thenBy { it.studentId },
                )
                .forEach { student ->
                    place(student, bestBucket(buckets.indices.toList(), student) { lowBehaviourCount[it] })
                }
        }

        if (options.useFeedbackComments) {
            remaining.filter(::isPassive)
                .sortedWith(compareByDescending<WorkGroupStudentInput> { it.passiveWeight }.thenBy { it.studentId })
                .forEach { student ->
                    place(student, bestBucket(buckets.indices.toList(), student) { passiveCount[it] })
                }
        }

        remaining.sortedWith(compareByDescending<WorkGroupStudentInput> { it.skillLevel }.thenBy { it.studentId })
            .forEach { student -> place(student, bestBucket(buckets.indices.toList(), student)) }

        if (options.mixSex) {
            rebalanceSexByLevel(buckets, locked = leaderIds)
        }
        equalizeSizes(buckets)
        refineBucketsForHistoryAndFeedback(buckets, options, locked = leaderIds)
    }

    /**
     * Como [rebalanceSex], pero sin mover a los líderes ni a los lesionados y cambiando
     * cada vez el chico y la chica de nivel más parecido, para no desequilibrar la técnica.
     */
    private fun rebalanceSexByLevel(
        buckets: List<MutableList<WorkGroupStudentInput>>,
        locked: Set<Long>,
    ) {
        fun movable(student: WorkGroupStudentInput, sex: StudentSex) =
            student.sex == sex && student.studentId !in locked && !student.isInjured
        repeat(buckets.size * 4) {
            val maleBalance = buckets.map { bucket ->
                bucket.count { it.sex == StudentSex.MALE } - bucket.count { it.sex == StudentSex.FEMALE }
            }
            val richest = maleBalance.indices.maxByOrNull { maleBalance[it] } ?: return
            val poorest = maleBalance.indices.minByOrNull { maleBalance[it] } ?: return
            if (richest == poorest || maleBalance[richest] - maleBalance[poorest] <= 1) return
            val pair = buckets[richest].filter { movable(it, StudentSex.MALE) }
                .flatMap { male -> buckets[poorest].filter { movable(it, StudentSex.FEMALE) }.map { male to it } }
                .minWithOrNull(
                    compareBy<Pair<WorkGroupStudentInput, WorkGroupStudentInput>> {
                        kotlin.math.abs(it.first.skillLevel - it.second.skillLevel)
                    }.thenBy { it.first.studentId }.thenBy { it.second.studentId },
                ) ?: return
            val (male, female) = pair
            buckets[richest][buckets[richest].indexOf(male)] = female
            buckets[poorest][buckets[poorest].indexOf(female)] = male
        }
    }

    private fun orderStudents(
        students: List<WorkGroupStudentInput>,
        options: WorkGroupComposeOptions,
    ): List<WorkGroupStudentInput> {
        val byGrade = compareByDescending<WorkGroupStudentInput> { it.average ?: Double.NEGATIVE_INFINITY }
            .thenBy { it.studentId }
        val sorted = when (options.strategy) {
            WorkGroupComposeStrategy.RANDOM_BALANCED -> students.shuffled(options.random)
            else -> students.sortedWith(byGrade)
        }
        if (!options.mixSex) return sorted

        val males = sorted.filter { it.sex == StudentSex.MALE }
        val females = sorted.filter { it.sex == StudentSex.FEMALE }
        val rest = sorted.filter { it.sex == StudentSex.UNSPECIFIED }
        val interleaved = mutableListOf<WorkGroupStudentInput>()
        val max = maxOf(males.size, females.size)
        for (index in 0 until max) {
            if (index < males.size) interleaved += males[index]
            if (index < females.size) interleaved += females[index]
        }
        interleaved += rest
        return interleaved
    }

    private fun distribute(
        students: List<WorkGroupStudentInput>,
        buckets: List<MutableList<WorkGroupStudentInput>>,
        strategy: WorkGroupComposeStrategy,
    ) {
        if (students.isEmpty() || buckets.isEmpty()) return
        when (strategy) {
            WorkGroupComposeStrategy.HOMOGENEOUS_GRADE -> {
                val chunk = ceil(students.size / buckets.size.toDouble()).toInt().coerceAtLeast(1)
                students.chunked(chunk).forEachIndexed { index, slice ->
                    buckets[index.coerceAtMost(buckets.lastIndex)].addAll(slice)
                }
            }
            WorkGroupComposeStrategy.HETEROGENEOUS_GRADE,
            WorkGroupComposeStrategy.RANDOM_BALANCED,
            // No llega aquí: compose() lo resuelve antes con composeBySkill.
            WorkGroupComposeStrategy.SKILL_LEVEL -> {
                snakeInto(students, buckets)
            }
        }
    }

    private fun snakeInto(
        students: List<WorkGroupStudentInput>,
        buckets: List<MutableList<WorkGroupStudentInput>>,
    ) {
        val count = buckets.size
        students.forEachIndexed { index, student ->
            val cycle = index / count
            val offset = index % count
            val bucketIndex = if (cycle % 2 == 0) offset else count - 1 - offset
            buckets[bucketIndex].add(student)
        }
    }

    private fun rebalanceSex(buckets: List<MutableList<WorkGroupStudentInput>>) {
        repeat(buckets.size * 4) {
            val maleBalance = buckets.map { bucket ->
                bucket.count { it.sex == StudentSex.MALE } - bucket.count { it.sex == StudentSex.FEMALE }
            }
            val richest = maleBalance.indices.maxByOrNull { maleBalance[it] } ?: return
            val poorest = maleBalance.indices.minByOrNull { maleBalance[it] } ?: return
            if (richest == poorest) return
            if (maleBalance[richest] - maleBalance[poorest] <= 1) return
            val maleIndex = buckets[richest].indexOfFirst { it.sex == StudentSex.MALE }
            val femaleIndex = buckets[poorest].indexOfFirst { it.sex == StudentSex.FEMALE }
            if (maleIndex < 0 || femaleIndex < 0) return
            val male = buckets[richest][maleIndex]
            buckets[richest][maleIndex] = buckets[poorest][femaleIndex]
            buckets[poorest][femaleIndex] = male
        }
    }

    private fun equalizeSizes(buckets: List<MutableList<WorkGroupStudentInput>>) {
        if (buckets.isEmpty()) return
        val total = buckets.sumOf { it.size }
        repeat(total) {
            val largest = buckets.indices.maxBy { buckets[it].size }
            val smallest = buckets.indices.minBy { buckets[it].size }
            if (buckets[largest].size - buckets[smallest].size <= 1) return
            buckets[smallest].add(buckets[largest].removeAt(buckets[largest].lastIndex))
        }
    }

    private fun pairKey(a: Long, b: Long): Pair<Long, Long> =
        if (a <= b) a to b else b to a

    private fun coOccurrenceCost(
        studentId: Long,
        bucket: List<WorkGroupStudentInput>,
        pairPenalties: Map<Pair<Long, Long>, Int>,
    ): Int {
        var sum = 0
        for (member in bucket) {
            if (member.studentId == studentId) continue
            sum += pairPenalties[pairKey(studentId, member.studentId)] ?: 0
        }
        return sum
    }

    /**
     * Refinamiento determinista mediante intercambios 1-a-1 entre grupos para:
     * 1. Reducir repeticiones de parejas que ya estuvieron juntas en el historial.
     * 2. Separar alumnos marcados como «molesta» o «no ayuda» y emparejarlos con alumnos
     *    que «trabajan bien en grupo», respetando tamaños, líderes, lesionados, sexo y nivel.
     */
    private fun refineBucketsForHistoryAndFeedback(
        buckets: List<MutableList<WorkGroupStudentInput>>,
        options: WorkGroupComposeOptions,
        locked: Set<Long>,
    ) {
        if (buckets.size < 2) return
        val hasHistory = options.avoidRepeatedGroups && options.pairPenalties.isNotEmpty()
        val hasFeedback = options.useFeedbackComments && buckets.any { bucket ->
            bucket.any { it.disruptiveWeight > 0 || it.passiveWeight > 0 || it.cooperativeWeight > 0 }
        }
        if (!hasHistory && !hasFeedback) return

        fun bucketPenalty(bucket: List<WorkGroupStudentInput>): Int {
            var score = 0
            if (hasHistory) {
                for (i in bucket.indices) {
                    for (j in i + 1 until bucket.size) {
                        score += (options.pairPenalties[pairKey(bucket[i].studentId, bucket[j].studentId)] ?: 0) * 10
                    }
                }
            }
            if (hasFeedback) {
                val disruptive = bucket.count { it.disruptiveWeight > 0 }
                val passive = bucket.count { it.passiveWeight > 0 }
                val cooperative = bucket.count { it.cooperativeWeight > 0 }
                if (disruptive >= 2) score += 25 * disruptive * (disruptive - 1) / 2
                if (passive >= 2) score += 15 * passive * (passive - 1) / 2
                if (disruptive + passive > 0 && cooperative == 0) score += 8
            }
            return score
        }

        fun levelMetric(student: WorkGroupStudentInput): Double = when (options.strategy) {
            WorkGroupComposeStrategy.SKILL_LEVEL -> student.skillLevel
            else -> student.average ?: WorkGroupStudentInput.NEUTRAL_LEVEL
        }

        val maxIterations = buckets.size * 12
        repeat(maxIterations) {
            var bestGain = 0
            var bestSwap: IntArray? = null

            for (bi in 0 until buckets.size) {
                for (bj in bi + 1 until buckets.size) {
                    val bucketA = buckets[bi]
                    val bucketB = buckets[bj]
                    val baseCost = bucketPenalty(bucketA) + bucketPenalty(bucketB)
                    if (baseCost == 0) continue

                    val sumA = bucketA.sumOf(::levelMetric)
                    val sumB = bucketB.sumOf(::levelMetric)
                    val baseLevelDiff = kotlin.math.abs(sumA - sumB)

                    for (ia in bucketA.indices) {
                        val sa = bucketA[ia]
                        if (sa.studentId in locked) continue
                        for (ib in bucketB.indices) {
                            val sb = bucketB[ib]
                            if (sb.studentId in locked) continue
                            if (options.mixSex && sa.sex != sb.sex) continue
                            if (options.spreadInjured && sa.isInjured != sb.isInjured) continue

                            // Respetar el criterio de nota/nivel dentro de una tolerancia razonable.
                            when (options.strategy) {
                                WorkGroupComposeStrategy.HOMOGENEOUS_GRADE -> {
                                    if (kotlin.math.abs(levelMetric(sa) - levelMetric(sb)) > 1.5) continue
                                }
                                WorkGroupComposeStrategy.HETEROGENEOUS_GRADE,
                                WorkGroupComposeStrategy.SKILL_LEVEL -> {
                                    val newSumA = sumA - levelMetric(sa) + levelMetric(sb)
                                    val newSumB = sumB - levelMetric(sb) + levelMetric(sa)
                                    val newDiff = kotlin.math.abs(newSumA - newSumB)
                                    if (newDiff > maxOf(baseLevelDiff + 1.5, 2.5)) continue
                                }
                                WorkGroupComposeStrategy.RANDOM_BALANCED -> Unit
                            }

                            bucketA[ia] = sb
                            bucketB[ib] = sa
                            val newCost = bucketPenalty(bucketA) + bucketPenalty(bucketB)
                            bucketA[ia] = sa
                            bucketB[ib] = sb

                            val gain = baseCost - newCost
                            if (gain > bestGain) {
                                bestGain = gain
                                bestSwap = intArrayOf(bi, ia, bj, ib)
                            }
                        }
                    }
                }
            }

            val swap = bestSwap ?: return
            val tmp = buckets[swap[0]][swap[1]]
            buckets[swap[0]][swap[1]] = buckets[swap[2]][swap[3]]
            buckets[swap[2]][swap[3]] = tmp
        }
    }
}
