package org.opentideconstants.sample;

import android.content.res.AssetManager;
import java.io.BufferedReader;
import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.util.Collections;
import java.util.HashSet;
import java.util.Set;

final class LocalFixtureServer implements AutoCloseable {
    private final AssetManager assets;
    private final ServerSocket server;
    private final Thread thread;
    private final Set<String> requests = Collections.synchronizedSet(new HashSet<String>());

    LocalFixtureServer(AssetManager assets) throws Exception {
        this.assets = assets;
        server = new ServerSocket(0, 8, InetAddress.getByName("127.0.0.1"));
        thread = new Thread(this::serve, "otc-fixture-server");
        thread.start();
    }

    String url() { return "http://127.0.0.1:" + server.getLocalPort() + "/"; }
    boolean requested(String name) { return requests.contains(name); }

    private void serve() {
        while (!server.isClosed()) {
            try (Socket socket = server.accept()) {
                BufferedReader input = new BufferedReader(new InputStreamReader(socket.getInputStream(), StandardCharsets.US_ASCII));
                String request = input.readLine();
                if (request == null) continue;
                String line;
                while ((line = input.readLine()) != null && !line.isEmpty()) { }
                String[] parts = request.split(" ");
                String name = parts.length >= 2 && parts[1].startsWith("/") ? parts[1].substring(1) : "";
                requests.add(name);
                byte[] body;
                boolean found = name.matches("[A-Za-z0-9_.-]+");
                String assetName = name.endsWith(".json.gz") ? name + ".fixture" : name;
                try (InputStream stream = found ? assets.open(assetName) : null; ByteArrayOutputStream bytes = new ByteArrayOutputStream()) {
                    if (stream != null) {
                        byte[] buffer = new byte[8192];
                        int count;
                        while ((count = stream.read(buffer)) != -1) bytes.write(buffer, 0, count);
                    }
                    body = bytes.toByteArray();
                } catch (java.io.IOException missing) {
                    found = false;
                    body = new byte[0];
                }
                OutputStream output = socket.getOutputStream();
                String header = "HTTP/1.1 " + (found ? "200 OK" : "404 Not Found") + "\r\nContent-Length: " + body.length + "\r\nConnection: close\r\n\r\n";
                output.write(header.getBytes(StandardCharsets.US_ASCII));
                output.write(body);
                output.flush();
            } catch (java.io.IOException error) {
                if (!server.isClosed()) throw new RuntimeException(error);
            }
        }
    }

    @Override public void close() throws Exception {
        server.close();
        thread.join(5000);
    }
}
