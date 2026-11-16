package com.jhuanglululu.buildex.transport;

import java.io.IOException;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.nio.ByteBuffer;
import java.nio.channels.ByteChannel;
import java.nio.channels.SelectionKey;
import java.nio.channels.SocketChannel;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.util.List;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.Executors;
import java.util.concurrent.RejectedExecutionException;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.TimeUnit;
import java.util.function.BiConsumer;
import org.java_websocket.WebSocket;
import org.java_websocket.WebSocketAdapter;
import org.java_websocket.WebSocketImpl;
import org.java_websocket.WebSocketServerFactory;
import org.java_websocket.drafts.Draft;
import org.java_websocket.enums.ReadyState;
import org.java_websocket.exceptions.InvalidDataException;
import org.java_websocket.framing.CloseFrame;
import org.java_websocket.handshake.ClientHandshake;
import org.java_websocket.handshake.ServerHandshakeBuilder;
import org.java_websocket.server.DefaultSSLWebSocketServerFactory;
import org.java_websocket.server.DefaultWebSocketServerFactory;
import org.java_websocket.server.WebSocketServer;
import javax.net.ssl.SSLContext;

/**
 * The plugin's WebSocket listener. Every upgrade must come from a native client: path
 * {@code /buildex} and no {@code Origin} header, which browsers always send. A loopback listener
 * then admits peers on this computer; a remote one runs TLS and admits a peer only with the
 * bearer token. A refused upgrade is answered 401, or 429 while its address is locked out, and
 * never opens: it is not among the connections, so it gets no replies or events, and its
 * messages are never read.
 *
 * <p>Before a peer is admitted it can hold little: an upgrade request past
 * {@link #MAX_UPGRADE_BYTES} closes the connection (the library would buffer it without limit),
 * and a connection not admitted within the admission deadline of being accepted, whether its TLS
 * handshake or its upgrade stalled, is closed.
 */
public final class BridgeSocket extends WebSocketServer {
    /** TLS and the token of a listener on a non-loopback address. */
    public record Remote(SSLContext tls, BridgeAuth auth) {}

    public interface Events {
        /** An upgrade with a missing or wrong token, or from a locked-out address. */
        void refused(InetAddress peer, BridgeAuth.Verdict verdict);
        /** A failure on an open connection, after startup. */
        void connectionError(Exception failure);
        /** An admitted connection closed. */
        void closed(WebSocket connection);
    }

    /** Largest upgrade request, headers included; the app's is a few hundred bytes. */
    static final int MAX_UPGRADE_BYTES = 16 * 1024;
    /** How long an accepted connection has to finish TLS and an admitted upgrade. */
    public static final Duration ADMISSION_DEADLINE = Duration.ofSeconds(10);

    /** The attachment of a connection whose upgrade passed every check. */
    private enum Admission { ADMITTED }
    final CountDownLatch ready = new CountDownLatch(1);
    volatile Exception startupFailure;
    private final Remote remote;
    private final BiConsumer<WebSocket, List<ByteBuffer>> onText;
    private final Events events;

    /** {@code remote} is null for a loopback listener. */
    public BridgeSocket(InetSocketAddress address, int requestLimit, Remote remote, Duration admissionDeadline,
            BiConsumer<WebSocket, List<ByteBuffer>> onText, Events events) {
        super(address, 1, List.of(new TextFrameDraft(requestLimit, (connection, message) -> admittedText(connection, message, onText))));
        this.remote = remote;
        this.onText = onText;
        this.events = events;
        setReuseAddr(true);
        setConnectionLostTimeout(30);
        setWebSocketFactory(new AdmissionFactory(
                remote == null ? new DefaultWebSocketServerFactory() : new DefaultSSLWebSocketServerFactory(remote.tls()),
                admissionDeadline));
    }

    /**
     * Wraps the plain or TLS factory: each accepted connection counts its upgrade bytes and is
     * closed at the deadline unless it was admitted by then.
     */
    private static final class AdmissionFactory implements WebSocketServerFactory {
        private final WebSocketServerFactory channels;
        private final Duration deadline;
        private final ScheduledExecutorService timer = Executors.newSingleThreadScheduledExecutor(
                Thread.ofPlatform().name("buildex-admission").daemon().factory());

        AdmissionFactory(WebSocketServerFactory channels, Duration deadline) {
            this.channels = channels;
            this.deadline = deadline;
        }

        @Override public WebSocketImpl createWebSocket(WebSocketAdapter listener, Draft draft) {
            return createWebSocket(listener, List.of(draft));
        }

        @Override public WebSocketImpl createWebSocket(WebSocketAdapter listener, List<Draft> drafts) {
            WebSocketImpl connection = new UpgradeLimited(listener, drafts);
            try {
                var _ = timer.schedule(() -> {
                    if (!admitted(connection) && !connection.isClosed()) {
                        connection.closeConnection(CloseFrame.POLICY_VALIDATION, "Not admitted in time");
                    }
                }, deadline.toMillis(), TimeUnit.MILLISECONDS);
            } catch (RejectedExecutionException stopping) {
                // The listener is stopping and closes every connection itself.
            }
            return connection;
        }

        @Override public ByteChannel wrapChannel(SocketChannel channel, SelectionKey key) throws IOException {
            return channels.wrapChannel(channel, key);
        }

        @Override public void close() {
            timer.shutdownNow();
            channels.close();
        }
    }

    /** A connection that stops reading its upgrade request past {@link #MAX_UPGRADE_BYTES}. */
    private static final class UpgradeLimited extends WebSocketImpl {
        /** Read only by the connection's one decoding worker. */
        private long upgradeBytes;

        UpgradeLimited(WebSocketAdapter listener, List<Draft> drafts) { super(listener, drafts); }

        @Override public void decode(ByteBuffer bytes) {
            if (getReadyState() == ReadyState.NOT_YET_CONNECTED) {
                upgradeBytes += bytes.remaining();
                if (upgradeBytes > MAX_UPGRADE_BYTES) {
                    // Closed outright: nothing about this connection is worth an answer.
                    closeConnection(CloseFrame.TOOBIG, "Upgrade request too large");
                    return;
                }
            }
            super.decode(bytes);
        }
    }

    /** The plain HTTP refusal {@link TextFrameDraft} writes for a status set below. */
    static byte[] refusal(int status) {
        String head = status == 429
                ? "HTTP/1.1 429 Too Many Requests\r\nRetry-After: 60\r\n"
                : "HTTP/1.1 401 Unauthorized\r\nWWW-Authenticate: Bearer\r\n";
        return (head + "Content-Length: 0\r\nConnection: close\r\n\r\n").getBytes(StandardCharsets.US_ASCII);
    }

    private static void admittedText(WebSocket connection, List<ByteBuffer> message,
            BiConsumer<WebSocket, List<ByteBuffer>> onText) {
        if (admitted(connection)) onText.accept(connection, message);
        else connection.close(CloseFrame.POLICY_VALIDATION, "Not admitted");
    }

    private static boolean admitted(WebSocket connection) {
        Object attachment = connection.getAttachment();
        return attachment == Admission.ADMITTED;
    }

    @Override public ServerHandshakeBuilder onWebsocketHandshakeReceivedAsServer(WebSocket connection, Draft draft,
            ClientHandshake request) throws InvalidDataException {
        if (!"/buildex".equals(request.getResourceDescriptor()) || request.hasFieldValue("Origin")) {
            throw new InvalidDataException(CloseFrame.POLICY_VALIDATION, "native_client_required");
        }
        InetSocketAddress from = connection.getRemoteSocketAddress();
        if (from == null) throw new InvalidDataException(CloseFrame.POLICY_VALIDATION, "no_peer");
        InetAddress peer = from.getAddress();
        ServerHandshakeBuilder response = super.onWebsocketHandshakeReceivedAsServer(connection, draft, request);
        if (remote == null) {
            // The listener is bound to a loopback address; this keeps the rule if that ever changes.
            if (!peer.isLoopbackAddress()) throw new InvalidDataException(CloseFrame.POLICY_VALIDATION, "loopback_only");
            connection.setAttachment(Admission.ADMITTED);
            return response;
        }
        BridgeAuth.Verdict verdict = remote.auth().check(peer, request.getFieldValue("Authorization"));
        if (verdict == BridgeAuth.Verdict.ADMITTED) {
            connection.setAttachment(Admission.ADMITTED);
            return response;
        }
        events.refused(peer, verdict);
        response.setHttpStatus((short) (verdict == BridgeAuth.Verdict.LOCKED ? 429 : 401));
        return response;
    }

    /**
     * Called as the library opens a connection, before any frame after the upgrade is read. A
     * refused upgrade is closed here without a close frame, once its refusal is written, so it never
     * joins the connections and the frames a client may have sent behind it are never decoded.
     */
    @Override protected boolean addConnection(WebSocket connection) {
        if (admitted(connection)) return super.addConnection(connection);
        connection.close(CloseFrame.ABNORMAL_CLOSE, "Refused");
        return false;
    }

    @Override public void onOpen(WebSocket connection, ClientHandshake request) { }
    @Override public void onClose(WebSocket connection, int code, String reason, boolean remote) {
        if (admitted(connection)) events.closed(connection);
    }
    @Override public void onStart() { ready.countDown(); }
    @Override public void onError(WebSocket connection, Exception failure) {
        if (ready.getCount() != 0) { startupFailure = failure; ready.countDown(); }
        else events.connectionError(failure);
    }
    @Override public void onMessage(WebSocket connection, ByteBuffer data) { connection.close(1003, "Requests are JSON text"); }

    /**
     * Waits for the listener to bind.
     *
     * @throws IOException when it failed to bind or did not answer within {@code timeout}
     */
    public void awaitStart(Duration timeout) throws IOException {
        try {
            if (!ready.await(timeout.toMillis(), TimeUnit.MILLISECONDS)) {
                throw new IOException("No response within " + timeout.toSeconds() + " s");
            }
        } catch (InterruptedException interrupted) {
            Thread.currentThread().interrupt();
            throw new IOException("Interrupted while starting", interrupted);
        }
        if (startupFailure != null) throw new IOException(startupFailure.getMessage(), startupFailure);
    }
    /** Text messages arrive through {@link TextFrameDraft}; this path only serves other drafts. */
    @Override public void onMessage(WebSocket connection, String message) {
        admittedText(connection, List.of(ByteBuffer.wrap(message.getBytes(StandardCharsets.UTF_8))), onText);
    }
}
