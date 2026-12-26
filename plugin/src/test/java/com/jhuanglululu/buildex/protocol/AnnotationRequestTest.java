package com.jhuanglululu.buildex.protocol;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;

import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import com.jhuanglululu.buildex.comm.Annotation;
import com.jhuanglululu.buildex.comm.AnnotationParts;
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
        Map<String, Object> box =
            put("{\"id\":\"wall\",\"kind\":\"box\",\"box\":[5,70,5,0,64,0]}").record();
        assertEquals(
            JsonParser.parseString(
                """
                {"id":"wall","kind":"box","box":[0,64,0,5,70,5],"color":"orange","expires":"2026-11-24T12:30:00Z"}"""
            ),
            Json.GSON.toJsonTree(box)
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
        // A line is only particles: no display, and no caption.
        assertEquals(List.of(), AnnotationParts.of(line));
        assertEquals(
            List.of(1.0, 320.0, -2.5),
            put("{\"id\":\"top\",\"kind\":\"label\",\"at\":[1,320,-2.5],\"text\":\"Roof\"}").at()
        );
        // A label is drawn exactly at its decimal point, not at a block corner.
        assertEquals(
            List.of(new AnnotationParts.Part(-3.25, 64.75, 0.5, -1, 0, 0)),
            AnnotationParts.of(put(
                "{\"id\":\"door\",\"kind\":\"label\",\"at\":[-3.25,64.75,0.5],\"text\":\"Door\"}"
            ))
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
                    "{\"id\":\"a\",\"kind\":\"line\",\"from\":[0,64,0],\"to\":[1,64,1],\"box\":[0,64,0,1,64,1]}",
                    "{\"id\":\"a\",\"kind\":\"box\",\"box\":[0,64,0,1,64.5,1]}",
                    "{\"id\":\"a\",\"kind\":\"box\",\"box\":[0,-65,0,1,64,1]}",
                    "{\"id\":\"a\",\"kind\":\"box\",\"box\":[0,64,0,1,64,1],\"color\":\"#FFAA00\"}",
                    "{\"id\":\"a\",\"kind\":\"box\",\"box\":[0,64,0,1,64,1],\"color\":\"Orange\"}",
                    "{\"id\":\"a\",\"kind\":\"box\",\"box\":[0,64,0,1,64,1],\"ttl_seconds\":0}",
                    "{\"id\":\"a\",\"kind\":\"box\",\"box\":[0,64,0,1,64,1],\"ttl_seconds\":86401}",
                    "{\"id\":\"a\",\"kind\":\"box\",\"box\":[0,64,0,1,64,1],\"ttl_seconds\":1.5}",
                    // Only a label has text; a caption is a label of its own.
                    "{\"id\":\"a\",\"kind\":\"box\",\"box\":[0,64,0,1,64,1],\"text\":\"Wall\"}",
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

    @Test
    void aBoxIsTooLargeToDrawPast96DisplaysCountingOnePerChunkPerHorizontalEdge() {
        // Inside one chunk: twelve edges.
        assertEquals(
            12,
            AnnotationParts.of(put("{\"id\":\"a\",\"kind\":\"box\",\"box\":[0,64,0,15,100,15]}"))
                .size()
        );
        // 0 to 160 crosses chunks 0 to 10 along x and z: 8 horizontal edges of 11 pieces and 4 vertical ones make 92.
        assertEquals(
            92,
            AnnotationParts.of(put("{\"id\":\"a\",\"kind\":\"box\",\"box\":[0,64,0,160,65,160]}"))
                .size()
        );
        // One more chunk along x adds a piece to each of the 4 edges along x: 96 is still drawn.
        assertEquals(
            96,
            AnnotationParts.of(put("{\"id\":\"a\",\"kind\":\"box\",\"box\":[0,64,0,176,65,160]}"))
                .size()
        );
        // One more along z too adds 4 more: 100 is not.
        assertEquals(
            "limit_exceeded",
            refused("{\"id\":\"a\",\"kind\":\"box\",\"box\":[0,64,0,176,65,176]}")
        );
    }
}
