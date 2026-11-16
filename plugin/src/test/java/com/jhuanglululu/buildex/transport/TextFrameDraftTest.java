package com.jhuanglululu.buildex.transport;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;

import java.io.ByteArrayOutputStream;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import org.java_websocket.exceptions.InvalidDataException;
import org.java_websocket.framing.ContinuousFrame;
import org.java_websocket.framing.DataFrame;
import org.java_websocket.framing.TextFrame;
import org.junit.jupiter.api.Test;

/**
 * A client may send a large commit as one text message in parts, which arrive as a text frame and
 * continuation frames; the draft hands the server the whole message, whatever the cuts, and
 * refuses a new message inside an unfinished one.
 */
class TextFrameDraftTest {
    private static final String TEXT = "{\"id\":7,\"op\":\"commit\",\"params\":{\"label\":\"é🌲.py\",\"cells\":[[1,2,3,0],[2,2,3,0]]}}";

    private static DataFrame frame(DataFrame frame, byte[] bytes, boolean fin) {
        frame.setPayload(ByteBuffer.wrap(bytes));
        frame.setFin(fin);
        return frame;
    }

    private static byte[] join(List<ByteBuffer> message) {
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        for (ByteBuffer part : message) {
            byte[] bytes = new byte[part.remaining()];
            part.duplicate().get(bytes);
            out.writeBytes(bytes);
        }
        return out.toByteArray();
    }

    @Test void aTextMessageInFragmentsIsReadWhole() throws Exception {
        byte[] bytes = TEXT.getBytes(StandardCharsets.UTF_8);
        // Cut inside the head, inside a cell and inside the four bytes of 🌲.
        int tree = TEXT.indexOf("🌲");
        int[] cuts = {20, bytes.length / 2 + 10, TEXT.substring(0, tree).getBytes(StandardCharsets.UTF_8).length + 2};
        Arrays.sort(cuts);
        List<List<ByteBuffer>> messages = new ArrayList<>();
        TextFrameDraft draft = new TextFrameDraft(1 << 20, (socket, message) -> messages.add(message));
        int start = 0;
        for (int i = 0; i <= cuts.length; i++) {
            int end = i < cuts.length ? cuts[i] : bytes.length;
            byte[] part = Arrays.copyOfRange(bytes, start, end);
            draft.processFrame(null, frame(i == 0 ? new TextFrame() : new ContinuousFrame(), part, i == cuts.length));
            assertEquals(i == cuts.length ? 1 : 0, messages.size());
            start = end;
        }
        assertEquals(4, messages.get(0).size());
        assertArrayEquals(bytes, join(messages.get(0)));
    }

    @Test void aNewMessageInsideAFragmentedOneIsRefused() throws Exception {
        TextFrameDraft draft = new TextFrameDraft(1 << 20, (socket, message) -> { });
        draft.processFrame(null, frame(new TextFrame(), "{\"a\":".getBytes(StandardCharsets.UTF_8), false));
        assertThrows(InvalidDataException.class,
                () -> draft.processFrame(null, frame(new TextFrame(), "{}".getBytes(StandardCharsets.UTF_8), true)));
    }
}
