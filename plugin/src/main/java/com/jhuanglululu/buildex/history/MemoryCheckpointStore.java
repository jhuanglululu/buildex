package com.jhuanglululu.buildex.history;

import com.jhuanglululu.buildex.world.Change;
import java.util.ArrayDeque;
import java.util.Deque;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.function.Function;

/**
 * Checkpoints held in memory until the server stops. Change lists are kept for the newest
 * checkpoints, at most {@link #KEPT_CHANGES} changes together; older ones are dropped first.
 */
public final class MemoryCheckpointStore implements CheckpointStore {
    static final int KEPT_CHANGES = 4_000_000;
    private final Map<String, Checkpoint> byRequest = new HashMap<>();
    private final Map<String, List<Change>> changes = new HashMap<>();
    private final Deque<String> order = new ArrayDeque<>();
    private long kept;
    private int next;

    @Override public synchronized Checkpoint find(String requestId) { return byRequest.get(requestId); }

    @Override public synchronized Checkpoint add(Function<String, Checkpoint> create, List<Change> made) {
        Checkpoint checkpoint = create.apply("cp-" + ++next);
        byRequest.put(checkpoint.request_id(), checkpoint);
        changes.put(checkpoint.id(), List.copyOf(made));
        order.addLast(checkpoint.id());
        kept += made.size();
        while (kept > KEPT_CHANGES && order.size() > 1) kept -= changes.remove(order.removeFirst()).size();
        return checkpoint;
    }

    /** The changes of checkpoint {@code id}, or null when they were dropped or never existed. */
    public synchronized List<Change> changes(String id) { return changes.get(id); }
}
