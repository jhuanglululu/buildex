package com.jhuanglululu.buildex.comm;

import com.jhuanglululu.buildex.history.Checkpoint;
import com.jhuanglululu.buildex.history.History;
import com.jhuanglululu.buildex.worktree.Worktrees;
import java.util.ArrayList;
import java.util.List;
import java.util.Objects;

/**
 * The regions around the newest checkpoint of each branch, read from the history every time:
 * {@code last_change} for main and {@code last_change.<worktree>}. May read files the first time
 * and wait for a commit being saved, so never on the server thread.
 */
public final class LastChanges {
    private final History history;
    private final Worktrees worktrees;

    public LastChanges(History history, Worktrees worktrees) {
        this.history = history;
        this.worktrees = worktrees;
    }

    public List<Region> of(String world) {
        List<Region> regions = new ArrayList<>();
        regions.add(newest(world, Worktrees.MAIN, Region.LAST_CHANGE));
        regions.addAll(worktrees.each(world, worktree -> newest(
            world,
            worktree.name(),
            Region.LAST_CHANGE + "." + worktree.name()
        )));
        regions.removeIf(Objects::isNull);
        return regions;
    }

    /** Null when the branch has no checkpoint, or its newest has no box. */
    private Region newest(String world, String branch, String name) {
        List<Checkpoint> log = history.store(world, branch).checkpoints();
        if (log.isEmpty() || log.getFirst().box() == null)
            return null;
        return new Region(
            name,
            log.getFirst().box(),
            List.of(),
            null,
            "",
            null,
            Region.Source.RUN,
            null,
            branch
        );
    }
}
