package com.jhuanglululu.buildex.world;

import static org.junit.jupiter.api.Assertions.assertEquals;

import com.jhuanglululu.buildex.world.CapturedEntity.Cells;
import org.junit.jupiter.api.Test;

/** Which cells make a worktree capture leave an entity out, from bounding boxes worked out by hand. */
class CapturedEntityTest {
    @Test
    void aHangingEntityHoldsItsOwnCellsAndTheBlockItHangsOn() {
        // An item frame in cell (10, 64, 4) on the north face of the block at z 5: 1/16 thick, ending on that face.
        assertEquals(new Cells(10, 64, 4, 10, 64, 5), CapturedEntity.hanging(10.125, 64.125, 4.9375, 10.875, 64.875, 5.0, 0, 0, 1));
        // A 2 × 1 painting on the east face of the wall at x -3, spanning z -6 to -5.
        assertEquals(new Cells(-3, 70, -6, -2, 70, -5), CapturedEntity.hanging(-2.0, 70.0, -6.0, -1.9375, 71.0, -4.0, -1, 0, 0));
        // An item frame lying on the floor: the block under it.
        assertEquals(new Cells(3, 63, 7, 3, 64, 7), CapturedEntity.hanging(3.125, 64.0, 7.125, 3.875, 64.0625, 7.875, 0, -1, 0));
    }

    @Test
    void aStandingEntityHoldsItsOwnCellsAndTheBlockUnderIt() {
        // An armour stand at (3.5, 64, 7.5) on a full block.
        assertEquals(new Cells(3, 63, 7, 3, 65, 7), CapturedEntity.standing(3.25, 64.0, 7.25, 3.75, 65.975, 7.75));
        // The same on a bottom slab in cell y 64, which its box already touches.
        assertEquals(new Cells(3, 64, 7, 3, 66, 7), CapturedEntity.standing(3.25, 64.5, 7.25, 3.75, 66.475, 7.75));
        // A player across the x 0 face, below zero, and across z 2.
        assertEquals(new Cells(-1, 63, 1, 0, 65, 2), CapturedEntity.standing(-0.3, 64.0, 1.7, 0.3, 65.8, 2.3));
    }

    @Test
    void aBoxWithoutThicknessTouchesTheCellItIsIn() {
        assertEquals(new Cells(0, 64, -1, 0, 64, -1), CapturedEntity.touched(0.5, 64.0, -0.5, 0.5, 64.0, -0.5));
    }
}
