package com.jhuanglululu.buildex.history;

import com.jhuanglululu.buildex.world.Change;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.function.Function;

/** Checkpoints held in memory until the process ends, for the in-memory world. */
public final class MemoryHistory implements History {
    private final int keep;
    private final Map<String, AtomicInteger> counters = new ConcurrentHashMap<>();
    private final Map<List<String>, Store> stores = new ConcurrentHashMap<>();

    /** {@code keep} is how many checkpoints each branch keeps. */
    public MemoryHistory(int keep) { this.keep = keep; }

    @Override public CheckpointStore store(String world, String branch) {
        AtomicInteger counter = counters.computeIfAbsent(world, key -> new AtomicInteger());
        return stores.computeIfAbsent(List.of(world, branch), key -> new Store(counter));
    }

    private final class Store implements CheckpointStore {
        private final AtomicInteger counter;
        /** Oldest first. */
        private final LinkedHashMap<String, Checkpoint> log = new LinkedHashMap<>();
        private final Map<String, List<Change>> changes = new HashMap<>();

        Store(AtomicInteger counter) { this.counter = counter; }

        @Override public synchronized Checkpoint find(String requestId) {
            return log.values().stream().filter(each -> each.request_id().equals(requestId)).findFirst().orElse(null);
        }

        @Override public synchronized Checkpoint add(Function<String, Checkpoint> create, List<Change> made) {
            Checkpoint checkpoint = create.apply("cp-" + counter.incrementAndGet());
            log.put(checkpoint.id(), checkpoint);
            changes.put(checkpoint.id(), List.copyOf(made));
            while (log.size() > keep) remove(log.keySet().iterator().next());
            return checkpoint;
        }

        @Override public synchronized List<Checkpoint> checkpoints() { return new ArrayList<>(log.values()).reversed(); }

        @Override public synchronized List<Change> changes(String id) { return changes.get(id); }

        @Override public synchronized void remove(String id) {
            log.remove(id);
            changes.remove(id);
        }
    }
}
