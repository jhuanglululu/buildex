package com.jhuanglululu.buildex.fake;

import com.jhuanglululu.buildex.comm.Players;
import com.jhuanglululu.buildex.comm.RegionRules;
import com.jhuanglululu.buildex.comm.RegionTarget;
import com.jhuanglululu.buildex.comm.Teleport;
import com.jhuanglululu.buildex.protocol.ProtocolError;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;

/**
 * Standing players put into the {@link FakeBackend}'s world by hand, and the lines told to them.
 * A teleport target is blocked unless its feet and head blocks are air.
 */
public final class FakePlayers implements Players {
    /** One line as {@code tell} delivered it; {@code button} is whether it had a {@code [tp]} button. */
    public record Line(List<String> to, String text, boolean button) {}

    private final FakeBackend backend;
    private final TreeMap<String, Seen> players = new TreeMap<>(String.CASE_INSENSITIVE_ORDER);
    private final List<Line> told = new ArrayList<>();
    private final Map<String, RegionRules> rules = new HashMap<>();

    public FakePlayers(FakeBackend backend) {
        this.backend = backend;
    }

    /** Puts a standing player with eyes at {@code (x, y, z)} into the world, replacing one of the same name. */
    public synchronized Seen put(
        String name,
        double x,
        double y,
        double z,
        float yaw,
        float pitch
    ) {
        Seen seen = new Seen(
            name,
            List.of(x, y, z),
            yaw,
            pitch,
            List.of(x, new Teleport(x, y, z, null, null).feetY(Teleport.STANDING_EYE_HEIGHT), z),
            null
        );
        players.put(name, seen);
        return seen;
    }

    /** Whether a player of that name was there. */
    public synchronized boolean remove(String name) {
        return players.remove(name) != null;
    }

    public synchronized List<Line> told() {
        return List.copyOf(told);
    }

    @Override
    public synchronized List<Seen> players(String world) {
        List<Seen> all = new ArrayList<>(world(world) ? players.values() : List.of());
        all.sort(Comparator.comparing(Seen::name, String.CASE_INSENSITIVE_ORDER));
        return all;
    }

    @Override
    public synchronized Told tell(String world, String text, String player, Teleport teleport) {
        List<String> to = players(world).stream()
            .map(Seen::name)
            .filter(name -> player == null || name.equalsIgnoreCase(player))
            .toList();
        if (to.isEmpty()) {
            if (player != null)
                throw new ProtocolError(
                    "player_not_found",
                    "No player named " + player + " is in world " + world + "."
                );
            throw new ProtocolError("no_players", "No players are in world " + world + ".");
        }
        boolean blocked = teleport != null && blocked(teleport);
        Line line = new Line(to, text, teleport != null && !blocked);
        told.add(line);
        System.out.println(
            "tell "
                + to
                + ": "
                + text
                + (line.button() ? " [tp]" : "")
                + (blocked ? " (teleport blocked)" : "")
        );
        Double standing = blocked
            ? teleport.nearestStanding(
                Teleport.STANDING_EYE_HEIGHT,
                backend.world.minY(),
                backend.world.maxY(),
                y -> free(teleport, y)
            )
            : null;
        return new Told(to, blocked, standing);
    }

    @Override
    public synchronized List<String> rule(String world, boolean show, List<RegionTarget> targets) {
        List<String> names = players(world).stream().map(Seen::name).toList();
        for (String name : names)
            rules.put(name, rules(name).with(show, targets));
        System.out.println((show ? "show " : "hide ") + targets + " for " + names);
        return names;
    }

    /** The player's region rules, kept also while they are out of the world. */
    public synchronized RegionRules rules(String name) {
        return rules.getOrDefault(name, RegionRules.NONE);
    }

    private boolean world(String name) {
        return backend.world.name().equals(name);
    }

    private boolean blocked(Teleport teleport) {
        FakeWorld world = backend.world;
        if (!teleport.insideHeight(Teleport.STANDING_EYE_HEIGHT, world.minY(), world.maxY()))
            return true;
        int y = teleport.feetBlockY(Teleport.STANDING_EYE_HEIGHT);
        return !free(teleport, y) || !free(teleport, y + 1);
    }

    private boolean free(Teleport teleport, int y) {
        return backend.world
            .stateAt(teleport.blockX(), y, teleport.blockZ())
            .equals("minecraft:air");
    }
}
