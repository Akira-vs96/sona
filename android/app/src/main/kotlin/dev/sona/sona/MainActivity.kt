package dev.sona.sona

import android.os.Handler
import android.os.Looper
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.BufferedReader
import java.io.InputStreamReader
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Executors

class MainActivity : AudioServiceActivity() {
    private val executor = Executors.newCachedThreadPool()
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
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
                                    connectTimeout = 8000
                                    readTimeout = 8000
                                    doOutput = true
                                    headers.forEach { (k, v) -> setRequestProperty(k, v) }
                                }
                                conn.outputStream.use { os ->
                                    os.write(bodyStr.toByteArray(Charsets.UTF_8))
                                }
                                val stream = if (conn.responseCode in 200..299) {
                                    conn.inputStream
                                } else {
                                    conn.errorStream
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
                                    connectTimeout = 8000
                                    readTimeout = 8000
                                    headers.forEach { (k, v) -> setRequestProperty(k, v) }
                                }
                                val statusCode = conn.responseCode
                                val cookies = conn.headerFields.entries
                                    .filter { (key, _) -> key != null && key.equals("Set-Cookie", ignoreCase = true) }
                                    .flatMap { (_, values) -> values ?: emptyList() }
                                val stream = if (statusCode in 200..299) {
                                    conn.inputStream
                                } else {
                                    conn.errorStream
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
