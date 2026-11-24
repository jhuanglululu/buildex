package com.jhuanglululu.buildex.comm;

import com.jhuanglululu.buildex.protocol.ProtocolError;
import java.time.Instant;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.function.Supplier;

/**
 * The annotations of every world, in memory only, by id in the order they were first put. An
 * annotation is gone once its {@code expires} has passed. Safe to call from several threads;
 * the drawing reads {@link #all} on the server thread.
 */
public final class Annotations {
    public static final int MAX_PER_WORLD = 128;
    private final Supplier<Instant> clock;
    private final Map<String, Map<String, Annotation>> worlds = new HashMap<>();

    public Annotations(Supplier<Instant> clock) { this.clock = clock; }

    public Instant now() { return clock.get(); }

    /**
     * Stores {@code annotation}, replacing one of the same id. Throws {@code annotation_limit}
     * when the world already has {@link #MAX_PER_WORLD} others.
     */
    public synchronized Annotation put(String world, Annotation annotation) {
        Map<String, Annotation> annotations = live(world, clock.get());
        if (!annotations.containsKey(annotation.id()) && annotations.size() >= MAX_PER_WORLD) {
            throw new ProtocolError("annotation_limit", "World " + world + " already has " + MAX_PER_WORLD
                    + " annotations; remove some or wait for them to expire.");
        }
        annotations.put(annotation.id(), annotation);
        return annotation;
    }

    /** The world's annotations that have not expired. */
    public synchronized List<Annotation> list(String world) { return new ArrayList<>(live(world, clock.get()).values()); }

    /** Throws {@code annotation_not_found} when there is no such annotation, also an expired one. */
    public synchronized void remove(String world, String id) {
        Map<String, Annotation> annotations = live(world, clock.get());
        if (annotations.remove(id) == null) {
            throw new ProtocolError("annotation_not_found", "Annotation \"" + id + "\" not found in world " + world
                    + " (it may have expired)" + ProtocolError.existing("annotations", List.copyOf(annotations.keySet())));
        }
    }

    /** Every world's annotations that have not expired, by world. */
    public synchronized Map<String, List<Annotation>> all() {
        Map<String, List<Annotation>> all = new HashMap<>();
        Instant now = clock.get();
        for (String world : List.copyOf(worlds.keySet())) {
            List<Annotation> each = new ArrayList<>(live(world, now).values());
            if (!each.isEmpty()) all.put(world, each);
        }
        return all;
    }

    /** Forgets every annotation, as the plugin stops. */
    public synchronized void clear() { worlds.clear(); }

    private Map<String, Annotation> live(String world, Instant now) {
        Map<String, Annotation> annotations = worlds.computeIfAbsent(world, key -> new LinkedHashMap<>());
        annotations.values().removeIf(annotation -> !annotation.expires().isAfter(now));
        return annotations;
    }
}
