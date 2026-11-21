package com.jhuanglululu.buildex.history;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.jhuanglululu.buildex.protocol.ProtocolError;
import com.jhuanglululu.buildex.world.Change;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.TreeMap;
import java.util.UUID;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * History on disk outlives the server: what one process wrote, the next reads back, a write cut
 * short never corrupts the log, and ids are never given out twice.
 */
class DiskHistoryTest {
    @TempDir Path root;
    private final List<String> warnings = new ArrayList<>();

    private DiskHistory open(int keep) { return new DiskHistory(root, keep, (problem, cause) -> warnings.add(problem)); }

    private static Checkpoint checkpoint(String id, String requestId) {
        return new Checkpoint(id, "main", "run", "wall.py", List.of(1, 2, 3), "2026-11-16T06:31:00Z", 2, 1,
                List.of(0, 64, 0, 1, 64, 0), new TreeMap<>(java.util.Map.of("minecraft:chest", 1, "minecraft:stone", 1)), requestId);
    }

    private static final String CHEST_STATE = "minecraft:chest[facing=north,type=single,waterlogged=false]";
    private static final byte[] PLAYER_CHEST = "{Items:[{Slot:4b,id:\"minecraft:apple\",count:1}]}".getBytes(StandardCharsets.UTF_8);
    private static final byte[] CHEST = "{Items:[{Slot:0b,id:\"minecraft:diamond\",count:3}]}".getBytes(StandardCharsets.UTF_8);
    private static final List<Change> CHANGES = List.of(
            new Change(0, 64, 0, "minecraft:chest[facing=north,type=single,waterlogged=false]", "minecraft:stone", CHEST, null),
            new Change(1, 64, 0, "minecraft:air", "minecraft:chest[facing=north,type=single,waterlogged=false]", null, new byte[0]));

    private static Checkpoint add(CheckpointStore store, String requestId, List<Change> changes) {
        return store.add(id -> checkpoint(id, requestId), changes);
    }

    private Path file(String branch, String id) { return root.resolve("world/branches/" + branch + "/" + id + ".bxh"); }

    @Test
    void aReopenedStoreHasTheRecordsChangesRequestIdsUndoneCheckpointsAndCounter() {
        String first = UUID.randomUUID().toString(), second = UUID.randomUUID().toString();
        DiskHistory history = open(200);
        CheckpointStore main = history.store("world", "main");
        add(main, first, CHANGES);
        // The counter is the world's: another branch takes the next number.
        assertEquals("cp-2", add(history.store("world", "feature"), UUID.randomUUID().toString(), List.of()).id());
        add(main, second, CHANGES);
        // The undo wrote over a player's chest in the first cell and nothing in the second.
        main.markUndone("cp-3", Arrays.asList(new Found(CHEST_STATE, PLAYER_CHEST), null));

        CheckpointStore reopened = open(200).store("world", "main");
        assertEquals(List.of(checkpoint("cp-1", first)), reopened.checkpoints());
        assertEquals(checkpoint("cp-1", first), reopened.find(first));
        assertNull(reopened.find(second), "an undone checkpoint left the log");
        List<Change> changes = reopened.changes("cp-1");
        assertEquals(2, changes.size());
        assertEquals(CHANGES.get(0).before(), changes.get(0).before());
        assertEquals(CHANGES.get(1).after(), changes.get(1).after());
        assertEquals(1, changes.get(1).x());
        assertArrayEquals(CHEST, changes.get(0).beforeEntity());
        assertNull(changes.get(0).afterEntity());
        assertNull(changes.get(1).beforeEntity());
        assertArrayEquals(new byte[0], changes.get(1).afterEntity());

        assertEquals(List.of(checkpoint("cp-3", second)), reopened.undone());
        assertNull(reopened.changes("cp-3"));
        CheckpointStore.Stored undone = reopened.undoRecord("cp-3");
        assertEquals(2, undone.changes().size());
        assertEquals(CHEST_STATE, undone.found().get(0).state());
        assertArrayEquals(PLAYER_CHEST, undone.found().get(0).entity());
        assertNull(undone.found().get(1));

        // cp-2 is on another branch and cp-3 is undone; neither number comes back. The new checkpoint ends redo.
        assertEquals("cp-4", add(reopened, UUID.randomUUID().toString(), List.of()).id());
        assertEquals(List.of(), reopened.undone());
        assertEquals(List.of(), open(200).store("world", "main").undone());
        assertEquals(List.of(), warnings);
    }

    @Test
    void aRedoneCheckpointIsBackInTheLogWithItsNewChangesAfterAReopen() {
        CheckpointStore main = open(200).store("world", "main");
        String requestId = UUID.randomUUID().toString();
        add(main, requestId, CHANGES);
        main.markUndone("cp-1", Arrays.asList(null, null));
        Change overridden = new Change(0, 64, 0, CHEST_STATE, "minecraft:stone", PLAYER_CHEST, null);
        main.markRedone("cp-1", List.of(overridden, CHANGES.get(1)));

        CheckpointStore reopened = open(200).store("world", "main");
        assertEquals(List.of(), reopened.undone());
        assertEquals(checkpoint("cp-1", requestId), reopened.find(requestId));
        assertArrayEquals(PLAYER_CHEST, reopened.changes("cp-1").get(0).beforeEntity());
    }

    @Test
    void aCutShortFileIsSetAsideAndEarlierCheckpointsStay() throws Exception {
        CheckpointStore main = open(200).store("world", "main");
        add(main, UUID.randomUUID().toString(), CHANGES);
        add(main, UUID.randomUUID().toString(), CHANGES);
        add(main, UUID.randomUUID().toString(), CHANGES);
        byte[] whole = Files.readAllBytes(file("main", "cp-3"));
        Files.write(file("main", "cp-3"), Arrays.copyOf(whole, whole.length - 10));
        // A flipped byte inside cp-2's changes keeps its length; it is listed but its changes are refused.
        byte[] flipped = Files.readAllBytes(file("main", "cp-2"));
        flipped[flipped.length - 40] ^= 1;
        Files.write(file("main", "cp-2"), flipped);
        Files.writeString(root.resolve("world/branches/main/cp-4.bxh.tmp"), "half a write");

        CheckpointStore reopened = open(200).store("world", "main");
        assertEquals(List.of("cp-2", "cp-1"), reopened.checkpoints().stream().map(Checkpoint::id).toList());
        assertEquals(2, reopened.changes("cp-1").size());
        ProtocolError damaged = assertThrows(ProtocolError.class, () -> reopened.changes("cp-2"));
        assertEquals("history_damaged", damaged.code());
        assertTrue(Files.exists(root.resolve("world/branches/main/cp-3.bxh.damaged")));
        assertFalse(Files.exists(root.resolve("world/branches/main/cp-4.bxh.tmp")));
        assertEquals("cp-4", add(reopened, UUID.randomUUID().toString(), List.of()).id());
        assertEquals(1, warnings.stream().filter(w -> w.contains("cp-3.bxh")).count(), warnings.toString());
    }

    @Test
    void eachBranchKeepsItsNewestCheckpoints() {
        CheckpointStore main = open(3).store("world", "main");
        for (int i = 0; i < 5; i++) add(main, UUID.randomUUID().toString(), CHANGES);
        assertEquals(List.of("cp-5", "cp-4", "cp-3"), main.checkpoints().stream().map(Checkpoint::id).toList());
        assertNull(main.changes("cp-2"));
        assertFalse(Files.exists(file("main", "cp-2")));
        // A lower limit at the next start drops the oldest then.
        assertEquals(List.of("cp-5", "cp-4"), open(2).store("world", "main").checkpoints().stream().map(Checkpoint::id).toList());
        assertFalse(Files.exists(file("main", "cp-3")));
    }
}
