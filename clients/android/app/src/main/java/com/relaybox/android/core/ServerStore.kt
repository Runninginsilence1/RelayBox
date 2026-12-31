package com.relaybox.android.core

import android.content.Context
import org.json.JSONArray

class ServerStore(context: Context) {
    private val prefs = context.applicationContext.getSharedPreferences("relaybox_store", Context.MODE_PRIVATE)

    fun loadProfiles(): List<ServerProfile> {
        val raw = prefs.getString(KEY_PROFILES, null) ?: return emptyList()
        return runCatching {
            val arr = JSONArray(raw)
            (0 until arr.length()).map { ServerProfile.fromJson(arr.getJSONObject(it)) }
        }.getOrDefault(emptyList())
    }

    fun saveProfiles(profiles: List<ServerProfile>) {
        val arr = JSONArray()
        profiles.forEach { arr.put(it.toJson()) }
        prefs.edit().putString(KEY_PROFILES, arr.toString()).apply()
    }

    fun upsert(profile: ServerProfile): List<ServerProfile> {
        val list = loadProfiles().toMutableList()
        val idx = list.indexOfFirst { it.id == profile.id }
        if (idx >= 0) list[idx] = profile else list.add(profile)
        saveProfiles(list)
        return list
    }

    fun remove(id: String): List<ServerProfile> {
        val list = loadProfiles().filterNot { it.id == id }
        saveProfiles(list)
        return list
    }

    var preferredServerId: String?
        get() = prefs.getString(KEY_PREFERRED, null)
        set(value) { prefs.edit().putString(KEY_PREFERRED, value).apply() }

    var collapseLongText: Boolean
        get() = prefs.getBoolean(KEY_COLLAPSE_LONG_TEXT, true)
        set(value) { prefs.edit().putBoolean(KEY_COLLAPSE_LONG_TEXT, value).apply() }

    companion object {
        private const val KEY_PROFILES = "profiles"
        private const val KEY_PREFERRED = "preferred_server_id"
        private const val KEY_COLLAPSE_LONG_TEXT = "collapse_long_text"
    }
}
