package com.weibreeze.argossh

import com.weibreeze.argossh.core.LatencyResult
import com.weibreeze.argossh.core.TcpLatency
import org.junit.Assert.assertEquals
import org.junit.Test
import java.net.ConnectException
import java.net.SocketTimeoutException
import java.net.UnknownHostException

class LatencyTest {

    @Test
    fun measuredConnectReportsElapsedMillis() {
        var clock = 1_000_000_000L
        val result = TcpLatency.measure(
            host = "example.com",
            port = 22,
            connect = { _, _, _ -> clock += 42_500_000L },
            nanoTime = { clock }
        )
        assertEquals(LatencyResult.Measured(42), result)
        assertEquals("延迟 42 ms", result.cardText)
    }

    @Test
    fun timeoutClassifiedSeparately() {
        val result = TcpLatency.measure(
            host = "example.com",
            port = 22,
            connect = { _, _, _ -> throw SocketTimeoutException("timed out") }
        )
        assertEquals(LatencyResult.Timeout, result)
        assertEquals("延迟 超时", result.cardText)
    }

    @Test
    fun refusedAndUnknownHostAreFailed() {
        val refused = TcpLatency.measure(
            host = "example.com",
            port = 22,
            connect = { _, _, _ -> throw ConnectException("refused") }
        )
        assertEquals(LatencyResult.Failed, refused)
        assertEquals("延迟 —", refused.cardText)

        val unknown = TcpLatency.measure(
            host = "no-such-host.invalid",
            port = 22,
            connect = { _, _, _ -> throw UnknownHostException() }
        )
        assertEquals(LatencyResult.Failed, unknown)
    }

    @Test
    fun connectReceivesHostPortAndTimeout() {
        var seen: Triple<String, Int, Int>? = null
        TcpLatency.measure(
            host = "vps.example.com",
            port = 2222,
            timeoutMillis = 3_000,
            connect = { host, port, timeout -> seen = Triple(host, port, timeout) }
        )
        assertEquals(Triple("vps.example.com", 2222, 3_000), seen)
    }
}
