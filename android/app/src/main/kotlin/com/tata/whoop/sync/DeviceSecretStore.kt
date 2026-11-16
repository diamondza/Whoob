package com.tata.whoop.sync

import android.content.Context
import android.util.Base64
import java.security.SecureRandom

object DeviceSecretStore {
    @Synchronized
    fun getOrCreate(context: Context): String {
        val prefs = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        prefs.getString(KEY_SECRET, null)?.let { return it }

        val bytes = ByteArray(32)
        SecureRandom().nextBytes(bytes)
        val secret = Base64.encodeToString(bytes, Base64.NO_WRAP)
        prefs.edit().putString(KEY_SECRET, secret).commit()
        return secret
    }

    private const val PREFS_NAME = "whoop_sync_secret"
    private const val KEY_SECRET = "device_secret"
}
