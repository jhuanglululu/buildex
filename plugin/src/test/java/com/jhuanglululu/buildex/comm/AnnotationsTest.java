package com.jhuanglululu.buildex.comm;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;

import com.jhuanglululu.buildex.protocol.ProtocolError;
import java.time.Duration;
import java.time.Instant;
import java.util.List;
import org.junit.jupiter.api.Test;

/** Annotation lifetime and the per-world limit, on a clock the test moves. */
class AnnotationsTest {
    private Instant now = Instant.parse("2026-11-24T12:00:00Z");
    private final Annotations annotations = new Annotations(() -> now);

    private Annotation label(String id, int ttlSeconds) {
        return new Annotation(
            id,
            Annotation.LABEL,
            null,
            null,
            null,
            List.of(0.5, 65.0, 0.5),
            "here",
            "orange",
            now.plusSeconds(ttlSeconds)
        );
    }

    @Test
    void anAnnotationIsGoneOnceItsExpiryPasses() {
        annotations.put("world", label("short", 10));
        annotations.put("world", label("long", 60));
        now = now.plus(Duration.ofSeconds(9));
        assertEquals(
            List.of("short", "long"),
            annotations.list("world").stream().map(Annotation::id).toList()
        );
        now = now.plus(Duration.ofSeconds(1));
        assertEquals(
            List.of("long"),
            annotations.list("world").stream().map(Annotation::id).toList()
        );
        assertEquals(
            "annotation_not_found",
            assertThrows(ProtocolError.class, () -> annotations.remove("world", "short")).code()
        );
        assertEquals(List.of("world"), List.copyOf(annotations.all().keySet()));
    }

    @Test
    void eachWorldHoldsAtMost128LiveAnnotationsAndReplacingDoesNotCount() {
        for (int i = 0; i < 127; i++)
            annotations.put("world", label("a" + i, 60));
        annotations.put("world", label("soon", 5));
        assertEquals(
            "annotation_limit",
            assertThrows(ProtocolError.class, () -> annotations.put("world", label("extra", 60)))
                .code()
        );
        annotations.put("world", label("a0", 120));
        annotations.put("world_nether", label("extra", 60));
        now = now.plusSeconds(5);
        annotations.put("world", label("extra", 60));
        assertEquals(128, annotations.list("world").size());
    }
}
