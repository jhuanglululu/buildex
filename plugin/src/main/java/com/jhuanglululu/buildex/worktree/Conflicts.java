package com.jhuanglululu.buildex.worktree;

import com.jhuanglululu.buildex.world.Block;
import com.jhuanglululu.buildex.world.WorldAccess;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.List;
import java.util.Map;

/** The cells where two branches disagree, ordered by x, then y, then z. */
public final class Conflicts {
    private Conflicts() {}

    /**
     * One conflict: what each branch shows there, in the order they were named, the worktree's
     * entry there (the first worktree's between two), and its base when one side is {@code main}.
     */
    public record Conflict(int x, int y, int z, Block a, Block b, Entry entry, Block base) {}

    private static final Comparator<Conflict> ORDER =
            Comparator.comparingInt(Conflict::x).thenComparingInt(Conflict::y).thenComparingInt(Conflict::z);

    /** Cells both worktrees have an entry for with different blocks, state or data. */
    public static List<Conflict> between(Worktree a, Worktree b) {
        List<Conflict> conflicts = new ArrayList<>();
        for (Overlay.Located mine : a.overlay().entries()) {
            Entry theirs = b.overlay().get(mine.x(), mine.y(), mine.z());
            if (theirs == null || theirs.block().equals(mine.entry().block())) continue;
            conflicts.add(new Conflict(mine.x(), mine.y(), mine.z(), mine.entry().block(), theirs.block(), mine.entry(), null));
        }
        conflicts.sort(ORDER);
        return conflicts;
    }

    /**
     * Entries where {@code main} now holds neither the recorded base nor the worktree's block.
     * With {@code worktreeFirst} the worktree's block is {@code a}, else {@code main}'s is.
     */
    public static List<Conflict> withMain(Worktree worktree, WorldAccess main, boolean worktreeFirst) {
        List<Overlay.Located> entries = worktree.overlay().entries();
        return withMain(entries, mainBlocks(entries, main), worktreeFirst);
    }

    /** As {@link #withMain(Worktree, WorldAccess, boolean)}, over entries and their {@link #mainBlocks}. */
    public static List<Conflict> withMain(List<Overlay.Located> entries, Map<Long, Block> current, boolean worktreeFirst) {
        List<Conflict> conflicts = new ArrayList<>();
        for (Overlay.Located each : entries) {
            Block onMain = current.get(MainBlocks.key(each.x(), each.y(), each.z()));
            Entry entry = each.entry();
            if (MainBlocks.matches(onMain, entry.base()) || MainBlocks.matches(onMain, entry.block())) continue;
            conflicts.add(new Conflict(each.x(), each.y(), each.z(), worktreeFirst ? entry.block() : onMain,
                    worktreeFirst ? onMain : entry.block(), entry, entry.base()));
        }
        conflicts.sort(ORDER);
        return conflicts;
    }

    /** The {@code main} block at each entry, read as for {@link #withMain}. */
    public static Map<Long, Block> mainBlocks(List<Overlay.Located> cells, WorldAccess main) {
        MainBlocks wanted = new MainBlocks();
        for (Overlay.Located each : cells) wanted.add(each.x(), each.y(), each.z());
        return wanted.read(main);
    }

    /** Whether {@code actual} is the block {@code expected} names; data counts only when {@code expected} has some. */
    public static boolean matches(Block actual, Block expected) { return MainBlocks.matches(actual, expected); }

    /** The key {@link #mainBlocks} uses for a cell. */
    public static long key(int x, int y, int z) { return MainBlocks.key(x, y, z); }

    /** The box around {@code conflicts}, or null when there are none. */
    public static List<Integer> box(List<Conflict> conflicts) {
        if (conflicts.isEmpty()) return null;
        int[] box = {Integer.MAX_VALUE, Integer.MAX_VALUE, Integer.MAX_VALUE, Integer.MIN_VALUE, Integer.MIN_VALUE, Integer.MIN_VALUE};
        for (Conflict c : conflicts) {
            box[0] = Math.min(box[0], c.x()); box[1] = Math.min(box[1], c.y()); box[2] = Math.min(box[2], c.z());
            box[3] = Math.max(box[3], c.x()); box[4] = Math.max(box[4], c.y()); box[5] = Math.max(box[5], c.z());
        }
        return List.of(box[0], box[1], box[2], box[3], box[4], box[5]);
    }
}
