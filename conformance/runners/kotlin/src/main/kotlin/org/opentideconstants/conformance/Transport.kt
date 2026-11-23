package org.opentideconstants.conformance

import java.io.File
import java.net.HttpURLConnection
import java.net.InetSocketAddress
import java.net.Proxy
import java.net.URL
import java.security.KeyStore
import java.security.cert.CertificateFactory
import javax.net.ssl.HttpsURLConnection
import javax.net.ssl.SSLContext
import javax.net.ssl.TrustManagerFactory
import org.json.JSONObject

/** Toolchain transport probe only. This does not implement SDK operations. */
object Transport {
    @JvmStatic
    fun main(args: Array<String>) {
        val input = System.`in`.bufferedReader()
        val output = System.out.bufferedWriter()
        while (true) {
            val line = input.readLine() ?: break
            val request = JSONObject(line)
            val reply = JSONObject()
                .put("id", request.getString("id"))
                .put("vm", System.getProperty("java.vm.name"))
                .put("environment", System.getenv("OTC_PROBE_VALUE"))
                .put("unwanted", System.getenv("OTC_PROBE_UNWANTED") ?: JSONObject.NULL)
                .put("home", System.getenv("HOME"))
            if (request.has("file")) {
                val file = File(request.getString("file"))
                if (request.has("value")) {
                    file.writeText(request.getString("value"))
                }
                reply.put("fileValue", file.readText())
            }
            if (request.has("url")) {
                val url = URL(request.getString("url"))
                val connection = if (request.has("proxyPort")) {
                    url.openConnection(Proxy(Proxy.Type.HTTP, InetSocketAddress("127.0.0.1", request.getInt("proxyPort"))))
                } else {
                    url.openConnection()
                } as HttpURLConnection
                connection.connectTimeout = 5000
                connection.readTimeout = 5000
                if (connection is HttpsURLConnection && request.has("ca")) {
                    val store = KeyStore.getInstance(KeyStore.getDefaultType())
                    store.load(null)
                    File(request.getString("ca")).inputStream().use {
                        store.setCertificateEntry("fixture", CertificateFactory.getInstance("X.509").generateCertificate(it))
                    }
                    val manager = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm())
                    manager.init(store)
                    val context = SSLContext.getInstance("TLS")
                    context.init(null, manager.trustManagers, null)
                    connection.sslSocketFactory = context.socketFactory
                }
                try {
                    reply.put("status", connection.responseCode)
                    connection.inputStream.bufferedReader().use { reply.put("body", it.readText()) }
                } finally {
                    connection.disconnect()
                }
            }
            output.write(reply.toString())
            output.newLine()
            output.flush()
        }
    }
}
