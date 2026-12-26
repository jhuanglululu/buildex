package com.jhuanglululu.buildex.protocol;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;

import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import com.jhuanglululu.buildex.comm.Annotation;
import com.jhuanglululu.buildex.fake.FakeWorld;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.Test;

/** What {@code annotation_put} accepts, in a world from y -64 to 319. */
class AnnotationRequestTest {
    private static final Instant NOW = Instant.parse("2026-11-24T12:00:00Z");
    private final FakeWorld world = new FakeWorld("world");

    private Annotation put(String json) {
        JsonObject params = JsonParser.parseString(json).getAsJsonObject();
        return CommunicationOps.annotation(params, world, NOW);
    }

    private String refused(String json) {
        return assertThrows(ProtocolError.class, () -> put(json), json).code();
    }

    @Test
    void defaultsAreOrangeAndThirtyMinutesAndTheRecordHasOnlyItsKindsFields() {
        Map<String, Object> label = put(
            "{\"id\":\"door\",\"kind\":\"label\",\"at\":[-3.25,64.75,0.5],\"text\":\"Door\"}"
        )
        .record();
        assertEquals(
            JsonParser.parseString(
                """
                {"id":"door","kind":"label","at":[-3.25,64.75,0.5],"text":"Door","color":"orange","expires":"2026-11-24T12:30:00Z"}"""
            ),
            Json.GSON.toJsonTree(label)
        );
        Annotation line = put(
            "{\"id\":\"l\",\"kind\":\"line\",\"from\":[0.5,64,0.5],\"to\":[3,65.5,3],"
                + "\"color\":\"light_blue\",\"ttl_seconds\":86400}"
        );
        assertEquals(
            JsonParser.parseString(
                """
                {"id":"l","kind":"line","from":[0.5,64.0,0.5],"to":[3.0,65.5,3.0],"color":"light_blue",
                 "expires":"2026-11-25T12:00:00Z"}"""
            ),
            Json.GSON.toJsonTree(line.record())
        );
        assertEquals(
            List.of(1.0, 320.0, -2.5),
            put("{\"id\":\"top\",\"kind\":\"label\",\"at\":[1,320,-2.5],\"text\":\"Roof\"}").at()
        );
    }

    @Test
    void malformedRequestsAreInvalidAnnotation() {
        for (
            String bad : List
                .of(
                    "{\"kind\":\"label\",\"at\":[0,64,0],\"text\":\"x\"}",
                    "{\"id\":\"has space\",\"kind\":\"label\",\"at\":[0,64,0],\"text\":\"x\"}",
                    "{\"id\":\""
                        + "a".repeat(65)
                        + "\",\"kind\":\"label\",\"at\":[0,64,0],\"text\":\"x\"}",
                    "{\"id\":\"a\",\"kind\":\"region\",\"box\":[0,64,0,1,65,1]}",
                    "{\"id\":\"a\",\"kind\":\"label\",\"at\":[0,64,0]}",
                    "{\"id\":\"a\",\"kind\":\"label\",\"at\":[0,64,0],\"text\":\"  \"}",
                    "{\"id\":\"a\",\"kind\":\"label\",\"at\":[0,64,0],\"text\":\""
                        + "x".repeat(257)
                        + "\"}",
                    "{\"id\":\"a\",\"kind\":\"label\",\"at\":[0,64,0],\"text\":\"tab\\there\"}",
                    "{\"id\":\"a\",\"kind\":\"label\",\"at\":[0,64],\"text\":\"x\"}",
                    "{\"id\":\"a\",\"kind\":\"label\",\"at\":[0,321,0],\"text\":\"x\"}",
                    "{\"id\":\"a\",\"kind\":\"line\",\"from\":[0,64,0]}",
                    "{\"id\":\"a\",\"kind\":\"box\",\"box\":[0,64,0,1,64,1]}",
                    "{\"id\":\"a\",\"kind\":\"label\",\"at\":[0,64,0],\"text\":\"x\",\"color\":\"#FFAA00\"}",
                    "{\"id\":\"a\",\"kind\":\"label\",\"at\":[0,64,0],\"text\":\"x\",\"color\":\"Orange\"}",
                    "{\"id\":\"a\",\"kind\":\"label\",\"at\":[0,64,0],\"text\":\"x\",\"ttl_seconds\":0}",
                    "{\"id\":\"a\",\"kind\":\"label\",\"at\":[0,64,0],\"text\":\"x\",\"ttl_seconds\":86401}",
                    "{\"id\":\"a\",\"kind\":\"label\",\"at\":[0,64,0],\"text\":\"x\",\"ttl_seconds\":1.5}",
                    // Only a label has text; a caption is a label of its own.
                    "{\"id\":\"a\",\"kind\":\"line\",\"from\":[0,64,0],\"to\":[1,64,1],\"text\":\"Path\"}"
                )
        ) {
            assertEquals("invalid_annotation", refused(bad));
        }
        // A label may span lines.
        assertEquals(
            "two\nlines",
            put("{\"id\":\"a\",\"kind\":\"label\",\"at\":[0,64,0],\"text\":\"two\\nlines\"}").text()
        );
    }
}
