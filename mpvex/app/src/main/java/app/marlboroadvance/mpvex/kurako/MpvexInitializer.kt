package app.marlboroadvance.mpvex.kurako

import android.content.Context
import android.util.Log
import app.marlboroadvance.mpvex.di.DatabaseModule
import app.marlboroadvance.mpvex.di.FileManagerModule
import app.marlboroadvance.mpvex.di.PreferencesModule
import app.marlboroadvance.mpvex.di.domainModule
import app.marlboroadvance.mpvex.domain.anime4k.Anime4KManager
import `is`.xyz.mpv.FastThumbnails
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import org.koin.android.ext.koin.androidContext
import org.koin.core.context.GlobalContext
import org.koin.core.context.startKoin

/**
 * Idempotent bootstrapper for mpvex DI, thumbnail engine, and bundled Anime4K shaders
 * when hosted inside the Kurako Application process.
 */
object MpvexInitializer {
  private const val TAG = "MpvexInitializer"

  @Volatile
  private var initialized = false

  private val initScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

  @Synchronized
  fun ensureInitialized(context: Context) {
    if (initialized) return
    val appContext = context.applicationContext

    if (GlobalContext.getOrNull() == null) {
      startKoin {
        androidContext(appContext)
        modules(
          PreferencesModule,
          DatabaseModule,
          FileManagerModule,
          domainModule,
        )
      }
    }

    runCatching {
      FastThumbnails.initialize(appContext)
    }.onFailure { error ->
      Log.w(TAG, "FastThumbnails.initialize failed", error)
    }

    initScope.launch {
      runCatching {
        Anime4KManager(appContext).initialize()
      }.onFailure { error ->
        Log.w(TAG, "Anime4KManager pre-init failed", error)
      }
    }

    initialized = true
  }
}
