package com.jhuanglululu.buildex.protocol;

import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.jhuanglululu.buildex.history.Checkpoint;
import com.jhuanglululu.buildex.history.CheckpointStore;
import com.jhuanglululu.buildex.history.Found;
import com.jhuanglululu.buildex.world.Change;
import com.jhuanglululu.buildex.world.Restore;
import com.jhuanglululu.buildex.world.WorldAccess;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;

/** {@code log}, {@code diff}, {@code undo} and {@code redo} on one branch's store. */
final class HistoryOps {
    static final int DEFAULT_LIMIT = 50;
    static final int MAX_LIMIT = 500;
    /** Overridden or skipped cells listed by one undo or redo; {@code total} still counts them all. */
    static final int LISTED = 50;

    private HistoryOps() {}

    /** {@code page} from 1 and {@code limit}, both optional. */
    record Page(int page, int limit) {
        static Page of(JsonObject params) {
            int page = params.has("page") && !params.get("page").isJsonNull()
                ? Params.integer(params, "page")
                : 1;
            int limit = params.has("limit") && !params.get("limit").isJsonNull()
                ? Params.integer(params, "limit")
                : DEFAULT_LIMIT;
            if (page < 1)
                throw ProtocolError.invalidParams("params.page starts at 1; found " + page + ".");
            if (limit < 1 || limit > MAX_LIMIT) {
                throw ProtocolError.invalidParams(
                    "params.limit must be 1 to " + MAX_LIMIT + "; found " + limit + "."
                );
            }
            return new Page(page, limit);
        }

        <T> List<T> of(List<T> items) {
            long start = (long) (page - 1) * limit;
            if (start >= items.size())
                return List.of();
            return items.subList((int) start, (int) Math.min(items.size(), start + limit));
        }
    }

    static Map<String, Object> log(CheckpointStore store, JsonObject params) {
        Page page = Page.of(params);
        List<Checkpoint> all = store.checkpoints();
        Map<String, Object> result = new LinkedHashMap<>();
        result.put("items", page.of(all));
        result.put("total", all.size());
        result.put("redoable", store.undone().size());
        return result;
    }

    static Map<String, Object> diff(CheckpointStore store, String branch, JsonObject params) {
        Page page = Page.of(params);
        String id = Params.optionalString(params, "checkpoint");
        List<Checkpoint> all = store.checkpoints();
        Checkpoint checkpoint;
        if (id == null) {
            if (all.isEmpty())
                throw new ProtocolError(
                    "checkpoint_not_found",
                    "The branch " + branch + " has no checkpoints."
                );
            checkpoint = all.getFirst();
        } else {
            checkpoint = all.stream()
                .filter(each -> each.id().equals(id))
                .findFirst()
                .orElseThrow(() -> new ProtocolError(
                    "checkpoint_not_found",
                    "Checkpoint "
                        + id
                        + " is not in the log of "
                        + branch
                        + "; it is undone, was dropped as too old, or was never on this branch."
                ));
        }
        List<Change> changes = store.changes(checkpoint.id());
        if (changes == null)
            throw new ProtocolError(
                "checkpoint_not_found",
                "Checkpoint " + checkpoint.id() + " just left the log."
            );
        List<Map<String, Object>> items = new ArrayList<>();
        for (Change change : page.of(changes)) {
            Map<String, Object> item = new LinkedHashMap<>();
            item.put("at", List.of(change.x(), change.y(), change.z()));
            item.put("before", change.before());
            item.put("after", change.after());
            items.add(item);
        }
        Map<String, Object> result = new LinkedHashMap<>();
        result.put("checkpoint", checkpoint);
        result.put("items", items);
        result.put("total", changes.size());
        return result;
    }

    /** What else must change when a checkpoint is undone or redone, such as a worktree's {@code merged_at}. */
    interface Hooks {
        Hooks NONE = new Hooks() {};

        /** Before the checkpoint's cells are written back. */
        default void beforeUndo(Checkpoint checkpoint) {}

        /** After the checkpoint, which made {@code changes}, left the log. */
        default void afterUndo(Checkpoint checkpoint, List<Change> changes) {}

        /** Before the checkpoint's cells are written again. */
        default void beforeRedo(Checkpoint checkpoint) {}

        /** After the checkpoint, which first made {@code changes}, is back in the log. */
        default void afterRedo(Checkpoint checkpoint, List<Change> changes) {}
    }

    static Map<String, Object> undo(
        WorldAccess world,
        CheckpointStore store,
        String branch,
        JsonObject params
    ) {
        return undo(world, store, branch, params, Hooks.NONE);
    }

    static Map<String, Object> redo(
        WorldAccess world,
        CheckpointStore store,
        String branch,
        JsonObject params
    ) {
        return redo(world, store, branch, params, Hooks.NONE);
    }

    /**
     * Undoes the newest {@code count} checkpoints, newest first, each as its own verified write
     * that returns every cell to its {@code before} block. A checkpoint moves to the undone list,
     * with the blocks the undo found, once its write succeeded. Runs on the world's queue.
     */
    static Map<String, Object> undo(
        WorldAccess world,
        CheckpointStore store,
        String branch,
        JsonObject params,
        Hooks hooks
    ) {
        int count = count(params);
        boolean keep = keep(params);
        List<Checkpoint> all = store.checkpoints();
        if (count > all.size()) {
            throw new ProtocolError(
                "not_enough_checkpoints",
                "The branch "
                    + branch
                    + " has "
                    + all.size()
                    + (all.size() == 1 ? " checkpoint" : " checkpoints")
                    + "; undo at most that many."
            );
        }
        List<String> newest = all.subList(0, count).stream().map(Checkpoint::id).toList();
        JsonElement expectedValue = params.get("expected");
        if (expectedValue != null && !expectedValue.isJsonNull()) {
            List<String> expected = new ArrayList<>();
            JsonArray list = Params.array(params, "expected");
            for (JsonElement each : list) {
                if (!each.isJsonPrimitive() || !each.getAsJsonPrimitive().isString()) {
                    throw ProtocolError.invalidParams(
                        "params.expected must be a list of checkpoint ids."
                    );
                }
                expected.add(each.getAsString());
            }
            if (!expected.equals(newest)) {
                throw new ProtocolError(
                    "history_changed",
                    "The newest checkpoints of "
                        + branch
                        + " are "
                        + String.join(", ", newest)
                        + ", not "
                        + (expected.isEmpty() ? "none" : String.join(", ", expected))
                        + "; check the log and undo again."
                );
            }
        }
        // Every change list is read first, so damaged history fails before anything is written.
        List<List<Change>> changes = new ArrayList<>();
        for (String id : newest) {
            List<Change> list = store.changes(id);
            if (list == null)
                throw new ProtocolError(
                    "history_changed",
                    "Checkpoint " + id + " just left the log; check the log."
                );
            changes.add(list);
        }
        Tally tally = new Tally("undone");
        for (int i = 0; i < newest.size(); i++) {
            List<Change> list = changes.get(i);
            List<Restore.Move> moves = new ArrayList<>(list.size());
            for (Change change : list) {
                moves.add(new Restore.Move(
                    change.x(),
                    change.y(),
                    change.z(),
                    change.after(),
                    change.before(),
                    change.beforeEntity()
                ));
            }
            hooks.beforeUndo(all.get(i));
            List<Restore.Result> results =
                tally.restore(world, moves, keep, newest.get(i), "undoing");
            List<Found> found = new ArrayList<>(results.size());
            for (Restore.Result result : results) {
                boolean written = result.outcome() == Restore.Outcome.RESTORED
                    || result.outcome() == Restore.Outcome.OVERRIDDEN;
                found.add(written ? new Found(result.found(), result.foundEntity()) : null);
            }
            store.markUndone(newest.get(i), found);
            hooks.afterUndo(all.get(i), list);
            tally.done(newest.get(i));
        }
        return tally.result();
    }

    /**
     * Redoes the {@code count} most recently undone checkpoints, most recently undone first:
     * every cell the undo wrote gets back the block the undo found there. Where redo writes over
     * or finds another block than the undo left, that block becomes the cell's {@code before}, so
     * a later undo puts it back. Runs on the world's queue.
     */
    static Map<String, Object> redo(
        WorldAccess world,
        CheckpointStore store,
        String branch,
        JsonObject params,
        Hooks hooks
    ) {
        int count = count(params);
        boolean keep = keep(params);
        List<Checkpoint> all = store.undone();
        if (count > all.size()) {
            throw new ProtocolError(
                "nothing_to_redo",
                "The branch "
                    + branch
                    + " has "
                    + (all.isEmpty() ? "no" : all.size())
                    + (all.size() == 1 ? " undone checkpoint" : " undone checkpoints")
                    + " to redo"
                    + (all.isEmpty() ? "." : "; redo at most that many.")
            );
        }
        List<String> ids = all.subList(0, count).stream().map(Checkpoint::id).toList();
        List<CheckpointStore.Stored> records = new ArrayList<>();
        for (String id : ids) {
            CheckpointStore.Stored record = store.undoRecord(id);
            if (record == null)
                throw new ProtocolError(
                    "history_changed",
                    "Checkpoint " + id + " can no longer be redone; check the log."
                );
            records.add(record);
        }
        Tally tally = new Tally("redone");
        for (int i = 0; i < ids.size(); i++) {
            List<Change> changes = records.get(i).changes();
            List<Found> found = records.get(i).found();
            List<Restore.Move> moves = new ArrayList<>();
            List<Integer> moved = new ArrayList<>();
            for (int c = 0; c < changes.size(); c++) {
                Found block = found.get(c);
                if (block == null)
                    continue;
                Change change = changes.get(c);
                moves.add(new Restore.Move(
                    change.x(),
                    change.y(),
                    change.z(),
                    change.before(),
                    block.state(),
                    block.entity()
                ));
                moved.add(c);
            }
            hooks.beforeRedo(all.get(i));
            List<Restore.Result> results = tally.restore(world, moves, keep, ids.get(i), "redoing");
            List<Change> updated = new ArrayList<>(changes);
            for (int m = 0; m < results.size(); m++) {
                Restore.Result result = results.get(m);
                if (
                    result.outcome() != Restore.Outcome.OVERRIDDEN
                    && result.outcome() != Restore.Outcome.UNCHANGED
                )
                    continue;
                Change change = changes.get(moved.get(m));
                updated.set(
                    moved.get(m),
                    new Change(
                        change.x(),
                        change.y(),
                        change.z(),
                        result.found(),
                        change.after(),
                        result.foundEntity(),
                        change.afterEntity()
                    )
                );
            }
            store.markRedone(ids.get(i), updated);
            hooks.afterRedo(all.get(i), changes);
            tally.done(ids.get(i));
        }
        return tally.result();
    }

    private static int count(JsonObject params) {
        int count = Params.integer(params, "count");
        if (count < 1)
            throw ProtocolError.invalidParams(
                "params.count must be 1 or more; found " + count + "."
            );
        return count;
    }

    private static boolean keep(JsonObject params) {
        JsonElement keep = params.get("keep");
        if (keep == null || keep.isJsonNull())
            return false;
        if (!keep.isJsonPrimitive() || !keep.getAsJsonPrimitive().isBoolean()) {
            throw ProtocolError.invalidParams("params.keep must be true or false.");
        }
        return keep.getAsBoolean();
    }

    /** The result of an undo or redo of several checkpoints, added up one checkpoint at a time. */
    private static final class Tally {
        private final String key;
        private final List<String> done = new ArrayList<>();
        // A cell written by two of the checkpoints counts once.
        private final Set<List<Integer>> restored = new HashSet<>();
        private final List<Map<String, Object>> overridden = new ArrayList<>(),
            skipped = new ArrayList<>();
        private int overriddenTotal, skippedTotal;
        private int[] box;

        Tally(String key) {
            this.key = key;
        }

        List<Restore.Result> restore(
            WorldAccess world,
            List<Restore.Move> moves,
            boolean keep,
            String id,
            String doing
        ) {
            List<Restore.Result> results;
            try {
                results = world.restore(moves, keep);
            } catch (ProtocolError failure) {
                if (done.isEmpty())
                    throw failure;
                throw new ProtocolError(
                    failure.code(),
                    (key.equals("undone") ? "Undid " : "Redid ")
                        + String.join(", ", done)
                        + ", then "
                        + doing
                        + " "
                        + id
                        + " failed: "
                        + failure.getMessage()
                );
            }
            for (int i = 0; i < results.size(); i++) {
                Restore.Move move = moves.get(i);
                Restore.Result result = results.get(i);
                List<Integer> at = List.of(move.x(), move.y(), move.z());
                switch (result.outcome()) {
                    case UNCHANGED -> {}
                    case RESTORED -> written(at);
                    case OVERRIDDEN -> {
                        written(at);
                        overriddenTotal++;
                        if (overridden.size() < LISTED)
                            overridden.add(item(at, null, result.found()));
                    }
                    case SKIPPED -> {
                        skippedTotal++;
                        if (skipped.size() < LISTED)
                            skipped.add(item(at, move.expect(), result.found()));
                    }
                }
            }
            return results;
        }

        private void written(List<Integer> at) {
            restored.add(at);
            int x = at.get(0), y = at.get(1), z = at.get(2);
            if (box == null)
                box = new int[] {x, y, z, x, y, z};
            box[0] = Math.min(box[0], x);
            box[1] = Math.min(box[1], y);
            box[2] = Math.min(box[2], z);
            box[3] = Math.max(box[3], x);
            box[4] = Math.max(box[4], y);
            box[5] = Math.max(box[5], z);
        }

        private static Map<String, Object> item(List<Integer> at, String expected, String found) {
            Map<String, Object> item = new LinkedHashMap<>();
            item.put("at", at);
            if (expected != null)
                item.put("expected", expected);
            item.put("found", found);
            return item;
        }

        void done(String id) {
            done.add(id);
        }

        Map<String, Object> result() {
            Map<String, Object> result = new LinkedHashMap<>();
            result.put(key, done);
            result.put("restored", restored.size());
            result.put("overridden", list(overridden, overriddenTotal));
            result.put("skipped", list(skipped, skippedTotal));
            result.put(
                "box",
                box == null ? null : List.of(box[0], box[1], box[2], box[3], box[4], box[5])
            );
            return result;
        }

        private static Map<String, Object> list(List<Map<String, Object>> items, int total) {
            Map<String, Object> list = new LinkedHashMap<>();
            list.put("items", items);
            list.put("total", total);
            return list;
        }
    }
}
