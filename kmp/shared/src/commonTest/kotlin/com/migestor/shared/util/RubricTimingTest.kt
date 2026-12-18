package com.migestor.shared.util

import com.migestor.shared.domain.RubricLevel
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

class RubricTimingTest {
    private val levels = listOf(
        RubricLevel(id = 14, criterionId = 1, name = "Nivel 4", points = 4, order = 0),
        RubricLevel(id = 11, criterionId = 1, name = "Nivel 1", points = 1, order = 3),
        RubricLevel(id = 13, criterionId = 1, name = "Nivel 3", points = 3, order = 1),
        RubricLevel(id = 12, criterionId = 1, name = "Nivel 2", points = 2, order = 2),
    )

    @Test
    fun menosEsMejorPoneElNivelSegunLosCortes() {
        val timing = RubricTiming.parse("lower;10.0;12.0;15.0")!!
        assertEquals(14L, timing.levelFor(9.8, levels)?.id)
        assertEquals(13L, timing.levelFor(10.0, levels)?.id)
        assertEquals(13L, timing.levelFor(11.4, levels)?.id)
        assertEquals(12L, timing.levelFor(12.0, levels)?.id)
        assertEquals(11L, timing.levelFor(15.0, levels)?.id)
        assertEquals(11L, timing.levelFor(21.0, levels)?.id)
    }

    @Test
    fun masEsMejorInvierteElSentido() {
        val timing = RubricTiming.parse("higher;3;5;8")!!
        assertEquals(11L, timing.levelFor(2.0, levels)?.id)
        assertEquals(14L, timing.levelFor(8.0, levels)?.id)
    }

    @Test
    fun textoMalFormadoONivelesQueNoCuadranNoDanNivel() {
        assertNull(RubricTiming.parse(null))
        assertNull(RubricTiming.parse("lower"))
        assertNull(RubricTiming.parse("faster;1;2"))
        assertNull(RubricTiming.parse("lower;12;10;15"))
        assertNull(RubricTiming.parse("lower;10;12")!!.levelFor(9.0, levels))
    }

    @Test
    fun aceptaComaDecimalYSeSerializaIgual() {
        val timing = RubricTiming.parse("lower; 10,5 ;12;15")!!
        assertEquals(listOf(10.5, 12.0, 15.0), timing.cuts)
        assertEquals(false, timing.progressive)
        assertEquals(timing, RubricTiming.parse(timing.serialize()))
    }

    @Test
    fun progresivoSeSerializaYParsea() {
        val timing = RubricTiming.parse("lower;450.0;630.0;780.0;progressive")!!
        assertEquals(true, timing.progressive)
        assertEquals(listOf(450.0, 630.0, 780.0), timing.cuts)
        assertEquals("lower;450.0;630.0;780.0;progressive", timing.serialize())
        assertEquals(timing, RubricTiming.parse(timing.serialize()))
        assertNull(RubricTiming.parse("lower;450;progressive;630"))
    }

    @Test
    fun progresivoInterpolaLinealmenteEntrePrimerYUltimoCorte() {
        val timing = RubricTiming.parse("lower;450;630;780;progressive")!!
        // En o por debajo de 7:30 -> 1.0 (10.0), en o por encima de 13:00 -> 0.25 (2.5)
        assertEquals(1.0, timing.scoreFractionFor(420.0, levels)!!, 0.0001)
        assertEquals(1.0, timing.scoreFractionFor(450.0, levels)!!, 0.0001)
        assertEquals(0.25, timing.scoreFractionFor(780.0, levels)!!, 0.0001)
        assertEquals(0.25, timing.scoreFractionFor(900.0, levels)!!, 0.0001)
        // 7:38 (458 s) saca claramente mas que 9:30 (570 s)
        val at738 = timing.scoreFractionFor(458.0, levels)!! * 10.0
        val at930 = timing.scoreFractionFor(570.0, levels)!! * 10.0
        assertEquals(9.818, at738, 0.01)
        assertEquals(7.273, at930, 0.01)
    }

    @Test
    fun progresivoMasEsMejorInvierteLaInterpolacion() {
        val timing = RubricTiming.parse("higher;30;60;90;progressive")!!
        assertEquals(0.25, timing.scoreFractionFor(20.0, levels)!!, 0.0001)
        assertEquals(0.625, timing.scoreFractionFor(60.0, levels)!!, 0.0001)
        assertEquals(1.0, timing.scoreFractionFor(100.0, levels)!!, 0.0001)
    }

    @Test
    fun sinProgresivoDevuelveNull() {
        val timing = RubricTiming.parse("lower;450;630;780")!!
        assertNull(timing.scoreFractionFor(458.0, levels))
    }

    @Test
    fun calculateScoreUsaEscalaProgresivaCuandoHayMedida() {
        val rubric = com.migestor.shared.domain.Rubric(id = 1, name = "Rally")
        val criterion = com.migestor.shared.domain.RubricCriterion(
            id = 1,
            rubricId = 1,
            description = "Tiempo",
            weight = 1.0,
            order = 0,
            timingConfig = "lower;450;630;780;progressive",
        )
        val detail = com.migestor.shared.domain.RubricDetail(
            rubric = rubric,
            criteria = listOf(com.migestor.shared.domain.RubricCriterionWithLevels(criterion, levels)),
        )
        // Sin medida usa el nivel discreto (Nivel 3 = 3/4 = 7.50)
        assertEquals(7.5, detail.calculateScore(mapOf(1L to 13L)))
        // Con 7:38 (458 s) -> 9.82; con 9:30 (570 s) -> 7.27
        assertEquals(9.82, detail.calculateScore(mapOf(1L to 13L), mapOf(1L to 458.0)))
        assertEquals(7.27, detail.calculateScore(mapOf(1L to 13L), mapOf(1L to 570.0)))
    }
}
