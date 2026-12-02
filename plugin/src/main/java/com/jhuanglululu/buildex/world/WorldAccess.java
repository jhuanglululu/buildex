package com.jhuanglululu.buildex.world;

import com.google.gson.JsonObject;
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
     * The sections at {@code at}, as {@link #readSections} reads them, and the entities of their
     * chunks whose origin is inside {@code box} ({@code [x1, y1, z1, x2, y2, z2]}, lower corner
     * first). Entities always come from the world itself; a worktree only leaves some out.
     */
    Captured capture(List<SectionPos> at, int[] box) throws ProtocolError;

    /** The lighting properties of a block state this world's sections hold. */
    StateLight light(String state);

    /**
     * The section data each block shows when it is not read from the world but placed from its
     * state and written data alone, as a worktree's entries are; null for a block that shows none.
     */
    List<JsonObject> shown(List<Block> blocks) throws ProtocolError;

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
