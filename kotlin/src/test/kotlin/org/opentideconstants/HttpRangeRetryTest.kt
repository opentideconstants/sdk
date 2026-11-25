package org.opentideconstants

import java.net.ServerSocket
import java.net.SocketException
import java.nio.charset.StandardCharsets
import java.util.concurrent.atomic.AtomicInteger
import kotlin.concurrent.thread

fun main() {
    var failures = 0
    for (status in listOf(500, 429)) {
        val server = ServerSocket(0, 2, java.net.InetAddress.getByName("127.0.0.1"))
        val requests = AtomicInteger()
        val worker = thread(isDaemon = true) {
            try {
                repeat(2) { index ->
                    server.accept().use { socket ->
                        val input = socket.getInputStream().bufferedReader(StandardCharsets.US_ASCII)
                        val lines = mutableListOf<String>()
                        while (true) {
                            val line = input.readLine() ?: break
                            if (line.isEmpty()) break
                            lines.add(line)
                        }
                        check(lines.any { it.equals("Range: bytes=2-5", ignoreCase = true) })
                        check(lines.any { it.equals("Accept-Encoding: identity", ignoreCase = true) })
                        requests.incrementAndGet()
                        val response = if (index == 0) {
                            "HTTP/1.1 $status Temporary\r\nRetry-After: 2\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                        } else {
                            "HTTP/1.1 206 Partial Content\r\nContent-Range: bytes 2-5/10\r\nContent-Length: 4\r\nConnection: close\r\n\r\n2345"
                        }
                        socket.getOutputStream().write(response.toByteArray(StandardCharsets.US_ASCII))
                    }
                }
            } catch (_: SocketException) {
                // The first request failed and the test closes its local server.
            }
        }
        try {
            val start = System.nanoTime()
            val result = runCatching { Http.range("http://127.0.0.1:${server.localPort}/fixture", 2, 4, 10, 5.0) }
            val elapsed = (System.nanoTime() - start) / 1_000_000
            val pass = result.getOrNull()?.let { String(it, StandardCharsets.US_ASCII) } == "2345" && requests.get() == 2 && elapsed >= 1900
            println("${if (pass) "PASS" else "FAIL"} local range HTTP $status then 206 requests=${requests.get()} elapsed_ms=$elapsed error=${result.exceptionOrNull()?.javaClass?.simpleName}")
            if (!pass) failures++
        } finally {
            server.close()
            worker.join()
        }
    }
    check(failures == 0) { "$failures range retry cases failed" }
}
