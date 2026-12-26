package com.jhuanglululu.buildex.protocol;

import com.google.gson.JsonObject;
import com.jhuanglululu.buildex.comm.Regions;
import com.jhuanglululu.buildex.history.Checkpoint;
import com.jhuanglululu.buildex.history.CheckpointStore;
import com.jhuanglululu.buildex.history.History;
import com.jhuanglululu.buildex.worktree.Conflicts;
import com.jhuanglululu.buildex.worktree.Overlay;
import com.jhuanglululu.buildex.worktree.Worktree;
import com.jhuanglululu.buildex.worktree.Worktrees;
import com.jhuanglululu.buildex.world.Block;
import com.jhuanglululu.buildex.world.CellList;
import com.jhuanglululu.buildex.world.Change;
import com.jhuanglululu.buildex.world.WorldAccess;
import java.time.Instant;
import java.time.temporal.ChronoUnit;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.UUID;
import java.util.function.Supplier;

/** The {@code worktree_*} operations. Run on the world's queue. */
final class WorktreeOps {
    private WorktreeOps() {}

    /** {@code {name, checkpoints, cells, box, merged_at}}. */
    static Map<String, Object> record(Worktree worktree, History history) {
        Map<String, Object> record = new LinkedHashMap<>();
        record.put("name", worktree.name());
        record.put(
            "checkpoints",
            history.store(worktree.world(), worktree.name()).checkpoints().size()
        );
        record.put("cells", worktree.overlay().size());
        record.put("box", worktree.overlay().box());
        record.put("merged_at", worktree.mergedAt());
        return record;
    }

    static Map<String, Object> create(
        Worktrees worktrees,
        History history,
        WorldAccess world,
        JsonObject params
    ) {
        Worktree worktree = worktrees.create(world.name(), Params.string(params, "name"));
        return Map.of("worktree", record(worktree, history));
    }

    static Map<String, Object> list(Worktrees worktrees, History history, WorldAccess world) {
        List<Map<String, Object>> items = new ArrayList<>();
        for (Worktree worktree : worktrees.list(world.name()))
            items.add(record(worktree, history));
        Map<String, Object> result = new LinkedHashMap<>();
        result.put("items", items);
        result.put("total", items.size());
        return result;
    }

    static Map<String, Object> remove(
        Worktrees worktrees,
        Regions regions,
        WorldAccess world,
        JsonObject params
    ) {
        String name = Params.string(params, "name");
        boolean force = params.has("force") && !params.get("force").isJsonNull() && bool(params);
        Worktree worktree = Branches.worktree(worktrees, world, name);
        if (!force && worktree.overlay().size() > 0 && worktree.mergedAt() == null) {
            throw new ProtocolError(
                "worktree_unmerged",
                "Worktree \""
                    + name
                    + "\" has "
                    + worktree.overlay().size()
                    + (worktree.overlay().size() == 1 ? " changed cell" : " changed cells")
                    + " that are not merged into main; merge it, or remove it with force to discard them."
            );
        }
        worktrees.remove(world.name(), name);
        try {
            regions.removeBranch(world.name(), name);
        } catch (ProtocolError failure) {
            throw new ProtocolError(
                failure.code(),
                "Worktree \""
                    + name
                    + "\" was removed, but the regions its scripts saved were not;"
                    + " remove those regions too. See the server log."
            );
        }
        return Map.of();
    }

    private static boolean bool(JsonObject params) {
        var value = params.get("force");
        if (!value.isJsonPrimitive() || !value.getAsJsonPrimitive().isBoolean()) {
            throw ProtocolError.invalidParams("params.force must be true or false.");
        }
        return value.getAsBoolean();
    }

    /**
     * A commit to {@code main} or a worktree, which a new checkpoint on a worktree leaves
     * unmerged; null, with nothing recorded and {@code merged_at} kept, when it changed no cell.
     */
    static Checkpoint commit(
        Worktrees worktrees,
        History history,
        WorldAccess world,
        CommitRequest request,
        Supplier<Instant> clock
    ) {
        WorldAccess view = Branches.view(worktrees, world, request.branch());
        CheckpointStore store = history.store(world.name(), request.branch());
        return Commits.commit(view, store, request, clock);
    }

    /** Items listed with a {@code conflicts} error. */
    static final int CONFLICT_ITEMS = 50;

    /** {@code worktree_conflicts}: the cells where branches {@code a} and {@code b} disagree, paged. */
    static Map<String, Object> conflicts(
        Worktrees worktrees,
        WorldAccess world,
        JsonObject params
    ) {
        HistoryOps.Page page = HistoryOps.Page.of(params);
        String a = Params.string(params, "a"), b = Params.string(params, "b");
        if (a.equals(b))
            throw ProtocolError.invalidParams(
                "params.a and params.b must name different branches; both are \"" + a + "\"."
            );
        List<Conflicts.Conflict> conflicts;
        if (Branches.MAIN.equals(a)) {
            conflicts = Conflicts.withMain(Branches.worktree(worktrees, world, b), world, false);
        } else if (Branches.MAIN.equals(b)) {
            conflicts = Conflicts.withMain(Branches.worktree(worktrees, world, a), world, true);
        } else {
            conflicts = Conflicts.between(
                Branches.worktree(worktrees, world, a),
                Branches.worktree(worktrees, world, b)
            );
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
            if (conflict.base() != null)
                item.put("base", conflict.base().state());
            items.add(item);
        }
        return items;
    }

    /** {@code params.name}, which must be a worktree. */
    private static Worktree named(Worktrees worktrees, WorldAccess world, JsonObject params) {
        String name = Params.string(params, "name");
        if (Branches.MAIN.equals(name))
            throw ProtocolError.invalidParams(
                "params.name must be a worktree; \"main\" is the world itself."
            );
        return Branches.worktree(worktrees, world, name);
    }

    /**
     * {@code worktree_yield}: drops the worktree's entries that conflict with {@code to}, only
     * those inside {@code box} when it is given, as one {@code yield} checkpoint on the worktree.
     */
    static Map<String, Object> yieldTo(
        Worktrees worktrees,
        History history,
        WorldAccess world,
        JsonObject params,
        Supplier<Instant> clock
    ) {
        Worktree worktree = named(worktrees, world, params);
        String to = Params.string(params, "to");
        if (to.equals(worktree.name()))
            throw ProtocolError.invalidParams("params.to must be another branch than params.name.");
        int[] box =
            params.has("box") && !params.get("box").isJsonNull() ? Params.box(params, "box") : null;
        List<Conflicts.Conflict> conflicts = Branches.MAIN.equals(to)
            ? Conflicts.withMain(worktree, world, true)
            : Conflicts.between(worktree, Branches.worktree(worktrees, world, to));
        List<Conflicts.Conflict> inside = new ArrayList<>();
        for (Conflicts.Conflict conflict : conflicts) {
            if (
                box == null
                || (conflict.x() >= box[0]
                    && conflict.y() >= box[1]
                    && conflict.z() >= box[2]
                    && conflict.x() <= box[3]
                    && conflict.y() <= box[4]
                    && conflict.z() <= box[5])
            )
                inside.add(conflict);
        }
        Map<String, Object> result = new LinkedHashMap<>();
        result.put("dropped", inside.size());
        if (inside.isEmpty())
            return result;
        // Without a box, the origin is the lower corner of the cells dropped.
        List<Integer> origin =
            box != null ? List.of(box[0], box[1], box[2]) : Conflicts.box(inside).subList(0, 3);
        worktree.changed();
        List<Change> changes = worktree.drop(inside, world);
        CommitRequest request = new CommitRequest(
            worktree.name(),
            UUID.randomUUID().toString(),
            "yield",
            to,
            origin,
            List.of(),
            new CellList(),
            Map.of(),
            new CellList()
        );
        String time = clock.get().truncatedTo(ChronoUnit.SECONDS).toString();
        Checkpoint checkpoint = history
            .store(world.name(), worktree.name())
            .add(id -> Commits.checkpoint(id, request, time, changes), changes);
        result.put("checkpoint", checkpoint);
        return result;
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
    static Map<String, Object> merge(
        Worktrees worktrees,
        History history,
        WorldAccess world,
        JsonObject params,
        Supplier<Instant> clock
    ) {
        Worktree worktree = named(worktrees, world, params);
        String requestId = Params.string(params, "request_id");
        CheckpointStore store = history.store(world.name(), Branches.MAIN);
        Checkpoint existing = store.find(requestId);
        if (existing != null)
            return Map.of("checkpoint", existing);
        List<Overlay.Located> entries = worktree.overlay().entries();
        Map<Long, Block> onMain = Conflicts.mainBlocks(entries, world);
        List<Conflicts.Conflict> conflicts = Conflicts.withMain(entries, onMain, true);
        if (!conflicts.isEmpty()) {
            Map<String, Object> details = new LinkedHashMap<>();
            details.put("total", conflicts.size());
            details.put("box", Conflicts.box(conflicts));
            details.put(
                "items",
                items(conflicts.subList(0, Math.min(CONFLICT_ITEMS, conflicts.size())))
            );
            throw new ProtocolError(
                "conflicts",
                "Worktree \""
                    + worktree.name()
                    + "\" has "
                    + conflicts.size()
                    + (conflicts.size() == 1 ? " conflict" : " conflicts")
                    + " with main; resolve them by yielding to main,"
                    + " syncing or running a script, then merge again.",
                details
            );
        }
        List<Overlay.Located> differing = new ArrayList<>();
        for (Overlay.Located each : entries) {
            if (
                !Conflicts.matches(
                    onMain.get(Conflicts.key(each.x(), each.y(), each.z())),
                    each.entry().block()
                )
            )
                differing.add(each);
        }
        if (differing.isEmpty()) {
            throw new ProtocolError(
                "nothing_to_merge",
                "Main already holds every block of worktree \""
                    + worktree.name()
                    + "\"; there is nothing to merge."
            );
        }
        differing.sort(
            Comparator.comparingInt(Overlay.Located::x)
                .thenComparingInt(Overlay.Located::y)
                .thenComparingInt(Overlay.Located::z)
        );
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
            if (block.data() != null)
                data.put(cells.size(), block.data());
            cells.add(each.x(), each.y(), each.z(), state);
            minX = Math.min(minX, each.x());
            minY = Math.min(minY, each.y());
            minZ = Math.min(minZ, each.z());
        }
        CommitRequest request = new CommitRequest(
            Branches.MAIN,
            requestId,
            "merge",
            worktree.name(),
            List.of(minX, minY, minZ),
            states,
            cells,
            data,
            new CellList()
        );
        Checkpoint checkpoint = Commits.commit(world, store, request, clock);
        if (checkpoint == null) {
            throw new ProtocolError(
                "nothing_to_merge",
                "Main already holds every block of worktree \""
                    + worktree.name()
                    + "\"; there is nothing to merge."
            );
        }
        worktree.merged(checkpoint.id());
        Set<Long> written = new HashSet<>();
        for (Overlay.Located each : differing)
            written.add(Conflicts.key(each.x(), each.y(), each.z()));
        worktree.rebaseMerged(entries, written);
        return Map.of("checkpoint", checkpoint);
    }

    /** A worktree's {@code merged_at} and bases follow its merges when {@code main}'s checkpoints are undone and redone. */
    static HistoryOps.Hooks mainHooks(Worktrees worktrees, WorldAccess world) {
        return new HistoryOps.Hooks() {
            @Override
            public void beforeUndo(Checkpoint checkpoint) {
                Worktree merged = merged(checkpoint);
                if (merged != null)
                    merged.mergeUndone(checkpoint.id());
            }

            @Override
            public void afterUndo(Checkpoint checkpoint, List<Change> changes) {
                Worktree merged = merged(checkpoint);
                if (merged != null)
                    merged.rebaseUnmerged(changes, world);
            }

            @Override
            public void afterRedo(Checkpoint checkpoint, List<Change> changes) {
                Worktree merged = merged(checkpoint);
                if (merged != null) {
                    merged.mergeRedone(checkpoint.id());
                    merged.rebaseRemerged(changes, world);
                }
            }

            private Worktree merged(Checkpoint checkpoint) {
                return "merge".equals(checkpoint.kind())
                    ? worktrees.get(world.name(), checkpoint.label())
                    : null;
            }
        };
    }

    /** A worktree whose own checkpoints are undone or redone may no longer match what was merged. */
    static HistoryOps.Hooks worktreeHooks(Worktree worktree) {
        return new HistoryOps.Hooks() {
            @Override
            public void beforeUndo(Checkpoint checkpoint) {
                worktree.changed();
            }

            @Override
            public void beforeRedo(Checkpoint checkpoint) {
                worktree.changed();
            }
        };
    }
}
