package com.jhuanglululu.buildex.protocol;

import com.jhuanglululu.buildex.history.History;
import com.jhuanglululu.buildex.world.WorldAccess;
import com.jhuanglululu.buildex.worktree.Worktree;
import com.jhuanglululu.buildex.worktree.Worktrees;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/** {@code worktree_create}, {@code worktree_list} and {@code worktree_remove}. Run on the world's queue. */
final class WorktreeOps {
    private WorktreeOps() {}

    /** {@code {name, checkpoints, cells, box, merged_at}}. */
    static Map<String, Object> record(Worktree worktree, History history) {
        Map<String, Object> record = new LinkedHashMap<>();
        record.put("name", worktree.name());
        record.put("checkpoints", history.store(worktree.world(), worktree.name()).checkpoints().size());
        record.put("cells", worktree.overlay().size());
        record.put("box", worktree.overlay().box());
        record.put("merged_at", worktree.mergedAt());
        return record;
    }

    static Map<String, Object> create(Worktrees worktrees, History history, WorldAccess world, com.google.gson.JsonObject params) {
        Worktree worktree = worktrees.create(world.name(), Params.string(params, "name"));
        return Map.of("worktree", record(worktree, history));
    }

    static Map<String, Object> list(Worktrees worktrees, History history, WorldAccess world) {
        List<Map<String, Object>> items = new ArrayList<>();
        for (Worktree worktree : worktrees.list(world.name())) items.add(record(worktree, history));
        Map<String, Object> result = new LinkedHashMap<>();
        result.put("items", items);
        result.put("total", items.size());
        return result;
    }

    static Map<String, Object> remove(Worktrees worktrees, WorldAccess world, com.google.gson.JsonObject params) {
        String name = Params.string(params, "name");
        boolean force = params.has("force") && !params.get("force").isJsonNull() && bool(params);
        Worktree worktree = Branches.worktree(worktrees, world, name);
        if (!force && worktree.overlay().size() > 0 && worktree.mergedAt() == null) {
            throw new ProtocolError("worktree_unmerged", "Worktree \"" + name + "\" has " + worktree.overlay().size()
                    + (worktree.overlay().size() == 1 ? " changed cell" : " changed cells")
                    + " and was never merged; merge it, or remove it with force to discard them.");
        }
        worktrees.remove(world.name(), name);
        return Map.of();
    }

    private static boolean bool(com.google.gson.JsonObject params) {
        var value = params.get("force");
        if (!value.isJsonPrimitive() || !value.getAsJsonPrimitive().isBoolean()) {
            throw ProtocolError.invalidParams("params.force must be true or false.");
        }
        return value.getAsBoolean();
    }
}
