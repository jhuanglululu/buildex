package com.jhuanglululu.buildex.world;

import com.jhuanglululu.buildex.protocol.ProtocolError;
import java.util.List;

/**
 * One world as the protocol uses it: the Minecraft world on a server, or an in-memory world in
 * tests. Methods block and are called off the server thread; {@link #write} and {@link #restore}
 * are called for one change at a time.
 */
public interface WorldAccess {
    String name();

    /** Lowest block y, inclusive. */
    int minY();

    /** Highest block y, inclusive. */
    int maxY();

    /** The sections at {@code at}, in that order, loading chunks as needed. */
    List<SectionContent> readSections(List<SectionPos> at) throws ProtocolError;

    /**
     * Checks every state and every data value, then every read against the world, then writes
     * the cells. Returns the cells whose state or data changed. On any failure nothing is left
     * changed and the error says why.
     */
    List<Change> write(Write write) throws ProtocolError;

    /**
     * Puts back the {@code before} block, with its block-entity data, of every change whose cell
     * still holds the {@code after} state; the others are skipped. States are compared, not data.
     * The writes are verified; on a failure nothing is left changed and the error says why.
     * {@code keepSkipped} limits how many skipped cells are listed, not how many are counted.
     */
    Restore restore(List<Change> changes, int keepSkipped) throws ProtocolError;
}
