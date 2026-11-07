package rhine.music.database.node

import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.security.MessageDigest

/** bundle.json 不合法或解压内容被篡改时抛出；NodeHost 会把它转成 FlutterError。 */
internal class BundleFormatException(message: String) : Exception(message)

internal data class BundleEntry(val path: String, val size: Long, val sha256: String)

internal data class BundleManifest(
    val format: Int,
    val bundleVersion: String,
    val entries: List<BundleEntry>,
) {
    companion object {
        const val SUPPORTED_FORMAT = 1
        private val SHA256_PATTERN = Regex("[0-9a-f]{64}")
        val REQUIRED_ENTRIES = listOf(
            "MusicBridge/ios-runtime.cjs",
            "MusicBridge/worker.cjs",
        )

        fun parse(text: String): BundleManifest {
            val root = try {
                JSONObject(text)
            } catch (error: Exception) {
                throw BundleFormatException("bundle.json 不是合法 JSON: ${error.message}")
            }
            val format = root.optInt("format", -1)
            if (format != SUPPORTED_FORMAT) {
                throw BundleFormatException("不支持的 bundle format=$format")
            }
            val version = root.optString("bundleVersion")
            if (version.isBlank()) {
                throw BundleFormatException("bundleVersion 为空")
            }
            val files = root.optJSONArray("files") ?: throw BundleFormatException("缺少 files 数组")
            val entries = ArrayList<BundleEntry>(files.length())
            val seen = HashSet<String>()
            for (index in 0 until files.length()) {
                val item = files.optJSONObject(index)
                    ?: throw BundleFormatException("files[$index] 不是对象")
                val path = NodeBundle.safeRelativePath(item.optString("path"))
                if (NodeBundle.isReservedEntry(path)) {
                    throw BundleFormatException("bundle.json 不能声明保留文件 $path")
                }
                val size = item.optLong("bytes", -1L)
                val sha256 = item.optString("sha256").lowercase()
                if (size < 0) {
                    throw BundleFormatException("$path 的 bytes 非法")
                }
                if (!SHA256_PATTERN.matches(sha256)) {
                    throw BundleFormatException("$path 的 sha256 非法")
                }
                if (!seen.add(path)) {
                    throw BundleFormatException("重复条目 $path")
                }
                entries += BundleEntry(path, size, sha256)
            }
            if (entries.isEmpty()) {
                throw BundleFormatException("files 为空")
            }
            val paths = entries.mapTo(HashSet()) { it.path }
            for (required in REQUIRED_ENTRIES) {
                if (!paths.contains(required)) {
                    throw BundleFormatException("bundle.json 缺必需条目 $required")
                }
            }
            return BundleManifest(format, version, entries)
        }
    }
}

/**
 * assets/node 的目录树协议（不是 zip，避免 zip-slip 与二次解压）：
 * bundle.json 列出白名单文件、字节数与 sha256；首启只复制这份白名单到 filesDir/node，
 * 全部校验通过后才整体 rename 切换，因此半途失败不会留下可用的半成品目录。
 */
internal object NodeBundle {
    const val STAMP_FILE = ".bundle-stamp.json"
    private const val MANIFEST_FILE = "bundle.json"
    private const val BUFFER_SIZE = 64 * 1024

    /** 这两个名字由解压协议自己使用；manifest 声明它们会覆盖版本戳或清单本身。 */
    internal fun isReservedEntry(path: String): Boolean =
        path == STAMP_FILE || path == MANIFEST_FILE || path.startsWith("$STAMP_FILE.")

    data class BundleStamp(val bundleVersion: String, val versionCode: Long)

    /** 只接受相对、正斜杠分隔、无 . / .. 段、无 NUL/反斜杠的路径。 */
    fun safeRelativePath(raw: String): String {
        if (raw.isBlank()) throw BundleFormatException("资源路径为空")
        if (raw.startsWith('/') || raw.startsWith('\\')) {
            throw BundleFormatException("资源路径不能是绝对路径: $raw")
        }
        if (raw.contains('\\')) {
            throw BundleFormatException("资源路径不能含反斜杠: $raw")
        }
        if (raw.contains('\u0000')) {
            throw BundleFormatException("资源路径不能含 NUL")
        }
        val segments = raw.split('/')
        if (segments.any { it.isEmpty() || it == "." || it == ".." }) {
            throw BundleFormatException("非法资源路径: $raw")
        }
        return raw
    }

    /**
     * 把 [manifest] 中的白名单条目逐字节复制到 [target]，边写边算 sha256。
     * [open] 由调用方提供（生产环境是 AssetManager.open，测试里可以是内存流）。
     */
    fun copy(
        manifest: BundleManifest,
        open: (String) -> InputStream,
        target: File,
        onProgress: (copiedBytes: Long, totalBytes: Long) -> Unit = { _, _ -> },
    ) {
        if (!target.isDirectory && !target.mkdirs()) {
            throw BundleFormatException("无法创建解压目录 ${target.path}")
        }
        val canonicalRoot = target.canonicalFile.toPath()
        val totalBytes = manifest.entries.sumOf { it.size }
        var copiedBytes = 0L
        for (entry in manifest.entries) {
            if (isReservedEntry(entry.path)) {
                throw BundleFormatException("资源路径占用保留文件: ${entry.path}")
            }
            val destination = File(target, entry.path)
            if (!destination.canonicalFile.toPath().startsWith(canonicalRoot)) {
                throw BundleFormatException("资源越界: ${entry.path}")
            }
            val parent = destination.parentFile
            if (parent != null && !parent.isDirectory && !parent.mkdirs()) {
                throw BundleFormatException("无法创建目录 ${parent.path}")
            }
            val digest = MessageDigest.getInstance("SHA-256")
            var written = 0L
            try {
                open(entry.path).use { input ->
                    destination.outputStream().buffered(BUFFER_SIZE).use { output ->
                        val buffer = ByteArray(BUFFER_SIZE)
                        while (true) {
                            val read = input.read(buffer)
                            if (read < 0) break
                            output.write(buffer, 0, read)
                            digest.update(buffer, 0, read)
                            written += read
                            copiedBytes += read
                            onProgress(copiedBytes, totalBytes)
                        }
                    }
                }
            } catch (error: IOException) {
                throw BundleFormatException("${entry.path} 复制失败: ${error.message}")
            }
            if (written != entry.size) {
                throw BundleFormatException(
                    "${entry.path} 大小不符: 期望 ${entry.size}，实际 $written",
                )
            }
            if (digest.digest().toHex() != entry.sha256) {
                throw BundleFormatException("${entry.path} sha256 校验失败")
            }
        }
    }

    fun stampFor(manifest: BundleManifest, versionCode: Long): BundleStamp =
        BundleStamp(manifest.bundleVersion, versionCode)

    fun readStamp(root: File): BundleStamp? {
        val file = File(root, STAMP_FILE)
        if (!file.isFile) return null
        return try {
            val json = JSONObject(file.readText())
            BundleStamp(json.getString("bundleVersion"), json.getLong("versionCode"))
        } catch (error: Exception) {
            null
        }
    }

    fun writeStamp(root: File, stamp: BundleStamp) {
        val json = JSONObject()
            .put("format", BundleManifest.SUPPORTED_FORMAT)
            .put("bundleVersion", stamp.bundleVersion)
            .put("versionCode", stamp.versionCode)
        // 同目录 temp + rename，崩溃时不会留下半个 JSON 被下一次 isCurrent 当成有效戳。
        val temporary = File(root, "$STAMP_FILE.tmp")
        temporary.writeText(json.toString())
        if (!temporary.renameTo(File(root, STAMP_FILE))) {
            temporary.delete()
            throw IOException("无法写入版本戳 ${File(root, STAMP_FILE).path}")
        }
    }

    /** 版本戳、长度与内容 sha256 全部一致才复用，避免只改大小或半写文件被误判。 */
    fun isCurrent(root: File, manifest: BundleManifest, versionCode: Long): Boolean {
        val stamp = readStamp(root) ?: return false
        if (stamp.bundleVersion != manifest.bundleVersion || stamp.versionCode != versionCode) {
            return false
        }
        return manifest.entries.all { entry ->
            val file = File(root, entry.path)
            if (!file.isFile || file.length() != entry.size) {
                return@all false
            }
            try {
                sha256(file) == entry.sha256
            } catch (error: IOException) {
                false
            }
        }
    }

    private fun sha256(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().buffered(BUFFER_SIZE).use { input ->
            val buffer = ByteArray(BUFFER_SIZE)
            while (true) {
                val read = input.read(buffer)
                if (read < 0) break
                digest.update(buffer, 0, read)
            }
        }
        return digest.digest().toHex()
    }

    private fun ByteArray.toHex(): String =
        joinToString("") { byte -> (byte.toInt() and 0xFF).toString(16).padStart(2, '0') }
}
