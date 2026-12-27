package com.mexo.browser

import android.util.Base64
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.OutputStream
import java.net.Socket
import java.net.URI
import java.security.MessageDigest
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import kotlin.concurrent.thread

/**
 * Minimal Chrome DevTools Protocol client over a raw WebSocket.
 * Written for Mexo Browser: no external dependencies, just java.net + org.json.
 * The engine it talks to is the bundled Mexo Browser (Obscura) native binary
 * serving CDP on 127.0.0.1.
 */
class CdpClient(private val wsUrl: String) {

    interface Listener {
        fun onEvent(method: String, params: JSONObject, sessionId: String?)
        fun onClosed(reason: String)
    }

    var listener: Listener? = null

    private lateinit var socket: Socket
    private lateinit var out: OutputStream
    private val nextId = AtomicInteger(1)
    private val pending = ConcurrentHashMap<Int, LinkedBlockingQueue<JSONObject>>()
    @Volatile private var open = false
    private val writeLock = Any()

    fun connect() {
        val uri = URI(wsUrl)
        val host = uri.host ?: "127.0.0.1"
        val port = if (uri.port > 0) uri.port else 80
        val path = (uri.rawPath ?: "/") + if (uri.rawQuery != null) "?" + uri.rawQuery else ""
        socket = Socket(host, port)
        socket.tcpNoDelay = true
        val input = BufferedInputStream(socket.getInputStream())
        out = socket.getOutputStream()

        val key = Base64.encodeToString(ByteArray(16) { (it * 37 + 11).toByte() }, Base64.NO_WRAP)
        val handshake = buildString {
            append("GET $path HTTP/1.1\r\n")
            append("Host: $host:$port\r\n")
            append("Upgrade: websocket\r\n")
            append("Connection: Upgrade\r\n")
            append("Sec-WebSocket-Key: $key\r\n")
            append("Sec-WebSocket-Version: 13\r\n")
            append("\r\n")
        }
        out.write(handshake.toByteArray(Charsets.US_ASCII))
        out.flush()

        // Read response headers byte by byte until CRLFCRLF.
        val header = ByteArrayOutputStream()
        var matched = 0
        val terminator = byteArrayOf(13, 10, 13, 10)
        while (matched < 4) {
            val b = input.read()
            if (b < 0) throw IllegalStateException("Engine closed the connection during handshake")
            header.write(b)
            matched = if (b.toByte() == terminator[matched]) matched + 1 else if (b == 13) 1 else 0
        }
        val statusLine = header.toString(Charsets.US_ASCII.name()).lineSequence().firstOrNull() ?: ""
        if (!statusLine.contains("101")) {
            throw IllegalStateException("WebSocket handshake failed: $statusLine")
        }
        // (Sec-WebSocket-Accept verification skipped: loopback-only engine.)
        open = true
        thread(name = "cdp-reader", isDaemon = true) { readLoop(input) }
    }

    fun isOpen(): Boolean = open

    fun close() {
        open = false
        try { socket.close() } catch (_: Exception) {}
    }

    /** Blocking CDP call. Call from a background thread. */
    fun call(method: String, params: JSONObject = JSONObject(), sessionId: String? = null,
             timeoutMs: Long = 30_000): JSONObject {
        val id = nextId.getAndIncrement()
        val queue = LinkedBlockingQueue<JSONObject>()
        pending[id] = queue
        val msg = JSONObject()
            .put("id", id)
            .put("method", method)
            .put("params", params)
        if (sessionId != null) msg.put("sessionId", sessionId)
        sendText(msg.toString())
        val response = queue.poll(timeoutMs, TimeUnit.MILLISECONDS)
            ?: throw IllegalStateException("Timed out waiting for $method")
        pending.remove(id)
        response.optJSONObject("error")?.let {
            throw IllegalStateException("$method failed: ${it.optString("message")}")
        }
        return response.optJSONObject("result") ?: JSONObject()
    }

    /** Fire-and-forget CDP call (input events, screencast acks). */
    fun callAsync(method: String, params: JSONObject = JSONObject(), sessionId: String? = null) {
        if (!open) return
        val msg = JSONObject()
            .put("id", nextId.getAndIncrement())
            .put("method", method)
            .put("params", params)
        if (sessionId != null) msg.put("sessionId", sessionId)
        try { sendText(msg.toString()) } catch (_: Exception) {}
    }

    private fun sendText(text: String) {
        val payload = text.toByteArray(Charsets.UTF_8)
        synchronized(writeLock) {
            val mask = byteArrayOf(0x3A, 0x7F, 0x11, 0x5C)
            val header = ByteArrayOutputStream()
            header.write(0x81) // FIN + text
            when {
                payload.size < 126 -> header.write(0x80 or payload.size)
                payload.size < 65536 -> {
                    header.write(0x80 or 126)
                    header.write(payload.size shr 8)
                    header.write(payload.size and 0xFF)
                }
                else -> {
                    header.write(0x80 or 127)
                    for (shift in 56 downTo 0 step 8) {
                        header.write(((payload.size.toLong() shr shift) and 0xFF).toInt())
                    }
                }
            }
            header.write(mask)
            out.write(header.toByteArray())
            val masked = ByteArray(payload.size) { i -> (payload[i].toInt() xor mask[i % 4].toInt()).toByte() }
            out.write(masked)
            out.flush()
        }
    }

    private fun sendPong(payload: ByteArray) {
        synchronized(writeLock) {
            val mask = byteArrayOf(0x21, 0x43, 0x65, 0x07)
            out.write(0x8A)
            out.write(0x80 or payload.size)
            out.write(mask)
            out.write(ByteArray(payload.size) { i -> (payload[i].toInt() xor mask[i % 4].toInt()).toByte() })
            out.flush()
        }
    }

    private fun readLoop(input: BufferedInputStream) {
        var reason = "closed"
        try {
            val fragments = ByteArrayOutputStream()
            while (open) {
                val b0 = input.read()
                if (b0 < 0) break
                val b1 = input.read()
                if (b1 < 0) break
                val fin = (b0 and 0x80) != 0
                val opcode = b0 and 0x0F
                val masked = (b1 and 0x80) != 0
                var length = (b1 and 0x7F).toLong()
                if (length == 126L) {
                    length = ((input.read() shl 8) or input.read()).toLong()
                } else if (length == 127L) {
                    length = 0
                    repeat(8) { length = (length shl 8) or input.read().toLong() }
                }
                val mask = if (masked) ByteArray(4) { input.read().toByte() } else null
                val payload = ByteArray(length.toInt())
                var read = 0
                while (read < payload.size) {
                    val n = input.read(payload, read, payload.size - read)
                    if (n < 0) throw IllegalStateException("stream ended mid-frame")
                    read += n
                }
                if (mask != null) {
                    for (i in payload.indices) {
                        payload[i] = (payload[i].toInt() xor mask[i % 4].toInt()).toByte()
                    }
                }
                when (opcode) {
                    0x8 -> { reason = "engine closed"; break }
                    0x9 -> sendPong(payload)
                    0xA -> { /* pong */ }
                    0x1, 0x2, 0x0 -> {
                        fragments.write(payload)
                        if (fin) {
                            val text = fragments.toString(Charsets.UTF_8.name())
                            fragments.reset()
                            dispatch(text)
                        }
                    }
                }
            }
        } catch (e: Exception) {
            reason = e.message ?: "read error"
        }
        open = false
        listener?.onClosed(reason)
    }

    private fun dispatch(text: String) {
        val msg = try { JSONObject(text) } catch (_: Exception) { return }
        if (msg.has("id")) {
            pending[msg.optInt("id")]?.offer(msg)
        } else {
            val method = msg.optString("method")
            val params = msg.optJSONObject("params") ?: JSONObject()
            val sessionId = if (msg.has("sessionId")) msg.optString("sessionId") else null
            listener?.onEvent(method, params, sessionId)
        }
    }

    companion object {
        /** SHA-1 helper kept for handshake debugging; not required on loopback. */
        fun acceptKey(key: String): String {
            val digest = MessageDigest.getInstance("SHA-1")
                .digest((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").toByteArray(Charsets.US_ASCII))
            return Base64.encodeToString(digest, Base64.NO_WRAP)
        }
    }
}
