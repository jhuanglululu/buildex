package com.jhuanglululu.buildex.worktree;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;

import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import com.jhuanglululu.buildex.history.Checkpoint;
import com.jhuanglululu.buildex.history.DiskHistory;
import com.jhuanglululu.buildex.history.History;
import com.jhuanglululu.buildex.world.Block;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/** Worktrees on disk outlive the server, and a write cut short by a crash never damages them. */
class WorktreesOnDiskTest {
    @TempDir
    Path root;
    private final List<String> warnings = new ArrayList<>();
    private static final JsonObject PATTERNS =
        JsonParser.parseString("{\"patterns\":[]}").getAsJsonObject();

    private History history() {
        return new DiskHistory(root.resolve("history"), 200, (problem, cause) -> warnings.add(
            problem
        ));
    }

    private Worktrees open() {
        return open(history());
    }

    private Worktrees open(History history) {
        return new Worktrees(root.resolve("worktrees"), history, (problem, cause) -> warnings.add(
            problem
        ));
    }

    private static Entry entry(String state, JsonObject data, String base) {
        return new Entry(new Block(state, data), new Block(base, null));
    }

    private static Map<List<Integer>, Entry> contents(Overlay overlay) {
        Map<List<Integer>, Entry> all = new HashMap<>();
        for (Overlay.Located each : overlay.entries())
            all.put(List.of(each.x(), each.y(), each.z()), each.entry());
        return all;
    }

    private Path folder(String name) {
        return root.resolve("worktrees/world/" + name);
    }

    @Test
    void anOverlayIsTheSameAfterAReopenAndACutShortWriteIsDropped() throws Exception {
        Worktree wall = open().create("world", "wall");
        wall.overlay().apply(List.of(
            new Overlay.Edit(
                0,
                70,
                0,
                entry("minecraft:white_banner[rotation=0]", PATTERNS, "minecraft:air")
            ),
            new Overlay.Edit(
                -17,
                -64,
                40_000,
                entry("minecraft:stone", null, "minecraft:deepslate")
            )
        ));
        wall.overlay().apply(List.of(
            new Overlay.Edit(0, 70, 0, null),
            new Overlay.Edit(
                1,
                70,
                0,
                entry("minecraft:dirt", null, "minecraft:grass_block[snowy=false]")
            )
        ));
        Map<List<Integer>, Entry> saved = contents(wall.overlay());
        byte[] journal = Files.readAllBytes(folder("wall").resolve("overlay.log"));

        Worktree reopened = open().get("world", "wall");
        assertEquals(saved, contents(reopened.overlay()));
        assertNull(reopened.overlay().get(0, 70, 0));

        // A crash in the middle of appending the next record leaves part of it on disk.
        reopened.overlay().apply(List.of(new Overlay.Edit(
            5,
            70,
            5,
            entry("minecraft:stone", null, "minecraft:air")
        )));
        byte[] longer = Files.readAllBytes(folder("wall").resolve("overlay.log"));
        Files.write(
            folder("wall").resolve("overlay.log"),
            Arrays.copyOf(longer, journal.length + (longer.length - journal.length) / 2)
        );
        Worktree afterCrash = open().get("world", "wall");
        assertEquals(saved, contents(afterCrash.overlay()));
        // The cut-off tail is gone, so the next record follows the last whole one.
        afterCrash.overlay().apply(List.of(new Overlay.Edit(
            6,
            70,
            6,
            entry("minecraft:stone", null, "minecraft:air")
        )));
        assertEquals(saved.size() + 1, open().get("world", "wall").overlay().size());
        assertEquals(List.of(), warnings);
    }

    @Test
    void aCrashBetweenWritingTheSnapshotAndEmptyingTheJournalLosesNothing() throws Exception {
        OverlayFiles files = new OverlayFiles(root.resolve("overlay"));
        Overlay overlay =
            new Overlay(files, files.load(), (problem, cause) -> warnings.add(problem));
        for (int round = 0; round < 3; round++) {
            List<Overlay.Edit> edits = new ArrayList<>();
            for (int x = 0; x < 300; x++)
                edits.add(new Overlay.Edit(
                    x,
                    64 + round,
                    0,
                    entry("minecraft:stone", null, "minecraft:air")
                ));
            // A cell that a merge wrote also keeps the block from before the merge.
            edits.add(new Overlay.Edit(
                400,
                64 + round,
                0,
                entry("minecraft:stone", null, "minecraft:air").merged(new Block(
                    "minecraft:stone",
                    null
                ))
            ));
            edits.add(new Overlay.Edit(round, 63 + round, 0, null));
            overlay.apply(edits);
        }
        byte[] journal = Files.readAllBytes(root.resolve("overlay/overlay.log"));
        files.compact(overlay.entries());
        Files.write(root.resolve("overlay/overlay.log"), journal);

        OverlayFiles again = new OverlayFiles(root.resolve("overlay"));
        Overlay reopened =
            new Overlay(again, again.load(), (problem, cause) -> warnings.add(problem));
        assertEquals(contents(overlay), contents(reopened));
        assertEquals(901, reopened.size());
    }

    @Test
    void removingAWorktreeDeletesItsOverlayAndHistoryAndIdsKeepCounting() throws Exception {
        History history = history();
        Worktrees worktrees = open(history);
        worktrees.create("world", "wall").overlay().apply(List.of(new Overlay.Edit(
            0,
            70,
            0,
            entry("minecraft:stone", null, "minecraft:air")
        )));
        assertEquals(
            "cp-1",
            history.store("world", "main").add(WorktreesOnDiskTest::checkpoint, List.of()).id()
        );
        assertEquals(
            "cp-2",
            history.store("world", "wall").add(WorktreesOnDiskTest::checkpoint, List.of()).id()
        );
        worktrees.remove("world", "wall");
        assertFalse(Files.exists(folder("wall")));
        assertFalse(Files.exists(root.resolve("history/world/branches/wall")));

        History restarted = history();
        Worktrees reopened = open(restarted);
        assertEquals(List.of(), reopened.list("world"));
        Worktree again = reopened.create("world", "wall");
        assertEquals(0, again.overlay().size());
        assertEquals(List.of(), restarted.store("world", "wall").checkpoints());
        assertEquals(
            "cp-3",
            restarted.store("world", "wall").add(WorktreesOnDiskTest::checkpoint, List.of()).id()
        );
        assertEquals(List.of(), warnings);
    }

    private static Checkpoint checkpoint(String id) {
        return new Checkpoint(
            id,
            "wall",
            "run",
            "a.py",
            List.of(0, 0, 0),
            "2026-11-21T00:00:00Z",
            0,
            0,
            null,
            new TreeMap<>(),
            id + "-request"
        );
    }
}
