package com.example.mywechat_client

import android.Manifest
import android.content.ContentUris
import android.content.ContentValues
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import androidx.annotation.RequiresApi
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    // One thread: backups of the same file never interleave.
    private val io = Executors.newSingleThreadExecutor()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "mychat/backup")
            .setMethodCallHandler { call, result ->
                val name = call.argument<String>("name")
                if (name == null || !SAFE_NAME.matches(name)) {
                    result.error("argument", "invalid backup file name", null)
                    return@setMethodCallHandler
                }
                if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q && !hasLegacyAccess()) {
                    requestPermissions(arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE), 4711)
                    result.error("permission", "storage permission is required for backups", null)
                    return@setMethodCallHandler
                }
                when (call.method) {
                    "publish" -> {
                        val source = call.argument<String>("source")
                        if (source == null) {
                            result.error("argument", "missing source", null)
                            return@setMethodCallHandler
                        }
                        background(result) { publish(File(source), name) }
                    }
                    "find" -> background(result) { find(name) }
                    else -> result.notImplemented()
                }
            }
    }

    private fun background(result: MethodChannel.Result, work: () -> String?) {
        io.execute {
            try {
                val value = work()
                runOnUiThread { result.success(value) }
            } catch (error: Exception) {
                runOnUiThread { result.error("io", error.message, null) }
            }
        }
    }

    private fun hasLegacyAccess(): Boolean =
        checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) ==
            PackageManager.PERMISSION_GRANTED

    private fun legacyFile(name: String): File {
        @Suppress("DEPRECATION")
        val downloads = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
        return File(File(downloads, FOLDER), name)
    }

    /** Download/MYChat/<name> owned by this install, if MediaStore shows it. */
    @RequiresApi(Build.VERSION_CODES.Q)
    private fun ownedUri(name: String): Uri? {
        val collection = MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
        contentResolver.query(
            collection,
            arrayOf(MediaStore.MediaColumns._ID),
            "${MediaStore.MediaColumns.RELATIVE_PATH}=? AND ${MediaStore.MediaColumns.DISPLAY_NAME}=?",
            arrayOf(RELATIVE_PATH, name),
            null,
        )?.use { cursor ->
            if (cursor.moveToFirst()) {
                return ContentUris.withAppendedId(collection, cursor.getLong(0))
            }
        }
        return null
    }

    private fun publish(source: File, name: String): String {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            val target = legacyFile(name)
            target.parentFile?.mkdirs()
            val staged = File(target.parentFile, "$name.part")
            source.copyTo(staged, overwrite = true)
            if (!staged.renameTo(target)) {
                target.delete()
                if (!staged.renameTo(target)) throw IOException("rename failed")
            }
            return target.absolutePath
        }
        val resolver = contentResolver
        val existing = ownedUri(name)
        val uri = existing ?: resolver.insert(
            MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY),
            ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, name)
                put(MediaStore.MediaColumns.MIME_TYPE, "application/octet-stream")
                put(MediaStore.MediaColumns.RELATIVE_PATH, RELATIVE_PATH)
                put(MediaStore.MediaColumns.IS_PENDING, 1)
            },
        ) ?: throw IOException("MediaStore insert failed")
        // "wt" truncates; plain "w" leaves stale bytes on some Android 10 builds.
        val output = resolver.openOutputStream(uri, "wt") ?: throw IOException("cannot open $uri")
        output.use { out -> source.inputStream().use { it.copyTo(out) } }
        if (existing == null) {
            resolver.update(uri, ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }, null, null)
        }
        return "Download/$FOLDER/$name"
    }

    /** Copies a readable automatic backup into the cache; null if none. */
    private fun find(name: String): String? {
        val target = File(cacheDir, "restore-$name")
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            val file = legacyFile(name)
            if (!file.canRead()) return null
            file.copyTo(target, overwrite = true)
            return target.absolutePath
        }
        val uri = ownedUri(name) ?: return null
        val input = contentResolver.openInputStream(uri) ?: return null
        input.use { source -> target.outputStream().use { source.copyTo(it) } }
        return target.absolutePath
    }

    companion object {
        private const val FOLDER = "MYChat"
        private val RELATIVE_PATH = Environment.DIRECTORY_DOWNLOADS + "/" + FOLDER + "/"
        private val SAFE_NAME = Regex("^MYChat-[A-Za-z0-9_-]{1,80}\\.mychat$")
    }
}
