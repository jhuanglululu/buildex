package com.jhuanglululu.buildex.world;

import com.jhuanglululu.buildex.protocol.ProtocolError;
import java.util.List;

/**
 * One world as the protocol uses it: the Minecraft world on a server, or an in-memory world in
 * tests. Methods block and are called off the server thread; {@link #write} is called for one
 * commit at a time.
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
}
