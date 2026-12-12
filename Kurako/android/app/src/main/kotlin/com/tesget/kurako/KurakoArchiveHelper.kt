package com.tesget.kurako

import android.content.Context
import android.os.ParcelFileDescriptor
import me.zhanghai.android.libarchive.Archive
import me.zhanghai.android.libarchive.ArchiveEntry
import java.io.File
import java.nio.charset.Charset
import java.nio.charset.CodingErrorAction
import java.util.zip.ZipFile

/**
 * Native libarchive + JDK ZipFile helper supporting ZIP (UTF-8 & GBK/CP936),
 * RAR (RAR4 & RAR5), 7Z, TAR, etc.
 */
object KurakoArchiveHelper {
    private fun decodeEntryPath(entry: Long): String {
        val utf8 = ArchiveEntry.pathnameUtf8(entry)
        if (!utf8.isNullOrBlank() && !utf8.contains('\uFFFD')) return utf8
        val raw = ArchiveEntry.pathname(entry) ?: return utf8.orEmpty()
        if (raw.isEmpty()) return utf8.orEmpty()
        // Many Chinese fansub/font archives use GBK / CP936 instead of UTF-8 flags.
        val utf8Strict = runCatching {
            Charsets.UTF_8.newDecoder()
                .onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT)
                .decode(java.nio.ByteBuffer.wrap(raw))
                .toString()
        }.getOrNull()
        if (!utf8Strict.isNullOrBlank()) return utf8Strict
        val gbk = runCatching {
            Charset.forName("GB18030").decode(java.nio.ByteBuffer.wrap(raw)).toString()
        }.getOrNull()
        return gbk?.takeIf { it.isNotBlank() } ?: (utf8 ?: String(raw, Charsets.UTF_8))
    }

    private fun sanitizeRelativePath(rawPath: String): String {
        val normalized = rawPath.replace('\\', '/').trim()
        val parts = normalized.split('/')
            .map { it.trim() }
            .filter { it.isNotEmpty() && it != "." && it != ".." }
        return parts.joinToString("/")
    }

    private fun looksLikeZip(file: File): Boolean =
        runCatching {
            file.inputStream().use { input ->
                val header = ByteArray(4)
                val read = input.read(header)
                read >= 2 && header[0] == 0x50.toByte() && header[1] == 0x4B.toByte()
            }
        }.getOrDefault(false)

    private fun extractZipWithJdk(
        archiveFile: File,
        destDir: File,
        lowerAllowed: Set<String>,
        flatten: Boolean,
        skipExisting: Boolean,
    ): Map<String, Any> {
        val destCanonical = destDir.canonicalFile
        val extracted = mutableListOf<Map<String, Any>>()
        var importedCount = 0
        var skippedCount = 0
        var ignoredCount = 0

        // Java ZipFile decodes entries with UTF-8 flag as UTF-8, and falls back
        // to the supplied charset (GB18030 covers GBK / CP936) for legacy ZIPs.
        ZipFile(archiveFile, Charset.forName("GB18030")).use { zip ->
            val entries = zip.entries()
            while (entries.hasMoreElements()) {
                val entry = entries.nextElement()
                if (entry.isDirectory) continue

                val safeRel = sanitizeRelativePath(entry.name)
                if (safeRel.isEmpty()) {
                    ignoredCount++
                    continue
                }

                val fileName = safeRel.substringAfterLast('/')
                if (fileName.startsWith("._")) {
                    ignoredCount++
                    continue
                }

                val ext = fileName.substringAfterLast('.', "").lowercase()
                if (lowerAllowed.isNotEmpty() && ext !in lowerAllowed) {
                    ignoredCount++
                    continue
                }

                val outRelPath = if (flatten) fileName else safeRel
                val targetFile = File(destDir, outRelPath)
                if (!targetFile.canonicalFile.path.startsWith(destCanonical.path + File.separator)) {
                    ignoredCount++
                    continue
                }

                if (skipExisting && targetFile.exists()) {
                    skippedCount++
                    continue
                }

                targetFile.parentFile?.mkdirs()
                zip.getInputStream(entry).use { input ->
                    targetFile.outputStream().use { output ->
                        input.copyTo(output)
                    }
                }
                importedCount++
                extracted.add(
                    mapOf(
                        "relativePath" to outRelPath,
                        "localPath" to targetFile.absolutePath,
                        "fileName" to fileName,
                        "size" to targetFile.length(),
                    ),
                )
            }
        }

        return mapOf(
            "extracted" to extracted,
            "importedCount" to importedCount,
            "skippedCount" to skippedCount,
            "ignoredCount" to ignoredCount,
        )
    }

    fun extractArchive(
        archiveFile: File,
        destDir: File,
        allowedExtensions: Set<String>,
        flatten: Boolean,
        skipExisting: Boolean,
    ): Map<String, Any> {
        require(archiveFile.exists() && archiveFile.isFile) {
            "压缩包不存在: ${archiveFile.absolutePath}"
        }
        if (!destDir.exists()) {
            destDir.mkdirs()
        }
        val destCanonical = destDir.canonicalFile
        val lowerAllowed = allowedExtensions.map { it.lowercase().trimStart('.') }.toSet()

        if (looksLikeZip(archiveFile)) {
            val zipRes = runCatching {
                extractZipWithJdk(
                    archiveFile = archiveFile,
                    destDir = destDir,
                    lowerAllowed = lowerAllowed,
                    flatten = flatten,
                    skipExisting = skipExisting,
                )
            }
            if (zipRes.isSuccess) {
                return zipRes.getOrThrow()
            }
        }

        val extracted = mutableListOf<Map<String, Any>>()
        var importedCount = 0
        var skippedCount = 0
        var ignoredCount = 0

        val pfd = ParcelFileDescriptor.open(archiveFile, ParcelFileDescriptor.MODE_READ_ONLY)
        val archive = Archive.readNew()
        try {
            Archive.readSupportFilterAll(archive)
            Archive.readSupportFormatAll(archive)
            runCatching {
                Archive.readSetOptions(archive, "hdrcharset=BINARY".toByteArray(Charsets.UTF_8))
            }
            runCatching {
                Archive.setCharset(archive, "BINARY".toByteArray(Charsets.UTF_8))
            }
            Archive.readOpenFd(archive, pfd.fd, 65536L)

            while (true) {
                val entry = Archive.readNextHeader(archive)
                if (entry == 0L) break

                val fileType = ArchiveEntry.filetype(entry)
                val isDir = (fileType and ArchiveEntry.AE_IFMT) == ArchiveEntry.AE_IFDIR
                if (isDir) {
                    continue
                }
                val isSymlink = (fileType and ArchiveEntry.AE_IFMT) == ArchiveEntry.AE_IFLNK
                if (isSymlink) {
                    ignoredCount++
                    runCatching { Archive.readDataSkip(archive) }
                    continue
                }

                val rawName = decodeEntryPath(entry)
                val safeRel = sanitizeRelativePath(rawName)
                if (safeRel.isEmpty()) {
                    ignoredCount++
                    runCatching { Archive.readDataSkip(archive) }
                    continue
                }

                val fileName = safeRel.substringAfterLast('/')
                // Skip macOS AppleDouble junk files like ._foo.ass
                if (fileName.startsWith("._")) {
                    ignoredCount++
                    runCatching { Archive.readDataSkip(archive) }
                    continue
                }

                val ext = fileName.substringAfterLast('.', "").lowercase()
                if (lowerAllowed.isNotEmpty() && ext !in lowerAllowed) {
                    ignoredCount++
                    runCatching { Archive.readDataSkip(archive) }
                    continue
                }

                val outRelPath = if (flatten) fileName else safeRel
                val targetFile = File(destDir, outRelPath)
                if (!targetFile.canonicalFile.path.startsWith(destCanonical.path)) {
                    ignoredCount++
                    runCatching { Archive.readDataSkip(archive) }
                    continue
                }

                if (skipExisting && targetFile.exists()) {
                    skippedCount++
                    runCatching { Archive.readDataSkip(archive) }
                    continue
                }

                targetFile.parentFile?.mkdirs()
                ParcelFileDescriptor.open(
                    targetFile,
                    ParcelFileDescriptor.MODE_CREATE or
                        ParcelFileDescriptor.MODE_TRUNCATE or
                        ParcelFileDescriptor.MODE_WRITE_ONLY,
                ).use { outPfd ->
                    Archive.readDataIntoFd(archive, outPfd.fd)
                }
                importedCount++
                val writtenSize = targetFile.length()
                extracted.add(
                    mapOf(
                        "relativePath" to outRelPath,
                        "localPath" to targetFile.absolutePath,
                        "fileName" to fileName,
                        "size" to writtenSize,
                    ),
                )
            }
        } finally {
            runCatching { Archive.readClose(archive) }
            runCatching { Archive.readFree(archive) }
            runCatching { pfd.close() }
        }

        return mapOf(
            "extracted" to extracted,
            "importedCount" to importedCount,
            "skippedCount" to skippedCount,
            "ignoredCount" to ignoredCount,
        )
    }

    fun importFonts(
        context: Context,
        paths: List<String>,
        allowedFontExts: Set<String>,
        allowedArchiveExts: Set<String>,
    ): Map<String, Any> {
        val fontsDir = File(context.filesDir, "fonts").apply { mkdirs() }
        val lowerFonts = allowedFontExts.map { it.lowercase().trimStart('.') }.toSet()
        val lowerArchives = allowedArchiveExts.map { it.lowercase().trimStart('.') }.toSet()

        var importedCount = 0
        var skippedCount = 0
        var ignoredCount = 0
        val failedFiles = mutableListOf<String>()

        for (rawPath in paths) {
            val file = File(rawPath)
            if (!file.exists() || !file.isFile) {
                failedFiles.add("${file.name}: 文件不可读")
                continue
            }
            val ext = file.extension.lowercase()
            if (ext in lowerFonts) {
                val target = File(fontsDir, file.name)
                if (target.exists()) {
                    skippedCount++
                } else {
                    runCatching {
                        file.inputStream().use { input ->
                            target.outputStream().use { output ->
                                input.copyTo(output)
                            }
                        }
                        importedCount++
                    }.onFailure { e ->
                        target.delete()
                        failedFiles.add("${file.name}: ${e.message ?: "复制失败"}")
                    }
                }
            } else if (ext in lowerArchives) {
                runCatching {
                    val res = extractArchive(
                        archiveFile = file,
                        destDir = fontsDir,
                        allowedExtensions = lowerFonts,
                        flatten = true,
                        skipExisting = true,
                    )
                    importedCount += (res["importedCount"] as? Int) ?: 0
                    skippedCount += (res["skippedCount"] as? Int) ?: 0
                    ignoredCount += (res["ignoredCount"] as? Int) ?: 0
                }.onFailure { e ->
                    failedFiles.add("${file.name}: ${e.message ?: "解压失败"}")
                }
            } else {
                ignoredCount++
            }
        }

        return mapOf(
            "importedCount" to importedCount,
            "skippedCount" to skippedCount,
            "ignoredCount" to ignoredCount,
            "failedFiles" to failedFiles,
        )
    }
}
