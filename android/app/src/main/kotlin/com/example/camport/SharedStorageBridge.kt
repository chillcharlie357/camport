package com.example.camport

import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.graphics.Bitmap
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.ParcelFileDescriptor
import android.provider.MediaStore
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import android.util.Size
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.security.MessageDigest

/** Publishes verified originals to Android shared storage via MediaStore. */
class SharedStorageBridge(private val context: Context) : MethodChannel.MethodCallHandler {
    private var channel: MethodChannel? = null

    fun attach(engine: FlutterEngine) {
        val messenger = engine.dartExecutor.binaryMessenger
        channel = MethodChannel(messenger, CHANNEL, StandardMethodCodec.INSTANCE, messenger.makeBackgroundTaskQueue()).also {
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
                "readPhoto" -> result.success(readPhoto(call))
                "readThumbnail" -> result.success(readThumbnail(call))
                "hashPhoto" -> result.success(hashPhoto(call))
                "listNames" -> listNames(call, result)
                else -> result.notImplemented()
            }
        } catch (error: IllegalArgumentException) {
            result.error("invalid_arguments", error.message, null)
        } catch (error: Exception) {
            result.error("shared_storage_error", error.message, error.javaClass.simpleName)
        }
    }

    private fun publish(call: MethodCall, result: MethodChannel.Result) {
        val sourcePath = required(call, "sourcePath")
        val displayName = required(call, "displayName")
        val relativePath = required(call, "relativePath")
        val mimeType = call.argument<String>("mimeType") ?: "application/octet-stream"
        val isImage = call.argument<Boolean>("isImage") ?: false

        if (Build.VERSION.SDK_INT < 29) {
            publishLegacy(sourcePath, displayName, relativePath, result)
            return
        }
        if (findByName(displayName, relativePath) != null) {
            result.success(mapOf("published" to false))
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
            check(resolver.update(uri, values, null, null) == 1) { "MediaStore publish failed" }
            result.success(mapOf("published" to true, "size" to size, "uri" to uri.toString()))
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
        if (!destination.createNewFile()) {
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
        val uri = call.argument<String>("uri")?.let { mediaUri(it) }
        val entry = uri?.let { findByUri(it) } ?: findByName(displayName, relativePath)
        if (entry == null) {
            result.success(mapOf("found" to false))
        } else {
            result.success(mapOf("found" to true, "size" to entry.size, "uri" to entry.uri?.toString()))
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

    private fun mediaUri(value: String): Uri {
        require(MEDIA_URI.matches(value)) { "Invalid MediaStore item URI" }
        return Uri.parse(value)
    }

    private fun readThumbnail(call: MethodCall): ByteArray? {
        if (Build.VERSION.SDK_INT < 29) return null
        val uri = mediaUri(required(call, "uri"))
        val expectedSize = requireNotNull(call.argument<Number>("size")).toLong()
        if (expectedSize <= 0 || findByUri(uri)?.size != expectedSize) return null
        val bitmap = context.contentResolver.loadThumbnail(uri, Size(256, 256), null)
        return try {
            val output = ByteArrayOutputStream()
            if (bitmap.compress(Bitmap.CompressFormat.JPEG, 88, output)) output.toByteArray() else null
        } finally {
            bitmap.recycle()
        }
    }

    private fun readPhoto(call: MethodCall): ByteArray {
        val uri = mediaUri(required(call, "uri"))
        val size = requireNotNull(call.argument<Number>("size")).toLong()
        require(size in 1..Int.MAX_VALUE.toLong())
        val descriptor = context.contentResolver.openFileDescriptor(uri, "r")
            ?: error("Cannot open shared photo")
        return DataInputStream(ParcelFileDescriptor.AutoCloseInputStream(descriptor)).use { input ->
            check(descriptor.statSize == size) { "Shared photo length mismatch" }
            ByteArray(size.toInt()).also { input.readFully(it) }
        }
    }

    private fun hashPhoto(call: MethodCall): String {
        val uri = mediaUri(required(call, "uri"))
        val size = requireNotNull(call.argument<Number>("size")).toLong()
        require(size >= 0)
        val descriptor = context.contentResolver.openFileDescriptor(uri, "r")
            ?: error("Cannot open shared photo")
        return ParcelFileDescriptor.AutoCloseInputStream(descriptor).use { input ->
            val statSize = descriptor.statSize
            if (statSize >= 0) {
                check(statSize == size) { "Shared photo length mismatch" }
            }
            val digest = MessageDigest.getInstance("SHA-256")
            val buffer = ByteArray(64 * 1024)
            var total = 0L
            while (true) {
                val read = input.read(buffer)
                if (read < 0) break
                digest.update(buffer, 0, read)
                total += read
            }
            check(total == size) { "Shared photo length mismatch" }
            digest.digest().joinToString("") { "%02x".format(it) }
        }
    }

    private data class Entry(val size: Long, val uri: Uri? = null)

    private fun measure(uri: Uri): Entry {
        val size = context.contentResolver.openFileDescriptor(uri, "r")?.use { it.statSize }
        check(size != null && size >= 0) { "Cannot determine shared file length" }
        return Entry(size, uri)
    }

    private fun findByUri(uri: Uri): Entry? {
        val cursor = context.contentResolver.query(uri, arrayOf(MediaStore.MediaColumns.IS_PENDING), null, null, null)
            ?: error("MediaStore query unavailable")
        return cursor.use {
            if (!it.moveToFirst()) return null
            check(it.getInt(0) == 0) { "Publication still pending" }
            measure(uri)
        }
    }

    private fun findByName(displayName: String, relativePath: String): Entry? {
        if (Build.VERSION.SDK_INT >= 29) {
            val collection = MediaStore.Files.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
            val cursor = context.contentResolver.query(
                collection, arrayOf(MediaStore.MediaColumns._ID, MediaStore.MediaColumns.IS_PENDING),
                "$DIRECTORY_SELECTION AND ${MediaStore.MediaColumns.DISPLAY_NAME}=?",
                directoryArgs(relativePath) + displayName, null,
            ) ?: error("MediaStore query unavailable")
            cursor.use {
                if (it.moveToFirst()) {
                    check(it.getInt(1) == 0) { "Publication still pending" }
                    return measure(ContentUris.withAppendedId(collection, it.getLong(0)))
                }
            }
        }
        val state = Environment.getExternalStorageState()
        check(state == Environment.MEDIA_MOUNTED || state == Environment.MEDIA_MOUNTED_READ_ONLY) {
            "Shared storage unavailable"
        }
        val file = File(File(Environment.getExternalStorageDirectory(), relativePath), displayName)
        return try {
            val stat = Os.stat(file.path)
            check(OsConstants.S_ISREG(stat.st_mode)) { "Not a regular file" }
            Entry(stat.st_size)
        } catch (error: ErrnoException) {
            if (error.errno == OsConstants.ENOENT) null else throw error
        }
    }

    private fun directoryArgs(relativePath: String): Array<String> {
        val directory = relativePath.trimEnd('/')
        return arrayOf(directory, "$directory/")
    }

    private fun listDisplayNames(relativePath: String): List<String> {
        val directory = File(Environment.getExternalStorageDirectory(), relativePath)
        val names = directory.list()?.toMutableSet() ?: mutableSetOf()
        if (Build.VERSION.SDK_INT >= 29) {
            val cursor = context.contentResolver.query(
                MediaStore.Files.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY),
                arrayOf(MediaStore.MediaColumns.DISPLAY_NAME), DIRECTORY_SELECTION, directoryArgs(relativePath), null,
            ) ?: error("MediaStore query unavailable")
            cursor.use { while (it.moveToNext()) names.add(it.getString(0)) }
        }
        return names.toList()
    }

    companion object {
        private val MEDIA_URI = Regex("content://media/external_primary/(images/media|downloads|file)/[0-9]+")
        private const val DIRECTORY_SELECTION = "${MediaStore.MediaColumns.RELATIVE_PATH} IN (?, ?)"
        const val CHANNEL = "camport/shared_storage"
    }
}
