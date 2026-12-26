package com.jhuanglululu.buildex.comm;

import com.jhuanglululu.buildex.protocol.ProtocolError;
import java.util.List;

/** The players of a world as the protocol sees them, and chat lines to them. Methods block. */
public interface Players {
    /** The block a player looks at: {@code at} {@code [x, y, z]}, {@code face} in lower case, {@code state} the block state. */
    record Target(List<Integer> at, String face, String state) {}

    /** {@code eye} and {@code feet} are {@code [x, y, z]}; {@code target} is null when no block is in reach. */
    record Seen(
        String name,
        List<Double> eye,
        float yaw,
        float pitch,
        List<Double> feet,
        Target target
    ) {}

    /**
     * {@code blocked} when a teleport was asked for and its target was blocked, so the line has no
     * button; {@code standing} is then the nearest eye height in that column where a player can
     * stand, or null.
     */
    record Told(List<String> delivered, boolean blocked, Double standing) {}

    /**
     * The players in {@code world} a capture would show, so never spectators, invisible or
     * vanished players, ordered by name.
     */
    List<Seen> players(String world) throws ProtocolError;

    /**
     * Sends {@code text} to {@code player} (any case), or to every player in {@code world} when it
     * is null, with a {@code [tp]} button when {@code teleport} is given and not blocked. Throws
     * {@code player_not_found} or {@code no_players}.
     */
    Told tell(String world, String text, String player, Teleport teleport) throws ProtocolError;

    /**
     * Adds a rule to show or hide each of {@code targets}, in that order, to the region rules of
     * every player in {@code world}, spectators and vanished ones too, and returns the names of
     * those {@link #players} lists, in name order.
     */
    List<String> rule(String world, boolean show, List<RegionTarget> targets) throws ProtocolError;
}
