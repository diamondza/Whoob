package com.tata.whoop.sync

import com.tata.whoop.e2ee.Envelope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL

interface TokenProvider {
    val provider: String
    suspend fun idToken(): String
}

sealed interface PutResult {
    data class Ok(val version: String) : PutResult
    data class Conflict(val serverVersion: String?) : PutResult
    data class Error(val code: Int, val message: String) : PutResult
}

data class RemoteMeta(val version: String, val updatedAt: Double, val deviceId: String)
data class RemoteBlob(val version: String, val envelope: Envelope)

fun interface HttpTransport {
    suspend fun send(
        method: String,
        url: String,
        headers: Map<String, String>,
        body: String?,
    ): Pair<Int, String>
}

class SyncClient(
    baseUrl: String,
    private val tokens: TokenProvider,
    private val http: HttpTransport,
) {
    private val baseUrl = baseUrl.trimEnd('/')

    suspend fun getMeta(): RemoteMeta? {
        val (status, body) = http.send("GET", "$baseUrl/v1/meta", authHeaders(), null)
        if (status == 404) return null
        if (status != 200) throw IllegalStateException("GET /v1/meta failed: $status ${errorMessage(body)}")

        val json = JSONObject(body)
        return RemoteMeta(
            version = json.getString("version"),
            updatedAt = json.getDouble("updatedAt"),
            deviceId = json.getString("deviceId"),
        )
    }

    suspend fun getBlob(): RemoteBlob? {
        val (status, body) = http.send("GET", "$baseUrl/v1/blob", authHeaders(), null)
        if (status == 404) return null
        if (status != 200) throw IllegalStateException("GET /v1/blob failed: $status ${errorMessage(body)}")

        val json = JSONObject(body)
        return RemoteBlob(
            version = json.getString("version"),
            envelope = Envelope.fromJson(json.getJSONObject("envelope").toString()),
        )
    }

    suspend fun putBlob(version: String, envelope: Envelope): PutResult {
        val body = JSONObject()
            .put("version", version)
            .put("envelope", JSONObject(envelope.toJson()))
            .toString()
        val (status, responseBody) = http.send("PUT", "$baseUrl/v1/blob", authHeaders(), body)
        return when (status) {
            200 -> PutResult.Ok(JSONObject(responseBody).getString("version"))
            409 -> {
                val json = JSONObject(responseBody)
                PutResult.Conflict(json.optString("serverVersion").takeIf { it.isNotEmpty() })
            }
            in 400..599 -> PutResult.Error(status, errorMessage(responseBody))
            else -> PutResult.Error(status, responseBody)
        }
    }

    suspend fun deleteAccount(): Boolean {
        val (status, body) = http.send("DELETE", "$baseUrl/v1/account", authHeaders(), null)
        return status == 200 && JSONObject(body).optBoolean("deleted", false)
    }

    private suspend fun authHeaders(): Map<String, String> =
        mapOf(
            "Authorization" to "Bearer ${tokens.idToken()}",
            "x-auth-provider" to tokens.provider,
        )

    private fun errorMessage(body: String): String =
        runCatching { JSONObject(body).optString("error") }.getOrNull()?.takeIf { it.isNotEmpty() } ?: body
}

class UrlHttpTransport(private val followRedirects: Boolean = true) : HttpTransport {
    override suspend fun send(
        method: String,
        url: String,
        headers: Map<String, String>,
        body: String?,
    ): Pair<Int, String> = withContext(Dispatchers.IO) {
        val connection = (URL(url).openConnection() as HttpURLConnection).apply {
            requestMethod = method
            instanceFollowRedirects = followRedirects
            connectTimeout = 15_000
            readTimeout = 15_000
            doInput = true
            headers.forEach { (key, value) -> setRequestProperty(key, value) }
            if (body != null) {
                doOutput = true
                setRequestProperty("Content-Type", "application/json")
                outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
            }
        }

        try {
            val status = connection.responseCode
            val stream = if (status in 200..399) connection.inputStream else connection.errorStream
            val responseBody = stream?.bufferedReader(Charsets.UTF_8)?.use { it.readText() }.orEmpty()
            status to responseBody
        } finally {
            connection.disconnect()
        }
    }
}
