package com.mexo.browser

import android.app.Activity
import android.content.Intent
import android.graphics.BitmapFactory
import android.graphics.Color
import android.net.Uri
import android.os.Bundle
import android.text.InputType
import android.util.Base64
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.inputmethod.EditorInfo
import android.widget.Button
import android.widget.EditText
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import org.json.JSONObject
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import kotlin.concurrent.thread
import kotlin.math.abs

/**
 * Mexo Browser for Android.
 *
 * The page is rendered by the bundled Mexo Browser engine (the Rust
 * Obscura-based binary cross-compiled for arm64, shipped in jniLibs as
 * libmexo-browser.so). This activity starts that engine on localhost,
 * connects over CDP, shows its screencast frames, and forwards taps,
 * scrolls and typing back to the engine. No Android WebView is used.
 *
 * Created by Mexo — https://t.me/mexopro
 */
class MainActivity : Activity() {

    private val port = 19222
    private var engineProcess: Process? = null
    private var cdp: CdpClient? = null
    private var sessionId: String? = null

    private lateinit var addressBar: EditText
    private lateinit var status: TextView
    private lateinit var pageView: ImageView

    // CSS viewport sent to the engine; frames come back at this size.
    private var viewportWidth = 412
    private var viewportHeight = 800

    private var downX = 0f
    private var downY = 0f
    private var lastY = 0f
    private var moved = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        buildUi()
        val startUrl = intent?.dataString ?: "https://example.com"
        addressBar.setText(startUrl)
        startEngine(startUrl)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        intent.dataString?.let { navigate(it) }
    }

    override fun onDestroy() {
        try { cdp?.close() } catch (_: Exception) {}
        try { engineProcess?.destroy() } catch (_: Exception) {}
        super.onDestroy()
    }

    // ------------------------------------------------------------------ UI

    private fun buildUi() {
        val density = resources.displayMetrics.density
        fun dp(v: Int) = (v * density).toInt()

        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(Color.parseColor("#0B1020"))
        }

        val bar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(6), dp(6), dp(6), dp(6))
        }
        fun navButton(label: String, action: () -> Unit) = Button(this).apply {
            text = label
            textSize = 16f
            setTextColor(Color.WHITE)
            setBackgroundColor(Color.TRANSPARENT)
            layoutParams = LinearLayout.LayoutParams(dp(44), dp(44))
            setOnClickListener { action() }
        }
        bar.addView(navButton("‹") { historyStep(-1) })
        bar.addView(navButton("›") { historyStep(1) })
        bar.addView(navButton("↻") { reload() })

        addressBar = EditText(this).apply {
            hint = "Search or type a URL"
            setHintTextColor(Color.parseColor("#8A93A6"))
            setTextColor(Color.WHITE)
            textSize = 15f
            isSingleLine = true
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI
            imeOptions = EditorInfo.IME_ACTION_GO
            setBackgroundColor(Color.parseColor("#1B2340"))
            setPadding(dp(12), dp(8), dp(12), dp(8))
            layoutParams = LinearLayout.LayoutParams(0, dp(44), 1f)
            setOnEditorActionListener { _, actionId, _ ->
                if (actionId == EditorInfo.IME_ACTION_GO) {
                    navigate(text.toString())
                    true
                } else false
            }
        }
        bar.addView(addressBar)
        bar.addView(navButton("⌨") { typeIntoPage() })
        root.addView(bar)

        status = TextView(this).apply {
            text = "Starting Mexo Browser engine…"
            setTextColor(Color.parseColor("#8A93A6"))
            textSize = 12f
            setPadding(dp(12), 0, dp(12), dp(4))
        }
        root.addView(status)

        pageView = ImageView(this).apply {
            scaleType = ImageView.ScaleType.FIT_XY
            setBackgroundColor(Color.WHITE)
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f
            )
            setOnTouchListener { v, event -> onPageTouch(v, event) }
        }
        root.addView(pageView)

        setContentView(root)

        pageView.post {
            val w = pageView.width
            val h = pageView.height
            if (w > 0 && h > 0) {
                // Render at CSS pixels: phone width / density, capped for speed.
                viewportWidth = (w / density).toInt().coerceIn(320, 540)
                viewportHeight = (viewportWidth.toFloat() * h / w).toInt().coerceIn(480, 1200)
            }
        }
    }

    private fun setStatus(text: String) {
        runOnUiThread { status.text = text }
    }

    // -------------------------------------------------------------- engine

    private fun startEngine(startUrl: String) {
        thread(name = "engine-start", isDaemon = true) {
            try {
                val nativeDir = applicationInfo.nativeLibraryDir
                val engine = File(nativeDir, "libmexo-browser.so")
                if (!engine.exists()) {
                    setStatus("Engine binary missing in this build (libmexo-browser.so). " +
                        "Build it with scripts/build-android.sh — see README.")
                    return@thread
                }
                val storage = File(filesDir, "storage").apply { mkdirs() }
                val builder = ProcessBuilder(
                    engine.absolutePath, "serve",
                    "--port", port.toString(),
                    "--host", "127.0.0.1",
                    "--storage-dir", storage.absolutePath
                )
                builder.environment()["HOME"] = filesDir.absolutePath
                builder.environment()["TMPDIR"] = cacheDir.absolutePath
                builder.redirectErrorStream(true)
                engineProcess = builder.start()
                thread(name = "engine-log", isDaemon = true) {
                    try {
                        engineProcess?.inputStream?.bufferedReader()?.forEachLine { line ->
                            if (line.isNotBlank()) setStatus(line.take(120))
                        }
                    } catch (_: Exception) {}
                }

                val wsUrl = waitForEngine()
                val client = CdpClient(wsUrl)
                client.listener = object : CdpClient.Listener {
                    override fun onEvent(method: String, params: JSONObject, sid: String?) {
                        when (method) {
                            "Page.screencastFrame" -> onFrame(params)
                            "Page.frameNavigated" -> {
                                val url = params.optJSONObject("frame")?.optString("url")
                                if (!url.isNullOrBlank() && url != "about:blank") {
                                    runOnUiThread {
                                        if (!addressBar.hasFocus()) addressBar.setText(url)
                                        status.text = url
                                    }
                                }
                            }
                            "Page.loadEventFired" -> setStatus("Loaded")
                        }
                    }
                    override fun onClosed(reason: String) {
                        setStatus("Engine connection closed: $reason")
                    }
                }
                client.connect()
                cdp = client

                val target = client.call("Target.createTarget",
                    JSONObject().put("url", "about:blank"))
                val targetId = target.optString("targetId")
                val attached = client.call("Target.attachToTarget",
                    JSONObject().put("targetId", targetId).put("flatten", true))
                sessionId = attached.optString("sessionId")

                client.call("Page.enable", JSONObject(), sessionId)
                client.call("Emulation.setDeviceMetricsOverride", JSONObject()
                    .put("width", viewportWidth)
                    .put("height", viewportHeight)
                    .put("deviceScaleFactor", 1)
                    .put("mobile", true), sessionId)
                client.call("Page.startScreencast", JSONObject()
                    .put("format", "jpeg")
                    .put("quality", 72)
                    .put("maxWidth", viewportWidth)
                    .put("maxHeight", viewportHeight)
                    .put("everyNthFrame", 1), sessionId)

                setStatus("Mexo Browser engine ready")
                navigate(startUrl)
            } catch (e: Exception) {
                setStatus("Engine failed to start: ${e.message}")
            }
        }
    }

    private fun waitForEngine(): String {
        val deadline = System.currentTimeMillis() + 60_000
        var lastError: Exception? = null
        while (System.currentTimeMillis() < deadline) {
            try {
                val conn = URL("http://127.0.0.1:$port/json/list")
                    .openConnection() as HttpURLConnection
                conn.connectTimeout = 1500
                conn.readTimeout = 1500
                val body = conn.inputStream.bufferedReader().readText()
                conn.disconnect()
                val list = org.json.JSONArray(body)
                if (list.length() > 0) {
                    val ws = list.getJSONObject(0).optString("webSocketDebuggerUrl")
                    if (ws.isNotBlank()) return ws
                }
            } catch (e: Exception) {
                lastError = e
            }
            Thread.sleep(400)
        }
        throw IllegalStateException("engine did not answer on port $port (${lastError?.message})")
    }

    private fun onFrame(params: JSONObject) {
        val data = params.optString("data")
        val ackId = params.optInt("sessionId", -1)
        if (ackId >= 0) {
            cdp?.callAsync("Page.screencastFrameAck",
                JSONObject().put("sessionId", ackId), sessionId)
        }
        if (data.isBlank()) return
        try {
            val bytes = Base64.decode(data, Base64.DEFAULT)
            val bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.size) ?: return
            runOnUiThread { pageView.setImageBitmap(bitmap) }
        } catch (_: Exception) {}
    }

    // ------------------------------------------------------------ browsing

    private fun normalizeUrl(input: String): String {
        val trimmed = input.trim()
        if (trimmed.isBlank()) return "about:blank"
        return when {
            trimmed.startsWith("http://") || trimmed.startsWith("https://") ||
                trimmed.startsWith("about:") || trimmed.startsWith("data:") -> trimmed
            trimmed.contains(".") && !trimmed.contains(" ") -> "https://$trimmed"
            else -> "https://duckduckgo.com/?q=" + Uri.encode(trimmed)
        }
    }

    private fun navigate(input: String) {
        val url = normalizeUrl(input)
        runOnUiThread { addressBar.setText(url); status.text = "Loading $url" }
        thread(isDaemon = true) {
            try {
                cdp?.call("Page.navigate", JSONObject().put("url", url), sessionId, 60_000)
            } catch (e: Exception) {
                setStatus("Navigation failed: ${e.message}")
            }
        }
    }

    private fun reload() {
        thread(isDaemon = true) {
            try { cdp?.call("Page.reload", JSONObject(), sessionId) }
            catch (e: Exception) { setStatus("Reload failed: ${e.message}") }
        }
    }

    private fun historyStep(delta: Int) {
        thread(isDaemon = true) {
            try {
                val client = cdp ?: return@thread
                val history = client.call("Page.getNavigationHistory", JSONObject(), sessionId)
                val current = history.optInt("currentIndex", 0)
                val entries = history.optJSONArray("entries") ?: return@thread
                val next = current + delta
                if (next in 0 until entries.length()) {
                    val entryId = entries.getJSONObject(next).optInt("id")
                    client.call("Page.navigateToHistoryEntry",
                        JSONObject().put("entryId", entryId), sessionId)
                }
            } catch (e: Exception) {
                setStatus("History failed: ${e.message}")
            }
        }
    }

    /** Type the address-bar text into the focused field on the page. */
    private fun typeIntoPage() {
        val text = addressBar.text.toString()
        if (text.isBlank()) {
            setStatus("Tap a text field on the page, type above, then tap ⌨")
            return
        }
        thread(isDaemon = true) {
            try {
                cdp?.call("Input.insertText", JSONObject().put("text", text), sessionId)
                setStatus("Typed into page")
            } catch (e: Exception) {
                setStatus("Typing failed: ${e.message}")
            }
        }
    }

    private fun onPageTouch(view: View, event: MotionEvent): Boolean {
        val scaleX = viewportWidth.toFloat() / view.width.coerceAtLeast(1)
        val scaleY = viewportHeight.toFloat() / view.height.coerceAtLeast(1)
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                downX = event.x; downY = event.y; lastY = event.y; moved = false
            }
            MotionEvent.ACTION_MOVE -> {
                if (abs(event.y - downY) > 12 || abs(event.x - downX) > 12) moved = true
                if (moved) {
                    val deltaY = (lastY - event.y) * scaleY
                    if (abs(deltaY) > 1) {
                        cdp?.callAsync("Input.dispatchMouseEvent", JSONObject()
                            .put("type", "mouseWheel")
                            .put("x", event.x * scaleX)
                            .put("y", event.y * scaleY)
                            .put("deltaX", 0)
                            .put("deltaY", deltaY.toDouble()), sessionId)
                    }
                    lastY = event.y
                }
            }
            MotionEvent.ACTION_UP -> {
                if (!moved) {
                    val x = event.x * scaleX
                    val y = event.y * scaleY
                    thread(isDaemon = true) {
                        try {
                            cdp?.call("Input.dispatchMouseEvent", JSONObject()
                                .put("type", "mousePressed").put("x", x).put("y", y)
                                .put("button", "left").put("clickCount", 1), sessionId)
                            cdp?.call("Input.dispatchMouseEvent", JSONObject()
                                .put("type", "mouseReleased").put("x", x).put("y", y)
                                .put("button", "left").put("clickCount", 1), sessionId)
                        } catch (e: Exception) {
                            setStatus("Tap failed: ${e.message}")
                        }
                    }
                }
            }
        }
        return true
    }

    @Deprecated("Deprecated in Java")
    override fun onBackPressed() {
        historyStep(-1)
    }
}
