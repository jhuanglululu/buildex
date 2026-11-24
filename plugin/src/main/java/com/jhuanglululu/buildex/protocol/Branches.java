package com.jhuanglululu.buildex.protocol;

import com.jhuanglululu.buildex.world.WorldAccess;
import com.jhuanglululu.buildex.worktree.Worktree;
import com.jhuanglululu.buildex.worktree.Worktrees;

/** Branch names: {@code main}, the world itself, or a worktree of the world. */
final class Branches {
    static final String MAIN = Worktrees.MAIN;

    private Branches() {}

    /** The branch as a world: {@code world} for {@code main}, else the worktree's view of it. */
    static WorldAccess view(Worktrees worktrees, WorldAccess world, String branch) {
        if (MAIN.equals(branch)) return world;
        return worktree(worktrees, world, branch).view(world);
    }

    static Worktree worktree(Worktrees worktrees, WorldAccess world, String name) {
        Worktree worktree = worktrees.get(world.name(), name);
        if (worktree == null) {
            throw new ProtocolError("worktree_not_found", "Worktree \"" + name + "\" not found in world " + world.name()
                    + ProtocolError.existing("worktrees", worktrees.list(world.name()).stream().map(Worktree::name).toList())
                    + " The world itself is the branch \"main\".");
        }
        return worktree;
    }
}
