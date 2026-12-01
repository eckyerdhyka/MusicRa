package com.musicra.app

import android.content.Intent
import android.os.Handler
import android.os.Looper
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

// AudioServiceActivity shares one Flutter engine with the playback service,
// so reopening the app reattaches to the music that kept playing.
class MainActivity : AudioServiceActivity() {
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    // One file dialog at a time: its reply, and the bytes to write when saving.
    private var pendingFile: MethodChannel.Result? = null
    private var pendingBytes: ByteArray? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        // Decodes a song to the WAV that on-device speech recognition reads
        // ("lyrics from audio"); runs off the main thread.
        MethodChannel(messenger, "com.musicra.app/audio").setMethodCallHandler { call, result ->
            if (call.method != "toWav16k") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val input = call.argument<String>("input")
            val output = call.argument<String>("output")
            if (input == null || output == null) {
                result.error("args", "input and output are required", null)
                return@setMethodCallHandler
            }
            worker.execute {
                try {
                    val seconds = WavDecoder.toWav16kMono(input, output)
                    main.post { result.success(seconds) }
                } catch (e: Exception) {
                    main.post { result.error("decode", e.message ?: e.toString(), null) }
                }
            }
        }

        // Saving and opening a file the user picks (lyrics backups), with the
        // system dialogs: no storage permission needed.
        MethodChannel(messenger, "com.musicra.app/files").setMethodCallHandler { call, result ->
            if (pendingFile != null) {
                result.error("busy", "A file dialog is already open", null)
                return@setMethodCallHandler
            }
            when (call.method) {
                "save" -> {
                    val name = call.argument<String>("name") ?: "musicra.json"
                    val mime = call.argument<String>("mime") ?: "application/octet-stream"
                    pendingBytes = call.argument<ByteArray>("bytes") ?: ByteArray(0)
                    pendingFile = result
                    val intent = Intent(Intent.ACTION_CREATE_DOCUMENT)
                        .addCategory(Intent.CATEGORY_OPENABLE)
                        .setType(mime)
                        .putExtra(Intent.EXTRA_TITLE, name)
                    startActivityForResult(intent, REQUEST_SAVE)
                }
                "open" -> {
                    pendingFile = result
                    val intent = Intent(Intent.ACTION_OPEN_DOCUMENT)
                        .addCategory(Intent.CATEGORY_OPENABLE)
                        .setType("*/*")
                    startActivityForResult(intent, REQUEST_OPEN)
                }
                else -> result.notImplemented()
            }
        }
    }

    @Deprecated("Uses the platform's activity-result callback, as Flutter does")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQUEST_SAVE && requestCode != REQUEST_OPEN) return
        val result = pendingFile ?: return
        val bytes = pendingBytes
        pendingFile = null
        pendingBytes = null
        val uri = data?.data
        if (resultCode != RESULT_OK || uri == null) {
            result.success(null) // cancelled
            return
        }
        worker.execute {
            try {
                if (requestCode == REQUEST_SAVE) {
                    contentResolver.openOutputStream(uri, "wt")!!.use { it.write(bytes ?: ByteArray(0)) }
                    main.post { result.success(true) }
                } else {
                    val read = contentResolver.openInputStream(uri)!!.use { it.readBytes() }
                    main.post { result.success(read) }
                }
            } catch (e: Exception) {
                main.post { result.error("io", e.message ?: e.toString(), null) }
            }
        }
    }

    private companion object {
        const val REQUEST_SAVE = 4101
        const val REQUEST_OPEN = 4102
    }
}
