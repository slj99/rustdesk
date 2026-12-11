// ffi.kt

package ffi

import android.content.Context
import java.nio.ByteBuffer

import com.hostapp.core.BuildConfig
import com.hostapp.core.RdClipboardManager

object FFI {
    init {
        // Name comes from the build (`app/build.gradle`, `BuildConfig.NATIVE_LIB`):
        // the archive in `jniLibs/<abi>/` is called that, not the product name.
        System.loadLibrary(BuildConfig.NATIVE_LIB)
    }

    external fun init(ctx: Context)
    external fun onAppStart(ctx: Context)
    external fun setClipboardManager(clipboardManager: RdClipboardManager)
    external fun startServer(app_dir: String, home_dir: String, custom_client_config: String)
    external fun startService()
    external fun onVideoFrameUpdate(buf: ByteBuffer)
    external fun onAudioFrameUpdate(buf: ByteBuffer)
    external fun translateLocale(localeName: String, input: String): String
    external fun refreshScreen()
    external fun closeAllSessions()
    external fun setFrameRawEnable(name: String, value: Boolean)
    external fun setCodecInfo(info: String)
    external fun getLocalOption(key: String): String
    external fun getBuildinOption(key: String): String
    external fun onClipboardUpdate(clips: ByteBuffer)
    external fun isServiceClipboardEnabled(): Boolean
    external fun setDocumentLogsEnabled(enabled: Boolean)
    external fun setInputServiceOpen(open: Boolean)
}
