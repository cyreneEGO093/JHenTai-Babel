// Modified for Bilingual Lite (2026-10-07); see NOTICE. Original JHenTai portions: Apache-2.0.
package io.github.cyreneego093.jhentai.bilingual

import androidx.activity.result.contract.ActivityResultContracts
import java.io.File
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.KeyEvent
import androidx.core.view.WindowCompat
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.EventChannel.EventSink
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugins.GeneratedPluginRegistrant

class MainActivity : FlutterFragmentActivity() {
    private var interceptVolumeEvent = false
    private lateinit var volumeMethodChannel: MethodChannel
    private var localOcr: LocalOcrChannel? = null

    // Let Android grant access to exactly one destination; stream the CBZ so
    // large books never cross the method channel as a byte array.
    private var pendingBook: Pair<File, MethodChannel.Result>? = null
    private val createBook = registerForActivityResult(
        ActivityResultContracts.CreateDocument("application/vnd.comicbook+zip")
    ) { uri ->
        val pending = pendingBook ?: return@registerForActivityResult
        pendingBook = null
        val (source, result) = pending
        if (uri == null) {
            result.success(false)
            return@registerForActivityResult
        }
        val resolver = applicationContext.contentResolver
        Thread {
            try {
                require(uri.scheme == "content")
                val out = resolver.openOutputStream(uri, "w") ?: error("destination unavailable")
                out.use { stream -> source.inputStream().use { it.copyTo(stream, 65536) } }
                runOnUiThread { result.success(true) }
            } catch (_: Exception) {
                runOnUiThread { result.error("write", "CBZ export failed", null) }
            }
        }.start()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        GeneratedPluginRegistrant.registerWith(flutterEngine)
        localOcr = LocalOcrChannel(applicationContext, flutterEngine.dartExecutor.binaryMessenger)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "jhentai.babel/export")
            .setMethodCallHandler { call, result ->
                if (call.method != "saveCbz") {
                    result.notImplemented()
                } else if (pendingBook != null) {
                    result.error("busy", "Export in progress", null)
                } else {
                    try {
                        val source = File(call.arguments as String).canonicalFile
                        val folder = requireNotNull(source.parentFile)
                        require(source.isFile && source.name == "pages.cbz" &&
                            folder.name.startsWith("babel-cbz-") && folder.parentFile == cacheDir.canonicalFile)
                        pendingBook = Pair(source, result)
                        createBook.launch("JHenTai-Babel.cbz")
                    } catch (_: Exception) {
                        pendingBook = null
                        result.error("save", "Cannot open document picker", null)
                    }
                }
            }

        volumeMethodChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "top.jtmonster.jhentai.volume.event.intercept"
        )

        volumeMethodChannel.setMethodCallHandler { call, result ->
            if (call.method == "set") {
                val value = call.arguments<Boolean>()
                if (value != null) {
                    interceptVolumeEvent = value
                }
                result.success(null)
            } else {
                result.notImplemented()
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        WindowCompat.setDecorFitsSystemWindows(getWindow(), false)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            // Disable the Android splash screen fade out animation to avoid
            // a flicker before the similar frame is drawn in Flutter.
            splashScreen.setOnExitAnimationListener { splashScreenView -> splashScreenView.remove() }
        }

        super.onCreate(savedInstanceState)
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent?): Boolean {
        if (interceptVolumeEvent && (keyCode == KeyEvent.KEYCODE_VOLUME_UP || keyCode == KeyEvent.KEYCODE_VOLUME_DOWN)) {
            volumeMethodChannel.invokeMethod(
                "event",
                if (keyCode == KeyEvent.KEYCODE_VOLUME_UP) 1 else -1
            )
            return true
        }
        return super.onKeyDown(keyCode, event)
    }

    override fun onKeyUp(keyCode: Int, event: KeyEvent?): Boolean {
        if (interceptVolumeEvent && (keyCode == KeyEvent.KEYCODE_VOLUME_UP || keyCode == KeyEvent.KEYCODE_VOLUME_DOWN)) {
            return true
        }
        return super.onKeyUp(keyCode, event)
    }

    override fun onDestroy() {
        pendingBook?.second?.success(false)
        pendingBook = null
        localOcr?.dispose()
        volumeMethodChannel.setMethodCallHandler(null)
        super.onDestroy()
    }
}
