package com.migestor.shared.util

import com.migestor.shared.domain.RubricLevel

/**
 * Cortes de cronómetro de un criterio de rúbrica: el tiempo medido pone el nivel.
 *
 * Se guarda como texto en `rubric_criteria.timing_config`:
 * - `"lower;10.0;12.0;15.0"` = menos es mejor; por debajo de 10 s nivel más alto,
 *   de 10 a 12 el siguiente, de 12 a 15 el siguiente y por encima de 15 el más bajo.
 * - `"higher;…"` invierte el sentido (más es mejor). Los cortes van siempre de menor a mayor.
 * - Sufijo opcional `";progressive"` = la nota del criterio se interpola linealmente
 *   entre el primer y el último corte (nota máxima en el mejor corte, mínima en el peor).
 */
data class RubricTiming(
    val lowerIsBetter: Boolean,
    val cuts: List<Double>,
    val progressive: Boolean = false,
) {
    /** Puesto del nivel desde abajo: 0 = el de menos puntos, `cuts.size` = el de más. */
    fun rankFor(value: Double): Int {
        val above = cuts.count { value >= it }
        return if (lowerIsBetter) cuts.size - above else above
    }

    /** Nivel de la rúbrica que corresponde al tiempo, ordenando los niveles por puntos. */
    fun levelFor(value: Double, levels: List<RubricLevel>): RubricLevel? {
        if (levels.size != cuts.size + 1) return null
        return levels.sortedWith(compareBy({ it.points }, { it.order }))[rankFor(value)]
    }

    /**
     * Fracción de nota (`0.0..1.0`) para [value] cuando [progressive] está activo.
     * Interpola linealmente entre el primer y el último corte usando los puntos mínimo y máximo
     * de [levels] (misma regla que `RubricDetail.calculateScore`). Devuelve `null` si el modo
     * progresivo está desactivado o el número de niveles no cuadra con los cortes.
     */
    fun scoreFractionFor(value: Double, levels: List<RubricLevel>): Double? {
        if (!progressive || levels.size != cuts.size + 1) return null
        val sorted = levels.sortedWith(compareBy({ it.points }, { it.order }))
        val points = sorted.map { if (it.points > 0) it.points.toDouble() else it.order.toDouble() }
        val maxPoints = points.maxOrNull()?.coerceAtLeast(1.0) ?: return null
        val firstCut = cuts.first()
        val lastCut = cuts.last()
        if (lastCut <= firstCut) {
            return (points[rankFor(value)] / maxPoints).coerceIn(0.0, 1.0)
        }
        val lowFrac = (points.first() / maxPoints).coerceIn(0.0, 1.0)
        val highFrac = (points.last() / maxPoints).coerceIn(0.0, 1.0)
        val t = ((value - firstCut) / (lastCut - firstCut)).coerceIn(0.0, 1.0)
        val progress = if (lowerIsBetter) 1.0 - t else t
        return (lowFrac + (highFrac - lowFrac) * progress).coerceIn(0.0, 1.0)
    }

    fun serialize(): String = buildList {
        add(if (lowerIsBetter) "lower" else "higher")
        cuts.forEach { add(it.toString()) }
        if (progressive) add(PROGRESSIVE_TOKEN)
    }.joinToString(";")

    companion object {
        private const val PROGRESSIVE_TOKEN = "progressive"

        fun parse(raw: String?): RubricTiming? {
            val parts = raw?.split(";")?.map { it.trim() } ?: return null
            val lowerIsBetter = when (parts.firstOrNull()) {
                "lower" -> true
                "higher" -> false
                else -> return null
            }
            val tail = parts.drop(1)
            val progressive = tail.lastOrNull()?.equals(PROGRESSIVE_TOKEN, ignoreCase = true) == true
            val cutParts = if (progressive) tail.dropLast(1) else tail
            val cuts = cutParts.map { it.replace(',', '.').toDoubleOrNull() ?: return null }
            if (cuts.isEmpty() || cuts.zipWithNext().any { (a, b) -> a >= b }) return null
            return RubricTiming(lowerIsBetter, cuts, progressive)
        }
    }
}
