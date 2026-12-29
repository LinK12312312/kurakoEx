package app.marlboroadvance.mpvex.kurako

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

data class KurakoEpisodeItem(
  val index: Int,
  val episodeId: Long,
  val episodeNo: Double,
  val title: String,
  val fileName: String,
  val sourceLabel: String,
  val lastPositionMs: Long,
  val durationMs: Long,
  val watched: Boolean,
)

data class KurakoSubtitleItem(
  val path: String,
  val title: String,
)

data class KurakoDirectorySubtitle(
  val uri: String,
  val fileName: String,
)

data class KurakoResolvedEpisode(
  val episodeId: Long,
  val episodeNo: Double,
  val animeId: Long,
  val animeTitle: String,
  val episodeTitle: String,
  val fileName: String,
  val mediaKey: String,
  val playableUrl: String,
  val resumePositionMs: Long,
  val subtitles: List<KurakoSubtitleItem>,
  val directorySubtitles: List<KurakoDirectorySubtitle> = emptyList(),
  val httpHeaders: Map<String, String> = emptyMap(),
)

interface KurakoSessionCallbacks {
  suspend fun resolveEpisode(sessionId: String, index: Int, episodeId: Long): KurakoResolvedEpisode?

  suspend fun stageSubtitle(sessionId: String, uri: String, fileName: String): KurakoSubtitleItem?

  fun reportProgress(
    sessionId: String,
    episodeId: Long,
    positionMs: Long,
    durationMs: Long,
    isFinal: Boolean,
  )

  fun reportWatchState(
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
  )

  fun releaseEpisodeUrl(sessionId: String, playableUrl: String)

  fun onSessionClosed(
    sessionId: String,
    lastEpisodeId: Long,
    positionMs: Long,
    durationMs: Long,
  )
}

class KurakoSession(
  val sessionId: String,
  val animeId: Long,
  val animeTitle: String,
  val episodes: List<KurakoEpisodeItem>,
  initialIndex: Int,
  initialResolved: KurakoResolvedEpisode,
) {
  private val _currentIndex = MutableStateFlow(initialIndex.coerceIn(0, (episodes.size - 1).coerceAtLeast(0)))
  val currentIndexFlow: StateFlow<Int> = _currentIndex.asStateFlow()

  var currentIndex: Int
    get() = _currentIndex.value
    set(value) {
      _currentIndex.value = value
    }

  @Volatile
  var currentEpisode: KurakoResolvedEpisode = initialResolved

  @Volatile
  var lastReportedPositionMs: Long = initialResolved.resumePositionMs

  @Volatile
  var lastReportedDurationMs: Long =
    episodes.getOrNull(currentIndex)?.durationMs ?: 0L

  fun episodeAt(index: Int): KurakoEpisodeItem? = episodes.getOrNull(index)

  fun hasPrevious(): Boolean = currentIndex > 0

  fun hasNext(): Boolean = currentIndex + 1 < episodes.size
}

object KurakoSessionManager {
  const val EXTRA_SESSION_ID = "kurako_session_id"

  @Volatile
  var callbacks: KurakoSessionCallbacks? = null

  @Volatile
  var activeSession: KurakoSession? = null
    private set

  fun startSession(session: KurakoSession) {
    activeSession = session
  }

  fun getSession(sessionId: String?): KurakoSession? {
    val session = activeSession ?: return null
    if (sessionId.isNullOrBlank()) return session
    return session.takeIf { it.sessionId == sessionId }
  }

  fun endSession(sessionId: String?) {
    val session = getSession(sessionId) ?: return
    val current = session.currentEpisode
    callbacks?.releaseEpisodeUrl(session.sessionId, current.playableUrl)
    callbacks?.onSessionClosed(
      sessionId = session.sessionId,
      lastEpisodeId = current.episodeId,
      positionMs = session.lastReportedPositionMs,
      durationMs = session.lastReportedDurationMs,
    )
    if (activeSession?.sessionId == session.sessionId) {
      activeSession = null
    }
  }
}
