package com.jhuanglululu.buildex.history;

import com.jhuanglululu.buildex.world.Change;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.atomic.AtomicLong;
import java.util.function.Function;

/** Checkpoints held in memory until the process ends, for the in-memory world. */
public final class MemoryHistory implements History {
    private final int keep;
    private final Map<String, AtomicLong> counters = new ConcurrentHashMap<>();
    private final Map<List<String>, Store> stores = new ConcurrentHashMap<>();

    /** {@code keep} is how many checkpoints each branch keeps. */
    public MemoryHistory(int keep) { this.keep = keep; }

    @Override public CheckpointStore store(String world, String branch) {
        AtomicLong counter = counters.computeIfAbsent(world, key -> new AtomicLong());
        return stores.computeIfAbsent(List.of(world, branch), key -> new Store(counter));
    }

    @Override public void delete(String world, String branch) { stores.remove(List.of(world, branch)); }

    private final class Store implements CheckpointStore {
        private final AtomicLong counter;
        /** By cp number. Undone ones are all newer than the log, the most recently undone lowest. */
        private final TreeMap<Long, Checkpoint> log = new TreeMap<>(), undone = new TreeMap<>();
        private final Map<String, Stored> stored = new HashMap<>();

        Store(AtomicLong counter) { this.counter = counter; }

        @Override public synchronized Checkpoint find(String requestId) {
            return log.values().stream().filter(each -> each.request_id().equals(requestId)).findFirst().orElse(null);
        }

        @Override public synchronized Checkpoint add(Function<String, Checkpoint> create, List<Change> changes) {
            long number = counter.incrementAndGet();
            Checkpoint checkpoint = create.apply("cp-" + number);
            for (Checkpoint each : undone.values()) stored.remove(each.id());
            undone.clear();
            log.put(number, checkpoint);
            stored.put(checkpoint.id(), new Stored(List.copyOf(changes), null));
            while (log.size() > keep) stored.remove(log.pollFirstEntry().getValue().id());
            return checkpoint;
        }

        @Override public synchronized List<Checkpoint> checkpoints() { return new ArrayList<>(log.descendingMap().values()); }

        @Override public synchronized List<Checkpoint> undone() { return new ArrayList<>(undone.values()); }

        @Override public synchronized List<Change> changes(String id) {
            return log.containsKey(number(id)) ? stored.get(id).changes() : null;
        }

        @Override public synchronized Stored undoRecord(String id) { return undone.containsKey(number(id)) ? stored.get(id) : null; }

        @Override public synchronized void markUndone(String id, List<Found> found) {
            Checkpoint checkpoint = log.remove(number(id));
            if (checkpoint == null) return;
            undone.put(number(id), checkpoint);
            stored.put(id, new Stored(stored.get(id).changes(), new ArrayList<>(found)));
        }

        @Override public synchronized void markRedone(String id, List<Change> changes) {
            Checkpoint checkpoint = undone.remove(number(id));
            if (checkpoint == null) return;
            log.put(number(id), checkpoint);
            stored.put(id, new Stored(List.copyOf(changes), null));
        }
    }

    private static long number(String id) { return Long.parseLong(id.substring(3)); }
}
