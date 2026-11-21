package com.jhuanglululu.buildex.protocol;

import com.google.gson.JsonArray;
import com.google.gson.JsonObject;
import com.jhuanglululu.buildex.history.Checkpoint;
import com.jhuanglululu.buildex.history.CheckpointStore;
import com.jhuanglululu.buildex.history.History;
import com.jhuanglululu.buildex.world.Block;
import com.jhuanglululu.buildex.world.CellList;
import com.jhuanglululu.buildex.world.Change;
import com.jhuanglululu.buildex.world.WorldAccess;
import com.jhuanglululu.buildex.worktree.Conflicts;
import com.jhuanglululu.buildex.worktree.Overlay;
import com.jhuanglululu.buildex.worktree.Worktree;
import com.jhuanglululu.buildex.worktree.Worktrees;
import java.time.Instant;
import java.time.temporal.ChronoUnit;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import java.util.function.Supplier;

/** The {@code worktree_*} operations. Run on the world's queue. */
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

    static Map<String, Object> create(Worktrees worktrees, History history, WorldAccess world, JsonObject params) {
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

    static Map<String, Object> remove(Worktrees worktrees, WorldAccess world, JsonObject params) {
        String name = Params.string(params, "name");
        boolean force = params.has("force") && !params.get("force").isJsonNull() && bool(params);
        Worktree worktree = Branches.worktree(worktrees, world, name);
        if (!force && worktree.overlay().size() > 0 && worktree.mergedAt() == null) {
            throw new ProtocolError("worktree_unmerged", "Worktree \"" + name + "\" has " + worktree.overlay().size()
                    + (worktree.overlay().size() == 1 ? " changed cell" : " changed cells")
                    + " that are not merged into main; merge it, or remove it with force to discard them.");
        }
        worktrees.remove(world.name(), name);
        return Map.of();
    }

    private static boolean bool(JsonObject params) {
        var value = params.get("force");
        if (!value.isJsonPrimitive() || !value.getAsJsonPrimitive().isBoolean()) {
            throw ProtocolError.invalidParams("params.force must be true or false.");
        }
        return value.getAsBoolean();
    }

    /** A commit to {@code main} or a worktree, which a new checkpoint on a worktree leaves unmerged. */
    static Checkpoint commit(Worktrees worktrees, History history, WorldAccess world, CommitRequest request, Supplier<Instant> clock) {
        WorldAccess view = Branches.view(worktrees, world, request.branch());
        CheckpointStore store = history.store(world.name(), request.branch());
        if (!Branches.MAIN.equals(request.branch()) && store.find(request.request_id()) == null) {
            // Cleared first, so a failure afterwards can leave it cleared but never wrongly set.
            Branches.worktree(worktrees, world, request.branch()).changed();
        }
        return Commits.commit(view, store, request, clock);
    }

    /** Items listed with a {@code conflicts} error. */
    static final int CONFLICT_ITEMS = 50;

    /** {@code worktree_conflicts}: the cells where branches {@code a} and {@code b} disagree, paged. */
    static Map<String, Object> conflicts(Worktrees worktrees, WorldAccess world, JsonObject params) {
        HistoryOps.Page page = HistoryOps.Page.of(params);
        String a = Params.string(params, "a"), b = Params.string(params, "b");
        if (a.equals(b)) throw ProtocolError.invalidParams("params.a and params.b must name different branches; both are \"" + a + "\".");
        List<Conflicts.Conflict> conflicts;
        if (Branches.MAIN.equals(a)) {
            conflicts = Conflicts.withMain(Branches.worktree(worktrees, world, b), world, false);
        } else if (Branches.MAIN.equals(b)) {
            conflicts = Conflicts.withMain(Branches.worktree(worktrees, world, a), world, true);
        } else {
            conflicts = Conflicts.between(Branches.worktree(worktrees, world, a), Branches.worktree(worktrees, world, b));
        }
        Map<String, Object> result = new LinkedHashMap<>();
        result.put("items", items(page.of(conflicts)));
        result.put("total", conflicts.size());
        result.put("box", Conflicts.box(conflicts));
        return result;
    }

    private static List<Map<String, Object>> items(List<Conflicts.Conflict> conflicts) {
        List<Map<String, Object>> items = new ArrayList<>(conflicts.size());
        for (Conflicts.Conflict conflict : conflicts) {
            Map<String, Object> item = new LinkedHashMap<>();
            item.put("at", List.of(conflict.x(), conflict.y(), conflict.z()));
            item.put("a", conflict.a().state());
            item.put("b", conflict.b().state());
            if (conflict.base() != null) item.put("base", conflict.base().state());
            items.add(item);
        }
        return items;
    }

    /** {@code params.name}, which must be a worktree. */
    private static Worktree named(Worktrees worktrees, WorldAccess world, JsonObject params) {
        String name = Params.string(params, "name");
        if (Branches.MAIN.equals(name)) throw ProtocolError.invalidParams("params.name must be a worktree; \"main\" is the world itself.");
        return Branches.worktree(worktrees, world, name);
    }

    /**
     * {@code worktree_take}: drops the worktree's entries in {@code box} that conflict with
     * {@code from}, as one {@code take} checkpoint on the worktree.
     */
    static Map<String, Object> take(Worktrees worktrees, History history, WorldAccess world, JsonObject params, Supplier<Instant> clock) {
        Worktree worktree = named(worktrees, world, params);
        String from = Params.string(params, "from");
        if (from.equals(worktree.name())) throw ProtocolError.invalidParams("params.from must be another branch than params.name.");
        int[] box = box(params);
        List<Conflicts.Conflict> conflicts = Branches.MAIN.equals(from) ? Conflicts.withMain(worktree, world, true)
                : Conflicts.between(worktree, Branches.worktree(worktrees, world, from));
        List<Conflicts.Conflict> inside = new ArrayList<>();
        for (Conflicts.Conflict conflict : conflicts) {
            if (conflict.x() >= box[0] && conflict.y() >= box[1] && conflict.z() >= box[2]
                    && conflict.x() <= box[3] && conflict.y() <= box[4] && conflict.z() <= box[5]) inside.add(conflict);
        }
        Map<String, Object> result = new LinkedHashMap<>();
        result.put("dropped", inside.size());
        if (inside.isEmpty()) return result;
        worktree.changed();
        List<Change> changes = worktree.drop(inside, world);
        CommitRequest request = new CommitRequest(worktree.name(), UUID.randomUUID().toString(), "take", from,
                List.of(box[0], box[1], box[2]), List.of(), new CellList(), Map.of(), new CellList());
        String time = clock.get().truncatedTo(ChronoUnit.SECONDS).toString();
        Checkpoint checkpoint = history.store(world.name(), worktree.name()).add(id -> Commits.checkpoint(id, request, time, changes), changes);
        result.put("checkpoint", checkpoint);
        return result;
    }

    /** A box param as min and max corners; the corners may come in either order. */
    private static int[] box(JsonObject params) {
        JsonArray value = Params.array(params, "box");
        int[] corners = new int[6];
        if (value.size() != 6) throw ProtocolError.invalidParams("params.box must be [x1, y1, z1, x2, y2, z2].");
        for (int i = 0; i < 6; i++) corners[i] = Params.integer(value.get(i));
        return new int[] {Math.min(corners[0], corners[3]), Math.min(corners[1], corners[4]), Math.min(corners[2], corners[5]),
                Math.max(corners[0], corners[3]), Math.max(corners[1], corners[4]), Math.max(corners[2], corners[5])};
    }

    /** {@code worktree_sync}: makes {@code main}'s current block the base of every cell in conflict with it. */
    static Map<String, Object> sync(Worktrees worktrees, WorldAccess world, JsonObject params) {
        Worktree worktree = named(worktrees, world, params);
        return Map.of("updated", worktree.rebase(Conflicts.withMain(worktree, world, true)));
    }

    /**
     * {@code worktree_merge}: with no conflict against {@code main}, writes every block of the
     * worktree that {@code main} does not hold as one {@code merge} checkpoint on {@code main}.
     */
    static Map<String, Object> merge(Worktrees worktrees, History history, WorldAccess world, JsonObject params, Supplier<Instant> clock) {
        Worktree worktree = named(worktrees, world, params);
        String requestId = Params.string(params, "request_id");
        CheckpointStore store = history.store(world.name(), Branches.MAIN);
        Checkpoint existing = store.find(requestId);
        if (existing != null) return Map.of("checkpoint", existing);
        List<Overlay.Located> entries = worktree.overlay().entries();
        Map<Long, Block> onMain = Conflicts.mainBlocks(entries, world);
        List<Conflicts.Conflict> conflicts = Conflicts.withMain(entries, onMain, true);
        if (!conflicts.isEmpty()) {
            Map<String, Object> details = new LinkedHashMap<>();
            details.put("total", conflicts.size());
            details.put("box", Conflicts.box(conflicts));
            details.put("items", items(conflicts.subList(0, Math.min(CONFLICT_ITEMS, conflicts.size()))));
            throw new ProtocolError("conflicts", "Worktree \"" + worktree.name() + "\" has " + conflicts.size()
                    + (conflicts.size() == 1 ? " conflict" : " conflicts") + " with main; resolve them with worktree_take,"
                    + " worktree_sync or a script, then merge again.", details);
        }
        List<Overlay.Located> differing = new ArrayList<>();
        for (Overlay.Located each : entries) {
            if (!Conflicts.matches(onMain.get(Conflicts.key(each.x(), each.y(), each.z())), each.entry().block())) differing.add(each);
        }
        if (differing.isEmpty()) {
            throw new ProtocolError("nothing_to_merge", "Main already holds every block of worktree \"" + worktree.name()
                    + "\"; there is nothing to merge.");
        }
        differing.sort(Comparator.comparingInt(Overlay.Located::x).thenComparingInt(Overlay.Located::y).thenComparingInt(Overlay.Located::z));
        List<String> states = new ArrayList<>();
        Map<String, Integer> index = new HashMap<>();
        CellList cells = new CellList();
        Map<Integer, JsonObject> data = new HashMap<>();
        int minX = Integer.MAX_VALUE, minY = Integer.MAX_VALUE, minZ = Integer.MAX_VALUE;
        for (Overlay.Located each : differing) {
            Block block = each.entry().block();
            int state = index.computeIfAbsent(block.state(), key -> {
                states.add(key);
                return states.size() - 1;
            });
            if (block.data() != null) data.put(cells.size(), block.data());
            cells.add(each.x(), each.y(), each.z(), state);
            minX = Math.min(minX, each.x()); minY = Math.min(minY, each.y()); minZ = Math.min(minZ, each.z());
        }
        CommitRequest request = new CommitRequest(Branches.MAIN, requestId, "merge", worktree.name(), List.of(minX, minY, minZ),
                states, cells, data, new CellList());
        Checkpoint checkpoint = Commits.commit(world, store, request, clock);
        worktree.merged(checkpoint.id());
        return Map.of("checkpoint", checkpoint);
    }

    /** What a worktree's {@code merged_at} must follow when {@code main}'s checkpoints are undone and redone. */
    static HistoryOps.Hooks mainHooks(Worktrees worktrees, WorldAccess world) {
        return new HistoryOps.Hooks() {
            @Override public void beforeUndo(Checkpoint checkpoint) {
                Worktree merged = merged(checkpoint);
                if (merged != null) merged.mergeUndone(checkpoint.id());
            }

            @Override public void afterRedo(Checkpoint checkpoint) {
                Worktree merged = merged(checkpoint);
                if (merged != null) merged.mergeRedone(checkpoint.id());
            }

            private Worktree merged(Checkpoint checkpoint) {
                return "merge".equals(checkpoint.kind()) ? worktrees.get(world.name(), checkpoint.label()) : null;
            }
        };
    }

    /** A worktree whose own checkpoints are undone or redone may no longer match what was merged. */
    static HistoryOps.Hooks worktreeHooks(Worktree worktree) {
        return new HistoryOps.Hooks() {
            @Override public void beforeUndo(Checkpoint checkpoint) { worktree.changed(); }

            @Override public void beforeRedo(Checkpoint checkpoint) { worktree.changed(); }
        };
    }
}
