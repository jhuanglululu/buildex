package com.jhuanglululu.buildex.protocol;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;

import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import com.jhuanglululu.buildex.fake.FakeWorld;
import com.jhuanglululu.buildex.history.Checkpoint;
import com.jhuanglululu.buildex.history.CheckpointStore;
import com.jhuanglululu.buildex.history.MemoryHistory;
import com.jhuanglululu.buildex.world.CellList;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import org.junit.jupiter.api.Test;

/** {@code log}, {@code diff}, {@code undo} and {@code redo} over checkpoints made by real commits to the in-memory world. */
class HistoryOpsTest {
    private static final String STONE = "minecraft:stone", DIRT = "minecraft:dirt", AIR = "minecraft:air";
    private static final String BANNER = "minecraft:white_banner[rotation=0]";
    private static final String CHEST = "minecraft:chest[facing=north,type=single,waterlogged=false]";
    private static final JsonObject PATTERNS = params("{\"patterns\":[{\"pattern\":\"minecraft:stripe_top\",\"color\":\"red\"}]}");
    private static final JsonObject APPLES = params("{\"Items\":[{\"Slot\":0,\"id\":\"minecraft:apple\",\"count\":3}]}");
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

    private JsonObject undo(String params) { return json(HistoryOps.undo(world, store, "main", params(params))).getAsJsonObject(); }

    private JsonObject redo(String params) { return json(HistoryOps.redo(world, store, "main", params(params))).getAsJsonObject(); }

    private ProtocolError undoRefused(String params) {
        return assertThrows(ProtocolError.class, () -> HistoryOps.undo(world, store, "main", params(params)));
    }

    private ProtocolError redoRefused(String params) {
        return assertThrows(ProtocolError.class, () -> HistoryOps.redo(world, store, "main", params(params)));
    }

    private List<String> log() { return store.checkpoints().stream().map(Checkpoint::id).toList(); }

    /** States and data of the cells {@code (x, 70, 0)} for x from 0 to 4. */
    private String row() {
        StringBuilder row = new StringBuilder();
        for (int x = 0; x < 5; x++) row.append(world.stateAt(x, 70, 0)).append(' ').append(world.dataAt(x, 70, 0)).append('\n');
        return row.toString();
    }

    @Test
    void undoWritesBackEveryCellListingTheOnesItOverrodeAndRedoPutsThemBack() {
        commit(BANNER, Map.of(0, PATTERNS), new int[] {0, 70, 0});
        commit(STONE, new int[] {0, 70, 0}, new int[] {1, 70, 0}, new int[] {2, 70, 0}, new int[] {3, 70, 0});
        world.set(2, 70, 0, CHEST, APPLES); // a player's chest
        world.set(3, 70, 0, AIR);           // already back to its before state
        String beforeUndo = row();

        assertEquals(params("{\"undone\":[\"cp-2\"],\"restored\":3,\"overridden\":{\"items\":[{\"at\":[2,70,0],"
                + "\"found\":\"" + CHEST + "\"}],\"total\":1},\"skipped\":{\"items\":[],\"total\":0},\"box\":[0,70,0,2,70,0]}"),
                undo("{\"count\":1,\"expected\":[\"cp-2\"]}"));
        assertEquals(BANNER, world.stateAt(0, 70, 0));
        assertEquals(PATTERNS, world.dataAt(0, 70, 0));
        assertEquals(AIR, world.stateAt(1, 70, 0));
        assertEquals(AIR, world.stateAt(2, 70, 0));
        assertNull(world.dataAt(2, 70, 0));
        assertEquals(List.of("cp-1"), log());
        assertEquals(1, json(HistoryOps.log(store, params("{}"))).getAsJsonObject().get("redoable").getAsInt());

        assertEquals(params("{\"redone\":[\"cp-2\"],\"restored\":3,\"overridden\":{\"items\":[],\"total\":0},"
                + "\"skipped\":{\"items\":[],\"total\":0},\"box\":[0,70,0,2,70,0]}"), redo("{\"count\":1}"));
        assertEquals(beforeUndo, row());
        assertEquals(List.of("cp-2", "cp-1"), log());
        assertEquals(0, json(HistoryOps.log(store, params("{}"))).getAsJsonObject().get("redoable").getAsInt());
    }

    @Test
    void redoOverridesACellChangedSinceTheUndoAndAnotherUndoPutsThatBlockBack() {
        commit(STONE, new int[] {0, 70, 0}, new int[] {1, 70, 0});
        undo("{\"count\":1}");
        world.set(1, 70, 0, CHEST, APPLES);
        String beforeRedo = row();

        assertEquals(params("{\"redone\":[\"cp-1\"],\"restored\":2,\"overridden\":{\"items\":[{\"at\":[1,70,0],"
                + "\"found\":\"" + CHEST + "\"}],\"total\":1},\"skipped\":{\"items\":[],\"total\":0},\"box\":[0,70,0,1,70,0]}"),
                redo("{\"count\":1}"));
        assertEquals(STONE, world.stateAt(1, 70, 0));
        // The chest is the cell's before now, so the next undo restores it with its items and overrides nothing.
        JsonObject undone = undo("{\"count\":1}");
        assertEquals(2, undone.get("restored").getAsInt());
        assertEquals(0, undone.getAsJsonObject("overridden").get("total").getAsInt());
        assertEquals(beforeRedo, row());
    }

    @Test
    void keepLeavesChangedCellsAloneAndListsThemOnUndoAndRedo() {
        commit(STONE, new int[] {0, 70, 0}, new int[] {1, 70, 0});
        world.set(1, 70, 0, DIRT);
        assertEquals(params("{\"undone\":[\"cp-1\"],\"restored\":1,\"overridden\":{\"items\":[],\"total\":0},\"skipped\":"
                + "{\"items\":[{\"at\":[1,70,0],\"expected\":\"minecraft:stone\",\"found\":\"minecraft:dirt\"}],\"total\":1},"
                + "\"box\":[0,70,0,0,70,0]}"), undo("{\"count\":1,\"keep\":true}"));
        assertEquals(DIRT, world.stateAt(1, 70, 0));

        world.set(0, 70, 0, DIRT);
        assertEquals(params("{\"redone\":[\"cp-1\"],\"restored\":0,\"overridden\":{\"items\":[],\"total\":0},\"skipped\":"
                + "{\"items\":[{\"at\":[0,70,0],\"expected\":\"minecraft:air\",\"found\":\"minecraft:dirt\"}],\"total\":1},"
                + "\"box\":null}"), redo("{\"count\":1,\"keep\":true}"));
        assertEquals(DIRT, world.stateAt(0, 70, 0));
        assertEquals(List.of("cp-1"), log());
    }

    @Test
    void atMostFiftyCellsAreListedAndAllAreCounted() {
        int[][] cells = new int[60][];
        for (int i = 0; i < 60; i++) cells[i] = new int[] {i, 70, 0};
        commit(STONE, cells);
        for (int i = 0; i < 60; i++) world.set(i, 70, 0, DIRT);
        JsonObject kept = undo("{\"count\":1,\"keep\":true}");
        assertEquals(0, kept.get("restored").getAsInt());
        assertEquals(JsonParser.parseString("null"), kept.get("box"));
        assertEquals(60, kept.getAsJsonObject("skipped").get("total").getAsInt());
        assertEquals(50, kept.getAsJsonObject("skipped").getAsJsonArray("items").size());

        redo("{\"count\":1}");
        JsonObject overridden = undo("{\"count\":1}");
        assertEquals(60, overridden.get("restored").getAsInt());
        assertEquals(60, overridden.getAsJsonObject("overridden").get("total").getAsInt());
        assertEquals(50, overridden.getAsJsonObject("overridden").getAsJsonArray("items").size());
        assertEquals(JsonParser.parseString("[0,70,0,59,70,0]"), overridden.get("box"));
    }

    @Test
    void undoingSeveralGoesNewestFirstAndRedoGoesBackInOrder() {
        commit(STONE, new int[] {5, 70, 5});
        commit(DIRT, new int[] {5, 70, 5}, new int[] {6, 70, 5});
        JsonObject result = undo("{\"count\":2,\"expected\":[\"cp-2\",\"cp-1\"]}");
        assertEquals(JsonParser.parseString("[\"cp-2\",\"cp-1\"]"), result.get("undone"));
        assertEquals(2, result.get("restored").getAsInt(), "a cell written by both counts once");
        assertEquals(0, result.getAsJsonObject("overridden").get("total").getAsInt());
        assertEquals(AIR, world.stateAt(5, 70, 5));
        assertEquals(List.of(), log());

        assertEquals(JsonParser.parseString("[\"cp-1\"]"), redo("{\"count\":1}").get("redone"));
        assertEquals(STONE, world.stateAt(5, 70, 5));
        assertEquals(JsonParser.parseString("[\"cp-2\"]"), redo("{\"count\":1}").get("redone"));
        assertEquals(DIRT, world.stateAt(5, 70, 5));
        assertEquals(DIRT, world.stateAt(6, 70, 5));
        assertEquals(List.of("cp-2", "cp-1"), log());
    }

    @Test
    void aNewCommitEndsRedo() {
        commit(STONE, new int[] {0, 70, 0});
        commit(STONE, new int[] {1, 70, 0});
        undo("{\"count\":2}");
        ProtocolError tooMany = redoRefused("{\"count\":3}");
        assertEquals("nothing_to_redo", tooMany.code());
        assertEquals("The branch main has 2 undone checkpoints to redo; redo at most that many.", tooMany.getMessage());
        commit(DIRT, new int[] {2, 70, 0});
        ProtocolError none = redoRefused("{\"count\":1}");
        assertEquals("nothing_to_redo", none.code());
        assertEquals("The branch main has no undone checkpoints to redo.", none.getMessage());
        assertEquals(0, json(HistoryOps.log(store, params("{}"))).getAsJsonObject().get("redoable").getAsInt());
        assertEquals(AIR, world.stateAt(0, 70, 0));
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
        assertEquals(2, json(HistoryOps.log(store, params("{}"))).getAsJsonObject().get("total").getAsInt());
    }
}
