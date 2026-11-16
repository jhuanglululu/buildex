package com.jhuanglululu.buildex.world;

/** A section position: block coordinates divided by 16, rounded down. */
public record SectionPos(int x, int y, int z) {
    @Override public String toString() { return "[" + x + ", " + y + ", " + z + "]"; }
}
