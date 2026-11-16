package com.jhuanglululu.buildex.protocol;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.util.List;
import org.junit.jupiter.api.Test;

/**
 * A commit frame is read as strict JSON with no key given twice, so it reads the same here as in
 * any strict parser, and every wrongly shaped field is refused with a message naming it.
 */
class CommitReaderTest {
    private static final String REQUEST_ID = "6f1c2a3b-0000-4000-8000-000000000001";

    private static String params(String cells) {
        return "\"branch\":\"main\",\"request_id\":\"" + REQUEST_ID + "\",\"kind\":\"run\",\"label\":\"wall.py\","
                + "\"origin\":[10,64,-3],\"states\":[\"minecraft:stone\",\"minecraft:air\"],\"cells\":" + cells
                + ",\"reads\":[[0,0,0,1]]";
    }

    private static String frame(String params) {
        return "{\"id\":7,\"op\":\"commit\",\"params\":{" + params + "}}";
    }

    private static CommitRequest read(String text) {
        return CommitReader.read(List.of(ByteBuffer.wrap(text.getBytes(StandardCharsets.UTF_8))));
    }

    private static ProtocolError refused(String text) {
        return assertThrows(ProtocolError.class, () -> read(text));
    }

    private static void notStrict(String name, String text) {
        ProtocolError failure = refused(text);
        assertEquals("invalid_json", failure.code(), name);
        String message = failure.getMessage();
        assertTrue(message.startsWith("The request is not strict JSON"), name + ": " + message);
        assertTrue(message.endsWith("; nothing was changed."), name + ": " + message);
        // A plain reason: never the reader's own advice or a decoder's internals.
        assertFalse(message.contains("Strictness") || message.contains("JsonReader") || message.contains("Input length"),
                name + ": " + message);
    }

    @Test
    void aCommitIsReadWithEveryField() {
        CommitRequest request = read(frame(params("[[1,2,3,0],[-4,-0.0e0,5,1]]")
                + ",\"data\":{\"1\":{\"patterns\":[]}},\"future_field\":{\"x\":1}"));
        assertEquals("main", request.branch());
        assertEquals(REQUEST_ID, request.request_id());
        assertEquals("run", request.kind());
        assertEquals("wall.py", request.label());
        assertEquals(List.of(10, 64, -3), request.origin());
        assertEquals(List.of("minecraft:stone", "minecraft:air"), request.states());
        assertEquals(2, request.cells().size());
        assertEquals("[-4, 0, 5]", request.cells().position(1));
        assertEquals(1, request.cells().state(1));
        assertEquals("{\"patterns\":[]}", request.data().get(1).toString());
        assertEquals(1, request.reads().size());
    }

    @Test
    void everyMalformedShapeIsInvalidJsonWithItsReason() {
        notStrict("a comment", frame(params("[/* x */[1,2,3,0]]")));
        notStrict("a line comment", frame(params("[[1,2,3,0] // x\n]")));
        notStrict("a single-quoted string", frame(params("[]").replace("\"wall.py\"", "'wall.py'")));
        notStrict("a bare word", frame(params("[]").replace("\"run\"", "run")));
        notStrict("a leading zero", frame(params("[[01,2,3,0]]")));
        notStrict("NaN", frame(params("[[NaN,2,3,0]]")));
        notStrict("a trailing comma in the array", frame(params("[[1,2,3,0],]")));
        notStrict("a trailing comma in an object", frame(params("[]") + ","));
        notStrict("a raw tab in a string", frame(params("[]").replace("wall.py", "wall\t.py")));
        notStrict("trailing bytes", frame(params("[]")) + " x");
        notStrict("a second document", frame(params("[]")) + "{}");
        notStrict("a nesting bomb", frame(params("[]") + ",\"extra\":" + "[".repeat(10_000) + "]".repeat(10_000)));
        notStrict("a key twice in the params", frame(params("[]") + ",\"label\":\"other.py\""));
        notStrict("a key twice inside a value", frame(params("[]") + ",\"data\":{\"0\":{\"a\":1,\"a\":2}}"));
        notStrict("params twice", "{\"id\":7,\"op\":\"commit\",\"params\":{" + params("[]") + "},\"params\":{}}");
    }

    @Test
    void theReasonSaysWhereOrThatTheTextIsNotUtf8() {
        ProtocolError comment = refused(frame(params("[/* x */[1,2,3,0]]")));
        assertTrue(comment.getMessage().matches("The request is not strict JSON at line 1 column \\d+; nothing was changed\\."),
                comment.getMessage());
        assertEquals("The request is not strict JSON (the key \"label\" appears twice in the params); nothing was changed.",
                refused(frame(params("[]") + ",\"label\":\"other.py\"")).getMessage());
        byte[] broken = frame(params("[]")).replace("wall.py", "wall?py").getBytes(StandardCharsets.UTF_8);
        broken[new String(broken, StandardCharsets.UTF_8).indexOf('?')] = (byte) 0xFF;
        ProtocolError utf8 = assertThrows(ProtocolError.class, () -> CommitReader.read(List.of(ByteBuffer.wrap(broken))));
        assertEquals("invalid_json", utf8.code());
        assertEquals("The request is not UTF-8; nothing was changed.", utf8.getMessage());
    }

    @Test
    void aWronglyShapedFieldIsInvalidParamsNamingIt() {
        record Case(String params, String message) {}
        for (Case each : List.of(
                new Case(params("[[1,2,3]]"), "params.cells[0] must be [x, y, z, state_index] in whole numbers."),
                new Case(params("[[1,2,3,0],[1,2,3.5,0]]"), "params.cells[1] must be [x, y, z, state_index] in whole numbers."),
                new Case(params("[[1,2,3,0,9]]"), "params.cells[0] must be [x, y, z, state_index] in whole numbers."),
                new Case(params("[[1,\"2\",3,0]]"), "params.cells[0] must be [x, y, z, state_index] in whole numbers."),
                new Case(params("[]").replace(",\"reads\":[[0,0,0,1]]", ""), "Missing params.reads."),
                new Case(params("[]").replace(REQUEST_ID, "job-1"), "params.request_id must be a UUID; found \"job-1\"."),
                new Case(params("[]").replace("\"run\"", "\"merge\""), "params.kind must be \"run\" or \"schematic\"; found \"merge\"."),
                new Case(params("[]").replace("[10,64,-3]", "[10,64]"), "params.origin must be [x, y, z] in whole numbers."),
                new Case(params("[]").replace("\"wall.py\"", "\"\""),
                        "params.label must be 1 to 512 characters, the script or schematic file name."),
                new Case(params("[]") + ",\"data\":{\"first\":{}}", "params.data keys must be indices into cells; found \"first\"."),
                new Case(params("[]") + ",\"data\":{\"0\":[1]}", "params.data[\"0\"] must be an object."))) {
            ProtocolError failure = refused(frame(each.params()));
            assertEquals("invalid_params", failure.code(), each.message());
            assertEquals(each.message(), failure.getMessage());
        }
    }
}
