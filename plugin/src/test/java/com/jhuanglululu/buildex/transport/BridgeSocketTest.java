package com.jhuanglululu.buildex.transport;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.net.SocketTimeoutException;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.KeyStore;
import java.security.cert.CertificateFactory;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.TimeUnit;
import javax.net.ssl.SSLContext;
import javax.net.ssl.TrustManagerFactory;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * The upgrade as a client sees it on the wire: a remote listener speaks TLS and answers 101 only
 * to the bearer token, 401 to a missing or wrong one and 429 to those while the address is locked out;
 * a refused upgrade never has a message handled. A loopback listener needs no token. Before
 * admission a peer can hold little: an oversized upgrade or one not admitted in time is closed.
 */
class BridgeSocketTest {
    private static final String TOKEN = "test-token";
    private final List<String> handled = new CopyOnWriteArrayList<>();
    private final List<BridgeAuth.Verdict> refused = new CopyOnWriteArrayList<>();
    private BridgeSocket listener;
    private SSLContext trust;
    @TempDir Path data;

    @AfterEach
    void stop() throws InterruptedException {
        if (listener != null) listener.stop(1000);
    }

    @Test
    void theTokenOpensATlsConnection() throws Exception {
        startRemote();
        try (Socket client = tls()) {
            assertTrue(upgrade(client, "Bearer " + TOKEN, new byte[0]).startsWith("HTTP/1.1 101 "));
            client.getOutputStream().write(frame("hello"));
            assertEquals("echo", readFrame(client.getInputStream()));
        }
        assertEquals(List.of("hello"), handled);
        assertEquals(List.of(), refused);
    }

    @Test
    void aMissingOrWrongTokenIs401AndItsMessagesAreNeverRead() throws Exception {
        startRemote();
        for (String authorization : new String[] {null, "Bearer wrong"}) {
            try (Socket client = tls()) {
                // A frame sent right behind the upgrade, before any answer.
                String head = upgrade(client, authorization, frame("sneaked"));
                assertTrue(head.startsWith("HTTP/1.1 401 Unauthorized\r\n"), head);
                assertTrue(head.contains("\r\nWWW-Authenticate: Bearer\r\n"), head);
                assertEquals(-1, client.getInputStream().read(), "closed after the refusal");
            }
        }
        Thread.sleep(200);
        assertEquals(List.of(), handled);
        assertEquals(List.of(BridgeAuth.Verdict.NO_TOKEN, BridgeAuth.Verdict.WRONG_TOKEN), refused);
    }

    @Test
    void aLockedOutAddressGets429ButTheTokenStillOpens() throws Exception {
        startRemote();
        List<String> heads = new ArrayList<>();
        for (int attempt = 1; attempt <= 6; attempt++) {
            try (Socket client = tls()) { heads.add(upgrade(client, "Bearer wrong", new byte[0])); }
        }
        heads.forEach(head -> assertTrue(head.startsWith("HTTP/1.1 401 "), head));
        try (Socket client = tls()) {
            String head = upgrade(client, "Bearer wrong", new byte[0]);
            assertTrue(head.startsWith("HTTP/1.1 429 Too Many Requests\r\n"), head);
            assertTrue(head.contains("\r\nRetry-After: 60\r\n"), head);
        }
        try (Socket client = tls()) {
            assertTrue(upgrade(client, "Bearer " + TOKEN, new byte[0]).startsWith("HTTP/1.1 101 "));
        }
        assertEquals(BridgeAuth.Verdict.LOCKED_OUT, refused.get(5));
        assertEquals(BridgeAuth.Verdict.LOCKED, refused.get(6));
        assertEquals(7, refused.size());
    }

    @Test
    void aLoopbackListenerTakesPlainWebSocketWithoutAToken() throws Exception {
        start(null, BridgeSocket.ADMISSION_DEADLINE);
        try (Socket client = new Socket(InetAddress.getLoopbackAddress(), listener.getPort())) {
            client.setSoTimeout(5000);
            assertTrue(upgrade(client, null, new byte[0]).startsWith("HTTP/1.1 101 "));
            client.getOutputStream().write(frame("hello"));
            assertEquals("echo", readFrame(client.getInputStream()));
        }
        assertEquals(List.of("hello"), handled);
    }

    @Test
    void anotherPathOrABrowserOriginIsNotAnUpgrade() throws Exception {
        start(null, BridgeSocket.ADMISSION_DEADLINE);
        for (String[] variant : new String[][] {{"/bridge", ""}, {"/buildex", "Origin: http://example.com\r\n"}}) {
            try (Socket client = new Socket(InetAddress.getLoopbackAddress(), listener.getPort())) {
                client.setSoTimeout(5000);
                String head = upgrade(client, variant[0], variant[1]);
                assertTrue(head.startsWith("HTTP/1.1 404 "), head);
            }
        }
        assertEquals(List.of(), handled);
    }

    @Test
    void anOversizedUpgradeIsClosedBeforeItEnds() throws Exception {
        startRemote();
        try (Socket client = tls()) {
            String start = "GET /buildex HTTP/1.1\r\nX-Padding: ";
            client.getOutputStream().write(start.getBytes(StandardCharsets.US_ASCII));
            client.getOutputStream().write(new byte[BridgeSocket.MAX_UPGRADE_BYTES]); // and no end of the head
            client.getOutputStream().flush();
            assertTrue(closedByServer(client));
        }
    }

    @Test
    void aConnectionNotAdmittedInTimeIsClosedAndAnAdmittedOneStays() throws Exception {
        startRemote(Duration.ofMillis(500));
        try (Socket stalledTls = new Socket(InetAddress.getLoopbackAddress(), listener.getPort());
                Socket halfUpgrade = tls();
                Socket admitted = tls()) {
            stalledTls.setSoTimeout(5000);
            halfUpgrade.getOutputStream().write("GET /buildex HTTP/1.1\r\n".getBytes(StandardCharsets.US_ASCII));
            halfUpgrade.getOutputStream().flush();
            assertTrue(upgrade(admitted, "Bearer " + TOKEN, new byte[0]).startsWith("HTTP/1.1 101 "));
            assertTrue(closedByServer(stalledTls), "no TLS handshake");
            assertTrue(closedByServer(halfUpgrade), "an upgrade that never ends");
            admitted.getOutputStream().write(frame("still here"));
            assertEquals("echo", readFrame(admitted.getInputStream()));
        }
        assertEquals(List.of("still here"), handled);
    }

    /**
     * True when the server closed the connection, after whatever it sent last (a TLS alert);
     * false when it is still open after the read timeout.
     */
    private static boolean closedByServer(Socket client) {
        try {
            InputStream in = client.getInputStream();
            while (in.read() != -1) { }
            return true;
        } catch (SocketTimeoutException stillOpen) {
            return false;
        } catch (IOException reset) {
            return true;
        }
    }

    private void startRemote() throws Exception {
        startRemote(BridgeSocket.ADMISSION_DEADLINE);
    }

    private void startRemote(Duration deadline) throws Exception {
        Path folder = data.resolve("tls");
        BridgeTls.Material material = BridgeTls.loadOrCreate(folder);
        KeyStore trusted = KeyStore.getInstance("PKCS12");
        trusted.load(null, null);
        try (InputStream in = Files.newInputStream(folder.resolve("cert.pem"))) {
            trusted.setCertificateEntry("bridge", CertificateFactory.getInstance("X.509").generateCertificate(in));
        }
        TrustManagerFactory managers = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm());
        managers.init(trusted);
        trust = SSLContext.getInstance("TLS");
        trust.init(null, managers.getTrustManagers(), null);
        start(new BridgeSocket.Remote(material.context(), new BridgeAuth(TOKEN)), deadline);
    }

    private void start(BridgeSocket.Remote remote, Duration deadline) throws Exception {
        listener = new BridgeSocket(new InetSocketAddress(InetAddress.getLoopbackAddress(), 0), 1 << 20, remote, deadline,
                (connection, message) -> {
                    handled.add(text(message));
                    connection.send("echo");
                },
                new BridgeSocket.Events() {
                    @Override public void refused(InetAddress peer, BridgeAuth.Verdict verdict) { refused.add(verdict); }
                    @Override public void connectionError(Exception failure) { }
                    @Override public void closed(org.java_websocket.WebSocket connection) { }
                });
        listener.start();
        assertTrue(listener.ready.await(5, TimeUnit.SECONDS));
        assertNull(listener.startupFailure);
    }

    private Socket tls() throws IOException {
        Socket client = trust.getSocketFactory().createSocket(InetAddress.getLoopbackAddress(), listener.getPort());
        client.setSoTimeout(5000);
        return client;
    }

    /** Sends the upgrade, then {@code after}, in one write; returns the response head. */
    private static String upgrade(Socket client, String authorization, byte[] after) throws IOException {
        return upgrade(client, "/buildex", (authorization == null ? "" : "Authorization: " + authorization + "\r\n"), after);
    }

    private static String upgrade(Socket client, String path, String headers) throws IOException {
        return upgrade(client, path, headers, new byte[0]);
    }

    private static String upgrade(Socket client, String path, String headers, byte[] after) throws IOException {
        String request = "GET " + path + " HTTP/1.1\r\nHost: bridge.test\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                + "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n" + headers + "\r\n";
        ByteArrayOutputStream bytes = new ByteArrayOutputStream();
        bytes.writeBytes(request.getBytes(StandardCharsets.US_ASCII));
        bytes.writeBytes(after);
        OutputStream out = client.getOutputStream();
        out.write(bytes.toByteArray());
        out.flush();
        InputStream in = client.getInputStream();
        StringBuilder head = new StringBuilder();
        while (!head.toString().endsWith("\r\n\r\n")) {
            int next = in.read();
            if (next < 0) break;
            head.append((char) next);
        }
        return head.toString();
    }

    /** A masked client text frame of fewer than 126 bytes. */
    private static byte[] frame(String text) {
        byte[] payload = text.getBytes(StandardCharsets.UTF_8);
        byte[] mask = {0x11, 0x22, 0x33, 0x44};
        byte[] frame = new byte[6 + payload.length];
        frame[0] = (byte) 0x81;
        frame[1] = (byte) (0x80 | payload.length);
        System.arraycopy(mask, 0, frame, 2, 4);
        for (int i = 0; i < payload.length; i++) frame[6 + i] = (byte) (payload[i] ^ mask[i % 4]);
        return frame;
    }

    /** An unmasked server text frame of fewer than 126 bytes. */
    private static String readFrame(InputStream in) throws IOException {
        assertEquals(0x81, in.read());
        int length = in.read();
        return new String(in.readNBytes(length), StandardCharsets.UTF_8);
    }

    private static String text(List<ByteBuffer> message) {
        StringBuilder text = new StringBuilder();
        for (ByteBuffer part : message) text.append(StandardCharsets.UTF_8.decode(part.duplicate()));
        return text.toString();
    }
}
