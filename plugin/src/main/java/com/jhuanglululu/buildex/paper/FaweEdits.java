package com.jhuanglululu.buildex.paper;

import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParseException;
import com.jhuanglululu.buildex.protocol.Json;
import com.jhuanglululu.buildex.protocol.ProtocolError;
import com.jhuanglululu.buildex.world.Block;
import com.jhuanglululu.buildex.world.CellList;
import com.jhuanglululu.buildex.world.Change;
import com.jhuanglululu.buildex.world.Prepared;
import com.jhuanglululu.buildex.world.Restore;
import com.jhuanglululu.buildex.world.Write;
import com.jhuanglululu.buildex.world.WriteErrors;
import com.sk89q.worldedit.EditSession;
import com.sk89q.worldedit.WorldEdit;
import com.sk89q.worldedit.bukkit.BukkitAdapter;
import com.sk89q.worldedit.math.BlockVector3;
import com.sk89q.worldedit.util.concurrency.LazyReference;
import com.sk89q.worldedit.world.block.BaseBlock;
import com.sk89q.worldedit.world.block.BlockState;
import java.io.ByteArrayInputStream;
import java.io.DataInputStream;
import java.io.IOException;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.IdentityHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.function.BiConsumer;
import org.bukkit.World;
import org.enginehub.linbus.format.snbt.LinStringIO;
import org.enginehub.linbus.stream.LinBinaryIO;
import org.enginehub.linbus.tree.LinCompoundTag;
import org.enginehub.linbus.tree.LinRootEntry;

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

    /** The write's states parsed, and each cell resolved for writing. */
    @SuppressWarnings("ArrayRecordComponent") // Internal; no equality is taken.
    private record Resolved(BlockState[] parsed, Placement[] placements) {}

    /** What {@link #write} would store, as Paper names and protocol data; nothing is read or written. */
    Prepared prepare(Write write) {
        Resolved resolved = resolve(write);
        Names names = new Names();
        List<String> states = new ArrayList<>(resolved.parsed().length);
        for (BlockState state : resolved.parsed()) states.add(names.of(state));
        // Cells without data share one placement per state.
        IdentityHashMap<Placement, Block> blocks = new IdentityHashMap<>();
        List<Block> cells = new ArrayList<>(resolved.placements().length);
        for (Placement placement : resolved.placements()) {
            cells.add(blocks.computeIfAbsent(placement, key -> new Block(names.of(key.state()),
                    key.data() == null ? null : Json.GSON.toJsonTree(key.data()).getAsJsonObject())));
        }
        return new Prepared(states, cells);
    }

    /** Off the server thread; one write at a time per world. */
    List<Change> write(World world, Write write) {
        Resolved resolved = resolve(write);
        BlockState[] parsed = resolved.parsed();
        Placement[] placements = resolved.placements();
        CellList cells = write.cells();
        CellList reads = write.reads();
        try (EditSession reader = builder(world, false)) {
            for (int i = 0; i < reads.size(); i++) {
                if ((i & 4095) == 0) stopIfStopping();
                if (!reader.getBlock(BlockVector3.at(reads.x(i), reads.y(i), reads.z(i))).equals(parsed[reads.state(i)])) {
                    throw WriteErrors.worldChanged(reads.position(i));
                }
            }
        }
        return write(world, cells, placements);
    }

    private static Resolved resolve(Write write) {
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
                            "data is only taken by banners, heads, shelves, chiseled bookshelves and signs.");
                }
                placements[i] = plain.computeIfAbsent(state, key -> new Placement(key, null, key.toBaseBlock()));
                continue;
            }
            BlockEntityData.Data data;
            try {
                data = given == null ? BlockEntityData.empty(kind) : Json.GSON.fromJson(given, BlockEntityData.Data.class);
                BlockEntityData.validate(kind, data);
                // A cell of these kinds without data clears any data already there, so record the empty payload.
                data = BlockEntityData.canonical(kind, data);
            } catch (ProtocolError invalid) {
                throw WriteErrors.invalidData(cells.position(i), invalid.getMessage());
            } catch (JsonParseException | IllegalStateException | ClassCastException invalid) {
                throw WriteErrors.invalidData(cells.position(i), "the value does not have the fields of this block.");
            }
            BlockState stored = BlockEntityData.storageState(state, kind, data);
            placements[i] = new Placement(stored, data, BlockEntityData.place(stored, kind, data));
        }
        return new Resolved(parsed, placements);
    }

    private List<Change> write(World world, CellList cells, Placement[] placements) {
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
                    // The whole block entity is kept for undo, whatever the block; only tile blocks pay for the lookup.
                    BaseBlock full = before.getBlockType().getMaterial().isTile() ? edit.getFullBlock(at) : null;
                    BlockEntityData.Kind kind = BlockEntityData.kind(before);
                    BlockEntityData.Data beforeData = kind == BlockEntityData.Kind.NONE ? null
                            : BlockEntityData.read(kind, full != null ? full : edit.getFullBlock(at));
                    if (before.equals(placement.state) && Objects.equals(beforeData, placement.data)) continue;
                    if (edit.setBlock(at.x(), at.y(), at.z(), placement.block)) {
                        changes.add(new Change(at.x(), at.y(), at.z(), names.of(before), names.of(placement.state),
                                full == null ? null : nbt(full.getNbt()), nbt(placement.block.getNbt())));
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
            throw rolledBack(world, edit, changes.stream().map(change -> new Expected(change.x(), change.y(), change.z(),
                    change.before())).toList(), failure);
        }
        return changes;
    }

    /** A cell and the state it must hold once a failed edit is undone. */
    private record Expected(int x, int y, int z, String state) {}

    /** Undoes {@code edit} after {@code failure} and returns the error to throw. */
    private ProtocolError rolledBack(World world, EditSession edit, List<Expected> restored, Exception failure) {
        try {
            try (EditSession target = builder(world, false)) { edit.undo(target); }
            try (EditSession reader = builder(world, false)) {
                for (Expected cell : restored) {
                    if (!reader.getBlock(BlockVector3.at(cell.x(), cell.y(), cell.z())).equals(BlockState.get(cell.state()))) {
                        throw new IllegalStateException("Undo check failed at " + cell.x() + " " + cell.y() + " " + cell.z());
                    }
                }
            }
        } catch (Exception rollback) {
            rollback.addSuppressed(failure);
            log.accept("Undo after a failed write", rollback);
            return new ProtocolError("rollback_failed",
                    "Undoing a failed write also failed; the world may hold part of the edit. See the server log.");
        }
        if (failure instanceof WriteCheckFailed check) {
            return new ProtocolError("write_failed", "The block at " + check.at + " did not read back as written; the edit was undone.");
        }
        if (failure instanceof ProtocolError error) return error;
        log.accept("Write", failure);
        return new ProtocolError("write_failed", "The write failed and was undone; see the server log.");
    }

    /**
     * Returns each cell to its move's target block with its whole block entity, as
     * {@link com.jhuanglululu.buildex.world.WorldAccess#restore} says, then reads the written
     * cells back. Off the server thread.
     */
    List<Restore.Result> restore(World world, List<Restore.Move> moves, boolean keep) {
        Names names = new Names();
        Map<String, BlockState> states = new HashMap<>();
        List<Restore.Result> results = new ArrayList<>(moves.size());
        List<Expected> written = new ArrayList<>();
        EditSession edit = builder(world, true);
        try {
            try (edit) {
                for (int i = 0; i < moves.size(); i++) {
                    if ((i & 4095) == 0) stopIfStopping();
                    Restore.Move move = moves.get(i);
                    BlockVector3 at = BlockVector3.at(move.x(), move.y(), move.z());
                    BlockState current = edit.getBlock(at);
                    BlockState target = states.computeIfAbsent(move.target(), BlockState::get);
                    boolean expected = current.equals(states.computeIfAbsent(move.expect(), BlockState::get));
                    Restore.Outcome outcome = expected ? Restore.Outcome.RESTORED
                            : current.equals(target) ? Restore.Outcome.UNCHANGED
                            : keep ? Restore.Outcome.SKIPPED : Restore.Outcome.OVERRIDDEN;
                    if (outcome == Restore.Outcome.SKIPPED) {
                        results.add(new Restore.Result(outcome, names.of(current), null));
                        continue;
                    }
                    byte[] foundEntity = current.getBlockType().getMaterial().isTile() ? nbt(edit.getFullBlock(at).getNbt()) : null;
                    results.add(new Restore.Result(outcome, names.of(current), foundEntity));
                    if (outcome == Restore.Outcome.UNCHANGED) continue;
                    BaseBlock block = move.targetEntity() == null ? target.toBaseBlock()
                            : target.toBaseBlock(LazyReference.computed(tag(move.targetEntity())));
                    edit.setBlock(move.x(), move.y(), move.z(), block);
                    written.add(new Expected(move.x(), move.y(), move.z(), move.target()));
                }
            }
            stopIfStopping();
            try (EditSession reader = builder(world, false)) {
                for (Expected cell : written) {
                    if (!reader.getBlock(BlockVector3.at(cell.x(), cell.y(), cell.z())).equals(states.get(cell.state()))) {
                        throw new WriteCheckFailed(CellList.position(cell.x(), cell.y(), cell.z()));
                    }
                }
            }
        } catch (Exception failure) {
            List<Expected> found = new ArrayList<>();
            for (int i = 0; i < results.size(); i++) {
                Restore.Move move = moves.get(i);
                Restore.Result result = results.get(i);
                if (result.outcome() == Restore.Outcome.RESTORED || result.outcome() == Restore.Outcome.OVERRIDDEN) {
                    found.add(new Expected(move.x(), move.y(), move.z(), result.found()));
                }
            }
            throw rolledBack(world, edit, found, failure);
        }
        return results;
    }

    /** The NBT of a block entity as bytes, or null for none. */
    private static byte[] nbt(LinCompoundTag tag) {
        return tag == null ? null : new LinRootEntry("", tag).writeToArray();
    }

    private static LinCompoundTag tag(byte[] bytes) throws IOException {
        return LinBinaryIO.readUsing(new DataInputStream(new ByteArrayInputStream(bytes)), LinRootEntry::readFrom).value();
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

    /**
     * The saved data a block of {@code state} gets when placed with {@code written}, as SNBT, or
     * null when there is none: {@code written} is the data a worktree entry holds, already checked.
     */
    static String snbt(String state, JsonObject written) {
        if (written == null) return null;
        BlockState parsed = BlockState.get(state);
        if (parsed == null) return null;
        BlockEntityData.Kind kind = BlockEntityData.kind(parsed);
        if (kind == BlockEntityData.Kind.NONE) return null;
        LinCompoundTag nbt = BlockEntityData.place(parsed, kind, Json.GSON.fromJson(written, BlockEntityData.Data.class)).getNbt();
        return nbt == null ? null : LinStringIO.writeToString(nbt);
    }

    private static JsonElement json(BlockEntityData.Data data) { return data == null ? null : Json.GSON.toJsonTree(data); }

    private static EditSession builder(World world, boolean historyEnabled) {
        var builder = WorldEdit.getInstance().newEditSessionBuilder().world(BukkitAdapter.adapt(world)).maxBlocks(MAX_BLOCKS).fastMode(false);
        if (historyEnabled) builder.changeSet(false, null); else builder.changeSetNull();
        return builder.build();
    }

    /** Plugin disable interrupts the commit thread; the edit is then undone. */
    private static void stopIfStopping() {
        if (Thread.currentThread().isInterrupted()) {
            throw new ProtocolError("server_stopping", "The server is stopping; nothing of this change was kept.");
        }
    }

    /** A flushed placement that reads back different; the edit is undone before the failure is reported. */
    private static final class WriteCheckFailed extends RuntimeException {
        final String at;
        WriteCheckFailed(String at) { super(null, null, false, false); this.at = at; }
    }
}
