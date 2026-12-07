package it.rignanese.leo.slimfacebook

import android.content.ContentValues
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.util.Log
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, DOWNLOADS_CHANNEL)
            .setMethodCallHandler { call, result ->
                if (call.method != "saveToDownloads") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val bytes = call.argument<ByteArray>("bytes")
                val name = call.argument<String>("name")
                val mimeType = call.argument<String>("mimeType")
                if (bytes == null || name.isNullOrBlank()) {
                    result.error("bad_args", "bytes and name are required", null)
                    return@setMethodCallHandler
                }
                // Disk work off the main thread; the reply goes back on it.
                Thread {
                    val uri = try {
                        saveToDownloads(bytes, name, mimeType)
                    } catch (e: Exception) {
                        Log.w(TAG, "saveToDownloads failed: ${e.javaClass.simpleName}")
                        null
                    }
                    Handler(Looper.getMainLooper()).post { result.success(uri) }
                }.start()
            }
    }

    /**
     * Writes [bytes] into the shared Downloads collection and returns the
     * new item's content uri, or null when it could not be written.
     *
     * Only on Android 10 (API 29) and later, where MediaStore.Downloads
     * exists and an app needs no storage permission to add its own files.
     * Older versions return null and the caller falls back to the share sheet.
     */
    private fun saveToDownloads(bytes: ByteArray, name: String, mimeType: String?): String? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return null

        val resolver = applicationContext.contentResolver
        val values = ContentValues().apply {
            put(MediaStore.Downloads.DISPLAY_NAME, name)
            if (!mimeType.isNullOrBlank()) put(MediaStore.Downloads.MIME_TYPE, mimeType)
            put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS)
            // Hidden from other apps until the bytes are fully written.
            put(MediaStore.Downloads.IS_PENDING, 1)
        }
        val collection = MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
        val uri = resolver.insert(collection, values) ?: return null

        return try {
            val out = resolver.openOutputStream(uri) ?: throw IllegalStateException("no output stream")
            out.use { it.write(bytes) }
            values.clear()
            values.put(MediaStore.Downloads.IS_PENDING, 0)
            // A row that stays pending is hidden from the reader: treat it as a failure.
            if (resolver.update(uri, values, null, null) != 1) {
                throw IllegalStateException("could not publish the download")
            }
            uri.toString()
        } catch (e: Exception) {
            Log.w(TAG, "write to Downloads failed: ${e.javaClass.simpleName}")
            // Do not leave an empty, pending entry behind.
            resolver.delete(uri, null, null)
            null
        }
    }

    companion object {
        const val DOWNLOADS_CHANNEL = "slimsocial/downloads"
        private const val TAG = "SlimSocialDownloads"
    }
}
