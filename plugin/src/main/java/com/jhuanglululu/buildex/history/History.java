package com.jhuanglululu.buildex.history;

/** Where the checkpoint stores of every world and branch come from. */
public interface History {
    /** The store of {@code branch} in {@code world}, the same object on every call. */
    CheckpointStore store(String world, String branch);
}
