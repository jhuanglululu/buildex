package com.jhuanglululu.buildex.worktree;

import com.jhuanglululu.buildex.protocol.ProtocolError;
import com.jhuanglululu.buildex.world.Block;
import java.io.IOException;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.function.BiConsumer;
import java.util.function.Consumer;

/**
 * A worktree's sparse overlay: one {@link Entry} per cell it changed, kept by section. Changes are
 * saved before they are applied, so what is in memory is always on disk too. Safe to call from
 * several threads.
 */
public final class Overlay {
    /** Sets the entry at a cell, or removes it when {@code entry} is null. */
    public record Edit(int x, int y, int z, Entry entry) {}

    /** An entry and its cell. */
    public record Located(int x, int y, int z, Entry entry) {}

    private final OverlayFiles files;
    private final BiConsumer<String, Throwable> warn;
    private final Map<Long, Map<Integer, Entry>> sections = new HashMap<>();
    /** One instance per state name, as overlays repeat a few states many times. */
    private final Map<String, String> names = new HashMap<>();
    private int size;
    /** Told every applied change, in order, while the overlay is locked; it must return quickly. */
    private volatile Consumer<List<Edit>> applied = edits -> {};

    /** {@code files} is null for an overlay kept only in memory. */
    Overlay(OverlayFiles files, List<Edit> saved, BiConsumer<String, Throwable> warn) {
        this.files = files;
        this.warn = warn;
        for (Edit edit : saved)
            put(edit);
    }

    static long sectionKey(int sx, int sy, int sz) {
        return ((long) (sx + (1 << 21)) << 31) | ((long) (sz + (1 << 21)) << 9) | (sy + 256L);
    }

    private static int cellIndex(int x, int y, int z) {
        return (y & 15) << 8 | (z & 15) << 4 | (x & 15);
    }

    /** {@code listener} is told the edits of every later {@link #apply}, after they are applied. */
    void onApply(Consumer<List<Edit>> listener) {
        applied = listener;
    }

    public synchronized Entry get(int x, int y, int z) {
        Map<Integer, Entry> section = sections.get(sectionKey(x >> 4, y >> 4, z >> 4));
        return section == null ? null : section.get(cellIndex(x, y, z));
    }

    /** The entries of one section by cell index, a copy; empty when it has none. */
    public synchronized Map<Integer, Entry> section(int sx, int sy, int sz) {
        Map<Integer, Entry> section = sections.get(sectionKey(sx, sy, sz));
        return section == null ? Map.of() : new HashMap<>(section);
    }

    public synchronized int size() {
        return size;
    }

    /** The box around every entry, or null when there are none. */
    public synchronized List<Integer> box() {
        if (size == 0)
            return null;
        int[] box = {
            Integer.MAX_VALUE,
            Integer.MAX_VALUE,
            Integer.MAX_VALUE,
            Integer.MIN_VALUE,
            Integer.MIN_VALUE,
            Integer.MIN_VALUE,
        };
        each((x, y, z, entry) -> {
            box[0] = Math.min(box[0], x);
            box[1] = Math.min(box[1], y);
            box[2] = Math.min(box[2], z);
            box[3] = Math.max(box[3], x);
            box[4] = Math.max(box[4], y);
            box[5] = Math.max(box[5], z);
        });
        return List.of(box[0], box[1], box[2], box[3], box[4], box[5]);
    }

    /** Every entry with its cell, in no particular order. */
    public synchronized List<Located> entries() {
        List<Located> all = new ArrayList<>(size);
        each((x, y, z, entry) -> all.add(new Located(x, y, z, entry)));
        return all;
    }

    private interface Visitor {
        void visit(int x, int y, int z, Entry entry);
    }

    private void each(Visitor visitor) {
        for (Map.Entry<Long, Map<Integer, Entry>> section : sections.entrySet()) {
            long key = section.getKey();
            int sx = (int) (key >>> 31) - (1 << 21),
                sz = (int) ((key >>> 9) & ((1 << 22) - 1)) - (1 << 21),
                sy = (int) (key & 511) - 256;
            for (Map.Entry<Integer, Entry> cell : section.getValue().entrySet()) {
                int index = cell.getKey();
                visitor.visit(
                    sx * 16 + (index & 15),
                    sy * 16 + (index >> 8),
                    sz * 16 + ((index >> 4) & 15),
                    cell.getValue()
                );
            }
        }
    }

    /**
     * Saves {@code edits} and then applies them, in order. When saving fails nothing is applied
     * and the error says so.
     */
    public synchronized void apply(List<Edit> edits) {
        if (edits.isEmpty())
            return;
        if (files != null) {
            try {
                files.append(edits);
            } catch (IOException failure) {
                warn.accept("Could not save a worktree change to " + files.folder(), failure);
                throw new ProtocolError(
                    "write_failed",
                    "The worktree's change could not be saved; nothing was changed. See the server log."
                );
            }
        }
        for (Edit edit : edits)
            put(edit);
        applied.accept(List.copyOf(edits));
        if (files != null && files.wantsCompaction()) {
            try {
                files.compact(entries());
            } catch (IOException failure) {
                // The journal still holds every change; compaction is tried again after the next one.
                warn.accept("Could not compact the worktree overlay in " + files.folder(), failure);
            }
        }
    }

    private void put(Edit edit) {
        long key = sectionKey(edit.x() >> 4, edit.y() >> 4, edit.z() >> 4);
        int index = cellIndex(edit.x(), edit.y(), edit.z());
        if (edit.entry() == null) {
            Map<Integer, Entry> section = sections.get(key);
            if (section != null && section.remove(index) != null) {
                size--;
                if (section.isEmpty())
                    sections.remove(key);
            }
            return;
        }
        Entry entry = edit.entry();
        Entry shared =
            new Entry(shared(entry.block()), shared(entry.base()), shared(entry.original()));
        if (sections.computeIfAbsent(key, k -> new HashMap<>()).put(index, shared) == null)
            size++;
    }

    /** {@code block} with the one instance of its state name; null for null. */
    private Block shared(Block block) {
        return block == null
            ? null
            : new Block(names.computeIfAbsent(block.state(), s -> s), block.data());
    }
}
