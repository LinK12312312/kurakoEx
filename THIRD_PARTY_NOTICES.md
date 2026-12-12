# Third-Party Open Source Notices

`kurakoEx` integrates and builds upon the following open-source projects:

1. **Kurako**
   - Upstream: https://github.com/Tesget512/Kurako
   - License: GNU General Public License v3.0 (`Kurako/LICENSE`, copied at repository root `LICENSE`)
   - Modifications in this derivative: embedded `:mpvex` playback integration, subtitle auto-matching engine & settings, Assrt online subtitle workflow & WebDAV uploader, font manager & archive extractor, WebDAV scan filters, Rust `anitomy-rs` UTF-8 safety fix, and disabled startup update checks.

2. **mpvex**
   - Upstream: https://github.com/marlboro-advance/mpvex
   - License: Apache License 2.0 (`mpvex/LICENSE`)
   - Modifications in this derivative: Kurako playback session bridge (`KurakoSession` / `KurakoMpvexBridge`), same-directory remote subtitle picker (`当前目录字幕`), Android `MANAGE_EXTERNAL_STORAGE` local subtitle file access prompt, external subtitle real filename preservation, sequential subtitle loading, and Chinese subtitle track auto-selection priority.

3. **anitomy-rs** (vendored under `Kurako/rust/third_party/anitomy-rs`)
   - License: Mozilla Public License 2.0 (`Kurako/rust/third_party/anitomy-rs/LICENSE`)
   - Modifications in this derivative: non-ASCII UTF-8 boundary slicing safety fixes in tokenizer/utils.

4. **libarchive-android** (`me.zhanghai.android.libarchive:library:1.1.6`)
   - License: Apache License 2.0 / BSD (libarchive)
   - Used on Android for extracting `.rar` (RAR4/RAR5), `.7z`, and fallback `.zip` subtitle/font archives.
