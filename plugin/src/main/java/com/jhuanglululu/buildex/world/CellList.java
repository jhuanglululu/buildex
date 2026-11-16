package com.jhuanglululu.buildex.world;

import java.util.Arrays;

/**
 * Cells {@code [x, y, z, state_index]} packed four ints each, so two million of them take 32 MB
 * instead of two million objects.
 */
public final class CellList {
    private int[] values;
    private int size;

    public CellList() { values = new int[64]; }

    public void add(int x, int y, int z, int state) {
        if (values.length < (size + 1) * 4) values = Arrays.copyOf(values, Math.max(64, values.length * 2));
        int at = size * 4;
        values[at] = x;
        values[at + 1] = y;
        values[at + 2] = z;
        values[at + 3] = state;
        size++;
    }

    public int size() { return size; }
    public int x(int i) { return values[i * 4]; }
    public int y(int i) { return values[i * 4 + 1]; }
    public int z(int i) { return values[i * 4 + 2]; }
    public int state(int i) { return values[i * 4 + 3]; }

    /** {@code [x, y, z]} of cell {@code i}, as messages show a position. */
    public String position(int i) { return position(x(i), y(i), z(i)); }

    public static String position(int x, int y, int z) { return "[" + x + ", " + y + ", " + z + "]"; }
}
