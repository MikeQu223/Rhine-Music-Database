package rhine.music.database.node

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.security.MessageDigest

class NodeBundleTest {
    private val tempDirs = mutableListOf<File>()

    @After
    fun cleanUp() {
        tempDirs.forEach { it.deleteRecursively() }
    }

    private fun tempDir(): File =
        Files.createTempDirectory("rhine-node-bundle").toFile().also { tempDirs += it }

    // 显式 and 0xFF，与生产的 toHex 保持一致；不依赖 Formatter 对 Byte 符号位的特殊处理。
    private fun sha256(content: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(content)
            .joinToString("") { "%02x".format(it.toInt() and 0xFF) }

    private fun entry(path: String, content: ByteArray): BundleEntry =
        BundleEntry(path, content.size.toLong(), sha256(content))

    private fun manifest(vararg entries: BundleEntry, version: String = "2026.11.08-1") =
        BundleManifest(BundleManifest.SUPPORTED_FORMAT, version, entries.toList())

    private fun openFrom(files: Map<String, ByteArray>): (String) -> ByteArrayInputStream =
        { path ->
            val content = files[path] ?: throw IOException("missing $path")
            ByteArrayInputStream(content)
        }

    @Test
    fun parseAcceptsWellFormedManifest() {
        val text = """
            {
              "format": 1,
              "bundleVersion": "2026.11.08-1",
              "files": [
                {"path": "MusicBridge/ios-runtime.cjs", "bytes": 3, "sha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"},
                {"path": "MusicBridge/worker.cjs", "bytes": 5, "sha256": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"}
              ]
            }
        """.trimIndent()

        val parsed = BundleManifest.parse(text)

        assertEquals("2026.11.08-1", parsed.bundleVersion)
        assertEquals(2, parsed.entries.size)
        assertEquals("MusicBridge/ios-runtime.cjs", parsed.entries[0].path)
        assertEquals(3L, parsed.entries[0].size)
    }

    @Test
    fun parseRejectsMissingRequiredRuntimeEntries() {
        val text = """
            {"format": 1, "bundleVersion": "v", "files": [
              {"path": "worker.cjs", "bytes": 1, "sha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}
            ]}
        """.trimIndent()

        assertThrows(BundleFormatException::class.java) { BundleManifest.parse(text) }
    }

    @Test
    fun parseRejectsUnsupportedFormat() {
        val text = """{"format": 2, "bundleVersion": "v", "files": []}"""

        assertThrows(BundleFormatException::class.java) { BundleManifest.parse(text) }
    }

    @Test
    fun parseRejectsTraversalPath() {
        val text = """
            {"format": 1, "bundleVersion": "v", "files": [
              {"path": "../escape.cjs", "bytes": 1, "sha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}
            ]}
        """.trimIndent()

        assertThrows(BundleFormatException::class.java) { BundleManifest.parse(text) }
    }

    @Test
    fun parseRejectsDuplicateEntries() {
        val digest = "a".repeat(64)
        val text = """
            {"format": 1, "bundleVersion": "v", "files": [
              {"path": "worker.cjs", "bytes": 1, "sha256": "$digest"},
              {"path": "worker.cjs", "bytes": 1, "sha256": "$digest"}
            ]}
        """.trimIndent()

        assertThrows(BundleFormatException::class.java) { BundleManifest.parse(text) }
    }

    @Test
    fun parseRejectsBadDigest() {
        val text = """{"format": 1, "bundleVersion": "v", "files": [
            {"path": "worker.cjs", "bytes": 1, "sha256": "not-a-digest"}
        ]}"""

        assertThrows(BundleFormatException::class.java) { BundleManifest.parse(text) }
    }

    @Test
    fun safeRelativePathAcceptsNestedPath() {
        assertEquals("upstream/index.cjs", NodeBundle.safeRelativePath("upstream/index.cjs"))
    }

    @Test
    fun safeRelativePathRejectsAbsoluteAndBackslashAndDotSegments() {
        listOf("/etc/passwd", "C:\\x", "a\\b", "../x", "a/../b", "a//b", "./a", "a/./b", "").forEach {
            assertThrows(it, BundleFormatException::class.java) {
                NodeBundle.safeRelativePath(it)
            }
        }
    }

    @Test
    fun copyWritesWhitelistedFiles() {
        val destination = File(tempDir(), "node")
        val files = mapOf(
            "ios-runtime.cjs" to "console.log('runtime')".toByteArray(),
            "upstream/index.cjs" to ByteArray(2048) { (it % 251).toByte() },
        )
        val manifest = manifest(
            entry("ios-runtime.cjs", files.getValue("ios-runtime.cjs")),
            entry("upstream/index.cjs", files.getValue("upstream/index.cjs")),
        )

        NodeBundle.copy(manifest, openFrom(files), destination)

        assertEquals(files.getValue("ios-runtime.cjs").size.toLong(), File(destination, "ios-runtime.cjs").length())
        assertTrue(File(destination, "upstream/index.cjs").isFile)
        assertNull(NodeBundle.readStamp(destination))
    }

    @Test
    fun copyRejectsChecksumMismatch() {
        val destination = File(tempDir(), "node")
        val expected = "expected".toByteArray()
        val actual = "tampered".toByteArray()
        val manifest = manifest(entry("worker.cjs", expected))

        assertThrows(BundleFormatException::class.java) {
            NodeBundle.copy(manifest, openFrom(mapOf("worker.cjs" to actual)), destination)
        }
        assertNull(NodeBundle.readStamp(destination))
    }

    @Test
    fun copyRejectsSizeMismatch() {
        val destination = File(tempDir(), "node")
        val content = "short".toByteArray()
        val manifest = BundleManifest(
            BundleManifest.SUPPORTED_FORMAT,
            "v",
            listOf(BundleEntry("worker.cjs", content.size + 10L, sha256(content))),
        )

        assertThrows(BundleFormatException::class.java) {
            NodeBundle.copy(manifest, openFrom(mapOf("worker.cjs" to content)), destination)
        }
    }

    @Test
    fun stampRoundTripAndCurrentCheck() {
        val root = File(tempDir(), "node").apply { mkdirs() }
        val content = "worker".toByteArray()
        val manifest = manifest(entry("worker.cjs", content))
        assertFalse(NodeBundle.isCurrent(root, manifest, 7L))

        File(root, "worker.cjs").writeBytes(content)
        NodeBundle.writeStamp(root, NodeBundle.stampFor(manifest, 7L))

        assertTrue(NodeBundle.isCurrent(root, manifest, 7L))
        assertFalse(NodeBundle.isCurrent(root, manifest, 8L))
        assertEquals("2026.11.08-1", NodeBundle.readStamp(root)?.bundleVersion)
    }

    @Test
    fun isCurrentRejectsSameSizeButTamperedContent() {
        val root = File(tempDir(), "node").apply { mkdirs() }
        val content = "worker".toByteArray()
        val manifest = manifest(entry("worker.cjs", content))
        File(root, "worker.cjs").writeBytes("WORKER".toByteArray())
        NodeBundle.writeStamp(root, NodeBundle.stampFor(manifest, 7L))

        assertFalse(NodeBundle.isCurrent(root, manifest, 7L))
    }

    @Test
    fun noStampWhenCopyFails() {
        val destination = File(tempDir(), "node")
        val manifest = manifest(entry("worker.cjs", "x".toByteArray()))

        assertThrows(BundleFormatException::class.java) {
            NodeBundle.copy(manifest, openFrom(emptyMap()), destination)
        }

        assertNull(NodeBundle.readStamp(destination))
    }

    @Test
    fun parseRejectsReservedStampEntry() {
        val text = """
            {
              "format": 1,
              "bundleVersion": "v",
              "files": [
                {"path": ".bundle-stamp.json", "bytes": 1, "sha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"},
                {"path": "MusicBridge/ios-runtime.cjs", "bytes": 1, "sha256": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"},
                {"path": "MusicBridge/worker.cjs", "bytes": 1, "sha256": "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"}
              ]
            }
        """.trimIndent()

        assertThrows(BundleFormatException::class.java) { BundleManifest.parse(text) }
    }

    @Test
    fun reservedEntryCoversStampTempFile() {
        assertTrue(NodeBundle.isReservedEntry(NodeBundle.STAMP_FILE))
        assertTrue(NodeBundle.isReservedEntry(NodeBundle.STAMP_FILE + ".tmp"))
        assertTrue(NodeBundle.isReservedEntry("bundle.json"))
        assertFalse(NodeBundle.isReservedEntry("MusicBridge/worker.cjs"))
    }

    @Test
    fun copyRejectsReservedEntriesEvenForConstructedManifest() {
        listOf(NodeBundle.STAMP_FILE, "bundle.json").forEach { reserved ->
            val destination = File(tempDir(), "node")
            val manifest = manifest(entry(reserved, "x".toByteArray()))

            assertThrows(reserved, BundleFormatException::class.java) {
                NodeBundle.copy(manifest, openFrom(mapOf(reserved to "x".toByteArray())), destination)
            }
            assertFalse(File(destination, reserved).exists())
        }
    }
}
