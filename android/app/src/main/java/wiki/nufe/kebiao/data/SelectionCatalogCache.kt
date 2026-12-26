package wiki.nufe.kebiao.data

import android.content.Context
import android.util.AtomicFile
import java.io.File
import java.security.MessageDigest
import java.util.Base64
import org.json.JSONObject

/** 目录可能很大，单独写加密文件，避免在主线程解析包含所有教学班的 SharedPreferences。 */
internal object SelectionCatalogCache {
    private const val MAX_ENTRIES = 6
    private const val MAX_BYTES = 3 * 1024 * 1024
    data class Entry(val data: SelectionCatalog, val savedAt: Long) {
        fun isFresh(now: Long = System.currentTimeMillis()) =
            CourseSelectionClient.isWithin(savedAt, now, CourseSelectionClient.TTL_CATALOG_MS)
    }
    private val memory = LinkedHashMap<String, Entry>(MAX_ENTRIES, 0.75f, true)

    internal fun key(turn: SelectionTurn, scope: String?, hosted: Boolean): String {
        val raw = "$hosted:${turn.id}:${turn.studentId}:${scope.orEmpty()}"
        val digest = MessageDigest.getInstance("SHA-256").digest(raw.toByteArray())
        return Base64.getUrlEncoder().withoutPadding().encodeToString(digest)
    }

    private fun directory(app: Context) = File(app.noBackupFilesDir, "selection-catalogs")
    private fun purpose(key: String) = "selection-catalog-v1/$key"
    private fun valid(time: Long, now: Long) =
        CourseSelectionClient.isWithin(time, now, CourseSelectionClient.MAX_STALE_CATALOG_MS)

    @Synchronized
    private fun remember(key: String, entry: Entry) {
        memory[key] = entry
        while (memory.size > MAX_ENTRIES) memory.remove(memory.keys.first())
    }

    @Synchronized
    fun clear(app: Context) {
        memory.clear()
        directory(app).listFiles()?.forEach { it.delete() }
    }

    // 仅读数据，不在异步解密后写回内存，避免重新引入退出前的目录。
    fun read(app: Context, turn: SelectionTurn, key: String): Entry? {
        val now = System.currentTimeMillis()
        synchronized(this) { memory[key] }?.takeIf { valid(it.savedAt, now) }?.let { return it }
        val file = File(directory(app), key)
        if (!file.isFile || file.length() > MAX_BYTES) return null
        return runCatching {
            val encrypted = synchronized(this) { AtomicFile(file).readFully() }
            val bytes = DeviceKeys.decrypt(encrypted, purpose(key))
            val payload = JSONObject(String(bytes, Charsets.UTF_8))
            if (!valid(payload.getLong("updated_at"), now)) return null
            Entry(CourseSelectionClient.parseCatalog(turn, payload), payload.getLong("updated_at"))
        }.getOrNull()
    }

    fun encode(key: String, data: SelectionCatalog, now: Long): ByteArray? = runCatching {
        val bytes = CourseSelectionClient.catalogToJson(data, now).toString().toByteArray()
        if (bytes.size > MAX_BYTES) return null
        DeviceKeys.encrypt(bytes, purpose(key)).takeIf { it.size <= MAX_BYTES }
    }.getOrNull()

    @Synchronized
    fun save(app: Context, key: String, data: SelectionCatalog, now: Long, encrypted: ByteArray?) {
        if (encrypted == null) memory.remove(key) else remember(key, Entry(data, now))
        runCatching {
            val dir = directory(app)
            val target = AtomicFile(File(dir, key))
            if (encrypted == null) {
                target.delete()
                return
            }
            dir.mkdirs()
            val out = target.startWrite()
            try {
                out.write(encrypted)
                target.finishWrite(out)
            } catch (e: Exception) {
                target.failWrite(out)
                throw e
            }
            dir.listFiles().orEmpty().filterNot { it.name == key }
                .sortedByDescending { it.lastModified() }
                .forEachIndexed { i, old ->
                    if (i >= MAX_ENTRIES - 1 || !valid(old.lastModified(), System.currentTimeMillis())) old.delete()
                }
        }
    }
}
