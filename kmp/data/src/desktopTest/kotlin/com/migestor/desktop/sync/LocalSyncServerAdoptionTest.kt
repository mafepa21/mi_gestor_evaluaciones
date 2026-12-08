package com.migestor.desktop.sync

import app.cash.sqldelight.db.QueryResult
import app.cash.sqldelight.driver.jdbc.sqlite.JdbcSqliteDriver
import com.migestor.data.db.AppDatabase
import com.migestor.data.di.KmpContainer
import com.migestor.data.platform.getAppDataPath
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.After
import org.junit.Before
import org.junit.Test
import java.io.File
import java.net.ServerSocket
import java.net.URL
import java.security.SecureRandom
import java.security.cert.X509Certificate
import javax.net.ssl.HostnameVerifier
import javax.net.ssl.HttpsURLConnection
import javax.net.ssl.SSLContext
import javax.net.ssl.TrustManager
import javax.net.ssl.X509TrustManager
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertTrue

class LocalSyncServerAdoptionTest {
    private companion object {
        const val LOCAL_CLIENT_TOKEN = "mac-app-local-test-token"
    }


    private lateinit var tempDbFile: File
    private lateinit var tempAppDataDir: File
    private lateinit var driver: JdbcSqliteDriver
    private lateinit var container: KmpContainer
    private lateinit var server: LocalSyncServer
    private var port: Int = 0
    private lateinit var sslContext: SSLContext
    private lateinit var token: String

    @Before
    fun setUp() {
        tempDbFile = File.createTempFile("test_desktop_db_", ".db")
        tempAppDataDir = java.nio.file.Files.createTempDirectory("migestor_adopt_test_").toFile()
        driver = JdbcSqliteDriver("jdbc:sqlite:${tempDbFile.absolutePath}")
        AppDatabase.Schema.create(driver)
        driver.execute(null, "PRAGMA user_version = ${AppDatabase.Schema.version}", 0)

        container = KmpContainer(driver)

        port = ServerSocket(0).use { it.localPort }
        server = LocalSyncServer(
            port = port,
            container = container,
            secureStoreServiceName = "com.migestor.sync.test",
            localClientToken = LOCAL_CLIENT_TOKEN,
            appDataDir = tempAppDataDir,
        )
        server.start()
        server.revokePairing()

        sslContext = trustAllSslContext()

        // Realizar handshake para obtener token de autorización
        val conn = openHttpsConnection("/sync/handshake", "POST")
        conn.doOutput = true
        conn.outputStream.use {
            it.write("""{"pin":"${server.currentPin()}","deviceId":"test-device"}""".toByteArray())
        }
        val code = conn.responseCode
        if (code != 200) {
            val err = conn.errorStream?.bufferedReader()?.readText()
            println("Handshake failed with code $code: $err")
        }
        assertEquals(200, code)
        val responseBody = conn.inputStream.bufferedReader().readText()
        val json = Json.parseToJsonElement(responseBody).jsonObject
        token = json["token"]!!.jsonPrimitive.content
    }

    @After
    fun tearDown() {
        server.revokePairing()
        server.stop()
        driver.close()
        tempDbFile.delete()
        tempAppDataDir.deleteRecursively()
    }

    private fun openHttpsConnection(path: String, method: String): HttpsURLConnection {
        val url = URL("https://127.0.0.1:$port$path")
        val conn = url.openConnection() as HttpsURLConnection
        conn.sslSocketFactory = sslContext.socketFactory
        conn.hostnameVerifier = HostnameVerifier { _, _ -> true }
        conn.requestMethod = method
        return conn
    }

    private fun trustAllSslContext(): SSLContext {
        val trustAll = arrayOf<TrustManager>(object : X509TrustManager {
            override fun getAcceptedIssuers(): Array<X509Certificate>? = null
            override fun checkClientTrusted(certs: Array<X509Certificate>?, authType: String?) {}
            override fun checkServerTrusted(certs: Array<X509Certificate>?, authType: String?) {}
        })
        val sc = SSLContext.getInstance("TLS")
        sc.init(null, trustAll, SecureRandom())
        return sc
    }

    @Test
    fun getFingerprintReturnsValidJsonAndDigest() {
        val conn = openHttpsConnection("/sync/fingerprint", "GET")
        conn.setRequestProperty("Authorization", "Bearer $token")
        assertEquals(200, conn.responseCode)

        val body = conn.inputStream.bufferedReader().readText()
        val json = Json.parseToJsonElement(body).jsonObject

        assertNotNull(json["digest"]?.jsonPrimitive?.content)
        assertEquals(AppDatabase.Schema.version.toString(), json["schemaVersion"]?.jsonPrimitive?.content)
        assertNotNull(json["countsByEntity"]?.jsonObject)
    }

    @Test
    fun getSnapshotDbExportsConsistentSqliteDatabase() {
        val conn = openHttpsConnection("/sync/snapshot/db", "GET")
        conn.setRequestProperty("Authorization", "Bearer $token")
        assertEquals(200, conn.responseCode)
        assertEquals(AppDatabase.Schema.version.toString(), conn.getHeaderField("X-Schema-Version"))
        assertNotNull(conn.getHeaderField("X-Dataset-Digest"))

        val bytes = conn.inputStream.use { it.readBytes() }
        assertTrue(bytes.size >= 16)
        val magic = bytes.sliceArray(0 until 16).toString(Charsets.US_ASCII)
        assertEquals("SQLite format 3\u0000", magic)

        val tempExport = File.createTempFile("verify_export_", ".db")
        try {
            tempExport.writeBytes(bytes)
            val testDriver = JdbcSqliteDriver("jdbc:sqlite:${tempExport.absolutePath}")
            val userVersion = testDriver.executeQuery(
                null,
                "PRAGMA user_version",
                { cursor -> QueryResult.Value(if (cursor.next().value) cursor.getLong(0) ?: 0L else 0L) },
                0
            ).value
            testDriver.close()
            assertEquals(AppDatabase.Schema.version, userVersion)
        } finally {
            tempExport.delete()
        }
    }

    @Test
    fun postSnapshotDbRejectsSchemaMismatch() {
        val conn = openHttpsConnection("/sync/snapshot/db", "POST")
        conn.setRequestProperty("Authorization", "Bearer $token")
        conn.setRequestProperty("X-Schema-Version", "999999")
        conn.doOutput = true
        conn.outputStream.use { it.write("fake-body".toByteArray()) }

        assertEquals(409, conn.responseCode)
        assertFalse(File(tempAppDataDir, "pending_adopt.json").exists())
    }

    @Test
    fun postSnapshotDbRejectsNonSqlitePayload() {
        val conn = openHttpsConnection("/sync/snapshot/db", "POST")
        conn.setRequestProperty("Authorization", "Bearer $token")
        conn.setRequestProperty("X-Schema-Version", AppDatabase.Schema.version.toString())
        conn.doOutput = true
        conn.outputStream.use { it.write("this is definitely not a sqlite database file".toByteArray()) }

        assertEquals(422, conn.responseCode)
        assertFalse(File(tempAppDataDir, "pending_adopt.json").exists())
        assertFalse(File(tempAppDataDir, "pending_adopt.db").exists())
    }

    @Test
    fun postSnapshotDbValidStagesDatabaseAndUpdatesStatus() {
        // 1. Obtener snapshot válido del GET
        val getConn = openHttpsConnection("/sync/snapshot/db", "GET")
        getConn.setRequestProperty("Authorization", "Bearer $token")
        val validBytes = getConn.inputStream.use { it.readBytes() }

        // 2. POST con el snapshot válido
        val postConn = openHttpsConnection("/sync/snapshot/db", "POST")
        postConn.setRequestProperty("Authorization", "Bearer $token")
        postConn.setRequestProperty("X-Schema-Version", AppDatabase.Schema.version.toString())
        postConn.setRequestProperty("X-Dataset-Digest", "test-valid-digest")
        postConn.doOutput = true
        postConn.outputStream.use { it.write(validBytes) }

        assertEquals(200, postConn.responseCode)

        val pendingMarker = File(tempAppDataDir, "pending_adopt.json")
        val pendingDb = File(tempAppDataDir, "pending_adopt.db")

        assertTrue(pendingMarker.exists())
        assertTrue(pendingDb.exists())

        val markerJson = Json.parseToJsonElement(pendingMarker.readText()).jsonObject
        assertEquals("test-device", markerJson["sourceDeviceId"]?.jsonPrimitive?.content)
        assertEquals("test-valid-digest", markerJson["digest"]?.jsonPrimitive?.content)
        assertEquals(AppDatabase.Schema.version.toString(), markerJson["schemaVersion"]?.jsonPrimitive?.content)

        // 3. Comprobar /sync/snapshot/status
        val statusConn = openHttpsConnection("/sync/snapshot/status", "GET")
        statusConn.setRequestProperty("Authorization", "Bearer $token")
        assertEquals(200, statusConn.responseCode)
        val statusJson = Json.parseToJsonElement(statusConn.inputStream.bufferedReader().readText()).jsonObject
        assertEquals("staged", statusJson["status"]?.jsonPrimitive?.content)
    }

    @Test
    fun loopbackDataRoutesWithoutTokenReturn401() {
        assertUnauthorized("/sync/pull", "GET")
        assertUnauthorized("/sync/push", "POST", """{"clientDeviceId":"local","changes":[]}""")
        assertUnauthorized("/sync/events", "GET")
        assertUnauthorized("/sync/fingerprint", "GET")
        assertUnauthorized("/sync/snapshot/status", "GET")
        assertUnauthorized("/sync/snapshot/db", "GET")
        assertUnauthorized(
            "/sync/documents/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            "GET",
        )
        assertUnauthorized("/sync/local-changes", "POST", "[]")

        val authed = openHttpsConnection("/sync/pull", "GET")
        authed.connectTimeout = 5_000
        authed.readTimeout = 5_000
        authed.setRequestProperty("Authorization", "Bearer $token")
        assertEquals(200, authed.responseCode)
        authed.disconnect()

        assertLocalChangesAcceptedWithBearer()
    }

    @Test
    fun localChangesLoopbackRequiresMatchingBearer() {
        assertUnauthorized("/sync/local-changes", "POST", "[]")

        val wrong = openHttpsConnection("/sync/local-changes", "POST")
        wrong.connectTimeout = 5_000
        wrong.readTimeout = 5_000
        wrong.doOutput = true
        wrong.setRequestProperty("Authorization", "Bearer token-incorrecto")
        wrong.setRequestProperty("Content-Type", "application/json")
        wrong.outputStream.use { it.write("[]".toByteArray()) }
        assertEquals(401, wrong.responseCode)
        val wrongBody = wrong.errorStream?.bufferedReader()?.readText().orEmpty()
        assertTrue(wrongBody.contains("unauthorized"), wrongBody)
        wrong.disconnect()

        assertLocalChangesAcceptedWithBearer()
    }

    private fun assertLocalChangesAcceptedWithBearer() {
        val local = openHttpsConnection("/sync/local-changes", "POST")
        local.connectTimeout = 5_000
        local.readTimeout = 5_000
        local.doOutput = true
        local.setRequestProperty("Authorization", "Bearer $token")
        local.setRequestProperty("Content-Type", "application/json")
        local.outputStream.use { it.write("[]".toByteArray()) }
        assertEquals(200, local.responseCode)
        local.disconnect()
    }

    @Test
    fun macAppLocalTokenIsAcceptedFromLoopbackEvenWithoutPairing() {
        server.revokePairing()

        val local = openHttpsConnection("/sync/pull", "GET")
        local.connectTimeout = 5_000
        local.readTimeout = 5_000
        local.setRequestProperty("Authorization", "Bearer $LOCAL_CLIENT_TOKEN")
        assertEquals(200, local.responseCode)
        local.disconnect()

        val wrong = openHttpsConnection("/sync/pull", "GET")
        wrong.connectTimeout = 5_000
        wrong.readTimeout = 5_000
        wrong.setRequestProperty("Authorization", "Bearer loopback-token")
        assertEquals(401, wrong.responseCode)
        wrong.disconnect()
    }

    private fun assertUnauthorized(path: String, method: String, body: String? = null) {
        val conn = openHttpsConnection(path, method)
        conn.connectTimeout = 5_000
        conn.readTimeout = 5_000
        if (body != null) {
            conn.doOutput = true
            conn.setRequestProperty("Content-Type", "application/json")
            conn.outputStream.use { it.write(body.toByteArray()) }
        }
        assertEquals(401, conn.responseCode, path)
        val error = conn.errorStream?.bufferedReader()?.readText().orEmpty()
        assertTrue(error.contains("unauthorized"), "$path -> $error")
        conn.disconnect()
    }

    @Test
    fun rePairingWithValidPinReplacesDeviceWithout409() {
        assertEquals("test-device", server.currentSnapshot().pairedDeviceId)

        val currentPin = server.currentPin()
        val conn = openHttpsConnection("/sync/handshake", "POST")
        conn.doOutput = true
        conn.outputStream.use {
            it.write("""{"pin":"$currentPin","deviceId":"new-ipad-device"}""".toByteArray())
        }

        assertEquals(200, conn.responseCode)
        val responseBody = conn.inputStream.bufferedReader().readText()
        val json = Json.parseToJsonElement(responseBody).jsonObject
        val newToken = json["token"]!!.jsonPrimitive.content
        assertNotNull(newToken)
        assertEquals("new-ipad-device", json["deviceId"]?.jsonPrimitive?.content)
        assertEquals("new-ipad-device", server.currentSnapshot().pairedDeviceId)
    }

    @Test
    fun testServiceUsesIsolatedKeystoreAndDoesNotOverwriteRealAppData() {
        assertTrue(File(tempAppDataDir, "sync_tls_identity.p12").exists())
        val realP12 = File(getAppDataPath("sync_tls_identity.p12"))
        val beforeMtime = if (realP12.exists()) realP12.lastModified() else -1L
        val beforeBytes = if (realP12.exists()) realP12.readBytes() else null

        val extraPort = ServerSocket(0).use { it.localPort }
        val extraServer = LocalSyncServer(
            port = extraPort,
            container = container,
            secureStoreServiceName = "com.migestor.sync.test.default-dir",
        )
        try {
            extraServer.start()
            assertTrue(extraServer.currentSnapshot().fingerprint.isNotBlank())
        } finally {
            extraServer.stop()
        }

        if (beforeBytes != null) {
            assertTrue(realP12.exists())
            assertEquals(beforeMtime, realP12.lastModified())
            assertTrue(beforeBytes.contentEquals(realP12.readBytes()))
        } else {
            assertFalse(realP12.exists())
        }
    }
}
