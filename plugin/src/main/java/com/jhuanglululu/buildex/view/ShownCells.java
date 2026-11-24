package com.jhuanglululu.buildex.view;

import com.jhuanglululu.buildex.world.Block;
import com.jhuanglululu.buildex.worktree.Overlay;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collection;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.SortedMap;
import java.util.TreeMap;
import java.util.function.ToIntFunction;

/**
 * The overlay cells a viewer's client is shown, by section: each cell's block and the client's
 * id for its state. Immutable, so packet threads read it while the server thread replaces it.
 */
public final class ShownCells {
    public static final ShownCells EMPTY = new ShownCells(Map.of());

    /**
     * One section's cells, sorted by cell index ({@code y << 8 | z << 4 | x} inside the section),
     * each with its state id and block. Never changed after construction.
     */
    public static final class Section {
        private final int sx, sy, sz;
        private final short[] cells;
        private final int[] ids;
        private final Block[] blocks;

        Section(int sx, int sy, int sz, short[] cells, int[] ids, Block[] blocks) {
            this.sx = sx;
            this.sy = sy;
            this.sz = sz;
            this.cells = cells;
            this.ids = ids;
            this.blocks = blocks;
        }

        public int sx() { return sx; }
        public int sy() { return sy; }
        public int sz() { return sz; }
        public int size() { return cells.length; }

        /** The cell index of the {@code i}th cell. */
        public int cell(int i) { return cells[i]; }

        /** The state id of the {@code i}th cell. */
        public int stateId(int i) { return ids[i]; }

        public Block block(int i) { return blocks[i]; }

        public int x(int i) { return sx * 16 + (cells[i] & 15); }
        public int y(int i) { return sy * 16 + (cells[i] >> 8); }
        public int z(int i) { return sz * 16 + ((cells[i] >> 4) & 15); }

        /** The state id shown at cell index {@code index}, or -1 when the cell is not shown. */
        public int idAt(int index) {
            int at = Arrays.binarySearch(cells, (short) index);
            return at < 0 ? -1 : ids[at];
        }
    }

    /** One section's difference: the cells to show (new or changed) and the cells no longer shown. */
    public static final class Change {
        private final Section show;
        private final short[] reverted;

        Change(Section show, short[] reverted) {
            this.show = show;
            this.reverted = reverted;
        }

        /** The cells to show, with their ids and blocks; it may have no cells. */
        public Section show() { return show; }

        public int sx() { return show.sx; }
        public int sy() { return show.sy; }
        public int sz() { return show.sz; }
        public int revertedCount() { return reverted.length; }

        /** The cell index of the {@code i}th cell no longer shown. */
        public int reverted(int i) { return reverted[i]; }
    }

    private final Map<Long, Section> sections;

    private ShownCells(Map<Long, Section> sections) { this.sections = sections; }

    static long key(int sx, int sy, int sz) {
        return ((long) (sx + (1 << 21)) << 31) | ((long) (sz + (1 << 21)) << 9) | (sy + 256L);
    }

    /** The cell index of a block inside its section. */
    public static int index(int x, int y, int z) { return (y & 15) << 8 | (z & 15) << 4 | (x & 15); }

    /** {@code entries} shown; {@code ids} gives a state's id, or -1 to leave its cells out. */
    public static ShownCells of(List<Overlay.Located> entries, ToIntFunction<String> ids) {
        List<Overlay.Edit> edits = new ArrayList<>(entries.size());
        for (Overlay.Located each : entries) edits.add(new Overlay.Edit(each.x(), each.y(), each.z(), each.entry()));
        return EMPTY.with(edits, ids);
    }

    /**
     * These cells with {@code edits} applied in order: an edit with an entry shows its block,
     * one without stops showing the cell. This object is left unchanged.
     */
    public ShownCells with(List<Overlay.Edit> edits, ToIntFunction<String> ids) {
        if (edits.isEmpty()) return this;
        Map<Long, SortedMap<Integer, Block>> touched = new HashMap<>();
        Map<Long, int[]> positions = new HashMap<>();
        for (Overlay.Edit edit : edits) {
            int sx = edit.x() >> 4, sy = edit.y() >> 4, sz = edit.z() >> 4;
            SortedMap<Integer, Block> cells = touched.computeIfAbsent(key(sx, sy, sz), k -> {
                positions.put(k, new int[] {sx, sy, sz});
                return blocks(sections.get(k));
            });
            int index = index(edit.x(), edit.y(), edit.z());
            if (edit.entry() == null) cells.remove(index); else cells.put(index, edit.entry().block());
        }
        Map<Long, Section> next = new HashMap<>(sections);
        for (Map.Entry<Long, SortedMap<Integer, Block>> each : touched.entrySet()) {
            int[] at = positions.get(each.getKey());
            Section section = section(at[0], at[1], at[2], each.getValue(), ids);
            if (section == null) next.remove(each.getKey()); else next.put(each.getKey(), section);
        }
        return new ShownCells(next);
    }

    private static SortedMap<Integer, Block> blocks(Section section) {
        SortedMap<Integer, Block> cells = new TreeMap<>();
        if (section != null) for (int i = 0; i < section.size(); i++) cells.put(section.cell(i), section.block(i));
        return cells;
    }

    /** The section of {@code cells}, leaving out states without an id; null when none is left. */
    private static Section section(int sx, int sy, int sz, SortedMap<Integer, Block> cells, ToIntFunction<String> ids) {
        short[] indexes = new short[cells.size()];
        int[] stateIds = new int[cells.size()];
        Block[] blocks = new Block[cells.size()];
        int n = 0;
        for (Map.Entry<Integer, Block> cell : cells.entrySet()) {
            int id = ids.applyAsInt(cell.getValue().state());
            if (id < 0) continue;
            indexes[n] = (short) (int) cell.getKey();
            stateIds[n] = id;
            blocks[n] = cell.getValue();
            n++;
        }
        if (n == 0) return null;
        return new Section(sx, sy, sz, Arrays.copyOf(indexes, n), Arrays.copyOf(stateIds, n), Arrays.copyOf(blocks, n));
    }

    /** How many cells are shown. */
    public int size() {
        int size = 0;
        for (Section section : sections.values()) size += section.size();
        return size;
    }

    /** The section, or null when it shows no cell. */
    public Section section(int sx, int sy, int sz) { return sections.get(key(sx, sy, sz)); }

    /** The state id shown at a cell, or -1 when the cell is not shown. */
    public int id(int x, int y, int z) {
        Section section = sections.get(key(x >> 4, y >> 4, z >> 4));
        return section == null ? -1 : section.idAt(index(x, y, z));
    }

    public Collection<Section> sections() { return sections.values(); }

    /** The sections of chunk {@code (cx, cz)} from section y {@code minSy} to {@code maxSy}, bottom first. */
    public List<Section> chunk(int cx, int cz, int minSy, int maxSy) {
        List<Section> found = new ArrayList<>();
        if (sections.isEmpty()) return found;
        for (int sy = minSy; sy <= maxSy; sy++) {
            Section section = sections.get(key(cx, sy, cz));
            if (section != null) found.add(section);
        }
        return found;
    }

    /**
     * What a client shown {@code from} needs to be shown {@code to}: per section, the cells that
     * are new or show another block, and the cells {@code to} no longer shows.
     */
    public static List<Change> diff(ShownCells from, ShownCells to) {
        Set<Long> keys = new HashSet<>(from.sections.keySet());
        keys.addAll(to.sections.keySet());
        List<Change> changes = new ArrayList<>();
        for (long key : keys) {
            Change change = diff(from.sections.get(key), to.sections.get(key));
            if (change != null) changes.add(change);
        }
        return changes;
    }

    /** Null when the two show the same. */
    private static Change diff(Section from, Section to) {
        Section any = to != null ? to : from;
        int fromSize = from == null ? 0 : from.size(), toSize = to == null ? 0 : to.size();
        short[] showCells = new short[toSize];
        int[] showIds = new int[toSize];
        Block[] showBlocks = new Block[toSize];
        short[] reverted = new short[fromSize];
        int shown = 0, gone = 0, i = 0, j = 0;
        while (i < fromSize || j < toSize) {
            int a = i < fromSize ? from.cells[i] : Integer.MAX_VALUE;
            int b = j < toSize ? to.cells[j] : Integer.MAX_VALUE;
            if (a < b) {
                reverted[gone++] = (short) a;
                i++;
                continue;
            }
            boolean same = a == b && from.ids[i] == to.ids[j] && from.blocks[i].equals(to.blocks[j]);
            if (!same) {
                showCells[shown] = (short) b;
                showIds[shown] = to.ids[j];
                showBlocks[shown] = to.blocks[j];
                shown++;
            }
            if (a == b) i++;
            j++;
        }
        if (shown == 0 && gone == 0) return null;
        Section show = new Section(any.sx, any.sy, any.sz, Arrays.copyOf(showCells, shown), Arrays.copyOf(showIds, shown),
                Arrays.copyOf(showBlocks, shown));
        return new Change(show, Arrays.copyOf(reverted, gone));
    }
}
