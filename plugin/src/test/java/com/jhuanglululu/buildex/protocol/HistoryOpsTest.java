package com.jhuanglululu.buildex.protocol;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;

import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import com.jhuanglululu.buildex.fake.FakeWorld;
import com.jhuanglululu.buildex.history.CheckpointStore;
import com.jhuanglululu.buildex.history.MemoryHistory;
import com.jhuanglululu.buildex.world.CellList;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import org.junit.jupiter.api.Test;

/** {@code log}, {@code diff} and {@code undo} over checkpoints made by real commits to the in-memory world. */
class HistoryOpsTest {
    private static final String STONE = "minecraft:stone", DIRT = "minecraft:dirt", AIR = "minecraft:air";
    private static final String BANNER = "minecraft:white_banner[rotation=0]";
    private final FakeWorld world = new FakeWorld("world");
    private final CheckpointStore store = new MemoryHistory(200).store("world", "main");

    /** Each cell is {@code {x, y, z}}, all set to {@code state}. */
    private String commit(String state, Map<Integer, JsonObject> data, int[]... cells) {
        CellList list = new CellList();
        for (int[] cell : cells) list.add(cell[0], cell[1], cell[2], 0);
        CommitRequest request = new CommitRequest("main", UUID.randomUUID().toString(), "run", "a.py", List.of(0, 0, 0),
                List.of(state), list, data, new CellList());
        return Commits.commit(world, store, request, () -> Instant.EPOCH).id();
    }

    private String commit(String state, int[]... cells) { return commit(state, Map.of(), cells); }

    private static JsonObject params(String json) { return JsonParser.parseString(json).getAsJsonObject(); }

    private static JsonElement json(Object result) { return Json.GSON.toJsonTree(result); }

    private JsonElement undo(String params) { return json(HistoryOps.undo(world, store, "main", params(params))); }

    private ProtocolError undoRefused(String params) {
        return assertThrows(ProtocolError.class, () -> HistoryOps.undo(world, store, "main", params(params)));
    }

    @Test
    void undoPutsBackCellsStillHoldingTheAfterStateWithTheirDataAndListsTheRest() {
        JsonObject patterns = params("{\"patterns\":[{\"pattern\":\"minecraft:stripe_top\",\"color\":\"red\"}]}");
        commit(BANNER, Map.of(0, patterns), new int[] {0, 70, 0});
        commit(STONE, new int[] {0, 70, 0}, new int[] {1, 70, 0}, new int[] {2, 70, 0}, new int[] {3, 70, 0});
        world.set(2, 70, 0, DIRT);

        assertEquals(params("{\"undone\":[\"cp-2\"],\"restored\":3,\"skipped\":{\"items\":[{\"at\":[2,70,0],"
                + "\"expected\":\"minecraft:stone\",\"found\":\"minecraft:dirt\"}],\"total\":1},\"box\":[0,70,0,3,70,0]}"),
                undo("{\"count\":1,\"expected\":[\"cp-2\"]}"));
        assertEquals(BANNER, world.stateAt(0, 70, 0));
        assertEquals(patterns, world.dataAt(0, 70, 0));
        assertEquals(AIR, world.stateAt(1, 70, 0));
        assertEquals(DIRT, world.stateAt(2, 70, 0));
        assertEquals(List.of("cp-1"), store.checkpoints().stream().map(c -> c.id()).toList());
    }

    @Test
    void undoListsAtMostFiftySkippedCellsAndCountsThemAll() {
        int[][] cells = new int[60][];
        for (int i = 0; i < 60; i++) cells[i] = new int[] {i, 70, 0};
        commit(STONE, cells);
        for (int i = 0; i < 60; i++) world.set(i, 70, 0, DIRT);
        JsonObject result = undo("{\"count\":1}").getAsJsonObject();
        assertEquals(0, result.get("restored").getAsInt());
        assertEquals(JsonParser.parseString("null"), result.get("box"));
        assertEquals(60, result.getAsJsonObject("skipped").get("total").getAsInt());
        assertEquals(50, result.getAsJsonObject("skipped").getAsJsonArray("items").size());
    }

    @Test
    void undoingSeveralGoesNewestFirstAndCountsACellOnce() {
        commit(STONE, new int[] {5, 70, 5});
        commit(DIRT, new int[] {5, 70, 5}, new int[] {6, 70, 5});
        JsonObject result = undo("{\"count\":2,\"expected\":[\"cp-2\",\"cp-1\"]}").getAsJsonObject();
        assertEquals(JsonParser.parseString("[\"cp-2\",\"cp-1\"]"), result.get("undone"));
        assertEquals(2, result.get("restored").getAsInt());
        assertEquals(0, result.getAsJsonObject("skipped").get("total").getAsInt());
        assertEquals(AIR, world.stateAt(5, 70, 5));
        assertEquals(List.of(), store.checkpoints());
    }

    @Test
    void undoRefusesBeforeChangingAnythingWhenTheLogIsNotAsExpected() {
        commit(STONE, new int[] {0, 70, 0});
        commit(DIRT, new int[] {1, 70, 0});
        assertEquals("history_changed", undoRefused("{\"count\":1,\"expected\":[\"cp-1\"]}").code());
        assertEquals("history_changed", undoRefused("{\"count\":2,\"expected\":[\"cp-2\"]}").code());
        ProtocolError tooMany = undoRefused("{\"count\":3}");
        assertEquals("not_enough_checkpoints", tooMany.code());
        assertEquals("The branch main has 2 checkpoints; undo at most that many.", tooMany.getMessage());
        assertEquals(STONE, world.stateAt(0, 70, 0));
        assertEquals(DIRT, world.stateAt(1, 70, 0));
        assertEquals(2, store.checkpoints().size());
    }

    @Test
    void logAndDiffArePagedAndDiffDefaultsToTheNewest() {
        commit(STONE, new int[] {0, 70, 0});
        commit(STONE, new int[] {1, 70, 0});
        commit(DIRT, new int[] {2, 70, 0}, new int[] {3, 70, 0}, new int[] {4, 70, 0});

        JsonObject log = json(HistoryOps.log(store, params("{\"page\":2,\"limit\":2}"))).getAsJsonObject();
        assertEquals(3, log.get("total").getAsInt());
        assertEquals(1, log.getAsJsonArray("items").size());
        assertEquals("cp-1", log.getAsJsonArray("items").get(0).getAsJsonObject().get("id").getAsString());
        JsonObject first = json(HistoryOps.log(store, params("{}"))).getAsJsonObject();
        assertEquals(3, first.getAsJsonArray("items").size());
        assertEquals("cp-3", first.getAsJsonArray("items").get(0).getAsJsonObject().get("id").getAsString());

        JsonObject diff = json(HistoryOps.diff(store, "main", params("{\"page\":2,\"limit\":2}"))).getAsJsonObject();
        assertEquals("cp-3", diff.getAsJsonObject("checkpoint").get("id").getAsString());
        assertEquals(3, diff.get("total").getAsInt());
        assertEquals(JsonParser.parseString("[{\"at\":[4,70,0],\"before\":\"minecraft:air\",\"after\":\"minecraft:dirt\"}]"),
                diff.get("items"));
        JsonObject older = json(HistoryOps.diff(store, "main", params("{\"checkpoint\":\"cp-1\"}"))).getAsJsonObject();
        assertEquals(JsonParser.parseString("[{\"at\":[0,70,0],\"before\":\"minecraft:air\",\"after\":\"minecraft:stone\"}]"),
                older.get("items"));

        undo("{\"count\":1}");
        ProtocolError gone = assertThrows(ProtocolError.class,
                () -> HistoryOps.diff(store, "main", params("{\"checkpoint\":\"cp-3\"}")));
        assertEquals("checkpoint_not_found", gone.code());
    }
}
