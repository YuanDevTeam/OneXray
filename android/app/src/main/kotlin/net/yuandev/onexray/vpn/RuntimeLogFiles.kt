package net.yuandev.onexray.vpn

import java.io.File
import java.io.IOException
import java.nio.charset.StandardCharsets
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.NoSuchFileException
import java.nio.file.Path
import java.nio.file.StandardOpenOption
import java.nio.file.attribute.BasicFileAttributes
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import net.yuandev.onexray.pigeon.JsonTool

/** Called only for an admitted new Core start, after the previous Core has stopped. */
internal object RuntimeLogFiles {
    fun clear(directory: File) {
        val root = directory.toPath()
        val rootAttributes = attributes(root) ?: return
        if (!rootAttributes.isDirectory) throw IOException("Invalid runtime log directory: $root")
        val files = listOf("access.log", "error.log").map { root.resolve(it) }.filter { path ->
            val attributes = attributes(path) ?: return@filter false
            if (!attributes.isRegularFile) throw IOException("Invalid runtime log file: $path")
            true
        }
        // Validate both before removing either, without enumerating the directory.
        files.forEach { Files.delete(it) }
    }

    fun isErrorLogEnabled(xrayJson: String?): Boolean {
        if (xrayJson.isNullOrBlank()) return false
        val root = runCatching { JsonTool.json.parseToJsonElement(xrayJson) as? JsonObject }
            .getOrNull() ?: return false
        val log = root["log"] as? JsonObject ?: return false
        val errorPrimitive = log["error"] as? JsonPrimitive ?: return false
        if (!errorPrimitive.isString) return false
        val errorPath = errorPrimitive.content.trim()
        return errorPath.isNotEmpty() && errorPath != "none"
    }

    private const val MAX_STARTUP_ERROR_MESSAGE_BYTES = 4096
    private const val MAX_ERROR_LOG_BYTES = 65536L

    /**
     * Appends a Core startup failure to managed `error.log` when error logging is enabled.
     * Never follows symbolic links, never creates a log file when logging is disabled,
     * bounds individual messages, and stops appending once `error.log` reaches the cap.
     */
    fun recordStartupError(directory: File, message: String, xrayJson: String?) {
        if (!isErrorLogEnabled(xrayJson)) return
        val trimmed = message.trim()
        if (trimmed.isEmpty()) return
        val bounded = truncateUtf8(trimmed, MAX_STARTUP_ERROR_MESSAGE_BYTES)
        val root = directory.toPath()
        val rootAttributes = attributes(root) ?: return
        if (!rootAttributes.isDirectory) throw IOException("Invalid runtime log directory: $root")
        val file = root.resolve("error.log")
        val fileAttributes = attributes(file)
        if (fileAttributes != null && !fileAttributes.isRegularFile) {
            throw IOException("Invalid runtime log file: $file")
        }
        val timestamp = SimpleDateFormat("yyyy/MM/dd HH:mm:ss", Locale.US).format(Date())
        val line = "$timestamp [Error] Failed to start Xray: $bounded\n"
        val bytes = line.toByteArray(StandardCharsets.UTF_8)
        val existingSize = fileAttributes?.size() ?: 0L
        if (existingSize < 0L || existingSize + bytes.size > MAX_ERROR_LOG_BYTES) return
        Files.newOutputStream(
            file,
            StandardOpenOption.CREATE,
            StandardOpenOption.WRITE,
            StandardOpenOption.APPEND,
            LinkOption.NOFOLLOW_LINKS,
        ).use { stream ->
            stream.write(bytes)
        }
    }

    private fun truncateUtf8(text: String, maxBytes: Int): String {
        if (text.toByteArray(StandardCharsets.UTF_8).size <= maxBytes) return text
        val suffix = "..."
        val budget = (maxBytes - suffix.length).coerceAtLeast(0)
        val builder = StringBuilder()
        var bytes = 0
        var index = 0
        while (index < text.length) {
            val codePoint = text.codePointAt(index)
            val charBytes = when {
                codePoint <= 0x7F -> 1
                codePoint <= 0x7FF -> 2
                codePoint <= 0xFFFF -> 3
                else -> 4
            }
            if (bytes + charBytes > budget) break
            builder.appendCodePoint(codePoint)
            bytes += charBytes
            index += Character.charCount(codePoint)
        }
        return builder.append(suffix).toString()
    }

    private fun attributes(path: Path): BasicFileAttributes? = try {
        Files.readAttributes(path, BasicFileAttributes::class.java, LinkOption.NOFOLLOW_LINKS)
    } catch (_: NoSuchFileException) {
        null
    }
}
