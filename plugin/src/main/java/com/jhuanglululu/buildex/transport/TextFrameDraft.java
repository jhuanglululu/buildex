package com.jhuanglululu.buildex.transport;

import java.nio.ByteBuffer;
import java.util.ArrayList;
import java.util.List;
import java.util.function.BiConsumer;
import org.java_websocket.WebSocket;
import org.java_websocket.WebSocketImpl;
import org.java_websocket.drafts.Draft;
import org.java_websocket.drafts.Draft_6455;
import org.java_websocket.enums.Opcode;
import org.java_websocket.exceptions.InvalidDataException;
import org.java_websocket.exceptions.LimitExceededException;
import org.java_websocket.extensions.permessage_deflate.PerMessageDeflateExtension;
import org.java_websocket.framing.Framedata;
import org.java_websocket.handshake.Handshakedata;
import org.java_websocket.handshake.ServerHandshake;

/**
 * Delivers text messages as their UTF-8 frame payloads instead of a decoded String, so a
 * large commit is read once as a stream and never held as characters or a JSON tree.
 * Control and binary frames keep the library's handling. Frames arrive here already inflated
 * when the connection negotiated per-message deflate.
 */
final class TextFrameDraft extends Draft_6455 {
    private final int limit;
    private final BiConsumer<WebSocket, List<ByteBuffer>> handler;
    private final List<ByteBuffer> fragments = new ArrayList<>();
    private long size;
    private boolean open;
    private boolean binaryOpen;

    TextFrameDraft(int limit, BiConsumer<WebSocket, List<ByteBuffer>> handler) {
        // Per-message deflate when the client offers it; each connection gets its own copy. The
        // default empty-name protocol stays: an empty protocol list would reject every client.
        super(List.of(new PerMessageDeflateExtension()), limit);
        this.limit = limit;
        this.handler = handler;
    }
    @Override public Draft copyInstance() { return new TextFrameDraft(limit, handler); }
    /**
     * The upgrade reply. The library always writes {@code 101}; a response that {@link BridgeSocket}
     * marked with a refusal status is written as that plain HTTP refusal instead.
     */
    @Override public List<ByteBuffer> createHandshake(Handshakedata handshake, boolean withContent) {
        if (handshake instanceof ServerHandshake response && response.getHttpStatus() >= 400) {
            return List.of(ByteBuffer.wrap(BridgeSocket.refusal(response.getHttpStatus())));
        }
        return super.createHandshake(handshake, withContent);
    }
    @Override public void processFrame(WebSocketImpl socket, Framedata frame) throws InvalidDataException {
        Opcode opcode = frame.getOpcode();
        // The library tracks fragmentation only for the frames it sees, so interleaving is checked here.
        if ((opcode == Opcode.TEXT || opcode == Opcode.BINARY) && (open || binaryOpen)) {
            throw new InvalidDataException(1002, "New message inside a fragmented message");
        }
        if (opcode == Opcode.BINARY || (opcode == Opcode.CONTINUOUS && binaryOpen)) {
            binaryOpen = !frame.isFin();
            super.processFrame(socket, frame);
            return;
        }
        if (opcode != Opcode.TEXT && opcode != Opcode.CONTINUOUS) { super.processFrame(socket, frame); return; }
        if (opcode == Opcode.CONTINUOUS && !open) throw new InvalidDataException(1002, "Continuation without a message");
        ByteBuffer payload = frame.getPayloadData();
        size += payload.remaining();
        if (size > limit) throw new LimitExceededException(limit);
        fragments.add(payload);
        open = !frame.isFin();
        if (open) return;
        List<ByteBuffer> message = List.copyOf(fragments);
        fragments.clear();
        size = 0;
        handler.accept(socket, message);
    }
    @Override public void reset() {
        super.reset();
        fragments.clear();
        size = 0;
        open = false;
        binaryOpen = false;
    }
}
