package com.tata.whoop.sync

import android.content.Context
import android.util.Base64
import androidx.credentials.CredentialManager
import androidx.credentials.CustomCredential
import androidx.credentials.GetCredentialRequest
import androidx.credentials.exceptions.GetCredentialException
import com.google.android.libraries.identity.googleid.GetSignInWithGoogleOption
import com.google.android.libraries.identity.googleid.GoogleIdTokenCredential
import com.tata.whoop.R
import org.json.JSONObject

data class GoogleAccountInfo(
    val sub: String,
    val email: String?,
    val idToken: String,
)

class GoogleTokenProvider(private val activityContext: Context) : TokenProvider {
    override val provider: String = "google"

    private val credentialManager = CredentialManager.create(activityContext)
    private var cachedToken: String? = null
    private var cachedSubject: String? = null
    private var cachedExpiresAtSec: Long? = null

    val subject: String?
        get() = cachedSubject

    suspend fun signIn(): GoogleAccountInfo {
        // GetSignInWithGoogleOption = the explicit "Sign in with Google" button flow: it always presents the full
        // account chooser when accounts exist, unlike GetGoogleIdOption which returns NoCredentialException on this
        // device (multiple Google accounts present, but none "authorized" yet for this app). Suits our explicit button.
        val option = GetSignInWithGoogleOption.Builder(activityContext.getString(R.string.server_client_id).trim()).build()
        val request = GetCredentialRequest.Builder()
            .addCredentialOption(option)
            .build()

        val credential = try {
            credentialManager.getCredential(activityContext, request).credential
        } catch (e: GetCredentialException) {
            throw IllegalStateException("Google sign-in failed: ${e.message ?: e::class.java.simpleName}", e)
        }

        val googleCredential = when (credential) {
            is CustomCredential -> {
                if (credential.type != GoogleIdTokenCredential.TYPE_GOOGLE_ID_TOKEN_CREDENTIAL) {
                    throw IllegalStateException("Google sign-in returned unsupported credential: ${credential.type}")
                }
                GoogleIdTokenCredential.createFrom(credential.data)
            }
            else -> throw IllegalStateException("Google sign-in returned unsupported credential")
        }

        val token = googleCredential.idToken
        val payload = parsePayload(token)
        val sub = payload.getString("sub")
        cachedToken = token
        cachedSubject = sub
        cachedExpiresAtSec = payload.optLong("exp").takeIf { it > 0L }
        return GoogleAccountInfo(sub = sub, email = googleCredential.id, idToken = token)
    }

    override suspend fun idToken(): String {
        val token = cachedToken ?: throw IllegalStateException("not signed in")
        if (isExpired()) return signIn().idToken
        return token
    }

    private fun isExpired(): Boolean {
        val expiresAt = cachedExpiresAtSec ?: return false
        return System.currentTimeMillis() / 1000L >= expiresAt - EXPIRY_SKEW_SEC
    }

    private fun parsePayload(idToken: String): JSONObject {
        val parts = idToken.split(".")
        require(parts.size >= 2) { "Google id-token is malformed" }
        val payload = Base64.decode(parts[1], Base64.URL_SAFE or Base64.NO_PADDING or Base64.NO_WRAP)
            .toString(Charsets.UTF_8)
        return JSONObject(payload)
    }

    private companion object {
        const val EXPIRY_SKEW_SEC = 60L
    }
}
