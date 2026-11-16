package com.jhuanglululu.buildex.history;

import com.jhuanglululu.buildex.world.Change;
import java.util.List;
import java.util.function.Function;

/**
 * The checkpoints of one world and its {@code cp-N} counter. Ids are numbered per world across
 * all branches and never reused. Called for one commit at a time.
 */
public interface CheckpointStore {
    /** The checkpoint recorded with {@code requestId}, or null. */
    Checkpoint find(String requestId);

    /**
     * Records a checkpoint and the changes it made. {@code create} receives the new id and
     * returns the checkpoint to keep, which is then returned.
     */
    Checkpoint add(Function<String, Checkpoint> create, List<Change> changes);
}
