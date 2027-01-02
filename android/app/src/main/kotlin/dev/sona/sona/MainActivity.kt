package dev.sona.sona

import android.Manifest
import android.content.ContentUris
import android.content.ContentValues
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.provider.Settings
import android.util.Size
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.BufferedReader
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.InputStreamReader
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Executors
import java.util.zip.GZIPInputStream

class MainActivity : AudioServiceActivity() {
    private val executor = Executors.newCachedThreadPool()
    private val mainHandler = Handler(Looper.getMainLooper())
    private val pendingPermissionResults = mutableMapOf<Int, MethodChannel.Result>()

    companion object {
        private const val REQ_AUDIO_PERMISSION = 4101
        private const val REQ_NOTIFICATION_PERMISSION = 4102
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        val pending = pendingPermissionResults.remove(requestCode)
        if (pending != null) {
            val granted = grantResults.isNotEmpty() && grantResults.all { it == PackageManager.PERMISSION_GRANTED }
            pending.success(granted)
            return
        }
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }

    private fun handlePermissionRequest(permission: String, requestCode: Int, result: MethodChannel.Result) {
        if (ContextCompat.checkSelfPermission(this, permission) == PackageManager.PERMISSION_GRANTED) {
            result.success(true)
            return
        }
        pendingPermissionResults[requestCode] = result
        ActivityCompat.requestPermissions(this, arrayOf(permission), requestCode)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.sona.player/permissions")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "requestAudioPermission" -> {
                        val perm = if (Build.VERSION.SDK_INT >= 33) {
                            Manifest.permission.READ_MEDIA_AUDIO
                        } else {
                            Manifest.permission.READ_EXTERNAL_STORAGE
                        }
                        handlePermissionRequest(perm, REQ_AUDIO_PERMISSION, result)
                    }

                    "requestNotificationPermission" -> {
                        if (Build.VERSION.SDK_INT >= 33) {
                            handlePermissionRequest(
                                Manifest.permission.POST_NOTIFICATIONS,
                                REQ_NOTIFICATION_PERMISSION,
                                result,
                            )
                        } else {
                            result.success(true)
                        }
                    }

                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.sona.player/native_http")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "postJson" -> {
                        val urlStr = call.argument<String>("url") ?: ""
                        val bodyStr = call.argument<String>("body") ?: "{}"
                        val timeoutMs = call.argument<Int>("timeoutMs") ?: 3000
                        @Suppress("UNCHECKED_CAST")
                        val headers = call.argument<Map<String, String>>("headers") ?: emptyMap()

                        executor.execute {
                            try {
                                val conn = (URL(urlStr).openConnection() as HttpURLConnection).apply {
                                    requestMethod = "POST"
                                    connectTimeout = minOf(timeoutMs, 2500)
                                    readTimeout = timeoutMs
                                    doOutput = true
                                    headers.forEach { (k, v) -> setRequestProperty(k, v) }
                                }
                                conn.outputStream.use { os ->
                                    os.write(bodyStr.toByteArray(Charsets.UTF_8))
                                }
                                val rawStream = if (conn.responseCode in 200..299) {
                                    conn.inputStream
                                } else {
                                    conn.errorStream
                                }
                                val stream = if (rawStream != null && conn.contentEncoding.equals("gzip", ignoreCase = true)) {
                                    GZIPInputStream(rawStream)
                                } else {
                                    rawStream
                                }
                                val response = stream?.use {
                                    BufferedReader(InputStreamReader(it, Charsets.UTF_8)).readText()
                                } ?: ""
                                conn.disconnect()
                                mainHandler.post { result.success(response) }
                            } catch (e: Exception) {
                                mainHandler.post { result.error("HTTP_ERROR", e.message, null) }
                            }
                        }
                    }

                    "getText" -> {
                        val urlStr = call.argument<String>("url") ?: ""
                        val timeoutMs = call.argument<Int>("timeoutMs") ?: 3000
                        @Suppress("UNCHECKED_CAST")
                        val headers = call.argument<Map<String, String>>("headers") ?: emptyMap()

                        executor.execute {
                            try {
                                val conn = (URL(urlStr).openConnection() as HttpURLConnection).apply {
                                    requestMethod = "GET"
                                    instanceFollowRedirects = true
                                    connectTimeout = minOf(timeoutMs, 2500)
                                    readTimeout = timeoutMs
                                    headers.forEach { (k, v) -> setRequestProperty(k, v) }
                                }
                                val statusCode = conn.responseCode
                                val cookies = conn.headerFields.entries
                                    .filter { (key, _) -> key != null && key.equals("Set-Cookie", ignoreCase = true) }
                                    .flatMap { (_, values) -> values ?: emptyList() }
                                val rawStream = if (statusCode in 200..299) {
                                    conn.inputStream
                                } else {
                                    conn.errorStream
                                }
                                val stream = if (rawStream != null && conn.contentEncoding.equals("gzip", ignoreCase = true)) {
                                    GZIPInputStream(rawStream)
                                } else {
                                    rawStream
                                }
                                val response = stream?.use {
                                    BufferedReader(InputStreamReader(it, Charsets.UTF_8)).readText()
                                } ?: ""
                                conn.disconnect()
                                mainHandler.post {
                                    result.success(
                                        mapOf(
                                            "body" to response,
                                            "setCookies" to cookies,
                                            "statusCode" to statusCode,
                                        )
                                    )
                                }
                            } catch (e: Exception) {
                                mainHandler.post { result.error("HTTP_ERROR", e.message, null) }
                            }
                        }
                    }

                    "probeStream" -> {
                        val urlStr = call.argument<String>("url") ?: ""
                        val isHls = call.argument<Boolean>("isHls") ?: false
                        val timeoutMs = call.argument<Int>("timeoutMs") ?: 2000
                        @Suppress("UNCHECKED_CAST")
                        val headers = call.argument<Map<String, String>>("headers") ?: emptyMap()

                        executor.execute {
                            var conn: HttpURLConnection? = null
                            try {
                                conn = (URL(urlStr).openConnection() as HttpURLConnection).apply {
                                    requestMethod = "GET"
                                    instanceFollowRedirects = true
                                    connectTimeout = timeoutMs
                                    readTimeout = timeoutMs
                                    headers.forEach { (k, v) -> setRequestProperty(k, v) }
                                    if (!isHls) {
                                        setRequestProperty("Range", "bytes=0-1")
                                    }
                                }
                                val statusCode = conn.responseCode
                                val contentRange = conn.getHeaderField("Content-Range") ?: ""
                                val contentLength = conn.getHeaderField("Content-Length") ?: ""
                                val contentType = conn.getHeaderField("Content-Type") ?: ""
                                var bodyPreview = ""
                                if (isHls && statusCode in 200..299) {
                                    val rawStream = conn.inputStream
                                    val stream = if (rawStream != null && conn.contentEncoding.equals("gzip", ignoreCase = true)) {
                                        GZIPInputStream(rawStream)
                                    } else {
                                        rawStream
                                    }
                                    stream?.use {
                                        val buf = CharArray(65536)
                                        val reader = BufferedReader(InputStreamReader(it, Charsets.UTF_8))
                                        val sb = StringBuilder()
                                        var total = 0
                                        while (total < 65536) {
                                            val n = reader.read(buf, 0, minOf(buf.size, 65536 - total))
                                            if (n <= 0) break
                                            sb.append(buf, 0, n)
                                            total += n
                                        }
                                        bodyPreview = sb.toString()
                                    }
                                } else if (statusCode in 200..299) {
                                    conn.inputStream?.use { it.read(ByteArray(2)) }
                                }
                                mainHandler.post {
                                    result.success(
                                        mapOf(
                                            "statusCode" to statusCode,
                                            "contentRange" to contentRange,
                                            "contentLength" to contentLength,
                                            "contentType" to contentType,
                                            "bodyPreview" to bodyPreview,
                                        )
                                    )
                                }
                            } catch (e: Exception) {
                                mainHandler.post { result.error("HTTP_ERROR", e.message, null) }
                            } finally {
                                conn?.disconnect()
                            }
                        }
                    }

                    "fetchRange" -> {
                        val urlStr = call.argument<String>("url") ?: ""
                        val startByte = call.argument<Number>("startByte")?.toLong() ?: 0L
                        val endByte = call.argument<Number>("endByte")?.toLong() ?: (startByte + 524287L)
                        val timeoutMs = call.argument<Int>("timeoutMs") ?: 6000
                        @Suppress("UNCHECKED_CAST")
                        val headers = call.argument<Map<String, String>>("headers") ?: emptyMap()

                        executor.execute {
                            var conn: HttpURLConnection? = null
                            try {
                                var currentUrl = urlStr
                                var activeHeaders = headers
                                var statusCode = 0
                                for (hop in 0..4) {
                                    conn?.disconnect()
                                    val parsedCurrent = URL(currentUrl)
                                    val currentScheme = parsedCurrent.protocol.lowercase()
                                    if (currentScheme != "http" && currentScheme != "https") {
                                        throw SecurityException("Unsupported redirect scheme: $currentScheme")
                                    }
                                    conn = (parsedCurrent.openConnection() as HttpURLConnection).apply {
                                        requestMethod = "GET"
                                        instanceFollowRedirects = false
                                        connectTimeout = minOf(timeoutMs, 3000)
                                        readTimeout = timeoutMs
                                        activeHeaders.forEach { (k, v) -> setRequestProperty(k, v) }
                                        setRequestProperty("Range", "bytes=$startByte-$endByte")
                                    }
                                    statusCode = conn.responseCode
                                    if (statusCode in listOf(301, 302, 303, 307, 308)) {
                                        val loc = conn.getHeaderField("Location")
                                        if (!loc.isNullOrEmpty()) {
                                            val nextParsed = URL(parsedCurrent, loc)
                                            val nextScheme = nextParsed.protocol.lowercase()
                                            if (nextScheme != "http" && nextScheme != "https") {
                                                throw SecurityException("Unsupported redirect scheme: $nextScheme")
                                            }
                                            val sameOrigin =
                                                currentScheme == nextScheme &&
                                                    parsedCurrent.host.equals(nextParsed.host, ignoreCase = true) &&
                                                    (if (parsedCurrent.port >= 0) parsedCurrent.port else parsedCurrent.defaultPort) ==
                                                    (if (nextParsed.port >= 0) nextParsed.port else nextParsed.defaultPort)
                                            if (!sameOrigin) {
                                                activeHeaders = activeHeaders.filterKeys { key ->
                                                    !key.equals("Authorization", ignoreCase = true) &&
                                                        !key.equals("Cookie", ignoreCase = true)
                                                }
                                            }
                                            currentUrl = nextParsed.toString()
                                            continue
                                        }
                                    }
                                    break
                                }
                                val activeConn = conn!!
                                val contentRange = activeConn.getHeaderField("Content-Range") ?: ""
                                val contentLength = activeConn.getHeaderField("Content-Length") ?: ""
                                val contentType = activeConn.getHeaderField("Content-Type") ?: ""
                                val maxBytes = ((endByte - startByte) + 1L).coerceIn(1L, 4L * 1024L * 1024L) + 65536L
                                val out = ByteArrayOutputStream()
                                if (statusCode in 200..299) {
                                    val buf = ByteArray(16384)
                                    activeConn.inputStream?.use { input ->
                                        var total = 0L
                                        while (total < maxBytes) {
                                            val n = input.read(buf, 0, minOf(buf.size.toLong(), maxBytes - total).toInt())
                                            if (n <= 0) break
                                            out.write(buf, 0, n)
                                            total += n
                                        }
                                    }
                                }
                                val bytes = out.toByteArray()
                                mainHandler.post {
                                    result.success(
                                        mapOf(
                                            "statusCode" to statusCode,
                                            "bytes" to bytes,
                                            "contentRange" to contentRange,
                                            "contentLength" to contentLength,
                                            "contentType" to contentType,
                                        )
                                    )
                                }
                            } catch (e: Exception) {
                                mainHandler.post { result.error("HTTP_ERROR", e.message, null) }
                            } finally {
                                conn?.disconnect()
                            }
                        }
                    }

                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.sona.player/media_store")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "listAudioFolders" -> {
                        executor.execute {
                            try {
                                val folders = queryMediaStoreFolders()
                                mainHandler.post { result.success(folders) }
                            } catch (e: Exception) {
                                mainHandler.post { result.error("MEDIA_STORE_ERROR", e.message, null) }
                            }
                        }
                    }

                    "scanAudioFolder" -> {
                        val folderPath = call.argument<String>("folderPath") ?: ""
                        val coverCacheDir = call.argument<String>("coverCacheDir")
                        executor.execute {
                            try {
                                val tracks = scanMediaStoreFolder(folderPath, coverCacheDir)
                                mainHandler.post { result.success(tracks) }
                            } catch (e: Exception) {
                                mainHandler.post { result.error("MEDIA_STORE_ERROR", e.message, null) }
                            }
                        }
                    }

                    "saveOfflineTrack" -> {
                        val tempPath = call.argument<String>("tempPath") ?: ""
                        val filename = call.argument<String>("filename") ?: ""
                        val mimeType = call.argument<String>("mimeType") ?: "audio/mpeg"
                        val title = call.argument<String>("title") ?: ""
                        val artist = call.argument<String>("artist") ?: ""
                        val album = call.argument<String>("album") ?: ""
                        executor.execute {
                            try {
                                val saved = saveOfflineTrackToMediaStore(tempPath, filename, mimeType, title, artist, album)
                                mainHandler.post { result.success(saved) }
                            } catch (e: Exception) {
                                mainHandler.post { result.error("MEDIA_STORE_ERROR", e.message, null) }
                            }
                        }
                    }

                    "listOfflineTracks" -> {
                        executor.execute {
                            try {
                                val items = listOfflineTracksFromMediaStore()
                                mainHandler.post { result.success(items) }
                            } catch (e: Exception) {
                                mainHandler.post { result.error("MEDIA_STORE_ERROR", e.message, null) }
                            }
                        }
                    }

                    "deleteOfflineTrack" -> {
                        val filename = call.argument<String>("filename") ?: ""
                        val contentUri = call.argument<String>("contentUri")
                        executor.execute {
                            try {
                                val ok = deleteOfflineTrackFromMediaStore(filename, contentUri)
                                mainHandler.post { result.success(ok) }
                            } catch (e: Exception) {
                                mainHandler.post { result.error("MEDIA_STORE_ERROR", e.message, null) }
                            }
                        }
                    }

                    "readOfflineIndex" -> {
                        executor.execute {
                            try {
                                val json = readOfflineIndexFromMediaStore()
                                mainHandler.post { result.success(json) }
                            } catch (e: Exception) {
                                mainHandler.post { result.error("MEDIA_STORE_ERROR", e.message, null) }
                            }
                        }
                    }

                    "writeOfflineIndex" -> {
                        val json = call.argument<String>("json") ?: ""
                        executor.execute {
                            try {
                                val ok = writeOfflineIndexToMediaStore(json)
                                mainHandler.post { result.success(ok) }
                            } catch (e: Exception) {
                                mainHandler.post { result.error("MEDIA_STORE_ERROR", e.message, null) }
                            }
                        }
                    }

                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.sona.player/updater")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getPrimaryAbi" -> {
                        result.success(Build.SUPPORTED_ABIS.firstOrNull() ?: "")
                    }

                    "openUrl" -> {
                        val url = call.argument<String>("url") ?: ""
                        if (url.isBlank()) {
                            result.success(false)
                            return@setMethodCallHandler
                        }
                        try {
                            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(intent)
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("OPEN_URL_FAILED", e.message, null)
                        }
                    }

                    "installApk" -> {
                        val filePath = call.argument<String>("filePath") ?: ""
                        val apkFile = File(filePath)
                        if (!apkFile.exists() || apkFile.length() == 0L) {
                            result.error("APK_MISSING", "Файл APK не найден или пуст", null)
                            return@setMethodCallHandler
                        }
                        if (Build.VERSION.SDK_INT >= 26 && !packageManager.canRequestPackageInstalls()) {
                            try {
                                val settingsIntent = Intent(
                                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                    Uri.parse("package:$packageName"),
                                ).apply {
                                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                }
                                startActivity(settingsIntent)
                            } catch (_: Exception) {
                            }
                            result.error(
                                "INSTALL_PERMISSION_REQUIRED",
                                "Разрешите установку из неизвестных источников для Sona и нажмите «Установить» снова.",
                                null,
                            )
                            return@setMethodCallHandler
                        }
                        try {
                            val uri = FileProvider.getUriForFile(
                                this,
                                "$packageName.fileprovider",
                                apkFile,
                            )
                            val installIntent = Intent(Intent.ACTION_VIEW).apply {
                                setDataAndType(uri, "application/vnd.android.package-archive")
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(installIntent)
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("INSTALL_FAILED", e.message ?: "Ошибка запуска установщика APK", null)
                        }
                    }

                    else -> result.notImplemented()
                }
            }
    }

    private fun queryMediaStoreFolders(): List<Map<String, Any>> {
        val counts = linkedMapOf<String, Int>()
        val names = mutableMapOf<String, String>()
        val projection = if (Build.VERSION.SDK_INT >= 29) {
            arrayOf(
                MediaStore.Audio.Media.DATA,
                MediaStore.Audio.Media.BUCKET_DISPLAY_NAME,
            )
        } else {
            arrayOf(MediaStore.Audio.Media.DATA)
        }
        val selection = "${MediaStore.Audio.Media.IS_MUSIC} != 0 OR ${MediaStore.Audio.Media.DURATION} > 0"
        contentResolver.query(
            MediaStore.Audio.Media.EXTERNAL_CONTENT_URI,
            projection,
            selection,
            null,
            null,
        )?.use { cursor ->
            val dataIdx = cursor.getColumnIndex(MediaStore.Audio.Media.DATA)
            val bucketIdx = if (Build.VERSION.SDK_INT >= 29) {
                cursor.getColumnIndex(MediaStore.Audio.Media.BUCKET_DISPLAY_NAME)
            } else {
                -1
            }
            while (cursor.moveToNext()) {
                if (dataIdx < 0) continue
                val filePath = cursor.getString(dataIdx) ?: continue
                if (filePath.isBlank()) continue
                val parent = File(filePath).parent ?: continue
                counts[parent] = (counts[parent] ?: 0) + 1
                if (!names.containsKey(parent)) {
                    val bucket = if (bucketIdx >= 0) cursor.getString(bucketIdx) else null
                    names[parent] = if (!bucket.isNullOrBlank()) bucket else File(parent).name
                }
            }
        }
        return counts.entries
            .map { (path, count) ->
                mapOf<String, Any>(
                    "path" to path,
                    "name" to (names[path] ?: File(path).name),
                    "trackCount" to count,
                    "isExternal" to !path.startsWith("/storage/emulated/0"),
                )
            }
            .sortedWith(compareByDescending<Map<String, Any>> { (it["trackCount"] as Int) }
                .thenBy { (it["name"] as String).lowercase() })
    }

    private fun scanMediaStoreFolder(
        rawFolderPath: String,
        coverCacheDir: String?,
    ): List<Map<String, Any?>> {
        val cleanFolder = rawFolderPath.trimEnd('/')
        if (cleanFolder.isEmpty()) return emptyList()
        val cacheDir = coverCacheDir?.takeIf { it.isNotBlank() }?.let { path ->
            File(path).apply { if (!exists()) mkdirs() }
        }
        val projection = arrayOf(
            MediaStore.Audio.Media._ID,
            MediaStore.Audio.Media.TITLE,
            MediaStore.Audio.Media.ARTIST,
            MediaStore.Audio.Media.ALBUM,
            MediaStore.Audio.Media.DURATION,
            MediaStore.Audio.Media.SIZE,
            MediaStore.Audio.Media.MIME_TYPE,
            MediaStore.Audio.Media.DATA,
        )
        val selection = "${MediaStore.Audio.Media.DATA} LIKE ?"
        val selectionArgs = arrayOf("$cleanFolder/%")
        val tracks = mutableListOf<Map<String, Any?>>()

        contentResolver.query(
            MediaStore.Audio.Media.EXTERNAL_CONTENT_URI,
            projection,
            selection,
            selectionArgs,
            "${MediaStore.Audio.Media.TITLE} ASC",
        )?.use { cursor ->
            val idIdx = cursor.getColumnIndex(MediaStore.Audio.Media._ID)
            val titleIdx = cursor.getColumnIndex(MediaStore.Audio.Media.TITLE)
            val artistIdx = cursor.getColumnIndex(MediaStore.Audio.Media.ARTIST)
            val albumIdx = cursor.getColumnIndex(MediaStore.Audio.Media.ALBUM)
            val durIdx = cursor.getColumnIndex(MediaStore.Audio.Media.DURATION)
            val sizeIdx = cursor.getColumnIndex(MediaStore.Audio.Media.SIZE)
            val mimeIdx = cursor.getColumnIndex(MediaStore.Audio.Media.MIME_TYPE)
            val dataIdx = cursor.getColumnIndex(MediaStore.Audio.Media.DATA)

            while (cursor.moveToNext()) {
                if (dataIdx < 0) continue
                val filePath = cursor.getString(dataIdx) ?: continue
                if (filePath.isBlank()) continue
                val mediaId = if (idIdx >= 0) cursor.getLong(idIdx) else -1L
                val title = if (titleIdx >= 0) cursor.getString(titleIdx) ?: "" else ""
                val artist = if (artistIdx >= 0) cursor.getString(artistIdx) ?: "" else ""
                val album = if (albumIdx >= 0) cursor.getString(albumIdx) ?: "" else ""
                val durationMs = if (durIdx >= 0) cursor.getLong(durIdx) else 0L
                val sizeBytes = if (sizeIdx >= 0) cursor.getLong(sizeIdx) else 0L
                val mime = if (mimeIdx >= 0) cursor.getString(mimeIdx) ?: "" else ""
                val format = detectAudioFormat(filePath, mime)
                val artworkPath = if (cacheDir != null) {
                    extractArtworkToCache(mediaId, filePath, cacheDir)
                } else {
                    null
                }
                tracks.add(
                    mapOf(
                        "path" to filePath,
                        "title" to title,
                        "artist" to artist,
                        "album" to album,
                        "durationMs" to durationMs,
                        "sizeBytes" to sizeBytes,
                        "format" to format,
                        "artworkPath" to artworkPath,
                    )
                )
            }
        }
        return tracks
    }

    private fun detectAudioFormat(filePath: String, mimeType: String): String {
        val ext = File(filePath).extension.uppercase()
        if (ext.isNotEmpty()) return ext
        return when (mimeType.lowercase()) {
            "audio/flac" -> "FLAC"
            "audio/mpeg" -> "MP3"
            "audio/opus" -> "OPUS"
            "audio/ogg" -> "OGG"
            "audio/mp4", "audio/m4a", "audio/aac" -> "M4A"
            "audio/wav", "audio/x-wav" -> "WAV"
            else -> "AUDIO"
        }
    }

    private fun extractArtworkToCache(mediaId: Long, filePath: String, cacheDir: File): String? {
        val hash = filePath.hashCode().toUInt().toString(16).padStart(8, '0')
        val outFile = File(cacheDir, "ms_$hash.jpg")
        if (outFile.exists() && outFile.length() > 0) return outFile.absolutePath

        if (Build.VERSION.SDK_INT >= 29 && mediaId >= 0L) {
            try {
                val uri = ContentUris.withAppendedId(MediaStore.Audio.Media.EXTERNAL_CONTENT_URI, mediaId)
                val bmp = contentResolver.loadThumbnail(uri, Size(512, 512), null)
                FileOutputStream(outFile).use { os ->
                    bmp.compress(Bitmap.CompressFormat.JPEG, 88, os)
                }
                bmp.recycle()
                if (outFile.exists() && outFile.length() > 0) return outFile.absolutePath
            } catch (_: Exception) {
                // Fall back to MediaMetadataRetriever below
            }
        }

        val retriever = MediaMetadataRetriever()
        return try {
            retriever.setDataSource(filePath)
            val pic = retriever.embeddedPicture ?: return null
            if (pic.isEmpty()) return null
            FileOutputStream(outFile).use { os -> os.write(pic) }
            outFile.absolutePath
        } catch (_: Exception) {
            null
        } finally {
            try {
                retriever.release()
            } catch (_: Exception) {
            }
        }
    }

    private val offlineRelativePath: String
        get() = "${Environment.DIRECTORY_MUSIC}/Sona"

    private val offlineIndexName = "sona_offline_index.json"

    @Suppress("DEPRECATION")
    private fun legacyPublicSonaDir(): File {
        val dir = File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_MUSIC), "Sona")
        if (!dir.exists()) dir.mkdirs()
        return dir
    }

    private fun saveOfflineTrackToMediaStore(
        tempPath: String,
        filename: String,
        mimeType: String,
        title: String,
        artist: String,
        album: String,
    ): Map<String, String?>? {
        val src = File(tempPath)
        if (!src.exists() || src.length() == 0L || filename.isBlank()) return null

        if (Build.VERSION.SDK_INT >= 29) {
            // Remove previous duplicate with same display name in Music/Sona
            deleteOfflineTrackFromMediaStore(filename, null)
            val values = ContentValues().apply {
                put(MediaStore.Audio.Media.DISPLAY_NAME, filename)
                put(MediaStore.Audio.Media.MIME_TYPE, mimeType)
                put(MediaStore.Audio.Media.RELATIVE_PATH, offlineRelativePath)
                put(MediaStore.Audio.Media.IS_MUSIC, 1)
                put(MediaStore.Audio.Media.IS_PENDING, 1)
                if (title.isNotBlank()) put(MediaStore.Audio.Media.TITLE, title)
                if (artist.isNotBlank()) put(MediaStore.Audio.Media.ARTIST, artist)
                if (album.isNotBlank()) put(MediaStore.Audio.Media.ALBUM, album)
            }
            val uri = contentResolver.insert(MediaStore.Audio.Media.EXTERNAL_CONTENT_URI, values) ?: return null
            try {
                contentResolver.openOutputStream(uri)?.use { out ->
                    src.inputStream().use { input -> input.copyTo(out) }
                } ?: run {
                    contentResolver.delete(uri, null, null)
                    return null
                }
                val doneValues = ContentValues().apply { put(MediaStore.Audio.Media.IS_PENDING, 0) }
                contentResolver.update(uri, doneValues, null, null)

                var realPath: String? = null
                @Suppress("DEPRECATION")
                contentResolver.query(uri, arrayOf(MediaStore.Audio.Media.DATA), null, null, null)?.use { c ->
                    if (c.moveToFirst()) realPath = c.getString(0)
                }
                return mapOf("contentUri" to uri.toString(), "path" to realPath)
            } catch (e: Exception) {
                try {
                    contentResolver.delete(uri, null, null)
                } catch (_: Exception) {
                }
                throw e
            }
        }

        val dest = File(legacyPublicSonaDir(), filename)
        src.inputStream().use { input -> FileOutputStream(dest).use { out -> input.copyTo(out) } }
        return mapOf("contentUri" to Uri.fromFile(dest).toString(), "path" to dest.absolutePath)
    }

    private fun listOfflineTracksFromMediaStore(): List<Map<String, Any?>> {
        val out = mutableListOf<Map<String, Any?>>()
        if (Build.VERSION.SDK_INT >= 29) {
            val projection = arrayOf(
                MediaStore.Audio.Media._ID,
                MediaStore.Audio.Media.DISPLAY_NAME,
                MediaStore.Audio.Media.TITLE,
                MediaStore.Audio.Media.ARTIST,
                MediaStore.Audio.Media.ALBUM,
                MediaStore.Audio.Media.DURATION,
                MediaStore.Audio.Media.SIZE,
                @Suppress("DEPRECATION")
                MediaStore.Audio.Media.DATA,
            )
            val selection = "${MediaStore.Audio.Media.RELATIVE_PATH} LIKE ?"
            val selectionArgs = arrayOf("$offlineRelativePath%")
            contentResolver.query(
                MediaStore.Audio.Media.EXTERNAL_CONTENT_URI,
                projection,
                selection,
                selectionArgs,
                "${MediaStore.Audio.Media.DATE_ADDED} DESC",
            )?.use { c ->
                val idIdx = c.getColumnIndexOrThrow(MediaStore.Audio.Media._ID)
                val nameIdx = c.getColumnIndexOrThrow(MediaStore.Audio.Media.DISPLAY_NAME)
                val titleIdx = c.getColumnIndexOrThrow(MediaStore.Audio.Media.TITLE)
                val artistIdx = c.getColumnIndexOrThrow(MediaStore.Audio.Media.ARTIST)
                val albumIdx = c.getColumnIndexOrThrow(MediaStore.Audio.Media.ALBUM)
                val durIdx = c.getColumnIndexOrThrow(MediaStore.Audio.Media.DURATION)
                val sizeIdx = c.getColumnIndexOrThrow(MediaStore.Audio.Media.SIZE)
                @Suppress("DEPRECATION")
                val dataIdx = c.getColumnIndexOrThrow(MediaStore.Audio.Media.DATA)
                while (c.moveToNext()) {
                    val id = c.getLong(idIdx)
                    val uri = ContentUris.withAppendedId(MediaStore.Audio.Media.EXTERNAL_CONTENT_URI, id)
                    out.add(
                        mapOf(
                            "contentUri" to uri.toString(),
                            "filename" to (c.getString(nameIdx) ?: ""),
                            "title" to (c.getString(titleIdx) ?: ""),
                            "artist" to (c.getString(artistIdx) ?: ""),
                            "album" to (c.getString(albumIdx) ?: ""),
                            "durationMs" to c.getLong(durIdx),
                            "sizeBytes" to c.getLong(sizeIdx),
                            "path" to c.getString(dataIdx),
                        ),
                    )
                }
            }
            return out
        }

        val dir = legacyPublicSonaDir()
        dir.listFiles()?.forEach { f ->
            if (f.isFile && f.name != offlineIndexName && !f.name.endsWith(".part")) {
                out.add(
                    mapOf(
                        "contentUri" to Uri.fromFile(f).toString(),
                        "filename" to f.name,
                        "title" to f.nameWithoutExtension,
                        "artist" to "",
                        "album" to "",
                        "durationMs" to 0L,
                        "sizeBytes" to f.length(),
                        "path" to f.absolutePath,
                    ),
                )
            }
        }
        return out
    }

    private fun deleteOfflineTrackFromMediaStore(filename: String, contentUri: String?): Boolean {
        if (Build.VERSION.SDK_INT >= 29) {
            if (!contentUri.isNullOrBlank() && contentUri.startsWith("content://")) {
                try {
                    val deleted = contentResolver.delete(Uri.parse(contentUri), null, null)
                    if (deleted > 0) return true
                } catch (_: Exception) {
                }
            }
            if (filename.isNotBlank()) {
                val selection = "${MediaStore.Audio.Media.RELATIVE_PATH} LIKE ? AND ${MediaStore.Audio.Media.DISPLAY_NAME} = ?"
                val args = arrayOf("$offlineRelativePath%", filename)
                return contentResolver.delete(MediaStore.Audio.Media.EXTERNAL_CONTENT_URI, selection, args) > 0
            }
            return false
        }
        if (filename.isBlank()) return false
        val f = File(legacyPublicSonaDir(), filename)
        return if (f.exists()) f.delete() else false
    }

    private fun readOfflineIndexFromMediaStore(): String? {
        if (Build.VERSION.SDK_INT >= 29) {
            val collection = MediaStore.Downloads.EXTERNAL_CONTENT_URI
            val selection = "${MediaStore.MediaColumns.RELATIVE_PATH} LIKE ? AND ${MediaStore.MediaColumns.DISPLAY_NAME} = ?"
            val args = arrayOf("${Environment.DIRECTORY_DOWNLOADS}/Sona%", offlineIndexName)
            contentResolver.query(collection, arrayOf(MediaStore.MediaColumns._ID), selection, args, null)?.use { c ->
                if (c.moveToFirst()) {
                    val id = c.getLong(0)
                    val uri = ContentUris.withAppendedId(collection, id)
                    return contentResolver.openInputStream(uri)?.bufferedReader()?.use { it.readText() }
                }
            }
            return null
        }
        val f = File(legacyPublicSonaDir(), offlineIndexName)
        return if (f.exists()) f.readText() else null
    }

    private fun writeOfflineIndexToMediaStore(json: String): Boolean {
        if (Build.VERSION.SDK_INT >= 29) {
            val collection = MediaStore.Downloads.EXTERNAL_CONTENT_URI
            val selection = "${MediaStore.MediaColumns.RELATIVE_PATH} LIKE ? AND ${MediaStore.MediaColumns.DISPLAY_NAME} = ?"
            val args = arrayOf("${Environment.DIRECTORY_DOWNLOADS}/Sona%", offlineIndexName)
            var existingUri: Uri? = null
            contentResolver.query(collection, arrayOf(MediaStore.MediaColumns._ID), selection, args, null)?.use { c ->
                if (c.moveToFirst()) {
                    existingUri = ContentUris.withAppendedId(collection, c.getLong(0))
                }
            }
            val uri = existingUri ?: contentResolver.insert(
                collection,
                ContentValues().apply {
                    put(MediaStore.MediaColumns.DISPLAY_NAME, offlineIndexName)
                    put(MediaStore.MediaColumns.MIME_TYPE, "application/json")
                    put(MediaStore.MediaColumns.RELATIVE_PATH, "${Environment.DIRECTORY_DOWNLOADS}/Sona")
                },
            ) ?: return false
            contentResolver.openOutputStream(uri, "wt")?.use { out ->
                out.write(json.toByteArray(Charsets.UTF_8))
            } ?: return false
            return true
        }
        val f = File(legacyPublicSonaDir(), offlineIndexName)
        f.writeText(json, Charsets.UTF_8)
        return true
    }
}
