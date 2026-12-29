package app.marlboroadvance.mpvex.kurako

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import app.marlboroadvance.mpvex.preferences.DecoderPreferences
import app.marlboroadvance.mpvex.preferences.PlayerPreferences
import app.marlboroadvance.mpvex.preferences.SubtitlesPreferences
import app.marlboroadvance.mpvex.ui.player.PlayerActivity
import app.marlboroadvance.mpvex.ui.preferences.VulkanUtils
import org.koin.core.context.GlobalContext
import java.io.File

/**
 * Pure-Android entrypoint exposed by the :mpvex module to Kurako's host Activity/Channel.
 */
object KurakoMpvexBridge {
  private const val CACHE_PREFS_NAME = "kurako_mpvex_cache"
  private const val KEY_STREAM_DISK_CACHE_MB = "stream_disk_cache_mb"
  const val DEFAULT_STREAM_DISK_CACHE_MB = 2048
  const val STREAM_DISK_CACHE_DIR = "mpv_stream_cache"

  fun getStreamDiskCacheMb(context: Context): Int {
    val prefs = context.getSharedPreferences(CACHE_PREFS_NAME, Context.MODE_PRIVATE)
    return prefs.getInt(KEY_STREAM_DISK_CACHE_MB, DEFAULT_STREAM_DISK_CACHE_MB).coerceIn(0, 4096)
  }

  fun setStreamDiskCacheMb(context: Context, maxMb: Int) {
    val clamped = maxMb.coerceIn(0, 4096)
    context
      .getSharedPreferences(CACHE_PREFS_NAME, Context.MODE_PRIVATE)
      .edit()
      .putInt(KEY_STREAM_DISK_CACHE_MB, clamped)
      .apply()
  }

  fun clearStreamDiskCache(context: Context) {
    runCatching {
      val dir = File(context.cacheDir, STREAM_DISK_CACHE_DIR)
      if (dir.exists()) {
        dir.listFiles()?.forEach { child ->
          runCatching { child.deleteRecursively() }
        }
      }
    }
  }

  fun registerCallbacks(callbacks: KurakoSessionCallbacks) {
    KurakoSessionManager.callbacks = callbacks
  }

  fun launchSession(
    activity: Activity,
    session: KurakoSession,
    savePositionOnQuit: Boolean?,
    autoplayNext: Boolean?,
  ) {
    MpvexInitializer.ensureInitialized(activity)
    val koin = GlobalContext.get()
    val playerPreferences = koin.get<PlayerPreferences>()
    if (savePositionOnQuit != null) {
      playerPreferences.savePositionOnQuit.set(savePositionOnQuit)
    }
    if (autoplayNext != null) {
      playerPreferences.autoplayNextVideo.set(autoplayNext)
    }

    KurakoSessionManager.startSession(session)

    val resolved = session.currentEpisode
    val rawUrl = resolved.playableUrl
    val uri = when {
      rawUrl.startsWith("/") -> Uri.fromFile(File(rawUrl))
      else -> Uri.parse(rawUrl)
    }

    val intent = Intent(activity, PlayerActivity::class.java).apply {
      action = Intent.ACTION_VIEW
      data = uri
      putExtra(KurakoSessionManager.EXTRA_SESSION_ID, session.sessionId)
      putExtra("title", formatPlayerTitle(resolved))
      if (resolved.playableUrl.startsWith("content://")) {
        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
      }
    }
    activity.startActivity(intent)
  }

  fun openSettings(context: Context, screen: String) {
    MpvexInitializer.ensureInitialized(context)
    val intent = MpvexSettingsActivity.createIntent(context, screen).apply {
      if (context !is Activity) {
        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
      }
    }
    context.startActivity(intent)
  }

  fun getSettingsSummary(context: Context): Map<String, Any?> {
    MpvexInitializer.ensureInitialized(context)
    val koin = GlobalContext.get()
    val playerPrefs = koin.get<PlayerPreferences>()
    val decoderPrefs = koin.get<DecoderPreferences>()
    val subPrefs = koin.get<SubtitlesPreferences>()

    return mapOf(
      "savePosition" to playerPrefs.savePositionOnQuit.get(),
      "autoplayNext" to playerPrefs.autoplayNextVideo.get(),
      "enableAnime4k" to decoderPrefs.enableAnime4K.get(),
      "anime4kMode" to decoderPrefs.anime4kMode.get(),
      "anime4kQuality" to decoderPrefs.anime4kQuality.get(),
      "tryHwDecoding" to decoderPrefs.tryHWDecoding.get(),
      "gpuNext" to decoderPrefs.gpuNext.get(),
      "useVulkan" to decoderPrefs.useVulkan.get(),
      "vulkanSupported" to VulkanUtils.isVulkanSupported(context),
      "profile" to decoderPrefs.profile.get(),
      "defaultSpeed" to playerPrefs.defaultSpeed.get().toDouble(),
      "defaultZoom" to playerPrefs.defaultVideoZoom.get().toDouble(),
      "subFontSize" to subPrefs.fontSize.get(),
      "subLanguages" to subPrefs.preferredLanguages.get(),
      "streamDiskCacheMb" to getStreamDiskCacheMb(context),
    )
  }

  fun setBehaviorPrefs(
    context: Context,
    savePosition: Boolean?,
    autoplayNext: Boolean?,
    streamDiskCacheMb: Int? = null,
  ) {
    MpvexInitializer.ensureInitialized(context)
    val playerPrefs = GlobalContext.get().get<PlayerPreferences>()
    if (savePosition != null) {
      playerPrefs.savePositionOnQuit.set(savePosition)
    }
    if (autoplayNext != null) {
      playerPrefs.autoplayNextVideo.set(autoplayNext)
    }
    if (streamDiskCacheMb != null) {
      setStreamDiskCacheMb(context, streamDiskCacheMb)
      if (streamDiskCacheMb <= 0) {
        clearStreamDiskCache(context)
      }
    }
  }

  fun formatPlayerTitle(resolved: KurakoResolvedEpisode): String {
    val epLabel = formatEpisodeNo(resolved.episodeNo)
    val titlePart = resolved.episodeTitle.trim().takeIf { it.isNotEmpty() }
    return buildString {
      if (resolved.animeTitle.isNotBlank()) {
        append(resolved.animeTitle.trim())
        append(" · ")
      }
      if (epLabel.isNotEmpty()) {
        append("第")
        append(epLabel)
        append("集")
      }
      if (titlePart != null && titlePart != resolved.fileName) {
        if (isNotEmpty()) append(" ")
        append(titlePart)
      }
      if (isEmpty()) append(resolved.fileName)
    }
  }

  private fun formatEpisodeNo(episodeNo: Double): String {
    if (episodeNo <= 0) return ""
    val asLong = episodeNo.toLong()
    return if (episodeNo == asLong.toDouble()) asLong.toString() else episodeNo.toString()
  }
}
