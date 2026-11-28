package com.jhuanglululu.buildex.comm;

import static org.junit.jupiter.api.Assertions.assertEquals;

import java.util.ArrayList;
import java.util.List;
import org.junit.jupiter.api.Test;

/** The blocks a player's view passes through, nearest first. */
class BlockRayTest {
    private static List<List<Integer>> walk(double x, double y, double z, double dx, double dy, double dz, double distance, int stopAfter) {
        List<List<Integer>> blocks = new ArrayList<>();
        BlockRay.walk(x, y, z, dx, dy, dz, distance, (bx, by, bz) -> {
            blocks.add(List.of(bx, by, bz));
            return blocks.size() < stopAfter;
        });
        return blocks;
    }

    @Test
    void aStraightRayVisitsEachBlockUpToItsDistanceAlsoAtNegativeCoordinates() {
        assertEquals(List.of(List.of(0, 64, 0), List.of(1, 64, 0), List.of(2, 64, 0), List.of(3, 64, 0)),
                walk(0.5, 64.5, 0.5, 2, 0, 0, 3, 100));
        assertEquals(List.of(List.of(-1, 64, -1), List.of(-2, 64, -1), List.of(-3, 64, -1)),
                walk(-0.5, 64.5, -0.5, -1, 0, 0, 2, 100));
        // Looking straight down from eyes at 65.62 reaches the block under the feet first.
        assertEquals(List.of(List.of(4, 65, 4), List.of(4, 64, 4), List.of(4, 63, 4)), walk(4.5, 65.62, 4.5, 0, -1, 0, 2, 100));
    }

    @Test
    void aSlantedRayCrossesTheNearerBorderFirstAndStopsWhenTold() {
        // Along (2, 1, 0) from (0.5, 0.5, 0.5): x = 1 at 0.56 blocks, y = 1 at 1.12, x = 2 at 1.68, x = 3 at 2.80.
        assertEquals(List.of(List.of(0, 0, 0), List.of(1, 0, 0), List.of(1, 1, 0), List.of(2, 1, 0)),
                walk(0.5, 0.5, 0.5, 2, 1, 0, 2.5, 100));
        assertEquals(List.of(List.of(0, 0, 0), List.of(1, 0, 0)), walk(0.5, 0.5, 0.5, 2, 1, 0, 2.5, 2));
    }
}
