package com.jhuanglululu.buildex.worktree;

import com.jhuanglululu.buildex.protocol.ProtocolError;
import com.jhuanglululu.buildex.world.Block;
import com.jhuanglululu.buildex.world.BlockEntityFields;
import com.jhuanglululu.buildex.world.SectionContent;
import com.jhuanglululu.buildex.world.SectionPos;
import com.jhuanglululu.buildex.world.WorldAccess;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/** Reads the blocks {@code main} holds at many cells, a batch of sections at a time, loading chunks as needed. */
final class MainBlocks {
    /** Sections of {@code main} read at once. */
    private static final int SECTIONS_PER_READ = 256;
    private final Map<SectionPos, List<Long>> wanted = new LinkedHashMap<>();

    void add(int x, int y, int z) {
        wanted.computeIfAbsent(new SectionPos(x >> 4, y >> 4, z >> 4), k -> new ArrayList<>()).add(key(x, y, z));
    }

    /** The block at every added cell, by {@link #key}. */
    Map<Long, Block> read(WorldAccess main) {
        Map<Long, Block> blocks = new HashMap<>();
        List<SectionPos> batch = new ArrayList<>(SECTIONS_PER_READ);
        for (SectionPos position : wanted.keySet()) {
            batch.add(position);
            if (batch.size() == SECTIONS_PER_READ) read(main, batch, blocks);
        }
        if (!batch.isEmpty()) read(main, batch, blocks);
        return blocks;
    }

    private void read(WorldAccess main, List<SectionPos> batch, Map<Long, Block> blocks) {
        if (Thread.currentThread().isInterrupted()) {
            throw new ProtocolError("server_stopping", "The server is stopping; nothing of this change was kept.");
        }
        List<SectionContent> sections = main.readSections(batch);
        for (int s = 0; s < batch.size(); s++) {
            SectionContent section = sections.get(s);
            for (long key : wanted.get(batch.get(s))) {
                int index = SectionContent.cellIndex(x(key), y(key), z(key));
                // Only the written fields: what an entry stores and a commit takes.
                blocks.put(key, new Block(section.states().get(section.cell(index)),
                        BlockEntityFields.written(section.data().get(index))));
            }
        }
        batch.clear();
    }

    /**
     * Whether {@code actual} is the block {@code expected} names: the same state, and the same
     * data unless {@code expected} has none, as data counts only for blocks that take written data.
     */
    static boolean matches(Block actual, Block expected) {
        return actual.state().equals(expected.state()) && (expected.data() == null || expected.data().equals(actual.data()));
    }

    /** x and z within ±2^25 in 26 bits each, y within ±2048 in 12 bits. */
    static long key(int x, int y, int z) {
        return ((long) (x + (1 << 25)) << 38) | ((long) (z + (1 << 25)) << 12) | (y + 2048L);
    }

    static int x(long key) { return (int) (key >>> 38) - (1 << 25); }
    static int z(long key) { return (int) ((key >>> 12) & ((1 << 26) - 1)) - (1 << 25); }
    static int y(long key) { return (int) (key & 4095) - 2048; }
}
