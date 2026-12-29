package dev.sona.sona

import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.BufferedReader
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
                        @Suppress("UNCHECKED_CAST")
                        val headers = call.argument<Map<String, String>>("headers") ?: emptyMap()

                        executor.execute {
                            try {
                                val conn = (URL(urlStr).openConnection() as HttpURLConnection).apply {
                                    requestMethod = "POST"
                                    connectTimeout = 12000
                                    readTimeout = 12000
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
                        @Suppress("UNCHECKED_CAST")
                        val headers = call.argument<Map<String, String>>("headers") ?: emptyMap()

                        executor.execute {
                            try {
                                val conn = (URL(urlStr).openConnection() as HttpURLConnection).apply {
                                    requestMethod = "GET"
                                    instanceFollowRedirects = true
                                    connectTimeout = 12000
                                    readTimeout = 12000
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

                    else -> result.notImplemented()
                }
            }
    }
}
