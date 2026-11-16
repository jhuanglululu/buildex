package com.jhuanglululu.buildex.world;

import com.jhuanglululu.buildex.protocol.ProtocolError;

/** The errors every world gives for the same failure, so a fake world answers like the real one. */
public final class WriteErrors {
    private WriteErrors() {}

    public static ProtocolError unknownState(Write write, int index) {
        String used = write.firstUse(index);
        String state = write.states().get(index);
        return new ProtocolError("invalid_state", used == null
                ? "Unknown block state in states[" + index + "]: " + state + "; use a state from the catalog."
                : "Unknown block state at " + used + ": " + state + "; use a state from the catalog.");
    }

    public static ProtocolError invalidData(String position, String problem) {
        return new ProtocolError("invalid_data", "Invalid block-entity data at " + position + ": " + problem);
    }

    public static ProtocolError worldChanged(String position) {
        return new ProtocolError("world_changed", "The world changed at " + position
                + " since the script read it; nothing was changed, run the script again.");
    }
}
