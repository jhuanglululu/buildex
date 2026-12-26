package com.jhuanglululu.buildex.comm;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.jhuanglululu.buildex.protocol.ProtocolError;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/** Regions on disk: what a restart reads back, and which names are allowed. */
class RegionsOnDiskTest {
    @TempDir
    Path root;
    private final List<String> warnings = new ArrayList<>();

    private Regions open() {
        return new Regions(root, (problem, cause) -> warnings.add(problem));
    }

    @Test
    void regionsSurviveAReopenPerWorldWithReplacementsAndRemovals() {
        Regions regions = open();
        regions.put("world", "tower", new int[] {0, 64, 0, 9, 90, 9}, "the north tower");
        regions.put("world", "gate", new int[] {20, 64, 0, 24, 70, 2}, null);
        regions.put("world", "tower", new int[] {1, 64, 1, 8, 80, 8}, "smaller");
        regions.put("world_nether", "gate", new int[] {-5, 30, -5, 5, 40, 5}, null);
        regions.put("world", "old", new int[] {0, 0, 0, 0, 0, 0}, null);
        regions.remove("world", "old");

        Regions reopened = open();
        assertEquals(
            List.of(
                new Regions.Region("gate", List.of(20, 64, 0, 24, 70, 2), ""),
                new Regions.Region("tower", List.of(1, 64, 1, 8, 80, 8), "smaller")
            ),
            reopened.list("world")
        );
        assertEquals(
            List.of(new Regions.Region("gate", List.of(-5, 30, -5, 5, 40, 5), "")),
            reopened.list("world_nether")
        );
        assertEquals(
            "region_not_found",
            assertThrows(ProtocolError.class, () -> reopened.remove("world", "old")).code()
        );
        assertTrue(warnings.isEmpty(), warnings.toString());
    }

    @Test
    void anUnreadableFileIsSetAsideAndTheWorldStartsEmpty() throws Exception {
        Path file = root.resolve("world").resolve("regions.json");
        Files.createDirectories(file.getParent());
        Files.writeString(
            file,
            "{\"regions\": [{\"name\": \"Bad Name\", \"box\": [0, 0, 0, 1, 1, 1]}]}",
            StandardCharsets.UTF_8
        );

        Regions regions = open();
        assertEquals(List.of(), regions.list("world"));
        assertEquals(1, warnings.size(), warnings.toString());
        assertTrue(Files.exists(root.resolve("world").resolve("regions.json.damaged")));
        assertFalse(Files.exists(file));
        // The next put writes a fresh file that reads back.
        regions.put("world", "keep", new int[] {0, 0, 0, 1, 1, 1}, null);
        assertEquals(1, open().list("world").size());
    }

    @Test
    void namesFollowTheWorktreeRule() {
        for (String good : List.of("a", "9", "north-wall_2", "main", "a".repeat(32))) {
            assertTrue(Regions.validName(good), good);
        }
        for (String bad : List.of("", "-a", "_a", "North", "a b", "a.b", "a".repeat(33), "é")) {
            assertFalse(Regions.validName(bad), bad);
            assertEquals(
                "invalid_region_name",
                assertThrows(ProtocolError.class, () -> open().put(
                    "world",
                    bad,
                    new int[] {0, 0, 0, 0, 0, 0},
                    null
                ))
                .code()
            );
        }
    }
}
