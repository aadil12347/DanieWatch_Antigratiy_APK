package com.daniewatch.native_muxer

import android.content.ContentValues
import android.content.Context
import android.media.MediaScannerConnection
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.StatFs
import android.provider.MediaStore
import android.util.Log
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import io.flutter.plugin.common.MethodChannel.Result
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

class NativeMuxerPlugin : FlutterPlugin, MethodCallHandler {
    private lateinit var channel: MethodChannel
    private lateinit var appContext: Context
    private var executor: ExecutorService? = null
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel = MethodChannel(binding.binaryMessenger, "com.daniewatch.app/native_muxer")
        channel.setMethodCallHandler(this)
        appContext = binding.applicationContext
        if (executor == null || executor!!.isShutdown) {
            executor = Executors.newSingleThreadExecutor()
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
        executor?.shutdown()
        executor = null
    }

    override fun onMethodCall(call: MethodCall, result: Result) {
        when (call.method) {
            "muxToMp4" -> {
                val segmentDir = call.argument<String>("segmentDir")
                val outputPath = call.argument<String>("outputPath")

                if (segmentDir == null || outputPath == null) {
                    result.error("INVALID_ARGS", "segmentDir and outputPath are required", null)
                    return
                }

                val currentExecutor = executor ?: Executors.newSingleThreadExecutor().also { executor = it }
                currentExecutor.execute {
                    try {
                        val muxer = TransformerMuxer(appContext)
                        // Wire progress reporting back to Dart via MethodChannel
                        muxer.onProgress = { phase, progress, method, elapsedMs ->
                            mainHandler.post {
                                try {
                                    channel.invokeMethod("onMuxProgress", mapOf(
                                        "phase" to phase,
                                        "progress" to progress,
                                        "method" to method,
                                        "elapsedMs" to elapsedMs
                                    ))
                                } catch (_: Exception) {}
                            }
                        }
                        muxer.muxSegmentsToMp4(segmentDir, outputPath, result, mainHandler)
                    } catch (e: Exception) {
                        Log.e("NativeMuxerPlugin", "Muxing failed: ${e.message}", e)
                        mainHandler.post {
                            result.error("MUX_ERROR", e.message ?: "Unknown muxing error", null)
                        }
                    }
                }
            }
            "getAvailableBytes" -> {
                val targetPath = call.argument<String>("path")
                try {
                    val candidate = if (!targetPath.isNullOrEmpty()) File(targetPath) else appContext.filesDir
                    val existing = generateSequence(candidate) { it.parentFile }
                        .firstOrNull { it.exists() } ?: appContext.filesDir
                    val stat = StatFs(existing.absolutePath)
                    result.success(stat.availableBytes)
                } catch (e: Exception) {
                    try {
                        result.success(StatFs(appContext.filesDir.absolutePath).availableBytes)
                    } catch (_: Exception) {
                        result.success(-1L)
                    }
                }
            }
            "saveToPublicDownloads" -> {
                val sourcePath = call.argument<String>("sourcePath")
                val rawFileName = call.argument<String>("fileName")
                val mimeType = call.argument<String>("mimeType")
                if (sourcePath.isNullOrEmpty() || rawFileName.isNullOrEmpty()) {
                    result.error("INVALID_ARGS", "sourcePath and fileName are required", null)
                    return
                }
                val currentExecutor = executor ?: Executors.newSingleThreadExecutor().also { executor = it }
                currentExecutor.execute {
                    val savedPath = copyToPublicDownloads(sourcePath, rawFileName, mimeType)
                    mainHandler.post {
                        result.success(savedPath)
                    }
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun sanitizeFileName(rawName: String): String {
        val cleaned = rawName.replace(Regex("[<>:\"/\\\\|?*\\x00-\\x1F]"), "_").trim()
        val dot = cleaned.lastIndexOf('.')
        val base = if (dot > 0) cleaned.substring(0, dot) else cleaned
        val ext = if (dot > 0) cleaned.substring(dot) else ""
        val cappedBase = if (base.length > 120) base.substring(0, 120).trimEnd() else base
        val safeBase = cappedBase.ifEmpty { "download_${System.currentTimeMillis()}" }
        return "$safeBase$ext"
    }

    private fun uniqueFileInDir(dir: File, fileName: String): File {
        var candidate = File(dir, fileName)
        if (!candidate.exists()) return candidate
        val dot = fileName.lastIndexOf('.')
        val base = if (dot > 0) fileName.substring(0, dot) else fileName
        val ext = if (dot > 0) fileName.substring(dot) else ""
        var counter = 1
        while (candidate.exists() && counter < 1000) {
            candidate = File(dir, "$base ($counter)$ext")
            counter++
        }
        return candidate
    }

    private fun inferMimeType(fileName: String, explicitMime: String?): String {
        if (!explicitMime.isNullOrEmpty()) return explicitMime
        val lower = fileName.lowercase()
        return when {
            lower.endsWith(".mp4") || lower.endsWith(".m4v") -> "video/mp4"
            lower.endsWith(".mkv") -> "video/x-matroska"
            lower.endsWith(".webm") -> "video/webm"
            lower.endsWith(".avi") -> "video/x-msvideo"
            lower.endsWith(".mov") -> "video/quicktime"
            lower.endsWith(".ts") -> "video/mp2t"
            lower.endsWith(".zip") -> "application/zip"
            lower.endsWith(".vtt") -> "text/vtt"
            lower.endsWith(".srt") -> "application/x-subrip"
            else -> "application/octet-stream"
        }
    }

    private fun copyToPublicDownloads(sourcePath: String, rawFileName: String, explicitMime: String?): String? {
        val src = File(sourcePath)
        if (!src.exists() || src.length() == 0L) return null
        val srcLength = src.length()
        val safeName = sanitizeFileName(rawFileName)
        val mime = inferMimeType(safeName, explicitMime)

        // Tier 1: MediaStore.Downloads on Android 10+ (Scoped-Storage compliant, no permissions needed)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val resolver = appContext.contentResolver
            var insertedUri: android.net.Uri? = null
            try {
                val values = ContentValues().apply {
                    put(MediaStore.MediaColumns.DISPLAY_NAME, safeName)
                    put(MediaStore.MediaColumns.MIME_TYPE, mime)
                    put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS)
                    put(MediaStore.MediaColumns.IS_PENDING, 1)
                }
                insertedUri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                if (insertedUri != null) {
                    var written = 0L
                    resolver.openOutputStream(insertedUri)?.use { out ->
                        FileInputStream(src).use { inp ->
                            val buf = ByteArray(1024 * 1024)
                            var n: Int
                            while (inp.read(buf).also { n = it } != -1) {
                                out.write(buf, 0, n)
                                written += n
                            }
                        }
                        out.flush()
                    }
                    if (written == srcLength) {
                        val doneValues = ContentValues().apply {
                            put(MediaStore.MediaColumns.IS_PENDING, 0)
                        }
                        resolver.update(insertedUri, doneValues, null, null)

                        var resolvedDataPath: String? = null
                        resolver.query(
                            insertedUri,
                            arrayOf(MediaStore.MediaColumns.DATA, MediaStore.MediaColumns.DISPLAY_NAME),
                            null, null, null
                        )?.use { cursor ->
                            if (cursor.moveToFirst()) {
                                val dataIdx = cursor.getColumnIndex(MediaStore.MediaColumns.DATA)
                                if (dataIdx >= 0) resolvedDataPath = cursor.getString(dataIdx)
                                if (resolvedDataPath.isNullOrEmpty()) {
                                    val nameIdx = cursor.getColumnIndex(MediaStore.MediaColumns.DISPLAY_NAME)
                                    val actualName = if (nameIdx >= 0) cursor.getString(nameIdx) else safeName
                                    val pubDir = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
                                    resolvedDataPath = File(pubDir, actualName ?: safeName).absolutePath
                                }
                            }
                        }
                        val finalPath = resolvedDataPath
                            ?: File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS), safeName).absolutePath
                        val verifyFile = File(finalPath)
                        if (verifyFile.exists() && verifyFile.canRead() && verifyFile.length() == srcLength) {
                            try { src.delete() } catch (_: Exception) {}
                            copySidecarSubtitlesIfAny(sourcePath, finalPath)
                            return finalPath
                        } else {
                            // On Android 10 or strict OEM FUSE configs where raw File() cannot stat
                            // MediaStore Downloads entries, remove the unreadable duplicate and fall
                            // through to appExternalFilesDir so File(localPath).exists() always works.
                            Log.w("NativeMuxerPlugin", "MediaStore path not directly readable via File ($finalPath); falling back to readable storage")
                            try { resolver.delete(insertedUri, null, null) } catch (_: Exception) {}
                        }
                    } else {
                        resolver.delete(insertedUri, null, null)
                    }
                }
            } catch (e: Exception) {
                Log.w("NativeMuxerPlugin", "MediaStore save failed, falling back to File copy: ${e.message}")
                if (insertedUri != null) {
                    try { resolver.delete(insertedUri, null, null) } catch (_: Exception) {}
                }
            }
        }

        // Tier 2: Direct public Download directory copy (Android 9 and below, or fallback)
        try {
            val pubDir = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
            if (!pubDir.exists()) pubDir.mkdirs()
            val dest = uniqueFileInDir(pubDir, safeName)
            FileInputStream(src).use { inp ->
                FileOutputStream(dest).use { out ->
                    val buf = ByteArray(1024 * 1024)
                    var n: Int
                    while (inp.read(buf).also { n = it } != -1) out.write(buf, 0, n)
                    out.flush()
                }
            }
            if (dest.exists() && dest.length() == srcLength) {
                try { src.delete() } catch (_: Exception) {}
                try { MediaScannerConnection.scanFile(appContext, arrayOf(dest.absolutePath), arrayOf(mime), null) } catch (_: Exception) {}
                copySidecarSubtitlesIfAny(sourcePath, dest.absolutePath)
                return dest.absolutePath
            } else if (dest.exists()) {
                try { dest.delete() } catch (_: Exception) {}
            }
        } catch (e: Exception) {
            Log.w("NativeMuxerPlugin", "Direct public Download copy failed: ${e.message}")
        }

        // Tier 3: App-specific external Download directory
        try {
            val extDir = appContext.getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS)
            if (extDir != null) {
                if (!extDir.exists()) extDir.mkdirs()
                val dest = uniqueFileInDir(extDir, safeName)
                FileInputStream(src).use { inp ->
                    FileOutputStream(dest).use { out ->
                        val buf = ByteArray(1024 * 1024)
                        var n: Int
                        while (inp.read(buf).also { n = it } != -1) out.write(buf, 0, n)
                        out.flush()
                    }
                }
                if (dest.exists() && dest.length() == srcLength) {
                    try { src.delete() } catch (_: Exception) {}
                    copySidecarSubtitlesIfAny(sourcePath, dest.absolutePath)
                    return dest.absolutePath
                }
            }
        } catch (e: Exception) {
            Log.w("NativeMuxerPlugin", "App external Download copy failed: ${e.message}")
        }

        return sourcePath
    }

    private fun copySidecarSubtitlesIfAny(sourceVideoPath: String, destVideoPath: String) {
        val srcDot = sourceVideoPath.lastIndexOf('.')
        val dstDot = destVideoPath.lastIndexOf('.')
        if (srcDot <= 0 || dstDot <= 0) return
        val srcBase = sourceVideoPath.substring(0, srcDot)
        val dstBase = destVideoPath.substring(0, dstDot)
        for (ext in listOf(".vtt", ".srt")) {
            val subSrc = File("$srcBase$ext")
            if (subSrc.exists() && subSrc.length() > 0L) {
                try {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q &&
                        destVideoPath.contains("/Download/")) {
                        val destSubName = File("$dstBase$ext").name
                        val values = ContentValues().apply {
                            put(MediaStore.MediaColumns.DISPLAY_NAME, destSubName)
                            put(MediaStore.MediaColumns.MIME_TYPE, inferMimeType(destSubName, null))
                            put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS)
                        }
                        val uri = appContext.contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                        if (uri != null) {
                            appContext.contentResolver.openOutputStream(uri)?.use { out ->
                                FileInputStream(subSrc).use { inp -> inp.copyTo(out) }
                            }
                            subSrc.delete()
                            continue
                        }
                    }
                    subSrc.copyTo(File("$dstBase$ext"), overwrite = true)
                    subSrc.delete()
                } catch (_: Exception) {}
            }
        }
    }
}
