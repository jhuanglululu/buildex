package com.jhuanglululu.buildex.world;

import java.util.List;

/**
 * What putting back one checkpoint's {@code before} blocks did: the cells restored (state index
 * unused), the first skipped cells up to the limit asked for, and how many were skipped in all.
 */
public record Restore(CellList restored, List<Skipped> skipped, int skippedTotal) {
    /** A cell left alone because it no longer holds the checkpoint's {@code after} state. */
    public record Skipped(int x, int y, int z, String expected, String found) {}
}
