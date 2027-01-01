package com.weibreeze.argossh.core

import java.io.IOException
import java.net.InetSocketAddress
import java.net.Socket
import java.net.SocketTimeoutException

/**
 * TCP connect latency for the server card. Measured with a real socket
 * connect to host:port during the status probe — never derived from
 * the probe command's elapsed time (it sleeps 1s for CPU sampling).
 */
sealed interface LatencyResult {
    data class Measured(val millis: Long) : LatencyResult
    data object Timeout : LatencyResult
    data object Failed : LatencyResult

    /** Fixed-width card text; every state keeps the same slot height. */
    val cardText: String
        get() = when (this) {
            is Measured -> "延迟 $millis ms"
            Timeout -> "延迟 超时"
            Failed -> "延迟 —"
        }
}

object TcpLatency {
    const val CONNECT_TIMEOUT_MILLIS = 5_000

    /**
     * Times one TCP connect. [connect] is injectable for tests; the
     * default opens a real socket and closes it immediately on success.
     * DNS resolution is part of the measured time, matching what the
     * SSH connect that follows will pay.
     */
    fun measure(
        host: String,
        port: Int,
        timeoutMillis: Int = CONNECT_TIMEOUT_MILLIS,
        connect: (host: String, port: Int, timeoutMillis: Int) -> Unit =
            ::socketConnect,
        nanoTime: () -> Long = System::nanoTime
    ): LatencyResult {
        val start = nanoTime()
        return try {
            connect(host, port, timeoutMillis)
            val elapsed = (nanoTime() - start) / 1_000_000
            LatencyResult.Measured(elapsed.coerceAtLeast(0))
        } catch (_: SocketTimeoutException) {
            LatencyResult.Timeout
        } catch (_: IOException) {
            LatencyResult.Failed
        } catch (_: IllegalArgumentException) {
            // Bad port / unresolvable literal: treat as unreachable.
            LatencyResult.Failed
        }
    }

    private fun socketConnect(host: String, port: Int, timeoutMillis: Int) {
        Socket().use { socket ->
            socket.connect(InetSocketAddress(host, port), timeoutMillis)
        }
    }
}
