package com.jhuanglululu.buildex.world;

import com.google.gson.JsonElement;
import java.util.List;
import java.util.SortedMap;

/**
 * What one 16³ section holds, as a world reads it. {@code cells} has 4,096 indices into
 * {@code states} in the order {@code y × 256 + z × 16 + x}; {@code biomes} has 64 indices into
 * {@code biomeNames}, one per 4×4×4 quart in the order {@code qy × 16 + qz × 4 + qx}; {@code data}
 * maps a cell index to its block-entity data. The lists may hold names no cell uses.
 */
public final class SectionContent {
    public static final int CELLS = 4096;
    public static final int QUARTS = 64;
    private final List<String> states;
    private final int[] cells;
    private final List<String> biomeNames;
    private final int[] biomes;
    private final SortedMap<Integer, JsonElement> data;

    public SectionContent(List<String> states, int[] cells, List<String> biomeNames, int[] biomes,
            SortedMap<Integer, JsonElement> data) {
        if (cells.length != CELLS || biomes.length != QUARTS) throw new IllegalArgumentException("section size");
        this.states = states;
        this.cells = cells;
        this.biomeNames = biomeNames;
        this.biomes = biomes;
        this.data = data;
    }

    public List<String> states() { return states; }
    public int cell(int index) { return cells[index]; }
    public List<String> biomeNames() { return biomeNames; }
    public int biome(int quart) { return biomes[quart]; }
    public SortedMap<Integer, JsonElement> data() { return data; }

    /** The cell index of a block position inside its section. */
    public static int cellIndex(int x, int y, int z) { return (y & 15) << 8 | (z & 15) << 4 | (x & 15); }

    /** The quart index of a block position inside its section. */
    public static int quartIndex(int x, int y, int z) { return ((y & 15) >> 2) << 4 | ((z & 15) >> 2) << 2 | (x & 15) >> 2; }
}
