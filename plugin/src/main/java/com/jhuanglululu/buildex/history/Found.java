package com.jhuanglululu.buildex.history;

/**
 * The block an undo found in a cell it wrote, which redo puts back: its state and whole block
 * entity in the world's own form (null for none).
 */
@SuppressWarnings("ArrayRecordComponent") // Stored and written back as bytes; no equality is taken.
public record Found(String state, byte[] entity) {}
