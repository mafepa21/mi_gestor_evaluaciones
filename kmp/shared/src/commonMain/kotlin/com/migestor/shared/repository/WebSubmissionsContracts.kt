package com.migestor.shared.repository

/**
 * Contrato de la tabla de correspondencias de las entregas del alumnado hechas
 * desde la web. Diseño en `plan_entregas_web_alumnado_2026-07-29.md`; esquema en
 * la migracion 39.
 *
 * Los modelos viven aqui y no en `domain/Models.kt` a proposito: son tipos de
 * frontera de esta feature, no conceptos del dominio docente. Un `WebAliasEntry`
 * no significa nada para el Cuaderno ni para las notas; solo existe para traducir
 * lo que manda un navegador. Mantenerlos fuera del dominio evita ademas tocar un
 * archivo protegido sin necesidad.
 *
 * Ninguna de estas cuatro entidades lleva `deviceId` ni `syncVersion`, y es
 * deliberado: no deben viajar por Sync LAN. Su valor de privacidad depende de
 * existir en un solo dispositivo. Ver la cabecera de `39.sqm`.
 */

/** Un formulario publicado. `formInstanceId` es lo unico que ve la web. */
data class WebFormInstance(
    val formInstanceId: String,
    val classId: Long,
    val columnId: String,
    val templateId: String?,
    val title: String,
    /** Clave publica X25519 etiquetada (`x25519:...`) que se publica en el manifiesto. */
    val recipientPublicKey: String,
    /**
     * Referencia a la clave privada en el llavero del sistema. La clave en si
     * NUNCA se guarda en la base de datos: si la base se copia o se restaura en
     * otro sitio, las entregas siguen sin poder abrirse.
     */
    val privateKeyRef: String,
    /** Clave publica Ed25519 etiquetada con la que se firma el manifiesto. */
    val publisherPublicKey: String?,
    val expiresAtEpochMs: Long,
    val revoked: Boolean,
    /** El docente la ha retirado de la bandeja operativa sin borrar su historial. */
    val archived: Boolean = false,
    /**
     * El manifiesto firmado tal cual se publico. El importador lo necesita para
     * validar cada respuesta contra el tipo declarado y para los titulos de la
     * previsualizacion. Se guarda el JSON entero y no troceado porque la firma se
     * verifica sobre bytes exactos. No contiene datos personales: solo preguntas
     * y claves publicas.
     */
    val manifestJson: String,
    /** Modo del formulario: "self" para autoevaluación o "peer" para coevaluación (43.sqm). */
    val mode: String = "self",
    val createdAtEpochMs: Long,
    val updatedAtEpochMs: Long,
)

/** alias -> alumno, dentro de un formulario concreto. */
data class WebAliasEntry(
    val alias: String,
    val studentId: Long,
    val createdAtEpochMs: Long,
)

/** Correspondencia de coevaluación: evaluador -> compañero evaluado (43.sqm). */
data class WebPeerTargetEntry(
    val evaluatorAlias: String,
    val targetAlias: String,
    val targetStudentId: Long,
    val targetDisplayName: String,
    val createdAtEpochMs: Long = 0L,
)

/** `webItemId` -> `notebook_instrument_items.id`. */
data class WebItemMapEntry(
    val webItemId: String,
    val itemId: String,
    val itemType: String,
)

/** Estado de una entrega ya vista. Sirve para la idempotencia. */
data class WebLedgerEntry(
    val submissionId: String,
    val formInstanceId: String,
    val alias: String?,
    val studentId: Long?,
    /** `IMPORTED` o `REJECTED`. */
    val status: String,
    val rejectReason: String?,
    val answerCount: Long,
    val clientSubmittedAtEpochMs: Long,
    val importedAtEpochMs: Long,
)

interface WebSubmissionsRepository {
    @Throws(Throwable::class)
    suspend fun getFormInstance(formInstanceId: String): WebFormInstance?

    @Throws(Throwable::class)
    suspend fun listFormInstancesForClass(classId: Long): List<WebFormInstance>

    /** Todos los formularios publicados, del más reciente al más antiguo. */
    @Throws(Throwable::class)
    suspend fun listAllFormInstances(): List<WebFormInstance>

    @Throws(Throwable::class)
    suspend fun saveFormInstance(instance: WebFormInstance)

    @Throws(Throwable::class)
    suspend fun revokeFormInstance(formInstanceId: String, updatedAtEpochMs: Long)

    /** Revoca varias tareas en una única operación lógica. */
    @Throws(Throwable::class)
    suspend fun revokeFormInstances(formInstanceIds: List<String>, updatedAtEpochMs: Long) {
        formInstanceIds.forEach { formInstanceId ->
            revokeFormInstance(formInstanceId, updatedAtEpochMs)
        }
    }

    /** Archiva varias tareas sin cambiar si la web sigue aceptando entregas. */
    @Throws(Throwable::class)
    suspend fun archiveFormInstances(formInstanceIds: List<String>, updatedAtEpochMs: Long) {
        formInstanceIds.forEach { formInstanceId ->
            archiveFormInstance(formInstanceId, updatedAtEpochMs)
        }
    }

    @Throws(Throwable::class)
    suspend fun archiveFormInstance(formInstanceId: String, updatedAtEpochMs: Long)

    @Throws(Throwable::class)
    suspend fun restoreArchivedFormInstances(formInstanceIds: List<String>, updatedAtEpochMs: Long) {
        formInstanceIds.forEach { formInstanceId ->
            restoreArchivedFormInstance(formInstanceId, updatedAtEpochMs)
        }
    }

    @Throws(Throwable::class)
    suspend fun restoreArchivedFormInstance(formInstanceId: String, updatedAtEpochMs: Long)

    /**
     * Reabre una tarea caducada o revocada ampliando su fecha límite mediante UPDATE directo
     * (sin INSERT OR REPLACE) para preservar alias, mapa de ítems, pares y ledger.
     */
    @Throws(Throwable::class)
    suspend fun extendFormInstanceDeadline(
        formInstanceId: String,
        newExpiresAtEpochMs: Long,
        updatedAtEpochMs: Long,
    )

    /**
     * Todos los alias de un formulario de una vez. La pantalla de importacion los
     * carga en bloque y luego resuelve en memoria: son pocos (uno por alumno) y
     * asi se evita una consulta por entrega.
     */
    @Throws(Throwable::class)
    suspend fun listAliases(formInstanceId: String): List<WebAliasEntry>

    @Throws(Throwable::class)
    suspend fun saveAliases(formInstanceId: String, entries: List<WebAliasEntry>)

    @Throws(Throwable::class)
    suspend fun listItemMap(formInstanceId: String): List<WebItemMapEntry>

    @Throws(Throwable::class)
    suspend fun saveItemMap(formInstanceId: String, entries: List<WebItemMapEntry>)

    /** Lista todas las correspondencias de coevaluación para un formulario. */
    @Throws(Throwable::class)
    suspend fun listPeerTargets(formInstanceId: String): List<WebPeerTargetEntry>

    /** Lista los compañeros a evaluar por un alumno específico (por su alias de evaluador). */
    @Throws(Throwable::class)
    suspend fun listPeerTargetsForEvaluator(formInstanceId: String, evaluatorAlias: String): List<WebPeerTargetEntry>

    /** Guarda las correspondencias de coevaluación en bloque. */
    @Throws(Throwable::class)
    suspend fun savePeerTargets(formInstanceId: String, entries: List<WebPeerTargetEntry>)

    @Throws(Throwable::class)
    suspend fun getLedgerEntry(submissionId: String): WebLedgerEntry?

    /** Los `submissionId` ya registrados de un formulario, para la idempotencia. */
    @Throws(Throwable::class)
    suspend fun listLedgerForForm(formInstanceId: String): List<WebLedgerEntry>

    @Throws(Throwable::class)
    suspend fun recordLedgerEntry(entry: WebLedgerEntry)
}
