package com.jhuanglululu.buildex.history;

import com.jhuanglululu.buildex.protocol.ProtocolError;
import com.jhuanglululu.buildex.world.Change;
import java.util.List;
import java.util.function.Function;

/**
 * The checkpoints of one branch of one world: the branch's log. Ids come from the world's
 * counter, shared by all its branches, and are never reused. Safe to call from several threads.
 */
public interface CheckpointStore {
    /** The checkpoint in the log recorded with {@code requestId}, or null. */
    Checkpoint find(String requestId);

    /**
     * Records a checkpoint and the changes it made. {@code create} receives the new id and
     * returns the checkpoint to keep, which is then returned. The oldest checkpoints past the
     * store's limit leave the log.
     */
    Checkpoint add(Function<String, Checkpoint> create, List<Change> changes);

    /** The log, newest first. */
    List<Checkpoint> checkpoints();

    /** The changes of checkpoint {@code id}, or null when it is not in the log. */
    List<Change> changes(String id) throws ProtocolError;

    /** Takes checkpoint {@code id} out of the log, as undo does. */
    void remove(String id);
}
