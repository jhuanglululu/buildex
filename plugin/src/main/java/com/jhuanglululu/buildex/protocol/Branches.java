package com.jhuanglululu.buildex.protocol;

/** Branch names. Only {@code main}, the world itself, exists until worktrees do. */
final class Branches {
    static final String MAIN = "main";

    private Branches() {}

    static void requireMain(String branch) {
        if (!MAIN.equals(branch)) {
            throw new ProtocolError("worktree_not_found", "Worktree \"" + branch + "\" not found; use the branch \"main\".");
        }
    }
}
