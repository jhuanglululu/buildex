package com.jhuanglululu.buildex.worktree;

import com.google.gson.JsonElement;
import com.jhuanglululu.buildex.protocol.ProtocolError;
import com.jhuanglululu.buildex.world.Block;
import com.jhuanglululu.buildex.world.CellList;
import com.jhuanglululu.buildex.world.Change;
import com.jhuanglululu.buildex.world.Prepared;
import com.jhuanglululu.buildex.world.Restore;
import com.jhuanglululu.buildex.world.SectionContent;
import com.jhuanglululu.buildex.world.SectionPos;
import com.jhuanglululu.buildex.world.WorldAccess;
import com.jhuanglululu.buildex.world.Write;
import com.jhuanglululu.buildex.world.WriteErrors;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.IOException;
import java.io.UncheckedIOException;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.TreeMap;

/**
 * A worktree as a world: reads show {@code main} with the overlay over it, and writes change only
 * the overlay. Its changes keep, as their block-entity bytes, the overlay entry on each side (or
 * none), so undo and redo put entries back with their bases.
 */
final class WorktreeWorld implements WorldAccess {
    /** Sections of {@code main} read at once while looking up bases. */
    private static final int SECTIONS_PER_READ = 256;
    private final WorldAccess main;
    private final Worktree worktree;

    WorktreeWorld(WorldAccess main, Worktree worktree) {
        this.main = main;
        this.worktree = worktree;
    }

    @Override public String name() { return main.name(); }
    @Override public int minY() { return main.minY(); }
    @Override public int maxY() { return main.maxY(); }

    @Override public List<SectionContent> readSections(List<SectionPos> at) {
        List<SectionContent> sections = main.readSections(at);
        List<SectionContent> shown = new ArrayList<>(sections.size());
        for (int i = 0; i < at.size(); i++) {
            SectionPos position = at.get(i);
            shown.add(apply(sections.get(i), worktree.overlay().section(position.x(), position.y(), position.z())));
        }
        return shown;
    }

    /** {@code section} with {@code entries} over it; the same object when there are none, so it hashes the same. */
    private static SectionContent apply(SectionContent section, Map<Integer, Entry> entries) {
        if (entries.isEmpty()) return section;
        List<String> states = new ArrayList<>(section.states());
        Map<String, Integer> index = new HashMap<>();
        for (int i = 0; i < states.size(); i++) index.putIfAbsent(states.get(i), i);
        int[] cells = new int[SectionContent.CELLS];
        for (int i = 0; i < cells.length; i++) cells[i] = section.cell(i);
        int[] biomes = new int[SectionContent.QUARTS];
        for (int i = 0; i < biomes.length; i++) biomes[i] = section.biome(i);
        TreeMap<Integer, JsonElement> data = new TreeMap<>(section.data());
        for (Map.Entry<Integer, Entry> each : entries.entrySet()) {
            Block block = each.getValue().block();
            cells[each.getKey()] = index.computeIfAbsent(block.state(), state -> {
                states.add(state);
                return states.size() - 1;
            });
            data.remove(each.getKey());
            if (block.data() != null) data.put(each.getKey(), block.data());
        }
        return new SectionContent(states, cells, section.biomeNames(), biomes, data);
    }

    @Override public Prepared prepare(Write write) { return main.prepare(write); }

    /**
     * Checks {@code reads} against what the worktree shows, then sets an entry for every cell
     * whose block differs from what it shows. A new entry's base is the block {@code main} holds.
     */
    @Override public List<Change> write(Write write) {
        Prepared prepared = main.prepare(write);
        CellList cells = write.cells(), reads = write.reads();
        Overlay overlay = worktree.overlay();
        Map<Long, Block> fromMain = mainBlocks(List.of(cells, reads));
        for (int i = 0; i < reads.size(); i++) {
            if (!shown(overlay, fromMain, reads.x(i), reads.y(i), reads.z(i)).state().equals(prepared.states().get(reads.state(i)))) {
                throw WriteErrors.worldChanged(reads.position(i));
            }
        }
        List<Overlay.Edit> edits = new ArrayList<>();
        List<Change> changes = new ArrayList<>();
        for (int i = 0; i < cells.size(); i++) {
            int x = cells.x(i), y = cells.y(i), z = cells.z(i);
            Entry old = overlay.get(x, y, z);
            Block shown = old != null ? old.block() : fromMain.get(key(x, y, z));
            Block next = prepared.cells().get(i);
            // As on main, data counts only for blocks that take written data.
            if (shown.state().equals(next.state()) && (next.data() == null || Objects.equals(shown.data(), next.data()))) continue;
            Entry entry = new Entry(next, old != null ? old.base() : shown);
            edits.add(new Overlay.Edit(x, y, z, entry));
            changes.add(new Change(x, y, z, shown.state(), next.state(), side(old), side(entry)));
        }
        overlay.apply(edits);
        return changes;
    }

    /**
     * Sets each move's target side, entry or none, whatever the cell holds: nothing but undo and
     * redo writes an overlay, so every cell still holds what its checkpoint left. Every result is
     * {@code RESTORED}, with the side it replaced.
     */
    @Override public List<Restore.Result> restore(List<Restore.Move> moves, boolean keep) {
        Overlay overlay = worktree.overlay();
        List<Overlay.Edit> edits = new ArrayList<>(moves.size());
        List<Restore.Result> results = new ArrayList<>(moves.size());
        for (Restore.Move move : moves) {
            Entry current = overlay.get(move.x(), move.y(), move.z());
            results.add(new Restore.Result(Restore.Outcome.RESTORED, move.expect(), side(current)));
            edits.add(new Overlay.Edit(move.x(), move.y(), move.z(), entry(move.targetEntity())));
        }
        overlay.apply(edits);
        return results;
    }

    private static Block shown(Overlay overlay, Map<Long, Block> fromMain, int x, int y, int z) {
        Entry entry = overlay.get(x, y, z);
        return entry != null ? entry.block() : fromMain.get(key(x, y, z));
    }

    /** The {@code main} block of every listed cell that has no entry, reading its sections a batch at a time. */
    private Map<Long, Block> mainBlocks(List<CellList> lists) {
        Overlay overlay = worktree.overlay();
        Map<SectionPos, List<Long>> wanted = new LinkedHashMap<>();
        for (CellList list : lists) {
            for (int i = 0; i < list.size(); i++) {
                int x = list.x(i), y = list.y(i), z = list.z(i);
                if (overlay.get(x, y, z) != null) continue;
                wanted.computeIfAbsent(new SectionPos(x >> 4, y >> 4, z >> 4), k -> new ArrayList<>()).add(key(x, y, z));
            }
        }
        Map<Long, Block> blocks = new HashMap<>();
        List<SectionPos> batch = new ArrayList<>(SECTIONS_PER_READ);
        for (SectionPos position : wanted.keySet()) {
            batch.add(position);
            if (batch.size() == SECTIONS_PER_READ) read(batch, wanted, blocks);
        }
        if (!batch.isEmpty()) read(batch, wanted, blocks);
        return blocks;
    }

    private void read(List<SectionPos> batch, Map<SectionPos, List<Long>> wanted, Map<Long, Block> blocks) {
        if (Thread.currentThread().isInterrupted()) {
            throw new ProtocolError("server_stopping", "The server is stopping; nothing of this change was kept.");
        }
        List<SectionContent> sections = main.readSections(batch);
        for (int s = 0; s < batch.size(); s++) {
            SectionContent section = sections.get(s);
            for (long key : wanted.get(batch.get(s))) {
                int index = SectionContent.cellIndex(x(key), y(key), z(key));
                JsonElement data = section.data().get(index);
                blocks.put(key, new Block(section.states().get(section.cell(index)),
                        data != null && data.isJsonObject() ? data.getAsJsonObject() : null));
            }
        }
        batch.clear();
    }

    /** The overlay side of a change: {@code 0} for no entry, or {@code 1} and the entry. */
    static byte[] side(Entry entry) {
        try {
            ByteArrayOutputStream bytes = new ByteArrayOutputStream();
            DataOutputStream out = new DataOutputStream(bytes);
            if (entry == null) {
                out.writeByte(0);
            } else {
                out.writeByte(1);
                entry.write(out);
            }
            return bytes.toByteArray();
        } catch (IOException impossible) {
            throw new UncheckedIOException(impossible);
        }
    }

    /** The entry a change side holds, or null for none. */
    static Entry entry(byte[] side) {
        if (side == null) throw new ProtocolError("history_damaged", "A worktree checkpoint has no overlay data; it cannot be undone.");
        try {
            DataInputStream in = new DataInputStream(new ByteArrayInputStream(side));
            return in.readByte() == 0 ? null : Entry.read(in);
        } catch (IOException damaged) {
            throw new ProtocolError("history_damaged", "A worktree checkpoint's overlay data cannot be read; it cannot be undone.");
        }
    }

    /** x and z within ±2^25 in 26 bits each, y within ±2048 in 12 bits. */
    private static long key(int x, int y, int z) {
        return ((long) (x + (1 << 25)) << 38) | ((long) (z + (1 << 25)) << 12) | (y + 2048L);
    }

    private static int x(long key) { return (int) (key >>> 38) - (1 << 25); }
    private static int z(long key) { return (int) ((key >>> 12) & ((1 << 26) - 1)) - (1 << 25); }
    private static int y(long key) { return (int) (key & 4095) - 2048; }
}
