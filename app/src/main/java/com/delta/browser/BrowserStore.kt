package com.delta.browser

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Log
import android.util.Base64
import java.net.URI
import java.nio.ByteBuffer
import java.security.KeyStore
import java.security.GeneralSecurityException
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import org.json.JSONException
import org.json.JSONArray
import org.json.JSONObject

internal data class BrowserPreferences(
    val homepage: String = "https://www.google.com",
    val searchEngine: String = "Google",
    val newTabMode: String = "home",
    val startupMode: String = "restore",
    val theme: String = "System",
    val safeBrowsingEnabled: Boolean = true,
    val googleAIMode: Boolean = false
)

internal data class BrowserTab(val id: Long, val url: String, val title: String)
internal data class BrowserItem(val title: String, val url: String, val date: Long = System.currentTimeMillis())
internal data class DownloadItem(
    val id: Long,
    val title: String,
    val status: Int,
    val uri: String?,
    val downloadedBytes: Long,
    val totalBytes: Long
) {
    val progress: Int
        get() = if (totalBytes <= 0L) 0 else ((downloadedBytes * 100) / totalBytes).toInt().coerceIn(0, 100)
}

internal class BrowserStore(context: Context) {
    private val preferences = context.getSharedPreferences("delta-browser", Context.MODE_PRIVATE)
    private val tag = "DeltaBrowserStore"
    private val securePrefix = "secure."
    private val encryptionAlias = "com.delta.browser.local-state.aes-gcm"
    private val legacyKeys = listOf(
        "homepage", "searchEngine", "newTabMode", "startupMode", "theme", "safeBrowsingEnabled", "googleAIMode",
        "bookmarks", "shortcuts", "history", "open-tabs", "download-ids"
    )
    private var encryptionUnavailable = false

    init {
        migrateLegacyValues()
    }

    fun loadPreferences(): BrowserPreferences {
        val homepage = readString("homepage", "https://www.google.com")
        val searchEngine = readString("searchEngine", "Google")
        val newTabMode = readString("newTabMode", "home")
        val startupMode = readString("startupMode", "restore")
        val theme = readString("theme", "System")
        val safeBrowsingEnabled = readString("safeBrowsingEnabled", "true").toBooleanStrictOrNull() ?: true
        val googleAIMode = readString("googleAIMode", "false").toBooleanStrictOrNull() ?: false
        return BrowserPreferences(
            homepage = homepage.takeIf { isWebUrl(it) || it.equals("about:blank", true) }
                ?: "https://www.google.com",
            searchEngine = searchEngine.takeIf { it in setOf("Google", "Bing", "DuckDuckGo") } ?: "Google",
            newTabMode = newTabMode.takeIf { it in setOf("home", "about") } ?: "home",
            startupMode = startupMode.takeIf { it in setOf("restore", "homepage", "about") } ?: "restore",
            theme = theme.takeIf { it in setOf("System", "Light", "Dark") } ?: "System",
            safeBrowsingEnabled = safeBrowsingEnabled,
            googleAIMode = googleAIMode
        )
    }

    fun savePreferences(value: BrowserPreferences) {
        writeString("homepage", value.homepage)
        writeString("searchEngine", value.searchEngine)
        writeString("newTabMode", value.newTabMode)
        writeString("startupMode", value.startupMode)
        writeString("theme", value.theme)
        writeString("safeBrowsingEnabled", value.safeBrowsingEnabled.toString())
        writeString("googleAIMode", value.googleAIMode.toString())
    }

    fun loadBookmarks(): List<BrowserItem> = if (containsValue("bookmarks")) {
        readItems("bookmarks")
    } else {
        listOf(
            BrowserItem("Google", "https://www.google.com"),
            BrowserItem("YouTube", "https://www.youtube.com"),
            BrowserItem("Wikipedia", "https://www.wikipedia.org"),
            BrowserItem("GitHub", "https://github.com"),
            BrowserItem("Roblox", "https://www.roblox.com")
        )
    }

    fun saveBookmarks(items: List<BrowserItem>) = writeItems("bookmarks", items)

    fun loadShortcuts(): List<BrowserItem> = if (containsValue("shortcuts")) {
        readItems("shortcuts")
    } else if (containsValue("bookmarks")) {
        readItems("bookmarks")
    } else {
        loadBookmarks()
    }

    fun saveShortcuts(items: List<BrowserItem>) = writeItems("shortcuts", items)

    fun loadHistory(): List<BrowserItem> = readItems("history")

    fun addHistory(item: BrowserItem) {
        if (item.url.startsWith("about:", true) ||
            item.url.startsWith("file:", true) ||
            item.url.startsWith("content:", true) ||
            item.url.startsWith("delta:", true)
        ) return
        if (item.title.length > 512 || !isWebUrl(item.url)) return
        val updated = (listOf(item) + loadHistory().filterNot { it.url == item.url }).take(1000)
        writeItems("history", updated)
    }

    fun clearHistory() = removeValue("history")

    fun loadTabs(): List<String> {
        val source = readString("open-tabs", "")
        if (source.isEmpty()) return emptyList()
        if (source.length > 64 * 1024) {
            Log.w(tag, "Saved tab list exceeds the 64 KiB limit")
            return emptyList()
        }
        return try {
            val array = JSONArray(source)
            List(minOf(array.length(), 20)) { index -> array.getString(index) }
                .filter { isWebUrl(it) || it.equals("about:blank", true) }
        } catch (error: JSONException) {
            Log.w(tag, "Saved tabs are invalid; starting with a new tab", error)
            emptyList()
        }
    }

    fun saveTabs(tabs: List<BrowserTab>) {
        val array = JSONArray()
        tabs.asSequence()
            .map { it.url }
            .filter { isWebUrl(it) || it.equals("about:blank", true) }
            .take(20)
            .forEach { array.put(it) }
        writeString("open-tabs", array.toString())
    }

    fun loadDownloadIds(): List<Long> {
        val source = readString("download-ids", "")
        if (source.isEmpty()) return emptyList()
        if (source.length > 64 * 1024) {
            Log.w(tag, "Saved download list exceeds the 64 KiB limit")
            return emptyList()
        }
        return try {
            val array = JSONArray(source)
            List(minOf(array.length(), 100)) { index -> array.getLong(index) }.filter { it > 0L }
        } catch (error: JSONException) {
            Log.w(tag, "Saved download list is invalid", error)
            emptyList()
        }
    }

    fun addDownloadId(id: Long) {
        if (id <= 0L) return
        val values = (loadDownloadIds() + id).takeLast(100)
        val array = JSONArray()
        values.forEach { array.put(it) }
        writeString("download-ids", array.toString())
    }

    private fun readItems(key: String): List<BrowserItem> {
        val source = readString(key, "")
        if (source.isEmpty()) return emptyList()
        if (source.length > 4 * 1024 * 1024) {
            Log.w(tag, "Saved $key data exceeds the 4 MiB limit")
            return emptyList()
        }
        return try {
            val array = JSONArray(source)
            List(minOf(array.length(), if (key == "history") 1000 else 500)) { index ->
                val item = array.getJSONObject(index)
                val title = item.optString("title", "")
                val url = item.optString("url", "")
                BrowserItem(title.take(512), url, item.optLong("date", 0L))
            }.filter { isWebUrl(it.url) }
        } catch (error: JSONException) {
            Log.w(tag, "Saved $key data is invalid", error)
            emptyList()
        }
    }

    private fun writeItems(key: String, items: List<BrowserItem>) {
        val array = JSONArray()
        items.asSequence()
            .filter { it.title.length <= 512 && isWebUrl(it.url) }
            .take(if (key == "history") 1000 else 500)
            .forEach { item ->
            array.put(JSONObject().apply {
                put("title", item.title)
                put("url", item.url)
                put("date", item.date)
            })
        }
        writeString(key, array.toString())
    }

    private fun readString(key: String, fallback: String): String {
        val encryptedKey = securePrefix + key
        if (preferences.contains(encryptedKey)) {
            return try {
                val encoded = preferences.getString(encryptedKey, null)
                    ?: throw GeneralSecurityException("Encrypted $key preference is empty")
                decrypt(key, encoded)
            } catch (error: GeneralSecurityException) {
                encryptionUnavailable = true
                Log.e(tag, "Could not decrypt saved $key; encrypted data will be preserved", error)
                fallback
            } catch (error: IllegalArgumentException) {
                encryptionUnavailable = true
                Log.e(tag, "Could not decrypt saved $key; encrypted data will be preserved", error)
                fallback
            } catch (error: ClassCastException) {
                encryptionUnavailable = true
                Log.e(tag, "Encrypted $key preference has an invalid type; data will be preserved", error)
                fallback
            }
        }
        return try {
            preferences.getString(key, fallback) ?: fallback
        } catch (error: ClassCastException) {
            Log.w(tag, "Saved $key preference has an invalid type", error)
            fallback
        }
    }

    private fun containsValue(key: String): Boolean =
        preferences.contains(securePrefix + key) || preferences.contains(key)

    private fun writeString(key: String, value: String) {
        if (encryptionUnavailable) {
            Log.e(tag, "Skipped saving $key because encrypted browser data is unavailable")
            return
        }
        try {
            val encrypted = encrypt(key, value)
            preferences.edit().putString(securePrefix + key, encrypted).remove(key).apply()
        } catch (error: GeneralSecurityException) {
            encryptionUnavailable = true
            Log.e(tag, "Could not encrypt $key; existing browser data will be preserved", error)
        } catch (error: IllegalArgumentException) {
            encryptionUnavailable = true
            Log.e(tag, "Could not encrypt $key; existing browser data will be preserved", error)
        }
    }

    private fun removeValue(key: String) {
        preferences.edit().remove(securePrefix + key).remove(key).apply()
    }

    private fun migrateLegacyValues() {
        try {
            val encryptedValues = legacyKeys.filter { preferences.contains(securePrefix + it) }
            if (encryptedValues.isNotEmpty() && loadExistingKey() == null) {
                encryptionUnavailable = true
                Log.e(tag, "Android Keystore key is missing; encrypted browser data will be preserved")
                return
            }
            encryptedValues.forEach { key ->
                decrypt(key, preferences.getString(securePrefix + key, null) ?: "")
            }
            val editor = preferences.edit()
            val migratedKeys = mutableListOf<String>()
            legacyKeys.forEach { key ->
                if (preferences.contains(key) && !preferences.contains(securePrefix + key)) {
                    val value = preferences.getString(key, null)
                    if (value != null) {
                        editor.putString(securePrefix + key, encrypt(key, value))
                        migratedKeys.add(key)
                    }
                }
            }
            if (migratedKeys.isNotEmpty()) {
                migratedKeys.forEach(editor::remove)
                check(editor.commit()) { "Could not commit encrypted browser-data migration" }
            } else if (legacyKeys.any(preferences::contains)) {
                Log.w(tag, "Legacy browser preferences were left unchanged because their types are unsupported")
            }
        } catch (error: GeneralSecurityException) {
            encryptionUnavailable = true
            Log.e(tag, "Could not migrate browser data to encrypted storage", error)
        } catch (error: IllegalArgumentException) {
            encryptionUnavailable = true
            Log.e(tag, "Could not migrate browser data to encrypted storage", error)
        } catch (error: ClassCastException) {
            encryptionUnavailable = true
            Log.e(tag, "Could not migrate browser data because a legacy value has an unsupported type", error)
        } catch (error: IllegalStateException) {
            encryptionUnavailable = true
            Log.e(tag, "Could not migrate browser data to encrypted storage", error)
        }
    }

    private fun loadExistingKey(): SecretKey? {
        val keyStore = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        return (keyStore.getKey(encryptionAlias, null) as? SecretKey)
    }

    private fun encryptionKey(): SecretKey {
        loadExistingKey()?.let { return it }
        if (legacyKeys.any { preferences.contains(securePrefix + it) }) {
            throw GeneralSecurityException("The encryption key for existing browser data is missing")
        }
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        generator.init(
            KeyGenParameterSpec.Builder(
                encryptionAlias,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .setRandomizedEncryptionRequired(true)
                .build()
        )
        return generator.generateKey()
    }

    private fun encrypt(key: String, value: String): String {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, encryptionKey())
        cipher.updateAAD(key.toByteArray(Charsets.UTF_8))
        val encrypted = cipher.doFinal(value.toByteArray(Charsets.UTF_8))
        val payload = ByteBuffer.allocate(cipher.iv.size + encrypted.size)
            .put(cipher.iv)
            .put(encrypted)
            .array()
        return Base64.encodeToString(payload, Base64.NO_WRAP)
    }

    private fun decrypt(key: String, encoded: String): String {
        val payload = Base64.decode(encoded, Base64.NO_WRAP)
        if (payload.size <= 12) throw GeneralSecurityException("Invalid encrypted value")
        val nonce = payload.copyOfRange(0, 12)
        val ciphertext = payload.copyOfRange(12, payload.size)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, loadExistingKey()
            ?: throw GeneralSecurityException("Android Keystore key is missing"), GCMParameterSpec(128, nonce))
        cipher.updateAAD(key.toByteArray(Charsets.UTF_8))
        return String(cipher.doFinal(ciphertext), Charsets.UTF_8)
    }

    private fun isWebUrl(value: String): Boolean {
        if (value.isBlank() || value.length > 4096) return false
        return try {
            val uri = URI(value)
            uri.scheme?.lowercase() in setOf("http", "https") &&
                !uri.host.isNullOrBlank() && uri.rawUserInfo == null
        } catch (_: java.net.URISyntaxException) {
            false
        }
    }
}
