package com.jhuanglululu.buildex.protocol;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertSame;
import static org.junit.jupiter.api.Assertions.assertThrows;

import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import com.jhuanglululu.buildex.fake.FakeWorld;
import com.jhuanglululu.buildex.history.Checkpoint;
import com.jhuanglululu.buildex.history.CheckpointStore;
import com.jhuanglululu.buildex.history.MemoryHistory;
import com.jhuanglululu.buildex.world.CellList;
import com.jhuanglululu.buildex.world.SectionContent;
import com.jhuanglululu.buildex.world.SectionPos;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;
import java.util.UUID;
import org.junit.jupiter.api.Test;

/**
 * A commit against an in-memory world: what is checked before anything is written, what the
 * checkpoint counts, and that a resent request id never edits twice.
 */
class CommitsTest {
    private final FakeWorld world = new FakeWorld("world");
    private final CheckpointStore store = new MemoryHistory(200).store("world", "main");

    /** Cells and reads as {@code {x, y, z, state_index}}. */
    private static CommitRequest request(String requestId, List<String> states, int[][] cells, int[][] reads,
            Map<Integer, JsonObject> data) {
        return new CommitRequest("main", requestId, "run", "wall.py", List.of(1, 2, 3), states, list(cells), data, list(reads));
    }

    private static CommitRequest request(List<String> states, int[][] cells, int[][] reads) {
        return request(UUID.randomUUID().toString(), states, cells, reads, Map.of());
    }

    private static CellList list(int[][] cells) {
        CellList list = new CellList();
        for (int[] cell : cells) list.add(cell[0], cell[1], cell[2], cell[3]);
        return list;
    }

    private Checkpoint commit(CommitRequest request) {
        return Commits.commit(world, store, request, () -> Instant.parse("2026-11-16T06:31:00.750Z"));
    }

    private ProtocolError refused(CommitRequest request) {
        return assertThrows(ProtocolError.class, () -> commit(request));
    }

    @Test
    void theCheckpointCountsChangedCellsTheirBoxAndTheirBlockIds() {
        world.set(0, 70, 0, "minecraft:cave_air");
        world.set(1, 70, 0, "minecraft:void_air");
        world.set(2, 70, 0, "minecraft:water");
        world.set(4, 70, 0, "minecraft:oak_planks");
        String stairs = "minecraft:oak_stairs[facing=north,half=bottom,shape=straight,waterlogged=false]";
        Checkpoint checkpoint = commit(request(List.of("minecraft:stone", stairs, "minecraft:oak_planks"), new int[][] {
                {0, 70, 0, 0},   // cave air, counts as air
                {1, 70, 0, 0},   // void air, counts as air
                {2, 70, 0, 1},   // water is replaced
                {3, 70, 5, 1},   // air
                {-2, -10, 0, 1}, // stone underground is replaced
                {4, 70, 0, 2},   // already oak planks: not placed
        }, new int[0][]));
        assertEquals("cp-1", checkpoint.id());
        assertEquals("main", checkpoint.branch());
        assertEquals("run", checkpoint.kind());
        assertEquals("wall.py", checkpoint.label());
        assertEquals(List.of(1, 2, 3), checkpoint.origin());
        assertEquals("2026-11-16T06:31:00Z", checkpoint.time());
        assertEquals(5, checkpoint.placed());
        assertEquals(2, checkpoint.replaced());
        assertEquals(List.of(-2, -10, 0, 3, 70, 5), checkpoint.box());
        assertEquals(new TreeMap<>(Map.of("minecraft:stone", 2, "minecraft:oak_stairs", 3)), checkpoint.palette());
        assertEquals(stairs, world.stateAt(3, 70, 5));
        assertEquals(5, store.changes("cp-1").size());
    }

    @Test
    void aCommitThatChangesNothingRecordsNothingSoRedoStillWorksAndNoIdIsUsed() {
        assertEquals("cp-1", commit(request(List.of("minecraft:stone"), new int[][] {{0, 70, 0, 0}}, new int[0][])).id());
        HistoryOps.undo(world, store, "main", JsonParser.parseString("{\"count\":1}").getAsJsonObject());
        assertEquals("minecraft:air", world.stateAt(0, 70, 0));

        // Air where there is air, and a read that holds: nothing changes.
        CommitRequest empty = request(List.of("minecraft:air"), new int[][] {{0, 70, 0, 0}}, new int[][] {{1, 70, 0, 0}});
        assertNull(commit(empty));
        assertNull(store.find(empty.request_id()));
        assertEquals(List.of(), store.checkpoints());
        assertEquals(List.of("cp-1"), store.undone().stream().map(Checkpoint::id).toList());

        HistoryOps.redo(world, store, "main", JsonParser.parseString("{\"count\":1}").getAsJsonObject());
        assertEquals("minecraft:stone", world.stateAt(0, 70, 0));
        assertEquals("cp-2", commit(request(List.of("minecraft:dirt"), new int[][] {{0, 70, 0, 0}}, new int[0][])).id());
    }

    @Test
    void aPositionGivenTwiceKeepsItsLastEntryAndItsData() {
        String banner = "minecraft:white_banner[rotation=0]";
        JsonObject patterns = JsonParser.parseString("{\"patterns\":[]}").getAsJsonObject();
        Checkpoint checkpoint = commit(request(UUID.randomUUID().toString(), List.of("minecraft:stone", banner),
                new int[][] {{0, 70, 0, 1}, {0, 70, 0, 0}, {1, 70, 0, 0}, {1, 70, 0, 1}}, new int[0][],
                Map.of(0, patterns, 3, patterns)));
        assertEquals(2, checkpoint.placed());
        assertEquals("minecraft:stone", world.stateAt(0, 70, 0));
        assertEquals(banner, world.stateAt(1, 70, 0));
        assertEquals(patterns, world.dataAt(1, 70, 0));
    }

    @Test
    void aSignCommitsAndReadsBackAndBadSignTextIsRefusedAtItsCell() {
        String sign = "minecraft:oak_wall_sign[facing=north,waterlogged=false]";
        JsonObject text = JsonParser.parseString("{\"front\":{\"lines\":[\"Shop\",\"\",\"\",\"\"],\"color\":\"red\",\"glowing\":true},"
                + "\"back\":{\"lines\":[\"\",\"\",\"\",\"\"],\"color\":\"black\",\"glowing\":false},\"waxed\":true}").getAsJsonObject();
        commit(request(UUID.randomUUID().toString(), List.of(sign), new int[][] {{0, 70, 0, 0}}, new int[0][], Map.of(0, text)));
        JsonObject read = world.readSections(List.of(new SectionPos(0, 4, 0))).getFirst().data().get(SectionContent.cellIndex(0, 70, 0))
                .getAsJsonObject();
        JsonObject expected = text.deepCopy();
        expected.addProperty("powered", false);
        assertEquals(expected, read);
        // Read back and committed unchanged: nothing changes.
        assertNull(commit(request(UUID.randomUUID().toString(), List.of(sign), new int[][] {{0, 70, 0, 0}}, new int[0][], Map.of(0, read))));
        JsonObject styled = text.deepCopy();
        styled.getAsJsonObject("back").getAsJsonArray("lines").set(0, JsonParser.parseString("{\"text\":\"x\"}"));
        ProtocolError failure = refused(request(UUID.randomUUID().toString(), List.of(sign), new int[][] {{3, 70, 0, 0}}, new int[0][],
                Map.of(0, styled)));
        assertEquals("invalid_data", failure.code());
        assertEquals("Invalid block-entity data at [3, 70, 0]: Line 1 of back must be a plain string.", failure.getMessage());
        assertEquals("minecraft:air", world.stateAt(3, 70, 0));
    }

    @Test
    void aReadThatNoLongerHoldsNamesTheFirstSuchPositionAndChangesNothing() {
        world.set(5, 70, 5, "minecraft:dirt");
        world.set(6, 70, 5, "minecraft:dirt");
        ProtocolError failure = refused(request(List.of("minecraft:stone", "minecraft:air"),
                new int[][] {{0, 70, 0, 0}}, new int[][] {{0, 69, 0, 1}, {5, 70, 5, 1}, {6, 70, 5, 1}}));
        assertEquals("world_changed", failure.code());
        assertEquals("The world changed at [5, 70, 5] since the script read it; nothing was changed, run the script again.",
                failure.getMessage());
        assertEquals("minecraft:air", world.stateAt(0, 70, 0));
        // Nothing recorded, so the next checkpoint is still cp-1.
        assertEquals("cp-1", commit(request(List.of("minecraft:stone"), new int[][] {{0, 70, 0, 0}}, new int[0][])).id());
    }

    @Test
    void invalidCellsAreRefusedBeforeAnythingIsWritten() {
        record Case(CommitRequest request, String code, String message) {}
        for (Case each : List.of(
                new Case(request(List.of("minecraft:stone"), new int[][] {{0, 70, 0, 0}, {1, 70, 0, 1}}, new int[0][]),
                        "invalid_params", "params.cells[1] uses state index 1, but states has 1 entries."),
                new Case(request(List.of("minecraft:stone"), new int[][] {{0, 70, 0, 0}}, new int[][] {{0, 70, 0, -1}}),
                        "invalid_params", "params.reads[0] uses state index -1, but states has 1 entries."),
                new Case(request(List.of("minecraft:stone"), new int[][] {{0, 70, 0, 0}, {0, 320, 0, 0}}, new int[0][]),
                        "outside_world", "The cell at [0, 320, 0] is outside the world height (-64 to 319)."),
                new Case(request(List.of("minecraft:stone"), new int[][] {{0, 70, 0, 0}}, new int[][] {{0, -65, 0, 0}}),
                        "outside_world", "The cell at [0, -65, 0] is outside the world height (-64 to 319)."),
                new Case(request(List.of("minecraft:stone"), new int[][] {{30_000_000, 70, 0, 0}}, new int[0][]),
                        "outside_world", "The cell at [30000000, 70, 0] is outside the world border (x and z within 29999984)."),
                new Case(request(List.of("minecraft:stone", "stone"), new int[][] {{0, 70, 0, 0}, {4, 70, 4, 1}}, new int[0][]),
                        "invalid_state", "Unknown block state at [4, 70, 4]: stone; use a state from the catalog."),
                new Case(request(UUID.randomUUID().toString(), List.of("minecraft:stone"), new int[][] {{0, 70, 0, 0}},
                        new int[0][], Map.of(0, new JsonObject())),
                        "invalid_data", "Invalid block-entity data at [0, 70, 0]: data is only taken by banners, heads,"
                                + " shelves, chiseled bookshelves and signs."),
                new Case(request(UUID.randomUUID().toString(), List.of("minecraft:stone"), new int[][] {{0, 70, 0, 0}},
                        new int[0][], Map.of(1, new JsonObject())),
                        "invalid_params", "params.data names cell 1, but cells has 1 entries."))) {
            ProtocolError failure = refused(each.request());
            assertEquals(each.code(), failure.code(), each.message());
            assertEquals(each.message(), failure.getMessage());
            assertEquals("minecraft:air", world.stateAt(0, 70, 0), each.message());
        }
    }

    @Test
    void aResentRequestIdReturnsItsCheckpointWithoutASecondEdit() {
        String id = UUID.randomUUID().toString();
        Checkpoint first = commit(request(id, List.of("minecraft:stone"), new int[][] {{0, 70, 0, 0}}, new int[0][], Map.of()));
        world.set(0, 70, 0, "minecraft:dirt");
        // Resent, even with a read that no longer holds: the stored checkpoint, and the dirt stays.
        Checkpoint again = commit(request(id, List.of("minecraft:stone", "minecraft:air"), new int[][] {{0, 70, 0, 0}},
                new int[][] {{0, 70, 0, 1}}, Map.of()));
        assertSame(first, again);
        assertEquals("minecraft:dirt", world.stateAt(0, 70, 0));
        assertEquals("cp-2", commit(request(List.of("minecraft:stone"), new int[][] {{0, 70, 0, 0}}, new int[0][])).id());
    }

    @Test
    void dataReadFromASectionCommitsWithOnlyItsWrittenFields() {
        String banner = "minecraft:white_banner[rotation=0]";
        JsonObject read = JsonParser.parseString("{\"clientSnbt\":\"{patterns:[]}\",\"powered\":false,"
                + "\"patterns\":[[\"minecraft:stripe_top\",\"red\"]]}").getAsJsonObject();
        JsonObject chest = JsonParser.parseString("{\"clientSnbt\":\"{}\",\"powered\":true,"
                + "\"animation\":{\"kind\":\"chest\",\"openTarget\":false}}").getAsJsonObject();
        commit(request(UUID.randomUUID().toString(), List.of(banner, "minecraft:chest[facing=north]"),
                new int[][] {{0, 70, 0, 0}, {1, 70, 0, 1}}, new int[0][], Map.of(0, read, 1, chest)));
        assertEquals(JsonParser.parseString("{\"patterns\":[[\"minecraft:stripe_top\",\"red\"]]}"), world.dataAt(0, 70, 0));
        // A chest's data is all shown fields, so it commits as a plain chest; the in-memory world refuses data on one.
        assertNull(world.dataAt(1, 70, 0));
    }
}
