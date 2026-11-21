package com.jhuanglululu.buildex.history;

import com.jhuanglululu.buildex.protocol.ProtocolError;
import com.jhuanglululu.buildex.world.Change;
import java.util.List;
import java.util.function.Function;

/**
 * The checkpoints of one branch of one world: the branch's log, and the undone checkpoints that
 * can still be redone. Ids come from the world's counter, shared by all its branches, and are
 * never reused. Safe to call from several threads.
 */
public interface CheckpointStore {
    /** The changes of a checkpoint and, for an undone one, what its undo found. */
    record Stored(List<Change> changes, List<Found> found) {}

    /** The checkpoint in the log recorded with {@code requestId}, or null. */
    Checkpoint find(String requestId);

    /**
     * Records a new checkpoint and the changes it made, and discards the undone checkpoints.
     * {@code create} receives the new id and returns the checkpoint to keep, which is then
     * returned. The oldest checkpoints past the store's limit leave the log.
     */
    Checkpoint add(Function<String, Checkpoint> create, List<Change> changes);

    /** The log, newest first. */
    List<Checkpoint> checkpoints();

    /** The undone checkpoints, most recently undone first. */
    List<Checkpoint> undone();

    /** The changes of checkpoint {@code id} in the log, or null when it is not there. */
    List<Change> changes(String id) throws ProtocolError;

    /** The stored changes and undo record of undone checkpoint {@code id}, or null. */
    Stored undoRecord(String id) throws ProtocolError;

    /**
     * Moves checkpoint {@code id} from the log to the undone checkpoints. {@code found} follows
     * its changes: the block the undo found where it wrote, null where it wrote nothing.
     */
    void markUndone(String id, List<Found> found);

    /** Moves undone checkpoint {@code id} back to the log as the newest, with {@code changes} replacing its changes. */
    void markRedone(String id, List<Change> changes);
}
