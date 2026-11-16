package com.jhuanglululu.buildex.world;

/**
 * One cell a write changed: the state before and after, and the complete block-entity data of
 * each side in the world's own form (null for a block without a block entity). The data is
 * opaque outside the world that wrote it and is never sent to clients; undo writes
 * {@code beforeEntity} back.
 */
@SuppressWarnings("ArrayRecordComponent") // Stored and written back as bytes; no equality is taken.
public record Change(int x, int y, int z, String before, String after, byte[] beforeEntity, byte[] afterEntity) {}
