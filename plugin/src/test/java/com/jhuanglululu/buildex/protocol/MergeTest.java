package com.jhuanglululu.buildex.protocol;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;

import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import com.jhuanglululu.buildex.fake.FakeWorld;
import com.jhuanglululu.buildex.history.Checkpoint;
import com.jhuanglululu.buildex.history.MemoryHistory;
import com.jhuanglululu.buildex.worktree.Entry;
import com.jhuanglululu.buildex.worktree.Worktree;
import com.jhuanglululu.buildex.worktree.Worktrees;
import com.jhuanglululu.buildex.world.CellList;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import org.junit.jupiter.api.Test;

/** Conflicts, yield, sync and merge between worktrees and the in-memory world, as the operations run them. */
class MergeTest {
    private static final String STONE = "minecraft:stone",
        DIRT = "minecraft:dirt",
        AIR = "minecraft:air";
    private static final String PLANKS = "minecraft:oak_planks",
        BANNER = "minecraft:white_banner[rotation=0]";
    private static final JsonObject RED =
        params("{\"patterns\":[{\"pattern\":\"minecraft:stripe_top\",\"color\":\"red\"}]}");
    private static final JsonObject BLUE =
        params("{\"patterns\":[{\"pattern\":\"minecraft:stripe_top\",\"color\":\"blue\"}]}");
    private final FakeWorld main = new FakeWorld("world");
    private final MemoryHistory history = new MemoryHistory(200);
    private final Worktrees worktrees = new Worktrees(null, history, (problem, cause) -> {
        throw new AssertionError(problem, cause);
    });

    private static JsonObject params(String json) {
        return JsonParser.parseString(json).getAsJsonObject();
    }

    private static JsonObject json(Object result) {
        return Json.GSON.toJsonTree(result).getAsJsonObject();
    }

    private Checkpoint commit(
        String branch,
        String state,
        Map<Integer, JsonObject> data,
        int[]... cells
    ) {
        CellList list = new CellList();
        for (int[] cell : cells)
            list.add(cell[0], cell[1], cell[2], 0);
        CommitRequest request = new CommitRequest(
            branch,
            UUID.randomUUID().toString(),
            "run",
            "a.py",
            List.of(0, 0, 0),
            List.of(state),
            list,
            data,
            new CellList()
        );
        return WorktreeOps.commit(worktrees, history, main, request, () -> Instant.EPOCH);
    }

    private Checkpoint commit(String branch, String state, int[]... cells) {
        return commit(branch, state, Map.of(), cells);
    }

    private JsonObject conflicts(String a, String b, String paging) {
        return json(WorktreeOps.conflicts(
            worktrees,
            main,
            params("{\"a\":\"" + a + "\",\"b\":\"" + b + "\"" + paging + "}")
        ));
    }

    /** {@code box} is JSON, or null to leave it out. */
    private JsonObject yieldTo(String name, String to, String box) {
        return json(WorktreeOps.yieldTo(
            worktrees,
            history,
            main,
            params(
                "{\"name\":\""
                    + name
                    + "\",\"to\":\""
                    + to
                    + "\""
                    + (box == null ? "" : ",\"box\":" + box)
                    + "}"
            ),
            () -> Instant.EPOCH
        ));
    }

    private JsonObject merge(String name, String requestId) {
        return json(WorktreeOps.merge(
            worktrees,
            history,
            main,
            params("{\"name\":\"" + name + "\",\"request_id\":\"" + requestId + "\"}"),
            () -> Instant.EPOCH
        ));
    }

    private JsonObject undo(String branch) {
        HistoryOps.Hooks hooks = branch.equals("main")
            ? WorktreeOps.mainHooks(worktrees, main)
            : WorktreeOps.worktreeHooks(worktree(branch));
        return json(HistoryOps.undo(
            Branches.view(worktrees, main, branch),
            history.store("world", branch),
            branch,
            params("{\"count\":1}"),
            hooks
        ));
    }

    private JsonObject redo(String branch) {
        HistoryOps.Hooks hooks = branch.equals("main")
            ? WorktreeOps.mainHooks(worktrees, main)
            : WorktreeOps.worktreeHooks(worktree(branch));
        return json(HistoryOps.redo(
            Branches.view(worktrees, main, branch),
            history.store("world", branch),
            branch,
            params("{\"count\":1}"),
            hooks
        ));
    }

    private Worktree worktree(String name) {
        return worktrees.get("world", name);
    }

    @Test
    void aConflictWithMainIsACellWhereMainHoldsNeitherTheBaseNorTheWorktreesBlock() {
        main.set(2, 70, 0, DIRT);
        worktrees.create("world", "w");
        commit(
            "w",
            STONE,
            new int[] {-1, 71, 0},
            new int[] {0, 70, 0},
            new int[] {1, 70, 0},
            new int[] {2, 70, 0},
            new int[] {3, 70, 0}
        );
        commit("w", DIRT, new int[] {2, 70, 0}); // back to its base
        main.set(-1, 71, 0, PLANKS);
        main.set(0, 70, 0, DIRT);
        main.set(1, 70, 0, STONE); // main already holds the worktree's block: no conflict
        main.set(2, 70, 0, PLANKS); // the entry equals its base, and main moved away from both

        assertEquals(
            params(
                "{\"items\":[{\"at\":[-1,71,0],\"a\":\"minecraft:stone\",\"b\":\"minecraft:oak_planks\",\"base\":\"minecraft:air\"},"
                    + "{\"at\":[0,70,0],\"a\":\"minecraft:stone\",\"b\":\"minecraft:dirt\",\"base\":\"minecraft:air\"},"
                    + "{\"at\":[2,70,0],\"a\":\"minecraft:dirt\",\"b\":\"minecraft:oak_planks\",\"base\":\"minecraft:dirt\"}],"
                    + "\"total\":3,\"box\":[-1,70,0,2,71,0]}"
            ),
            conflicts("w", "main", "")
        );
        assertEquals(
            params(
                "{\"items\":[{\"at\":[2,70,0],\"a\":\"minecraft:oak_planks\",\"b\":\"minecraft:dirt\",\"base\":\"minecraft:dirt\"}],"
                    + "\"total\":3,\"box\":[-1,70,0,2,71,0]}"
            ),
            conflicts("main", "w", ",\"page\":2,\"limit\":2")
        );
        assertEquals(
            "invalid_params",
            assertThrows(ProtocolError.class, () -> conflicts("w", "w", "")).code()
        );
        assertEquals(
            "worktree_not_found",
            assertThrows(ProtocolError.class, () -> conflicts("w", "nope", "")).code()
        );
    }

    @Test
    void twoWorktreesConflictWhereBothWroteDifferentBlocks() {
        worktrees.create("world", "w1");
        worktrees.create("world", "w2");
        commit("w1", STONE, new int[] {0, 70, 0}, new int[] {1, 70, 0}, new int[] {2, 70, 0});
        commit("w2", DIRT, new int[] {0, 70, 0});
        commit("w2", STONE, new int[] {1, 70, 0});
        commit("w1", BANNER, Map.of(0, RED), new int[] {3, 70, 0});
        commit("w2", BANNER, Map.of(0, BLUE), new int[] {3, 70, 0});
        assertEquals(
            params(
                "{\"items\":[{\"at\":[0,70,0],\"a\":\"minecraft:dirt\",\"b\":\"minecraft:stone\"},"
                    + "{\"at\":[3,70,0],\"a\":\""
                    + BANNER
                    + "\",\"b\":\""
                    + BANNER
                    + "\"}],\"total\":2,\"box\":[0,70,0,3,70,0]}"
            ),
            conflicts("w2", "w1", "")
        );
    }

    @Test
    void yieldDropsTheConflictingEntriesInTheBoxAsACheckpointThatUndoAndRedoFollow() {
        worktrees.create("world", "w");
        commit("w", STONE, new int[] {0, 70, 0}, new int[] {5, 70, 0}, new int[] {1, 70, 0});
        main.set(0, 70, 0, DIRT);
        main.set(5, 70, 0, DIRT);
        Entry entry = worktree("w").overlay().get(0, 70, 0);

        assertEquals(params("{\"dropped\":0}"), yieldTo("w", "main", "[10,60,10,20,80,20]"));
        assertEquals(1, history.store("world", "w").checkpoints().size());
        JsonObject yielded = yieldTo("w", "main", "[2,80,2,-2,60,-2]");
        assertEquals(1, yielded.get("dropped").getAsInt());
        JsonObject checkpoint = yielded.getAsJsonObject("checkpoint");
        assertEquals("yield", checkpoint.get("kind").getAsString());
        assertEquals("main", checkpoint.get("label").getAsString());
        assertEquals("w", checkpoint.get("branch").getAsString());
        assertEquals(1, checkpoint.get("placed").getAsInt());
        assertNull(worktree("w").overlay().get(0, 70, 0));
        assertEquals(2, worktree("w").overlay().size());
        assertEquals(1, conflicts("w", "main", "").get("total").getAsInt());

        undo("w");
        assertEquals(entry, worktree("w").overlay().get(0, 70, 0));
        redo("w");
        assertNull(worktree("w").overlay().get(0, 70, 0));
        assertEquals(DIRT, main.stateAt(0, 70, 0));
    }

    @Test
    void syncMakesMainsBlockTheBaseAndEndsTheConflicts() {
        worktrees.create("world", "w");
        commit("w", STONE, new int[] {0, 70, 0}, new int[] {1, 70, 0}, new int[] {2, 70, 0});
        main.set(0, 70, 0, DIRT);
        main.set(1, 70, 0, PLANKS);
        assertEquals(
            params("{\"updated\":2}"),
            json(WorktreeOps.sync(worktrees, main, params("{\"name\":\"w\"}")))
        );
        assertEquals(0, conflicts("w", "main", "").get("total").getAsInt());
        Entry synced = worktree("w").overlay().get(1, 70, 0);
        assertEquals(STONE, synced.block().state());
        assertEquals(PLANKS, synced.base().state());
        assertEquals(AIR, worktree("w").overlay().get(2, 70, 0).base().state());
        assertEquals(
            1,
            history.store("world", "w").checkpoints().size(),
            "sync is not a checkpoint"
        );
    }

    @Test
    void mergeRefusesWithTheConflictsAndChangesNothing() {
        worktrees.create("world", "w");
        commit("w", STONE, new int[] {0, 70, 0}, new int[] {1, 70, 0});
        main.set(1, 70, 0, DIRT);
        ProtocolError refused =
            assertThrows(ProtocolError.class, () -> merge("w", UUID.randomUUID().toString()));
        assertEquals("conflicts", refused.code());
        assertEquals(
            params(
                "{\"total\":1,\"box\":[1,70,0,1,70,0],\"items\":[{\"at\":[1,70,0],\"a\":\"minecraft:stone\","
                    + "\"b\":\"minecraft:dirt\",\"base\":\"minecraft:air\"}]}"
            ),
            json(refused.details())
        );
        assertEquals(AIR, main.stateAt(0, 70, 0));
        assertEquals(List.of(), history.store("world", "main").checkpoints());
        assertNull(worktree("w").mergedAt());
    }

    @Test
    void mergeWritesWhatMainLacksAndUndoingItOnMainUnmergesTheWorktree() {
        worktrees.create("world", "w");
        commit("w", STONE, new int[] {0, 70, 0}, new int[] {1, 70, 0});
        commit("w", BANNER, Map.of(0, RED), new int[] {2, 70, 0});
        main.set(1, 70, 0, STONE);
        String requestId = UUID.randomUUID().toString();

        JsonObject checkpoint = merge("w", requestId).getAsJsonObject("checkpoint");
        assertEquals("cp-3", checkpoint.get("id").getAsString());
        assertEquals("merge", checkpoint.get("kind").getAsString());
        assertEquals("w", checkpoint.get("label").getAsString());
        assertEquals("main", checkpoint.get("branch").getAsString());
        assertEquals(2, checkpoint.get("placed").getAsInt());
        assertEquals(STONE, main.stateAt(0, 70, 0));
        assertEquals(RED, main.dataAt(2, 70, 0));
        assertEquals("cp-3", worktree("w").mergedAt());
        assertEquals(
            checkpoint,
            merge("w", requestId).getAsJsonObject("checkpoint"),
            "a resent merge returns its checkpoint"
        );
        assertEquals(3, worktree("w").overlay().size(), "the overlay is kept");

        assertEquals(2, undo("main").get("restored").getAsInt());
        assertEquals(AIR, main.stateAt(0, 70, 0));
        assertEquals(AIR, main.stateAt(2, 70, 0));
        assertEquals(STONE, main.stateAt(1, 70, 0));
        assertNull(worktree("w").mergedAt());
        redo("main");
        assertEquals("cp-3", worktree("w").mergedAt());
        assertEquals(STONE, main.stateAt(0, 70, 0));
        assertEquals(
            "nothing_to_merge",
            assertThrows(ProtocolError.class, () -> merge("w", UUID.randomUUID().toString())).code()
        );
        // A worktree commit that changes no cell records nothing and leaves it merged.
        assertNull(commit("w", STONE, new int[] {0, 70, 0}));
        assertEquals("cp-3", worktree("w").mergedAt());

        // A new worktree checkpoint unmerges it, and the next merge writes only the new cell.
        commit("w", DIRT, new int[] {7, 70, 0});
        assertNull(worktree("w").mergedAt());
        JsonObject second = merge("w", UUID.randomUUID().toString()).getAsJsonObject("checkpoint");
        assertEquals(1, second.get("placed").getAsInt());
        assertEquals(JsonParser.parseString("[7,70,0,7,70,0]"), second.get("box"));
        // Undoing the worktree's own checkpoint also unmerges it.
        undo("w");
        assertNull(worktree("w").mergedAt());
    }

    @Test
    void aWorktreeChangedAfterItsMergeMergesAgainAndOnlyLaterChangesOfMainConflict() {
        worktrees.create("world", "w");
        commit("w", STONE, new int[] {0, 70, 0}, new int[] {1, 70, 0}, new int[] {2, 70, 0});
        merge("w", UUID.randomUUID().toString());
        commit("w", DIRT, new int[] {0, 70, 0}, new int[] {1, 70, 0});
        main.set(1, 70, 0, PLANKS);

        JsonObject found = conflicts("w", "main", "");
        assertEquals(1, found.get("total").getAsInt());
        assertEquals(JsonParser.parseString("[1,70,0,1,70,0]"), found.get("box"));
        yieldTo("w", "main", null);
        merge("w", UUID.randomUUID().toString());
        assertEquals(DIRT, main.stateAt(0, 70, 0));
        assertEquals(PLANKS, main.stateAt(1, 70, 0));

        // Undoing both merges leaves the bases as before the first one, so it merges as at first.
        undo("main");
        assertEquals(STONE, main.stateAt(0, 70, 0));
        assertEquals(0, conflicts("w", "main", "").get("total").getAsInt());
        undo("main");
        assertEquals(AIR, main.stateAt(0, 70, 0));
        assertEquals(0, conflicts("w", "main", "").get("total").getAsInt());
        assertEquals(AIR, worktree("w").overlay().get(0, 70, 0).base().state());
        redo("main");
        redo("main");
        assertEquals(DIRT, main.stateAt(0, 70, 0));
        assertEquals(0, conflicts("w", "main", "").get("total").getAsInt());
    }

    @Test
    void undoingAWorktreeCheckpointFromBeforeTheMergeIsCarriedToMainByTheNextMerge() {
        main.set(0, 70, 0, BANNER, RED);
        worktrees.create("world", "w");
        commit("w", STONE, new int[] {0, 70, 0}, new int[] {1, 70, 0});
        merge("w", UUID.randomUUID().toString());

        undo("w");
        assertEquals(0, conflicts("w", "main", "").get("total").getAsInt());
        merge("w", UUID.randomUUID().toString());
        assertEquals(BANNER, main.stateAt(0, 70, 0));
        assertEquals(RED, main.dataAt(0, 70, 0));
        assertEquals(AIR, main.stateAt(1, 70, 0));

        redo("w");
        merge("w", UUID.randomUUID().toString());
        assertEquals(STONE, main.stateAt(0, 70, 0));
        assertEquals(STONE, main.stateAt(1, 70, 0));
    }

    @Test
    void twoOverlappingWorktreesAreResolvedWithYieldAndBothMerged() {
        worktrees.create("world", "w1");
        worktrees.create("world", "w2");
        commit(
            "w1",
            STONE,
            new int[] {0, 70, 0},
            new int[] {1, 70, 0},
            new int[] {2, 70, 0},
            new int[] {3, 70, 0}
        );
        commit(
            "w2",
            DIRT,
            new int[] {2, 70, 0},
            new int[] {3, 70, 0},
            new int[] {4, 70, 0},
            new int[] {5, 70, 0}
        );
        assertEquals(2, conflicts("w1", "w2", "").get("total").getAsInt());
        // Without a box, every conflict is dropped; the origin is the lower corner of the cells dropped.
        JsonObject yielded = yieldTo("w2", "w1", null);
        assertEquals(2, yielded.get("dropped").getAsInt());
        assertEquals(
            JsonParser.parseString("[2,70,0]"),
            yielded.getAsJsonObject("checkpoint").get("origin")
        );
        assertEquals("w1", yielded.getAsJsonObject("checkpoint").get("label").getAsString());
        assertEquals(0, conflicts("w1", "w2", "").get("total").getAsInt());

        merge("w1", UUID.randomUUID().toString());
        assertEquals(0, conflicts("w2", "main", "").get("total").getAsInt());
        merge("w2", UUID.randomUUID().toString());
        List<String> expected = List.of(STONE, STONE, STONE, STONE, DIRT, DIRT, AIR);
        for (int x = 0; x < expected.size(); x++)
            assertEquals(expected.get(x), main.stateAt(x, 70, 0), "x " + x);
        assertFalse(worktree("w1").mergedAt() == null || worktree("w2").mergedAt() == null);
    }
}
