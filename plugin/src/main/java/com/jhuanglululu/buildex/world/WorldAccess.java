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
     * Checks {@code write}'s states and data as {@link #write} does and returns what it would
     * store, without reading or changing the world. Worktrees use it to store what {@code main}
     * would.
     */
    Prepared prepare(Write write) throws ProtocolError;

    /**
     * Returns each move's cell to its target block. A cell holding the target state, unless that
     * is also {@code expect}, is not written. A cell holding neither is written over, or with
     * {@code keep} left alone. States are compared, not data. The writes are verified; on a
     * failure nothing is left changed and the error says why. The results follow {@code moves}.
     */
    List<Restore.Result> restore(List<Restore.Move> moves, boolean keep) throws ProtocolError;
}
