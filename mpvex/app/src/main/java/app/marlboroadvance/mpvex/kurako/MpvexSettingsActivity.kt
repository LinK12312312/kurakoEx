package app.marlboroadvance.mpvex.kurako

import android.content.Context
import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.slideIn
import androidx.compose.animation.slideOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.Surface
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.unit.IntOffset
import androidx.navigation3.runtime.NavBackStack
import androidx.navigation3.runtime.NavEntry
import androidx.navigation3.runtime.rememberNavBackStack
import androidx.navigation3.ui.NavDisplay
import app.marlboroadvance.mpvex.preferences.AppearancePreferences
import app.marlboroadvance.mpvex.preferences.preference.collectAsState
import app.marlboroadvance.mpvex.presentation.Screen
import app.marlboroadvance.mpvex.ui.preferences.AdvancedPreferencesScreen
import app.marlboroadvance.mpvex.ui.preferences.AppearancePreferencesScreen
import app.marlboroadvance.mpvex.ui.preferences.AudioPreferencesScreen
import app.marlboroadvance.mpvex.ui.preferences.DecoderPreferencesScreen
import app.marlboroadvance.mpvex.ui.preferences.GesturePreferencesScreen
import app.marlboroadvance.mpvex.ui.preferences.PlayerControlsPreferencesScreen
import app.marlboroadvance.mpvex.ui.preferences.PlayerPreferencesScreen
import app.marlboroadvance.mpvex.ui.preferences.SettingsSearchScreen
import app.marlboroadvance.mpvex.ui.preferences.SubtitlesPreferencesScreen
import app.marlboroadvance.mpvex.ui.theme.DarkMode
import app.marlboroadvance.mpvex.ui.theme.MpvexTheme
import app.marlboroadvance.mpvex.ui.utils.LocalBackStack
import org.koin.android.ext.android.inject

/**
 * Hosts mpvex's native Compose preference screens when opened directly from Kurako Settings.
 */
class MpvexSettingsActivity : ComponentActivity() {
  private val appearancePreferences by inject<AppearancePreferences>()

  override fun onCreate(savedInstanceState: Bundle?) {
    MpvexInitializer.ensureInitialized(this)
    super.onCreate(savedInstanceState)

    val initialScreen = resolveScreen(intent.getStringExtra(EXTRA_SCREEN))

    setContent {
      val dark by appearancePreferences.darkMode.collectAsState()
      val isSystemInDark = isSystemInDarkTheme()
      val isDarkMode = dark == DarkMode.Dark || (dark == DarkMode.System && isSystemInDark)
      enableEdgeToEdge(
        SystemBarStyle.auto(
          lightScrim = Color.White.toArgb(),
          darkScrim = Color.Transparent.toArgb(),
        ) { isDarkMode },
      )

      val backstack = rememberNavBackStack(initialScreen)
      @Suppress("UNCHECKED_CAST")
      val typedBackstack = backstack as NavBackStack<Screen>

      MpvexTheme {
        Surface {
          if (typedBackstack.isEmpty()) {
            LaunchedEffect(Unit) {
              finish()
            }
          } else {
            CompositionLocalProvider(LocalBackStack provides typedBackstack) {
              NavDisplay(
                backStack = typedBackstack,
                onBack = {
                  if (typedBackstack.size > 1) {
                    typedBackstack.removeLastOrNull()
                  } else {
                    finish()
                  }
                },
                entryProvider = { route -> NavEntry(route) { route.Content() } },
                popTransitionSpec = {
                  (
                    fadeIn(animationSpec = tween(220)) +
                      slideIn(animationSpec = tween(220)) { IntOffset(-it.width / 2, 0) }
                    ) togetherWith (
                    fadeOut(animationSpec = tween(220)) +
                      slideOut(animationSpec = tween(220)) { IntOffset(it.width / 2, 0) }
                    )
                },
                transitionSpec = {
                  (
                    fadeIn(animationSpec = tween(220)) +
                      slideIn(animationSpec = tween(220)) { IntOffset(it.width / 2, 0) }
                    ) togetherWith (
                    fadeOut(animationSpec = tween(220)) +
                      slideOut(animationSpec = tween(220)) { IntOffset(-it.width / 2, 0) }
                    )
                },
                predictivePopTransitionSpec = {
                  (
                    fadeIn(animationSpec = tween(220)) +
                      scaleIn(
                        animationSpec = tween(220, delayMillis = 30),
                        initialScale = .9f,
                        transformOrigin = TransformOrigin(.5f, .5f),
                      )
                    ) togetherWith (
                    fadeOut(animationSpec = tween(220)) +
                      scaleOut(
                        animationSpec = tween(220),
                        targetScale = .9f,
                        transformOrigin = TransformOrigin(.5f, .5f),
                      )
                    )
                },
              )
            }
          }
        }
      }
    }
  }

  private fun resolveScreen(key: String?): Screen =
    when (key) {
      "decoder" -> DecoderPreferencesScreen
      "player" -> PlayerPreferencesScreen
      "subtitles" -> SubtitlesPreferencesScreen
      "audio" -> AudioPreferencesScreen
      "gestures" -> GesturePreferencesScreen
      "layout" -> PlayerControlsPreferencesScreen
      "appearance" -> AppearancePreferencesScreen
      "advanced" -> AdvancedPreferencesScreen
      "search" -> SettingsSearchScreen
      else -> KurakoMpvexPreferencesScreen
    }

  companion object {
    const val EXTRA_SCREEN = "screen"

    fun createIntent(context: Context, screen: String): Intent =
      Intent(context, MpvexSettingsActivity::class.java).apply {
        putExtra(EXTRA_SCREEN, screen)
      }
  }
}
