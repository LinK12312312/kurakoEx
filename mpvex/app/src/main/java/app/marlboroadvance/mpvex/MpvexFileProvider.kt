package app.marlboroadvance.mpvex

import androidx.core.content.FileProvider

/** Dedicated FileProvider subclass to prevent manifest merger clashes with host FileProviders. */
class MpvexFileProvider : FileProvider()
