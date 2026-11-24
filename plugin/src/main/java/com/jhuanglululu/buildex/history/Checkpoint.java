package com.jhuanglululu.buildex.history;

import java.util.List;
import java.util.SortedMap;

/**
 * One checkpoint as the protocol sends it. {@code origin} is {@code [x, y, z]}; {@code box} is
 * {@code [x1, y1, z1, x2, y2, z2]} around the placed cells, or null when nothing was placed;
 * {@code palette} counts placed cells by block id.
 */
public record Checkpoint(String id, String branch, String kind, String label, List<Integer> origin, String time,
        int placed, int replaced, List<Integer> box, SortedMap<String, Integer> palette, String request_id) {
    public Checkpoint {
        // worktree_yield was once worktree_take; checkpoints saved then read as yield.
        if ("take".equals(kind)) kind = "yield";
    }
}
