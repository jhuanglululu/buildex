package com.jhuanglululu.buildex.world;

/** The cell-by-cell writes undo and redo make: each cell is returned to a stored block. */
public final class Restore {
    private Restore() {}

    /**
     * Return the cell to {@code target} with its block-entity data ({@code targetEntity}, null
     * for none). {@code expect} is the state the cell holds if nothing changed it since.
     */
    @SuppressWarnings("ArrayRecordComponent") // Written to the world as bytes; no equality is taken.
    public record Move(int x, int y, int z, String expect, String target, byte[] targetEntity) {}

    public enum Outcome {
        /** The cell already holds the target state and differs from {@code expect}: not written. */
        UNCHANGED,
        /** The cell held {@code expect} and was written. */
        RESTORED,
        /** The cell held another state and was written over. */
        OVERRIDDEN,
        /** The cell held another state and was left alone, as asked. */
        SKIPPED,
    }

    /**
     * What one move did and the block the cell held before it: its state, and its whole block
     * entity in the world's own form (null for none, and always null when skipped).
     */
    @SuppressWarnings("ArrayRecordComponent") // Stored and written back as bytes; no equality is taken.
    public record Result(Outcome outcome, String found, byte[] foundEntity) {}
}
