package com.jhuanglululu.buildex.comm;

import java.util.function.IntPredicate;

/**
 * Where a {@code [tp]} button takes the clicking player: their eyes at {@code (x, y, z)}.
 * {@code yaw} and {@code pitch} are null to keep the player's own.
 */
public record Teleport(double x, double y, double z, Float yaw, Float pitch) {
    /** A standing player's eye height at normal scale, used before anyone has clicked. */
    public static final double STANDING_EYE_HEIGHT = 1.62;

    /**
     * The feet y for a player whose eyes are {@code eyeHeight} above their feet. Rounded to a
     * millionth of a block, so eyes reported as feet plus eye height give the feet back exactly.
     */
    public double feetY(double eyeHeight) {
        return Math.round((y - eyeHeight) * 1_000_000) / 1_000_000.0;
    }

    /**
     * The y of the feet block; the head block is the one above. The target is blocked unless
     * both are passable and inside {@code minY} to {@code maxY}, inclusive.
     */
    public int feetBlockY(double eyeHeight) {
        return (int) Math.floor(feetY(eyeHeight));
    }

    /** Whether the feet and head blocks are inside the world height {@code minY} to {@code maxY}, inclusive. */
    public boolean insideHeight(double eyeHeight, int minY, int maxY) {
        int feet = feetBlockY(eyeHeight);
        return feet >= minY && feet + 1 <= maxY;
    }

    /**
     * The eye height of a player standing in this column at the height nearest to the target: on a
     * block that is not passable, with the two blocks above it passable. Null when there is none
     * inside {@code minY} to {@code maxY}, inclusive.
     */
    public Double nearestStanding(double eyeHeight, int minY, int maxY, IntPredicate passable) {
        int target = Math.clamp(feetBlockY(eyeHeight), minY, maxY);
        for (int away = 0; away <= maxY - minY; away++) {
            for (int feet : new int[] {target - away, target + away}) {
                if (feet <= minY || feet + 1 > maxY)
                    continue;
                if (passable.test(feet) && passable.test(feet + 1) && !passable.test(feet - 1))
                    return feet + eyeHeight;
            }
        }
        return null;
    }

    /** The x of the feet and head blocks. */
    public int blockX() {
        return (int) Math.floor(x);
    }

    /** The z of the feet and head blocks. */
    public int blockZ() {
        return (int) Math.floor(z);
    }
}
