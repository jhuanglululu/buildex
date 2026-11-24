package com.jhuanglululu.buildex.comm;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import org.junit.jupiter.api.Test;

/** A {@code [tp]} target is given as the eye position; the player is moved by their feet. */
class TeleportTest {
    @Test
    void eyesGivenAsFeetPlusEyeHeightGiveTheFeetBackExactly() {
        // A player standing on the block at y 63 has feet at 64.0 and eyes at 65.62.
        Teleport standing = new Teleport(10.5, 65.62, -3.5, null, null);
        assertEquals(64.0, standing.feetY(Teleport.STANDING_EYE_HEIGHT));
        assertEquals(64, standing.feetBlockY(Teleport.STANDING_EYE_HEIGHT));
        assertEquals(10, standing.blockX());
        assertEquals(-4, standing.blockZ());
        // A player scaled to half size has eyes 0.81 above the feet.
        assertEquals(64.0, new Teleport(0, 64.81, 0, null, null).feetY(0.81));
        // Eyes just under a block's top put the feet in the block below.
        assertEquals(63, new Teleport(0, 65.6, 0, null, null).feetBlockY(Teleport.STANDING_EYE_HEIGHT));
    }

    @Test
    void feetAndHeadBlocksMustBothBeInsideTheWorldHeight() {
        double eye = Teleport.STANDING_EYE_HEIGHT;
        assertTrue(new Teleport(0, -64 + eye, 0, null, null).insideHeight(eye, -64, 319));
        assertFalse(new Teleport(0, -65 + eye, 0, null, null).insideHeight(eye, -64, 319));
        // Feet in the top block leave the head above the world.
        assertTrue(new Teleport(0, 318 + eye, 0, null, null).insideHeight(eye, -64, 319));
        assertFalse(new Teleport(0, 319 + eye, 0, null, null).insideHeight(eye, -64, 319));
    }
}
