package com.jhuanglululu.buildex.comm;

/** The blocks a ray passes through, nearest first, one block at a time so the caller can stop early. */
public final class BlockRay {
    /** Receives each block the ray enters; returns false to stop. */
    public interface Visitor {
        boolean visit(int x, int y, int z);
    }

    private BlockRay() {}

    /**
     * Visits every block from the one holding {@code (x, y, z)} along the direction
     * {@code (dx, dy, dz)} (any length but zero) until {@code distance} blocks from the start, or
     * until {@code visitor} stops. Where the ray leaves a block through an edge or a corner, the
     * blocks beside it are visited too, x before y before z.
     */
    public static void walk(double x, double y, double z, double dx, double dy, double dz, double distance, Visitor visitor) {
        double length = Math.sqrt(dx * dx + dy * dy + dz * dz);
        if (!(length > 0)) throw new IllegalArgumentException("A ray needs a direction");
        dx /= length;
        dy /= length;
        dz /= length;
        int bx = (int) Math.floor(x), by = (int) Math.floor(y), bz = (int) Math.floor(z);
        int sx = dx > 0 ? 1 : -1, sy = dy > 0 ? 1 : -1, sz = dz > 0 ? 1 : -1;
        // How far along the ray each next block border is, and how far apart the borders of one axis are.
        double nextX = border(x, bx, dx), nextY = border(y, by, dy), nextZ = border(z, bz, dz);
        double stepX = dx == 0 ? Double.POSITIVE_INFINITY : 1 / Math.abs(dx);
        double stepY = dy == 0 ? Double.POSITIVE_INFINITY : 1 / Math.abs(dy);
        double stepZ = dz == 0 ? Double.POSITIVE_INFINITY : 1 / Math.abs(dz);
        if (!visitor.visit(bx, by, bz)) return;
        while (true) {
            double next = Math.min(nextX, Math.min(nextY, nextZ));
            if (next > distance) return;
            if (nextX == next) {
                bx += sx;
                nextX += stepX;
            } else if (nextY == next) {
                by += sy;
                nextY += stepY;
            } else {
                bz += sz;
                nextZ += stepZ;
            }
            if (!visitor.visit(bx, by, bz)) return;
        }
    }

    /** The distance along the ray to the first border of the block at {@code block} on one axis. */
    private static double border(double at, int block, double direction) {
        if (direction > 0) return (block + 1 - at) / direction;
        if (direction < 0) return (at - block) / -direction;
        return Double.POSITIVE_INFINITY;
    }
}
