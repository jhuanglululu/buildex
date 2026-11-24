package com.jhuanglululu.buildex.protocol;

import com.google.gson.JsonObject;
import com.jhuanglululu.buildex.history.Checkpoint;
import com.jhuanglululu.buildex.history.CheckpointStore;
import com.jhuanglululu.buildex.world.BlockEntityFields;
import com.jhuanglululu.buildex.world.CellList;
import com.jhuanglululu.buildex.world.Change;
import com.jhuanglululu.buildex.world.WorldAccess;
import com.jhuanglululu.buildex.world.Write;
import java.time.Instant;
import java.time.temporal.ChronoUnit;
import java.util.Arrays;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.TreeMap;
import java.util.function.Supplier;

/**
 * A commit to a branch, {@code main} or a worktree's view: the checks every branch shares, the
 * write, and the checkpoint. Called for one commit of a world at a time.
 */
final class Commits {
    /** The farthest x or z a block can have. */
    static final int MAX_COORDINATE = 29_999_984;
    private static final Set<String> AIR = Set.of("minecraft:air", "minecraft:cave_air", "minecraft:void_air");

    private Commits() {}

    /**
     * Returns the checkpoint in the branch's log recorded with the request's {@code request_id}
     * without touching the world; otherwise checks the request, writes it and records a new
     * checkpoint. Returns null, recording nothing, when the write changed no cell: no id is used,
     * the {@code request_id} is not kept, and the branch's undone checkpoints stay redoable.
     */
    static Checkpoint commit(WorldAccess world, CheckpointStore store, CommitRequest request, Supplier<Instant> clock) {
        Checkpoint existing = store.find(request.request_id());
        if (existing != null) return existing;
        checkStates(request.states().size(), request.cells(), "cells");
        checkStates(request.states().size(), request.reads(), "reads");
        checkPositions(world, request.cells());
        checkPositions(world, request.reads());
        for (int index : request.data().keySet()) {
            if (index >= request.cells().size()) {
                throw ProtocolError.invalidParams("params.data names cell " + index + ", but cells has "
                        + request.cells().size() + " entries.");
            }
        }
        Write write = lastOfEachPosition(request);
        List<Change> changes = world.write(write);
        if (changes.isEmpty()) return null;
        String time = clock.get().truncatedTo(ChronoUnit.SECONDS).toString();
        return store.add(id -> checkpoint(id, request, time, changes), changes);
    }

    /** The checkpoint's numbers: placed and replaced cells, their box and their block ids. */
    static Checkpoint checkpoint(String id, CommitRequest request, String time, List<Change> changes) {
        int replaced = 0;
        TreeMap<String, Integer> palette = new TreeMap<>();
        int minX = Integer.MAX_VALUE, minY = Integer.MAX_VALUE, minZ = Integer.MAX_VALUE;
        int maxX = Integer.MIN_VALUE, maxY = Integer.MIN_VALUE, maxZ = Integer.MIN_VALUE;
        for (Change change : changes) {
            if (!AIR.contains(blockId(change.before()))) replaced++;
            palette.merge(blockId(change.after()), 1, Integer::sum);
            minX = Math.min(minX, change.x()); minY = Math.min(minY, change.y()); minZ = Math.min(minZ, change.z());
            maxX = Math.max(maxX, change.x()); maxY = Math.max(maxY, change.y()); maxZ = Math.max(maxZ, change.z());
        }
        List<Integer> box = changes.isEmpty() ? null : List.of(minX, minY, minZ, maxX, maxY, maxZ);
        return new Checkpoint(id, request.branch(), request.kind(), request.label(), request.origin(), time,
                changes.size(), replaced, box, palette, request.request_id());
    }

    /** {@code minecraft:oak_stairs} for {@code minecraft:oak_stairs[facing=north,...]}. */
    static String blockId(String state) {
        int bracket = state.indexOf('[');
        return bracket < 0 ? state : state.substring(0, bracket);
    }

    private static void checkStates(int count, CellList cells, String name) {
        for (int i = 0; i < cells.size(); i++) {
            if (cells.state(i) < 0 || cells.state(i) >= count) {
                throw ProtocolError.invalidParams("params." + name + "[" + i + "] uses state index " + cells.state(i)
                        + ", but states has " + count + " entries.");
            }
        }
    }

    private static void checkPositions(WorldAccess world, CellList cells) {
        for (int i = 0; i < cells.size(); i++) {
            int y = cells.y(i);
            if (y < world.minY() || y > world.maxY()) {
                throw new ProtocolError("outside_world", "The cell at " + cells.position(i) + " is outside the world height ("
                        + world.minY() + " to " + world.maxY() + ").");
            }
            if (Math.abs((long) cells.x(i)) > MAX_COORDINATE || Math.abs((long) cells.z(i)) > MAX_COORDINATE) {
                throw new ProtocolError("outside_world", "The cell at " + cells.position(i)
                        + " is outside the world border (x and z within " + MAX_COORDINATE + ").");
            }
        }
    }

    /**
     * The cells with each position once: a position listed twice keeps its last entry, and data
     * given for a dropped entry is dropped with it. Data keeps only its written fields, so data
     * read from a section commits unchanged; a value with none (a chest's) is no data. Positions
     * must already be inside the world.
     */
    static Write lastOfEachPosition(CommitRequest request) {
        CellList cells = request.cells();
        long[] keys = new long[cells.size()];
        for (int i = 0; i < keys.length; i++) keys[i] = key(cells.x(i), cells.y(i), cells.z(i));
        long[] sorted = keys.clone();
        Arrays.sort(sorted);
        Set<Long> repeated = new HashSet<>();
        for (int i = 1; i < sorted.length; i++) if (sorted[i] == sorted[i - 1]) repeated.add(sorted[i]);
        if (repeated.isEmpty()) {
            Map<Integer, JsonObject> data = new HashMap<>();
            request.data().forEach((i, value) -> {
                JsonObject written = BlockEntityFields.written(value);
                if (written != null) data.put(i, written);
            });
            return new Write(request.states(), cells, data, request.reads());
        }
        Map<Long, Integer> last = new HashMap<>();
        for (int i = 0; i < keys.length; i++) if (repeated.contains(keys[i])) last.put(keys[i], i);
        CellList kept = new CellList();
        Map<Integer, JsonObject> data = new HashMap<>();
        for (int i = 0; i < keys.length; i++) {
            if (repeated.contains(keys[i]) && last.get(keys[i]) != i) continue;
            JsonObject value = BlockEntityFields.written(request.data().get(i));
            if (value != null) data.put(kept.size(), value);
            kept.add(cells.x(i), cells.y(i), cells.z(i), cells.state(i));
        }
        return new Write(request.states(), kept, data, request.reads());
    }

    /** x and z within ±2^25 in 26 bits each, y within ±2048 in 12 bits. */
    private static long key(int x, int y, int z) {
        return ((long) (x + (1 << 25)) << 38) | ((long) (z + (1 << 25)) << 12) | (y + 2048L);
    }
}
