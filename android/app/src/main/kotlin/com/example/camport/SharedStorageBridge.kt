package com.example.camport

import android.content.ContentResolver
import android.content.ContentValues
import android.content.Context
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.util.Log
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream

/** Publishes verified originals to Android shared storage via MediaStore. */
class SharedStorageBridge(private val context: Context) : MethodChannel.MethodCallHandler {
    private var channel: MethodChannel? = null

    fun attach(engine: FlutterEngine) {
        channel = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL).also {
            it.setMethodCallHandler(this)
        }
    }

    fun detach() {
        channel?.setMethodCallHandler(null)
        channel = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "storageRoot" -> result.success(Environment.getExternalStorageDirectory()?.absolutePath ?: "")
                "publish" -> publish(call, result)
                "find" -> find(call, result)
                "listNames" -> listNames(call, result)
                else -> result.notImplemented()
            }
        } catch (error: IllegalArgumentException) {
            result.error("invalid_arguments", error.message, null)
        } catch (error: RuntimeException) {
            result.error("shared_storage_error", error.message, error.javaClass.simpleName)
        }
    }

    private fun publish(call: MethodCall, result: MethodChannel.Result) {
        val sourcePath = required(call, "sourcePath")
        val displayName = required(call, "displayName")
        val relativePath = required(call, "relativePath")
        val mimeType = call.argument<String>("mimeType") ?: "application/octet-stream"
        val isImage = call.argument<Boolean>("isImage") ?: false

        if (existingSize(displayName, relativePath, isImage) != null) {
            result.success(mapOf("published" to false))
            return
        }
        if (Build.VERSION.SDK_INT < 29) {
            publishLegacy(sourcePath, displayName, relativePath, result)
            return
        }
        val collection = collectionFor(relativePath, isImage)
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, displayName)
            put(MediaStore.MediaColumns.MIME_TYPE, mimeType)
            put(MediaStore.MediaColumns.RELATIVE_PATH, relativePath)
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }
        val resolver = context.contentResolver
        val uri = resolver.insert(collection, values)
            ?: throw IllegalStateException("MediaStore insert failed")
        var size = 0L
        try {
            resolver.openOutputStream(uri)?.use { out ->
                FileInputStream(File(sourcePath)).use { input ->
                    val buffer = ByteArray(64 * 1024)
                    while (true) {
                        val read = input.read(buffer)
                        if (read < 0) break
                        out.write(buffer, 0, read)
                        size += read
                    }
                }
            } ?: throw IllegalStateException("MediaStore output stream unavailable")
            values.clear()
            values.put(MediaStore.MediaColumns.IS_PENDING, 0)
            resolver.update(uri, values, null, null)
            Log.i("SharedStorage", "Published $displayName size=$size relative=$relativePath")
            result.success(mapOf("published" to true, "size" to size))
        } catch (error: Exception) {
            resolver.delete(uri, null, null)
            throw error
        }
    }

    private fun publishLegacy(
        sourcePath: String, displayName: String, relativePath: String, result: MethodChannel.Result,
    ) {
        val root = Environment.getExternalStorageDirectory() ?: throw IllegalStateException("No external storage")
        val directory = File(root, relativePath)
        if (!directory.exists() && !directory.mkdirs()) {
            throw IllegalStateException("Cannot create shared storage directory")
        }
        val destination = File(directory, displayName)
        if (destination.exists()) {
            result.success(mapOf("published" to false))
            return
        }
        var size = 0L
        try {
            FileInputStream(File(sourcePath)).use { input ->
                FileOutputStream(destination).use { out ->
                    val buffer = ByteArray(64 * 1024)
                    while (true) {
                        val read = input.read(buffer)
                        if (read < 0) break
                        out.write(buffer, 0, read)
                        size += read
                    }
                }
            }
            result.success(mapOf("published" to true, "size" to size))
        } catch (error: Exception) {
            destination.delete()
            throw error
        }
    }

    private fun find(call: MethodCall, result: MethodChannel.Result) {
        val displayName = required(call, "displayName")
        val relativePath = required(call, "relativePath")
        val size = existingSize(displayName, relativePath, null)
        if (size == null) {
            result.success(mapOf("found" to false))
        } else {
            result.success(mapOf("found" to true, "size" to size))
        }
    }

    private fun listNames(call: MethodCall, result: MethodChannel.Result) {
        val relativePath = required(call, "relativePath")
        result.success(listDisplayNames(relativePath))
    }

    private fun required(call: MethodCall, key: String): String =
        call.argument<String>(key)?.takeIf { it.isNotEmpty() }
            ?: throw IllegalArgumentException("$key is required")

    private fun collectionFor(relativePath: String, isImage: Boolean): Uri {
        val isDownload = relativePath.startsWith("Download/")
        return when {
            isDownload -> MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
            isImage -> MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
            else -> MediaStore.Files.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
        }
    }

    private fun existingSize(displayName: String, relativePath: String, isImage: Boolean?): Long? {
        val collections = if (isImage != null) {
            listOf(collectionFor(relativePath, isImage))
        } else {
            allCollections()
        }
        for (collection in collections) {
            querySize(collection, displayName, relativePath)?.let { return it }
        }
        // Legacy (API < 29) fallback: check the filesystem directly.
        if (Build.VERSION.SDK_INT < 29) {
            val root = Environment.getExternalStorageDirectory() ?: return null
            val file = File(File(root, relativePath), displayName)
            if (file.isFile) return file.length()
        }
        return null
    }

    private fun allCollections(): List<Uri> {
        val collections = mutableListOf(
            MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY),
            MediaStore.Files.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY),
        )
        if (Build.VERSION.SDK_INT >= 29) {
            collections.add(MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY))
        }
        return collections
    }

    private fun listDisplayNames(relativePath: String): List<String> {
        val names = mutableSetOf<String>()
        for (collection in allCollections()) {
            queryNames(collection, relativePath, names)
        }
        if (Build.VERSION.SDK_INT < 29) {
            val root = Environment.getExternalStorageDirectory() ?: return names.toList()
            File(root, relativePath).listFiles()?.forEach { names.add(it.name) }
        }
        return names.toList()
    }

    private fun querySize(collection: Uri, displayName: String, relativePath: String): Long? {
        val (selection, args) = selectionFor(displayName, relativePath)
        return context.contentResolver.query(
            collection, arrayOf(MediaStore.MediaColumns.SIZE), selection, args, null,
        )?.use { cursor ->
            if (cursor.moveToFirst()) cursor.getLong(cursor.getColumnIndexOrThrow(MediaStore.MediaColumns.SIZE))
            else null
        }
    }

    private fun queryNames(collection: Uri, relativePath: String, names: MutableSet<String>) {
        val selection = if (Build.VERSION.SDK_INT >= 29) {
            "${MediaStore.MediaColumns.RELATIVE_PATH}=?"
        } else null
        val args = if (Build.VERSION.SDK_INT >= 29) arrayOf(relativePath) else null
        context.contentResolver.query(
            collection, arrayOf(MediaStore.MediaColumns.DISPLAY_NAME), selection, args, null,
        )?.use { cursor ->
            val index = cursor.getColumnIndexOrThrow(MediaStore.MediaColumns.DISPLAY_NAME)
            while (cursor.moveToNext()) names.add(cursor.getString(index))
        }
    }

    private fun selectionFor(displayName: String, relativePath: String): Pair<String, Array<String>> =
        if (Build.VERSION.SDK_INT >= 29) {
            "${MediaStore.MediaColumns.RELATIVE_PATH}=? AND ${MediaStore.MediaColumns.DISPLAY_NAME}=?" to
                arrayOf(relativePath, displayName)
        } else {
            "${MediaStore.MediaColumns.DISPLAY_NAME}=?" to arrayOf(displayName)
        }

    companion object {
        const val CHANNEL = "camport/shared_storage"
    }
}
