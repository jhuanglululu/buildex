package com.jhuanglululu.buildex.paper;

import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParseException;
import com.jhuanglululu.buildex.protocol.Json;
import com.jhuanglululu.buildex.protocol.ProtocolError;
import com.jhuanglululu.buildex.world.CellList;
import com.jhuanglululu.buildex.world.Change;
import com.jhuanglululu.buildex.world.Write;
import com.jhuanglululu.buildex.world.WriteErrors;
import com.sk89q.worldedit.EditSession;
import com.sk89q.worldedit.WorldEdit;
import com.sk89q.worldedit.bukkit.BukkitAdapter;
import com.sk89q.worldedit.math.BlockVector3;
import com.sk89q.worldedit.world.block.BaseBlock;
import com.sk89q.worldedit.world.block.BlockState;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.function.BiConsumer;
import org.bukkit.World;

/**
 * Block reads and writes through FastAsyncWorldEdit. A write is checked, applied, read back
 * through a fresh session and, on any failure, undone with the edit's own FAWE history, which
 * also restores the original block-entity contents. Only this class touches FAWE types, so the
 * plugin loads without FAWE.
 */
final class FaweEdits {
    static final int MAX_BLOCKS = 2_000_000;
    private final BiConsumer<String, Throwable> log;

    /** {@code log} receives failures the client only sees as "see the server log". */
    FaweEdits(BiConsumer<String, Throwable> log) { this.log = log; }

    /** A cell resolved for writing: the plain state, the block-entity payload, and the block FAWE receives. */
    private record Placement(BlockState state, BlockEntityData.Data data, BaseBlock block) {}

    /** Paper's string for a FAWE state, memoised for one write. */
    private static final class Names {
        private final Map<BlockState, String> names = new HashMap<>();
        String of(BlockState state) { return names.computeIfAbsent(state, key -> BukkitAdapter.adapt(key).getAsString()); }
    }

    /** Off the server thread; one write at a time per world. */
    List<Change> write(World world, Write write) {
        List<String> states = write.states();
        BlockState[] parsed = new BlockState[states.size()];
        for (int i = 0; i < parsed.length; i++) {
            String state = states.get(i);
            try {
                if (!state.startsWith("minecraft:") || state.length() > 512) throw new IllegalArgumentException();
                parsed[i] = BlockState.get(state);
            } catch (RuntimeException unknown) {
                throw WriteErrors.unknownState(write, i);
            }
            if (parsed[i] == null) throw WriteErrors.unknownState(write, i);
        }
        CellList cells = write.cells();
        Placement[] placements = new Placement[cells.size()];
        Map<BlockState, Placement> plain = new HashMap<>();
        for (int i = 0; i < placements.length; i++) {
            BlockState state = parsed[cells.state(i)];
            BlockEntityData.Kind kind = BlockEntityData.kind(state);
            JsonObject given = write.data().get(i);
            if (kind == BlockEntityData.Kind.NONE) {
                if (given != null) {
                    throw WriteErrors.invalidData(cells.position(i),
                            "data is only taken by banners, heads, shelves and chiseled bookshelves.");
                }
                placements[i] = plain.computeIfAbsent(state, key -> new Placement(key, null, key.toBaseBlock()));
                continue;
            }
            BlockEntityData.Data data;
            try {
                data = given == null ? BlockEntityData.empty(kind) : Json.GSON.fromJson(given, BlockEntityData.Data.class);
                BlockEntityData.validate(kind, data);
                // A banner or head cell without data clears any data already there, so record the empty payload.
                data = BlockEntityData.canonical(kind, data);
            } catch (ProtocolError invalid) {
                throw WriteErrors.invalidData(cells.position(i), invalid.getMessage());
            } catch (JsonParseException | IllegalStateException | ClassCastException invalid) {
                throw WriteErrors.invalidData(cells.position(i), "the value does not have the fields of this block.");
            }
            BlockState stored = BlockEntityData.storageState(state, kind, data);
            placements[i] = new Placement(stored, data, BlockEntityData.place(stored, kind, data));
        }
        CellList reads = write.reads();
        try (EditSession reader = builder(world, false)) {
            for (int i = 0; i < reads.size(); i++) {
                if ((i & 4095) == 0) stopIfStopping();
                if (!reader.getBlock(BlockVector3.at(reads.x(i), reads.y(i), reads.z(i))).equals(parsed[reads.state(i)])) {
                    throw WriteErrors.worldChanged(reads.position(i));
                }
            }
        }
        Names names = new Names();
        EditSession edit = builder(world, true);
        List<Change> changes = new ArrayList<>();
        try {
            try (edit) {
                for (int i = 0; i < placements.length; i++) {
                    if ((i & 4095) == 0) stopIfStopping();
                    BlockVector3 at = BlockVector3.at(cells.x(i), cells.y(i), cells.z(i));
                    Placement placement = placements[i];
                    BlockState before = edit.getBlock(at);
                    BlockEntityData.Kind kind = BlockEntityData.kind(before);
                    BlockEntityData.Data beforeData = kind == BlockEntityData.Kind.NONE ? null
                            : BlockEntityData.read(kind, edit.getFullBlock(at));
                    if (before.equals(placement.state) && Objects.equals(beforeData, placement.data)) continue;
                    if (edit.setBlock(at.x(), at.y(), at.z(), placement.block)) {
                        changes.add(new Change(at.x(), at.y(), at.z(), names.of(before), names.of(placement.state),
                                json(beforeData), json(placement.data)));
                    }
                }
            }
            stopIfStopping();
            // FAWE can report adapter/chunk failures in its own log. Verify flushed writes
            // through a fresh session before reporting a successful checkpoint.
            try (EditSession reader = builder(world, false)) {
                for (int i = 0; i < placements.length; i++) {
                    // State only: the server resolves head profiles asynchronously, so their data can still be in flight.
                    if (!reader.getBlock(BlockVector3.at(cells.x(i), cells.y(i), cells.z(i))).equals(placements[i].state)) {
                        throw new WriteCheckFailed(cells.position(i));
                    }
                }
            }
        } catch (Exception failure) {
            try {
                try (EditSession target = builder(world, false)) { edit.undo(target); }
                verifyRestored(world, changes);
            } catch (Exception rollback) {
                rollback.addSuppressed(failure);
                log.accept("Undo after a failed write", rollback);
                throw new ProtocolError("rollback_failed",
                        "Undoing a failed write also failed; the world may hold part of the edit. See the server log.");
            }
            if (failure instanceof WriteCheckFailed check) {
                throw new ProtocolError("write_failed", "The block at " + check.at + " did not read back as written; the edit was undone.");
            }
            if (failure instanceof ProtocolError error) throw error;
            log.accept("Write", failure);
            throw new ProtocolError("write_failed", "The write failed and was undone; see the server log.");
        }
        return changes;
    }

    /**
     * The block-entity data at a position in the old plugin's format, or null for a block that
     * has none Buildex reads. On the server thread.
     */
    JsonElement readData(World world, int x, int y, int z, String state) {
        BlockEntityData.Kind kind = BlockEntityData.kind(state);
        if (kind == BlockEntityData.Kind.NONE) return null;
        BaseBlock block = BukkitAdapter.adapt(world).getFullBlock(BlockVector3.at(x, y, z));
        return json(BlockEntityData.read(kind, block));
    }

    private static JsonElement json(BlockEntityData.Data data) { return data == null ? null : Json.GSON.toJsonTree(data); }

    private static EditSession builder(World world, boolean historyEnabled) {
        var builder = WorldEdit.getInstance().newEditSessionBuilder().world(BukkitAdapter.adapt(world)).maxBlocks(MAX_BLOCKS).fastMode(false);
        if (historyEnabled) builder.changeSet(false, null); else builder.changeSetNull();
        return builder.build();
    }

    private static void verifyRestored(World world, List<Change> changes) {
        try (EditSession reader = builder(world, false)) {
            for (Change change : changes) {
                if (!reader.getBlock(BlockVector3.at(change.x(), change.y(), change.z())).equals(BlockState.get(change.before()))) {
                    throw new IllegalStateException("Undo check failed at " + change.x() + " " + change.y() + " " + change.z());
                }
            }
        }
    }

    /** Plugin disable interrupts the commit thread; the edit is then undone. */
    private static void stopIfStopping() {
        if (Thread.currentThread().isInterrupted()) {
            throw new ProtocolError("server_stopping", "The server is stopping; nothing of this commit was kept.");
        }
    }

    /** A flushed placement that reads back different; the edit is undone before the failure is reported. */
    private static final class WriteCheckFailed extends RuntimeException {
        final String at;
        WriteCheckFailed(String at) { super(null, null, false, false); this.at = at; }
    }
}
