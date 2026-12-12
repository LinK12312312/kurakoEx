package com.tesget.kurako

import android.app.Application
import app.marlboroadvance.mpvex.kurako.MpvexInitializer

class KurakoApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        MpvexInitializer.ensureInitialized(this)
    }
}
