package com.jhuanglululu.buildex.world;

import com.google.gson.JsonObject;

/**
 * One entity a capture read from the world: its record, as sent to the client, and what a
 * worktree capture decides with, which is never sent. A worktree capture leaves out every mob, and
 * every other entity whose {@code cells} hold an overlay entry.
 *
 * @param mob whether the entity is a mob (a Bukkit {@code Mob})
 * @param cells the cells the entity's bounding box touches, and the cells that hold it up
 */
public record CapturedEntity(JsonObject record, boolean mob, Cells cells) {
    /** The cells from {@code (x1, y1, z1)} to {@code (x2, y2, z2)}, both corners inclusive, lower corner first. */
    public record Cells(int x1, int y1, int z1, int x2, int y2, int z2) {
        public boolean contains(int x, int y, int z) {
            return x >= x1 && y >= y1 && z >= z1 && x <= x2 && y <= y2 && z <= z2;
        }

        /** The number of cells, which can exceed an int. */
        public long volume() { return ((long) x2 - x1 + 1) * ((long) y2 - y1 + 1) * ((long) z2 - z1 + 1); }
    }

    /**
     * The cells a bounding box touches: those whose inside it overlaps. A box that ends on a
     * block face does not touch the block past it; a box with no thickness along an axis
     * touches the one cell it lies in.
     */
    public static Cells touched(double minX, double minY, double minZ, double maxX, double maxY, double maxZ) {
        int x1 = floor(minX), y1 = floor(minY), z1 = floor(minZ);
        return new Cells(x1, y1, z1, last(x1, maxX), last(y1, maxY), last(z1, maxZ));
    }

    /**
     * {@link #touched} and the layer of cells under it that holds up an entity standing on the
     * box's bottom face: the layer just below {@code minY}, which is inside the box already when
     * the entity stands on a block lower than a full one, such as a slab.
     */
    public static Cells standing(double minX, double minY, double minZ, double maxX, double maxY, double maxZ) {
        Cells box = touched(minX, minY, minZ, maxX, maxY, maxZ);
        return new Cells(box.x1, (int) Math.ceil(minY) - 1, box.z1, box.x2, box.y2, box.z2);
    }

    /**
     * {@link #touched} and the cells behind it that hold up an entity hanging on a block face,
     * one step toward {@code (dx, dy, dz)}, the direction of the face it is attached to.
     */
    public static Cells hanging(double minX, double minY, double minZ, double maxX, double maxY, double maxZ,
            int dx, int dy, int dz) {
        Cells box = touched(minX, minY, minZ, maxX, maxY, maxZ);
        return new Cells(box.x1 + Math.min(dx, 0), box.y1 + Math.min(dy, 0), box.z1 + Math.min(dz, 0),
                box.x2 + Math.max(dx, 0), box.y2 + Math.max(dy, 0), box.z2 + Math.max(dz, 0));
    }

    private static int floor(double value) { return (int) Math.floor(value); }

    /** The last cell a box from cell {@code first} to {@code max} touches. */
    private static int last(int first, double max) { return Math.max(first, (int) Math.ceil(max) - 1); }
}
