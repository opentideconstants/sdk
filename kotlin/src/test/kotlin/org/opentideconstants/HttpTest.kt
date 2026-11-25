package org.opentideconstants

import java.net.ServerSocket
import java.nio.charset.StandardCharsets
import kotlin.concurrent.thread

fun main(args: Array<String>) {
    val base = args.single()
    val url = base + "OTC_latest.json"
    val response = Http.response(url, 5.0, maxBytes = 1024 * 1024)
    check(response.status == 200 && response.bytes.isNotEmpty() && response.etag != null)
    check(Http.get(url, 5.0, maxBytes = 1024 * 1024).contentEquals(response.bytes))
    val cached = Http.response(url, 5.0, etag = response.etag, maxBytes = 1024 * 1024)
    check(cached.status == 304 && cached.bytes.isEmpty())
    println("PASS actual fixture HTTP GET and conditional ETag response")
    check(runCatching { Http.get(base + "not-present.json", 5.0, maxBytes = 1024) }.exceptionOrNull() is ReleaseNotFoundException)
    println("PASS actual fixture HTTP missing release")
    val server = ServerSocket(0, 2, java.net.InetAddress.getByName("127.0.0.1"))
    val worker = thread {
        repeat(2) { index ->
            server.accept().use { socket ->
                val input = socket.getInputStream().bufferedReader(StandardCharsets.US_ASCII)
                val headers = mutableListOf<String>()
                while (true) {
                    val line = input.readLine() ?: break
                    if (line.isEmpty()) break
                    headers.add(line)
                }
                check(headers.any { it.equals("Range: bytes=2-5", ignoreCase = true) })
                check(headers.any { it.equals("Accept-Encoding: identity", ignoreCase = true) })
                val status = if (index == 0) "206 Partial Content" else "200 OK"
                val range = if (index == 0) "Content-Range: bytes 2-5/10\r\nContent-Encoding: identity\r\n" else ""
                socket.getOutputStream().write("HTTP/1.1 $status\r\n${range}Content-Length: 4\r\nConnection: close\r\n\r\n2345".toByteArray(StandardCharsets.US_ASCII))
            }
        }
    }
    try {
        val rangeUrl = "http://127.0.0.1:${server.localPort}/fixture"
        check(String(Http.range(rangeUrl, 2, 4, 10, 5.0), StandardCharsets.US_ASCII) == "2345")
        check(runCatching { Http.range(rangeUrl, 2, 4, 10, 5.0) }.exceptionOrNull() is NetworkException)
        println("PASS local HTTP range and ignored-range rejection")
    } finally {
        server.close()
        worker.join()
    }
}
