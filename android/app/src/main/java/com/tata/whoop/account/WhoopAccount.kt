package com.tata.whoop.account

import android.content.Context
import android.net.Uri
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import com.tata.whoop.BuildConfig
import com.tata.whoop.sync.HttpTransport
import com.tata.whoop.sync.UrlHttpTransport
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.io.File
import java.io.FileNotFoundException
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

private const val callbackUrl = "com.tata.whoop://oauth/whoop"

internal data class WhoopAccountUi(
    val configured: Boolean,
    val connected: Boolean = false,
    val awaitingConsent: Boolean = false,
    val busy: Boolean = false,
    val message: String? = null,
    val snapshot: WhoopSnapshot? = null,
)

internal class WhoopAccount private constructor(context: Context) {
    private val broker = BuildConfig.WHOOP_BROKER_URL
    private val http = UrlHttpTransport(followRedirects = false)
    private val api = WhoopApi(http)
    private val authorization = AuthorizationClient(broker, http)
    private val vault = AccountVault(context)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val operation = Mutex()
    private val mutable = MutableStateFlow(WhoopAccountUi(configured = broker.isNotEmpty()))
    val state = mutable.asStateFlow()

    private var session: Session? = null
    private var pending: Pending? = null
    private val initialized = scope.launch {
        val saved = try {
            withContext(Dispatchers.IO) { vault.load() }
        } catch (error: CancellationException) {
            throw error
        } catch (_: Exception) {
            mutable.update { it.copy(message = "Saved WHOOP sign-in could not be opened. Connect again.") }
            JSONObject()
        }
        session = saved.optJSONObject("session")?.let(Session::fromSaved)
        pending = saved.optJSONObject("pending")?.let(Pending::fromSaved)?.takeIf { it.valid }
        mutable.update { it.copy(connected = session != null, awaitingConsent = pending != null) }
    }

    fun connect(open: (Uri) -> Unit) = execute {
        if (session != null) return@execute
        val (url, request) = authorization.begin()
        persist(session = null, pending = request)
        pending = request
        mutable.update { it.copy(awaitingConsent = true) }
        open(url)
    }

    fun accept(uri: Uri?): Boolean {
        if (uri?.scheme != "com.tata.whoop" || uri.encodedAuthority != "oauth" ||
            uri.encodedPath != "/whoop" || uri.fragment != null
        ) return false

        val returnedState = uri.getQueryParameters("state").singleOrNull() ?: return false
        val code = uri.getQueryParameters("code").singleOrNull()
        val denied = uri.getQueryParameter("error") != null
        execute {
            val request = pending ?: return@execute
            if (request.state != returnedState) return@execute
            if (!request.valid || denied || code.isNullOrBlank() || code.length > 4096) {
                persist(session = null, pending = null)
                pending = null
                mutable.update { it.copy(awaitingConsent = false, message = "WHOOP sign-in expired or was declined. Connect again.") }
                return@execute
            }
            val connected = authorization.exchange(code, request)
            persist(session = connected, pending = null)
            session = connected
            pending = null
            mutable.update { it.copy(connected = true, awaitingConsent = false) }
            pull()
        }
        return true
    }

    fun refresh() = execute {
        if (session != null) pull()
    }

    fun disconnect() = execute {
        if (session != null) {
            val access = activeToken()
            try {
                api.revoke(access)
            } catch (error: WhoopHttpException) {
                if (error.status != 401) throw error
                try {
                    api.revoke(activeToken(force = true))
                } catch (retry: WhoopHttpException) {
                    if (retry.status == 401) throw AuthorizationExpired()
                    throw retry
                }
            }
            clear()
        }
    }

    private suspend fun pull() {
        val snapshot = try {
            api.read(activeToken())
        } catch (error: WhoopHttpException) {
            if (error.status != 401) throw error
            try {
                api.read(activeToken(force = true))
            } catch (retry: WhoopHttpException) {
                if (retry.status == 401) throw AuthorizationExpired()
                throw retry
            }
        }
        mutable.update { it.copy(snapshot = snapshot) }
    }

    private suspend fun activeToken(force: Boolean = false): String {
        val current = session ?: throw AuthorizationExpired()
        if (!force && current.expiresAt > System.currentTimeMillis() + 30_000) {
            return current.accessToken
        }
        val refresh = current.refreshToken ?: throw AuthorizationExpired()
        val next = authorization.refresh(refresh)
        persist(session = next, pending = pending)
        session = next
        return next.accessToken
    }

    private fun execute(block: suspend () -> Unit) {
        if (broker.isEmpty()) return
        scope.launch {
            initialized.join()
            operation.withLock {
                mutable.update { it.copy(busy = true, message = null) }
                try {
                    block()
                } catch (error: CancellationException) {
                    throw error
                } catch (_: AuthorizationExpired) {
                    clear()
                    mutable.update { it.copy(message = "WHOOP sign-in expired. Connect again.") }
                } catch (error: WhoopHttpException) {
                    val message = if (error.status == 429) "WHOOP request limit reached. Try again later."
                    else "WHOOP could not complete the request. Try again."
                    mutable.update { it.copy(message = message) }
                } catch (_: Exception) {
                    mutable.update { it.copy(message = "Could not connect to WHOOP. Check your connection and try again.") }
                } finally {
                    mutable.update { it.copy(busy = false) }
                }
            }
        }
    }

    private suspend fun clear() {
        persist(session = null, pending = null)
        session = null
        pending = null
        mutable.update { it.copy(connected = false, awaitingConsent = false, snapshot = null) }
    }

    private suspend fun persist(session: Session?, pending: Pending?) = withContext(Dispatchers.IO) {
        vault.save(JSONObject().put("session", session?.json()).put("pending", pending?.json()))
    }

    companion object {
        private var instance: WhoopAccount? = null

        @Synchronized
        fun get(context: Context): WhoopAccount =
            instance ?: WhoopAccount(context.applicationContext).also { instance = it }
    }
}

private class AuthorizationExpired : Exception()

private class AuthorizationClient(private val broker: String, private val http: HttpTransport) {
    suspend fun begin(): Pair<Uri, Pending> {
        val response = post("connect", JSONObject())
        val state = response.getString("state")
        require(state.matches(Regex("[A-Z2-7]{8}")))
        val uri = Uri.parse(response.getString("authorization_url"))
        require(
            uri.scheme == "https" && uri.encodedAuthority == "api.prod.whoop.com" &&
                uri.path == "/oauth/oauth2/auth" && uri.getQueryParameter("state") == state &&
                uri.getQueryParameter("redirect_uri") == callbackUrl,
        )
        val pending = Pending(state, response.getString("ticket"), System.currentTimeMillis() + 600_000)
        return uri to pending
    }

    suspend fun exchange(code: String, pending: Pending): Session = token(
        post("exchange", JSONObject().put("code", code).put("state", pending.state).put("ticket", pending.ticket)),
    )

    suspend fun refresh(current: String): Session = token(
        post("refresh", JSONObject().put("refresh_token", current)),
        previousRefresh = current,
    )

    private suspend fun post(action: String, request: JSONObject): JSONObject {
        val (status, response) = http.send(
            "POST", "$broker/v1/whoop/$action", mapOf("Accept" to "application/json"), request.toString(),
        )
        if (status == 401) throw AuthorizationExpired()
        if (status != 200) throw WhoopHttpException(status)
        return JSONObject(response)
    }

    private fun token(response: JSONObject, previousRefresh: String? = null): Session {
        val access = response.getString("access_token")
        val expires = response.getLong("expires_in")
        require(access.isNotBlank() && expires in 1..31_536_000)
        return Session(access, response.string("refresh_token") ?: previousRefresh, System.currentTimeMillis() + expires * 1000)
    }
}

private data class Session(val accessToken: String, val refreshToken: String?, val expiresAt: Long) {
    fun json() = JSONObject().put("access_token", accessToken).put("refresh_token", refreshToken).put("expires_at", expiresAt)

    companion object {
        fun fromSaved(json: JSONObject): Session? = json.string("access_token")?.let {
            Session(it, json.string("refresh_token"), json.optLong("expires_at"))
        }
    }
}

private data class Pending(val state: String, val ticket: String, val expiresAt: Long) {
    val valid get() = expiresAt > System.currentTimeMillis()

    fun json() = JSONObject().put("state", state).put("ticket", ticket).put("expires_at", expiresAt)

    companion object {
        fun fromSaved(json: JSONObject): Pending? {
            val state = json.string("state") ?: return null
            val ticket = json.string("ticket") ?: return null
            return Pending(state, ticket, json.optLong("expires_at"))
        }
    }
}

private class AccountVault(context: Context) {
    private val file = AtomicFile(File(context.noBackupFilesDir, "whoop-account"))
    private val alias = "whoob-whoop-oauth-v1"

    fun load(): JSONObject {
        val bytes = try {
            file.readFully()
        } catch (_: FileNotFoundException) {
            return JSONObject()
        }
        require(bytes.size > 12)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, bytes.copyOfRange(0, 12)))
        return JSONObject(cipher.doFinal(bytes, 12, bytes.size - 12).toString(Charsets.UTF_8))
    }

    fun save(document: JSONObject) {
        if (document.length() == 0) {
            file.delete()
            return
        }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key())
        val bytes = cipher.iv + cipher.doFinal(document.toString().toByteArray(Charsets.UTF_8))
        val output = file.startWrite()
        try {
            output.write(bytes)
            file.finishWrite(output)
        } catch (error: Exception) {
            file.failWrite(output)
            throw error
        }
    }

    private fun key(): SecretKey {
        val keys = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (keys.getKey(alias, null) as? SecretKey)?.let { return it }
        val spec = KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .build()
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").run {
            init(spec)
            generateKey()
        }
    }
}
