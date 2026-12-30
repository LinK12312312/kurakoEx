package com.tesget.kurako

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import android.provider.Settings
import app.marlboroadvance.mpvex.kurako.KurakoDirectorySubtitle
import app.marlboroadvance.mpvex.kurako.KurakoEpisodeItem
import app.marlboroadvance.mpvex.kurako.KurakoMpvexBridge
import app.marlboroadvance.mpvex.kurako.KurakoResolvedEpisode
import app.marlboroadvance.mpvex.kurako.KurakoSession
import app.marlboroadvance.mpvex.kurako.KurakoSessionCallbacks
import app.marlboroadvance.mpvex.kurako.KurakoSubtitleBundle
import app.marlboroadvance.mpvex.kurako.KurakoSubtitleItem
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.suspendCancellableCoroutine
import java.io.File
import java.util.concurrent.Executors
import kotlin.coroutines.resume

/**
 * Attaches Flutter MethodChannel "kurako/mpvex" to mpvex's KurakoMpvexBridge.
 */
object KurakoMpvexMethodChannel {
    private const val CHANNEL_NAME = "kurako/mpvex"
    private val mainHandler = Handler(Looper.getMainLooper())
    private val ioExecutor = Executors.newCachedThreadPool()

    fun attach(activity: Activity, flutterEngine: FlutterEngine) {
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL_NAME)

        KurakoMpvexBridge.registerCallbacks(
            object : KurakoSessionCallbacks {
                override suspend fun resolveEpisode(
                    sessionId: String,
                    index: Int,
                    episodeId: Long,
                ): KurakoResolvedEpisode? = suspendCancellableCoroutine { continuation ->
                    mainHandler.post {
                        channel.invokeMethod(
                            "resolveEpisode",
                            mapOf(
                                "sessionId" to sessionId,
                                "index" to index,
                                "episodeId" to episodeId,
                            ),
                            object : MethodChannel.Result {
                                override fun success(result: Any?) {
                                    @Suppress("UNCHECKED_CAST")
                                    val map = result as? Map<String, Any?>
                                    val resolved = map?.let(::parseResolvedEpisode)
                                    if (continuation.isActive) {
                                        continuation.resume(resolved)
                                    }
                                }

                                override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
                                    if (continuation.isActive) {
                                        continuation.resume(null)
                                    }
                                }

                                override fun notImplemented() {
                                    if (continuation.isActive) {
                                        continuation.resume(null)
                                    }
                                }
                            },
                        )
                    }
                }

                override suspend fun loadEpisodeSubtitles(
                    sessionId: String,
                    index: Int,
                    episodeId: Long,
                ): KurakoSubtitleBundle? = suspendCancellableCoroutine { continuation ->
                    mainHandler.post {
                        channel.invokeMethod(
                            "loadEpisodeSubtitles",
                            mapOf(
                                "sessionId" to sessionId,
                                "index" to index,
                                "episodeId" to episodeId,
                            ),
                            object : MethodChannel.Result {
                                override fun success(result: Any?) {
                                    @Suppress("UNCHECKED_CAST")
                                    val map = result as? Map<String, Any?>
                                    val bundle = map?.let { m ->
                                        val subs = (m["subtitles"] as? List<*>)?.mapNotNull { item ->
                                            val entry = item as? Map<*, *> ?: return@mapNotNull null
                                            val path = entry["path"] as? String ?: return@mapNotNull null
                                            val title = entry["title"] as? String ?: File(path).name
                                            KurakoSubtitleItem(path = path, title = title)
                                        }.orEmpty()
                                        val dirSubs = (m["directorySubtitles"] as? List<*>)?.mapNotNull { item ->
                                            val entry = item as? Map<*, *> ?: return@mapNotNull null
                                            val uri = entry["uri"] as? String ?: return@mapNotNull null
                                            val fileName = entry["fileName"] as? String ?: return@mapNotNull null
                                            KurakoDirectorySubtitle(uri = uri, fileName = fileName)
                                        }.orEmpty()
                                        KurakoSubtitleBundle(
                                            subtitles = subs,
                                            directorySubtitles = dirSubs,
                                        )
                                    }
                                    if (continuation.isActive) {
                                        continuation.resume(bundle)
                                    }
                                }

                                override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
                                    if (continuation.isActive) {
                                        continuation.resume(null)
                                    }
                                }

                                override fun notImplemented() {
                                    if (continuation.isActive) {
                                        continuation.resume(null)
                                    }
                                }
                            },
                        )
                    }
                }

                override suspend fun stageSubtitle(
                    sessionId: String,
                    uri: String,
                    fileName: String,
                ): KurakoSubtitleItem? = suspendCancellableCoroutine { continuation ->
                    mainHandler.post {
                        channel.invokeMethod(
                            "stageSubtitle",
                            mapOf(
                                "sessionId" to sessionId,
                                "uri" to uri,
                                "fileName" to fileName,
                            ),
                            object : MethodChannel.Result {
                                override fun success(result: Any?) {
                                    @Suppress("UNCHECKED_CAST")
                                    val map = result as? Map<String, Any?>
                                    val path = map?.get("path") as? String
                                    val title = map?.get("title") as? String
                                    val item = if (!path.isNullOrBlank()) {
                                        KurakoSubtitleItem(path = path, title = title ?: fileName)
                                    } else {
                                        null
                                    }
                                    if (continuation.isActive) {
                                        continuation.resume(item)
                                    }
                                }

                                override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
                                    if (continuation.isActive) {
                                        continuation.resume(null)
                                    }
                                }

                                override fun notImplemented() {
                                    if (continuation.isActive) {
                                        continuation.resume(null)
                                    }
                                }
                            },
                        )
                    }
                }

                override fun reportProgress(
                    sessionId: String,
                    episodeId: Long,
                    positionMs: Long,
                    durationMs: Long,
                    isFinal: Boolean,
                ) {
                    mainHandler.post {
                        channel.invokeMethod(
                            "onProgress",
                            mapOf(
                                "sessionId" to sessionId,
                                "episodeId" to episodeId,
                                "positionMs" to positionMs,
                                "durationMs" to durationMs,
                                "isFinal" to isFinal,
                            ),
                        )
                    }
                }

                override fun reportWatchState(
                    sessionId: String,
                    mediaKey: String,
                    animeId: Long,
                    episodeId: Long,
                    episodeNo: Double,
                    animeTitle: String,
                    episodeTitle: String,
                    fileName: String,
                    ready: Boolean,
                    playing: Boolean,
                    buffering: Boolean,
                    foreground: Boolean,
                    stop: Boolean,
                ) {
                    mainHandler.post {
                        channel.invokeMethod(
                            "onWatchState",
                            mapOf(
                                "sessionId" to sessionId,
                                "mediaKey" to mediaKey,
                                "animeId" to animeId,
                                "episodeId" to episodeId,
                                "episodeNo" to episodeNo,
                                "animeTitle" to animeTitle,
                                "episodeTitle" to episodeTitle,
                                "fileName" to fileName,
                                "ready" to ready,
                                "playing" to playing,
                                "buffering" to buffering,
                                "foreground" to foreground,
                                "stop" to stop,
                            ),
                        )
                    }
                }

                override fun releaseEpisodeUrl(sessionId: String, playableUrl: String) {
                    mainHandler.post {
                        channel.invokeMethod(
                            "releaseEpisodeUrl",
                            mapOf(
                                "sessionId" to sessionId,
                                "playableUrl" to playableUrl,
                            ),
                        )
                    }
                }

                override fun onSessionClosed(
                    sessionId: String,
                    lastEpisodeId: Long,
                    positionMs: Long,
                    durationMs: Long,
                ) {
                    mainHandler.post {
                        channel.invokeMethod(
                            "onSessionClosed",
                            mapOf(
                                "sessionId" to sessionId,
                                "lastEpisodeId" to lastEpisodeId,
                                "positionMs" to positionMs,
                                "durationMs" to durationMs,
                            ),
                        )
                    }
                }
            },
        )

        channel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "playEpisode" -> {
                        val sessionId = call.argument<String>("sessionId") ?: error("missing sessionId")
                        val animeId = (call.argument<Number>("animeId") ?: 0L).toLong()
                        val animeTitle = call.argument<String>("animeTitle") ?: ""
                        val currentIndex = (call.argument<Number>("currentIndex") ?: 0).toInt()
                        val rawEpisodes = call.argument<List<Map<String, Any?>>>("episodes").orEmpty()
                        val rawResolved = call.argument<Map<String, Any?>>("resolved")
                            ?: error("missing resolved episode")
                        val savePosition = call.argument<Boolean>("savePosition")
                        val autoplayNext = call.argument<Boolean>("autoplayNext")

                        val episodes = rawEpisodes.mapIndexed { idx, ep ->
                            KurakoEpisodeItem(
                                index = (ep["index"] as? Number)?.toInt() ?: idx,
                                episodeId = (ep["episodeId"] as? Number)?.toLong() ?: 0L,
                                episodeNo = (ep["episodeNo"] as? Number)?.toDouble() ?: 0.0,
                                title = ep["title"] as? String ?: "",
                                fileName = ep["fileName"] as? String ?: "",
                                sourceLabel = ep["sourceLabel"] as? String ?: "",
                                lastPositionMs = (ep["lastPositionMs"] as? Number)?.toLong() ?: 0L,
                                durationMs = (ep["durationMs"] as? Number)?.toLong() ?: 0L,
                                watched = ep["watched"] as? Boolean ?: false,
                            )
                        }
                        val resolved = parseResolvedEpisode(rawResolved)
                        val session = KurakoSession(
                            sessionId = sessionId,
                            animeId = animeId,
                            animeTitle = animeTitle,
                            episodes = episodes,
                            initialIndex = currentIndex,
                            initialResolved = resolved,
                        )
                        KurakoMpvexBridge.launchSession(
                            activity = activity,
                            session = session,
                            savePositionOnQuit = savePosition,
                            autoplayNext = autoplayNext,
                        )
                        result.success(null)
                    }

                    "openSettings" -> {
                        val screen = call.argument<String>("screen") ?: "hub"
                        KurakoMpvexBridge.openSettings(activity, screen)
                        result.success(null)
                    }

                    "getSettingsSummary" -> {
                        result.success(KurakoMpvexBridge.getSettingsSummary(activity))
                    }

                    "setBehaviorPrefs" -> {
                        KurakoMpvexBridge.setBehaviorPrefs(
                            context = activity,
                            savePosition = call.argument<Boolean>("savePosition"),
                            autoplayNext = call.argument<Boolean>("autoplayNext"),
                            streamDiskCacheMb = (call.argument<Number>("streamDiskCacheMb"))?.toInt(),
                        )
                        result.success(null)
                    }

                    "listSafSubtitles" -> {
                        val videoUri = call.argument<String>("videoUri").orEmpty()
                        val videoFileName = call.argument<String>("videoFileName").orEmpty()
                        result.success(listSafSubtitles(activity, videoUri, videoFileName))
                    }

                    "hasAllFilesAccess" -> {
                        val granted =
                            Build.VERSION.SDK_INT < Build.VERSION_CODES.R ||
                                Environment.isExternalStorageManager()
                        result.success(granted)
                    }

                    "requestAllFilesAccess" -> {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                            val pkgIntent = Intent(
                                Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                                Uri.parse("package:${activity.packageName}"),
                            )
                            runCatching { activity.startActivity(pkgIntent) }
                                .onFailure {
                                    activity.startActivity(
                                        Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION),
                                    )
                                }
                        }
                        result.success(null)
                    }

                    "getFontsDir" -> {
                        val fontsDir = File(activity.filesDir, "fonts").apply { mkdirs() }
                        result.success(fontsDir.absolutePath)
                    }

                    "extractArchive" -> {
                        val archivePath = call.argument<String>("archivePath")
                            ?: error("missing archivePath")
                        val destDirPath = call.argument<String>("destDir")
                            ?: error("missing destDir")
                        val allowedExts = call.argument<List<String>>("allowedExtensions")
                            .orEmpty()
                            .toSet()
                        val flatten = call.argument<Boolean>("flatten") ?: false
                        val skipExisting = call.argument<Boolean>("skipExisting") ?: false

                        ioExecutor.execute {
                            try {
                                val res = KurakoArchiveHelper.extractArchive(
                                    archiveFile = File(archivePath),
                                    destDir = File(destDirPath),
                                    allowedExtensions = allowedExts,
                                    flatten = flatten,
                                    skipExisting = skipExisting,
                                )
                                mainHandler.post { result.success(res) }
                            } catch (e: Exception) {
                                mainHandler.post {
                                    result.error(
                                        "ARCHIVE_EXTRACT_ERROR",
                                        e.message ?: e.javaClass.simpleName,
                                        null,
                                    )
                                }
                            }
                        }
                    }

                    "importFontFiles" -> {
                        val paths = call.argument<List<String>>("paths").orEmpty()
                        val allowedFontExts = call.argument<List<String>>("allowedFontExts")
                            .orEmpty()
                            .toSet()
                        val allowedArchiveExts = call.argument<List<String>>("allowedArchiveExts")
                            .orEmpty()
                            .toSet()

                        ioExecutor.execute {
                            try {
                                val res = KurakoArchiveHelper.importFonts(
                                    context = activity,
                                    paths = paths,
                                    allowedFontExts = allowedFontExts,
                                    allowedArchiveExts = allowedArchiveExts,
                                )
                                mainHandler.post { result.success(res) }
                            } catch (e: Exception) {
                                mainHandler.post {
                                    result.error(
                                        "FONT_IMPORT_ERROR",
                                        e.message ?: e.javaClass.simpleName,
                                        null,
                                    )
                                }
                            }
                        }
                    }

                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("MPVEX_BRIDGE", e.message ?: e.javaClass.simpleName, null)
            }
        }
    }

    private fun parseResolvedEpisode(map: Map<String, Any?>): KurakoResolvedEpisode {
        @Suppress("UNCHECKED_CAST")
        val subs = (map["subtitles"] as? List<*>)?.mapNotNull { item ->
            val entry = item as? Map<*, *> ?: return@mapNotNull null
            val path = entry["path"] as? String ?: return@mapNotNull null
            val title = entry["title"] as? String ?: ""
            KurakoSubtitleItem(path = path, title = title)
        }.orEmpty()
        val dirSubs = (map["directorySubtitles"] as? List<*>)?.mapNotNull { item ->
            val entry = item as? Map<*, *> ?: return@mapNotNull null
            val uri = entry["uri"] as? String ?: return@mapNotNull null
            val fileName = entry["fileName"] as? String ?: return@mapNotNull null
            KurakoDirectorySubtitle(uri = uri, fileName = fileName)
        }.orEmpty()
        val httpHeaders = (map["httpHeaders"] as? Map<*, *>)
            ?.entries
            ?.mapNotNull { (k, v) ->
                val key = k?.toString()?.trim().orEmpty()
                val value = v?.toString()?.trim().orEmpty()
                if (key.isNotEmpty() && value.isNotEmpty()) key to value else null
            }
            ?.toMap()
            .orEmpty()
        return KurakoResolvedEpisode(
            episodeId = (map["episodeId"] as? Number)?.toLong() ?: 0L,
            episodeNo = (map["episodeNo"] as? Number)?.toDouble() ?: 0.0,
            animeId = (map["animeId"] as? Number)?.toLong() ?: 0L,
            animeTitle = map["animeTitle"] as? String ?: "",
            episodeTitle = map["episodeTitle"] as? String ?: "",
            fileName = map["fileName"] as? String ?: "",
            mediaKey = map["mediaKey"] as? String ?: "",
            playableUrl = map["playableUrl"] as? String ?: "",
            resumePositionMs = (map["resumePositionMs"] as? Number)?.toLong() ?: 0L,
            subtitles = subs,
            directorySubtitles = dirSubs,
            httpHeaders = httpHeaders,
            deferredSubtitles = map["deferredSubtitles"] as? Boolean ?: false,
        )
    }

    private fun listSafSubtitles(
        activity: Activity,
        videoUriStr: String,
        videoFileName: String,
    ): Map<String, Any> {
        val empty = mapOf("subtitles" to emptyList<Map<String, String>>(), "videoCount" to 0)
        if (videoUriStr.isBlank() || videoFileName.isBlank()) return empty
        val uri = Uri.parse(videoUriStr)
        if (!DocumentsContract.isTreeUri(uri)) return empty

        val allowedSubExts = setOf(
            "ass", "ssa", "srt", "vtt", "smi", "sami", "lrc", "sub", "mpl", "mpl2", "sup",
        )
        val allowedVideoExts = setOf(
            "mkv", "mp4", "avi", "mov", "wmv", "flv", "webm", "m4v", "ts", "m2ts",
            "rmvb", "rm", "mpg", "mpeg", "3gp", "ogv",
        )

        return runCatching {
            val docId = DocumentsContract.getDocumentId(uri)
            val colonIdx = docId.indexOf(':')
            val lastSlash = docId.lastIndexOf('/')
            val parentDocId = if (lastSlash > colonIdx) {
                docId.substring(0, lastSlash)
            } else {
                DocumentsContract.getTreeDocumentId(uri)
            }
            val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(uri, parentDocId)
            val projection = arrayOf(
                DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            )
            val subtitles = mutableListOf<Map<String, String>>()
            var videoCount = 0
            activity.contentResolver.query(childrenUri, projection, null, null, null)?.use { cursor ->
                val idCol = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DOCUMENT_ID)
                val nameCol = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
                if (idCol < 0 || nameCol < 0) return@use
                while (cursor.moveToNext()) {
                    val childId = cursor.getString(idCol) ?: continue
                    val name = cursor.getString(nameCol) ?: continue
                    val ext = name.substringAfterLast('.', "").lowercase()
                    if (ext in allowedVideoExts) {
                        videoCount += 1
                    }
                    if (name == videoFileName || ext !in allowedSubExts) continue
                    val childUri = DocumentsContract.buildDocumentUriUsingTree(uri, childId)
                    subtitles.add(
                        mapOf(
                            "uri" to childUri.toString(),
                            "fileName" to name,
                        ),
                    )
                }
            }
            mapOf("subtitles" to subtitles, "videoCount" to videoCount)
        }.getOrDefault(empty)
    }
}
