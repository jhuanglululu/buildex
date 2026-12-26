package com.jhuanglululu.buildex.protocol;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;

import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import com.jhuanglululu.buildex.comm.Regions;
import com.jhuanglululu.buildex.fake.FakeWorld;
import com.jhuanglululu.buildex.history.Checkpoint;
import com.jhuanglululu.buildex.history.MemoryHistory;
import com.jhuanglululu.buildex.worktree.Entry;
import com.jhuanglululu.buildex.worktree.Worktrees;
import com.jhuanglululu.buildex.world.CellList;
import com.jhuanglululu.buildex.world.SectionContent;
import com.jhuanglululu.buildex.world.SectionPos;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import org.junit.jupiter.api.Test;

/** A worktree over the in-memory world: what it shows, what a commit changes, and its history. */
class WorktreeTest {
    private static final String STONE = "minecraft:stone",
        DIRT = "minecraft:dirt",
        AIR = "minecraft:air";
    private static final String BANNER = "minecraft:white_banner[rotation=0]";
    private final FakeWorld main = new FakeWorld("world");
    private final MemoryHistory history = new MemoryHistory(200);
    private final Worktrees worktrees = new Worktrees(null, history, (problem, cause) -> {
        throw new AssertionError(problem, cause);
    });

    private final Regions regions = new Regions(
        null,
        () -> Instant.EPOCH,
        world -> List.of(),
        (problem, cause) -> {
            throw new AssertionError(problem, cause);
        }
    );

    private static JsonObject params(String json) {
        return JsonParser.parseString(json).getAsJsonObject();
    }

    private static JsonElement json(Object result) {
        return Json.GSON.toJsonTree(result);
    }

    /** Cells and reads are {@code {x, y, z, state index}}. */
    private Checkpoint commit(
        String branch,
        List<String> states,
        int[][] cells,
        int[][] reads,
        Map<Integer, JsonObject> data
    ) {
        CommitRequest request = new CommitRequest(
            branch,
            UUID.randomUUID().toString(),
            "run",
            "a.py",
            List.of(0, 0, 0),
            states,
            list(cells),
            data,
            list(reads)
        );
        return Commits.commit(
            Branches.view(worktrees, main, branch),
            history.store("world", branch),
            request,
            () -> Instant.EPOCH
        );
    }

    private Checkpoint commit(String branch, String state, int[]... cells) {
        int[][] withState = new int[cells.length][];
        for (int i = 0; i < cells.length; i++)
            withState[i] = new int[] {cells[i][0], cells[i][1], cells[i][2], 0};
        return commit(branch, List.of(state), withState, new int[0][], Map.of());
    }

    private static CellList list(int[][] cells) {
        CellList list = new CellList();
        for (int[] cell : cells)
            list.add(cell[0], cell[1], cell[2], cell[3]);
        return list;
    }

    private SectionContent section(String branch, int sx, int sy, int sz) {
        return Branches.view(worktrees, main, branch)
            .readSections(List.of(new SectionPos(sx, sy, sz)))
            .getFirst();
    }

    private static String stateAt(SectionContent section, int x, int y, int z) {
        return section.states().get(section.cell(SectionContent.cellIndex(x, y, z)));
    }

    private JsonObject record(String name) {
        return json(WorktreeOps.record(worktrees.get("world", name), history)).getAsJsonObject();
    }

    @Test
    void aCommitChangesOnlyTheOverlayAndReadsFallThroughToMain() {
        worktrees.create("world", "wall");
        main.set(1, 70, 0, "minecraft:oak_planks");
        Checkpoint checkpoint =
            commit("wall", STONE, new int[] {0, 70, 0}, new int[] {1, 70, 0}, new int[] {2, 70, 0});
        assertEquals("wall", checkpoint.branch());
        assertEquals(3, checkpoint.placed());
        assertEquals(1, checkpoint.replaced());
        assertEquals(AIR, main.stateAt(0, 70, 0));
        assertEquals("minecraft:oak_planks", main.stateAt(1, 70, 0));

        // A main change after the worktree's commit shows through where the worktree has no entry.
        main.set(3, 70, 0, DIRT);
        SectionContent shown = section("wall", 0, 4, 0);
        assertEquals(STONE, stateAt(shown, 1, 70, 0));
        assertEquals(DIRT, stateAt(shown, 3, 70, 0));
        // Reads are checked against what the worktree shows: its entry, and main elsewhere.
        commit(
            "wall",
            List.of(DIRT, STONE),
            new int[][] {{4, 70, 0, 0}},
            new int[][] {{3, 70, 0, 0}, {0, 70, 0, 1}},
            Map.of()
        );
        ProtocolError changed = assertThrows(ProtocolError.class, () -> commit(
            "wall",
            List.of(DIRT, "minecraft:oak_planks"),
            new int[][] {{5, 70, 0, 0}},
            new int[][] {{1, 70, 0, 1}},
            Map.of()
        ));
        assertEquals("world_changed", changed.code());

        // Writing the block the worktree already shows is not a change.
        Checkpoint same = commit("wall", STONE, new int[] {0, 70, 0}, new int[] {6, 70, 0});
        assertEquals(1, same.placed());
        assertEquals(
            params(
                "{\"name\":\"wall\",\"checkpoints\":3,\"cells\":5,\"box\":[0,70,0,6,70,0],\"merged_at\":null}"
            ),
            record("wall")
        );
        assertEquals(AIR, main.stateAt(6, 70, 0));
    }

    @Test
    void aSectionTheWorktreeNeverWroteHashesAsOnMain() {
        worktrees.create("world", "wall");
        main.set(20, 70, 0, DIRT);
        commit("wall", STONE, new int[] {0, 70, 0});
        String mainUntouched = SectionBytes.encode(section("main", 1, 4, 0)).hash();
        assertEquals(mainUntouched, SectionBytes.encode(section("wall", 1, 4, 0)).hash());
        assertNotEquals(
            SectionBytes.encode(section("main", 0, 4, 0)).hash(),
            SectionBytes.encode(section("wall", 0, 4, 0)).hash()
        );
        // Undone, the section is main's again, byte for byte.
        HistoryOps.undo(
            Branches.view(worktrees, main, "wall"),
            history.store("world", "wall"),
            "wall",
            params("{\"count\":1}")
        );
        assertEquals(
            SectionBytes.encode(section("main", 0, 4, 0)).hash(),
            SectionBytes.encode(section("wall", 0, 4, 0)).hash()
        );
    }

    @Test
    void undoRemovesEntriesAndRedoPutsThemBackWithTheirBases() {
        worktrees.create("world", "wall");
        JsonObject patterns =
            params("{\"patterns\":[{\"pattern\":\"minecraft:stripe_top\",\"color\":\"red\"}]}");
        main.set(0, 70, 0, BANNER, patterns);
        commit("wall", STONE, new int[] {0, 70, 0}, new int[] {1, 70, 0});
        commit("wall", DIRT, new int[] {1, 70, 0}, new int[] {2, 70, 0});
        Entry banner = worktrees.get("world", "wall").overlay().get(0, 70, 0);
        assertEquals(BANNER, banner.base().state());
        assertEquals(patterns, banner.base().data());

        JsonObject diff = json(HistoryOps.diff(
            history.store("world", "wall"),
            "wall",
            params("{}")
        ))
        .getAsJsonObject();
        assertEquals(
            params(
                "{\"items\":[{\"at\":[1,70,0],\"before\":\"minecraft:stone\",\"after\":\"minecraft:dirt\"},"
                    + "{\"at\":[2,70,0],\"before\":\"minecraft:air\",\"after\":\"minecraft:dirt\"}]}"
            )
            .get("items"),
            diff.get("items")
        );

        JsonObject undone = json(HistoryOps.undo(
            Branches.view(worktrees, main, "wall"),
            history.store("world", "wall"),
            "wall",
            params("{\"count\":2}")
        ))
        .getAsJsonObject();
        assertEquals(
            params(
                "{\"undone\":[\"cp-2\",\"cp-1\"],\"restored\":3,\"overridden\":{\"items\":[],\"total\":0},"
                    + "\"skipped\":{\"items\":[],\"total\":0},\"box\":[0,70,0,2,70,0]}"
            ),
            undone
        );
        assertEquals(0, worktrees.get("world", "wall").overlay().size());
        assertEquals(BANNER, stateAt(section("wall", 0, 4, 0), 0, 70, 0));

        HistoryOps.redo(
            Branches.view(worktrees, main, "wall"),
            history.store("world", "wall"),
            "wall",
            params("{\"count\":2}")
        );
        assertEquals(banner, worktrees.get("world", "wall").overlay().get(0, 70, 0));
        Entry dirt = worktrees.get("world", "wall").overlay().get(1, 70, 0);
        assertEquals(DIRT, dirt.block().state());
        assertEquals(AIR, dirt.base().state(), "the base is main's block from the first write");
        assertEquals(3, worktrees.get("world", "wall").overlay().size());
        assertEquals(AIR, main.stateAt(1, 70, 0));
        assertEquals(BANNER, main.stateAt(0, 70, 0));
    }

    @Test
    void removeRefusesAnUnmergedWorktreeWithCellsUnlessForced() {
        worktrees.create("world", "empty");
        worktrees.create("world", "wall");
        commit("wall", STONE, new int[] {0, 70, 0});
        WorktreeOps.remove(worktrees, regions, main, params("{\"name\":\"empty\"}"));
        ProtocolError unmerged = assertThrows(ProtocolError.class, () -> WorktreeOps.remove(
            worktrees,
            regions,
            main,
            params("{\"name\":\"wall\"}")
        ));
        assertEquals("worktree_unmerged", unmerged.code());
        assertEquals(List.of("wall"), worktrees.list("world").stream().map(w -> w.name()).toList());
        WorktreeOps.remove(worktrees, regions, main, params("{\"name\":\"wall\",\"force\":true}"));
        assertEquals(List.of(), worktrees.list("world"));

        // A new worktree of the same name starts empty, and ids keep counting.
        worktrees.create("world", "wall");
        assertEquals(0, history.store("world", "wall").checkpoints().size());
        assertNull(worktrees.get("world", "wall").overlay().get(0, 70, 0));
        assertEquals("cp-2", commit("main", DIRT, new int[] {9, 70, 9}).id());
    }

    @Test
    void namesAreCheckedAndUnique() {
        for (String name : List.of("main", "Wall", "-wall", "a".repeat(33), "wall.b", "")) {
            assertEquals(
                "invalid_worktree_name",
                assertThrows(ProtocolError.class, () -> worktrees.create("world", name)).code(),
                name
            );
        }
        worktrees.create("world", "a".repeat(32));
        worktrees.create("world", "w_1-2");
        assertEquals(
            "worktree_exists",
            assertThrows(ProtocolError.class, () -> worktrees.create("world", "w_1-2")).code()
        );
        // Worktrees belong to one world.
        assertNull(worktrees.get("nether", "w_1-2"));
    }
}
