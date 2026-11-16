package com.jhuanglululu.buildex.protocol;

import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.jhuanglululu.buildex.history.Checkpoint;
import com.jhuanglululu.buildex.history.CheckpointStore;
import com.jhuanglululu.buildex.world.CellList;
import com.jhuanglululu.buildex.world.Change;
import com.jhuanglululu.buildex.world.Restore;
import com.jhuanglululu.buildex.world.WorldAccess;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;

/** {@code log}, {@code diff} and {@code undo} on one branch's store. */
final class HistoryOps {
    static final int DEFAULT_LIMIT = 50;
    static final int MAX_LIMIT = 500;
    /** Skipped cells listed by one undo; {@code total} still counts them all. */
    static final int SKIPPED_ITEMS = 50;

    private HistoryOps() {}

    /** {@code page} from 1 and {@code limit}, both optional. */
    private record Page(int page, int limit) {
        static Page of(JsonObject params) {
            int page = params.has("page") && !params.get("page").isJsonNull() ? Params.integer(params, "page") : 1;
            int limit = params.has("limit") && !params.get("limit").isJsonNull() ? Params.integer(params, "limit") : DEFAULT_LIMIT;
            if (page < 1) throw ProtocolError.invalidParams("params.page starts at 1; found " + page + ".");
            if (limit < 1 || limit > MAX_LIMIT) {
                throw ProtocolError.invalidParams("params.limit must be 1 to " + MAX_LIMIT + "; found " + limit + ".");
            }
            return new Page(page, limit);
        }

        <T> List<T> of(List<T> items) {
            long start = (long) (page - 1) * limit;
            if (start >= items.size()) return List.of();
            return items.subList((int) start, (int) Math.min(items.size(), start + limit));
        }
    }

    static Map<String, Object> log(CheckpointStore store, JsonObject params) {
        Page page = Page.of(params);
        List<Checkpoint> all = store.checkpoints();
        Map<String, Object> result = new LinkedHashMap<>();
        result.put("items", page.of(all));
        result.put("total", all.size());
        return result;
    }

    static Map<String, Object> diff(CheckpointStore store, String branch, JsonObject params) {
        Page page = Page.of(params);
        String id = Params.optionalString(params, "checkpoint");
        List<Checkpoint> all = store.checkpoints();
        Checkpoint checkpoint;
        if (id == null) {
            if (all.isEmpty()) throw new ProtocolError("checkpoint_not_found", "The branch " + branch + " has no checkpoints.");
            checkpoint = all.getFirst();
        } else {
            checkpoint = all.stream().filter(each -> each.id().equals(id)).findFirst().orElseThrow(() -> new ProtocolError(
                    "checkpoint_not_found", "Checkpoint " + id + " is not in the log of " + branch
                            + "; it was undone, dropped as too old, or never on this branch."));
        }
        List<Change> changes = store.changes(checkpoint.id());
        if (changes == null) throw new ProtocolError("checkpoint_not_found", "Checkpoint " + checkpoint.id() + " just left the log.");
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

    /**
     * Undoes the newest {@code count} checkpoints, newest first, each as its own verified write.
     * A checkpoint leaves the log once its write succeeded. Runs on the world's queue.
     */
    static Map<String, Object> undo(WorldAccess world, CheckpointStore store, String branch, JsonObject params) {
        int count = Params.integer(params, "count");
        if (count < 1) throw ProtocolError.invalidParams("params.count must be 1 or more; found " + count + ".");
        List<Checkpoint> all = store.checkpoints();
        if (count > all.size()) {
            throw new ProtocolError("not_enough_checkpoints", "The branch " + branch + " has " + all.size()
                    + (all.size() == 1 ? " checkpoint" : " checkpoints") + "; undo at most that many.");
        }
        List<String> newest = all.subList(0, count).stream().map(Checkpoint::id).toList();
        JsonElement expectedValue = params.get("expected");
        if (expectedValue != null && !expectedValue.isJsonNull()) {
            List<String> expected = new ArrayList<>();
            JsonArray list = Params.array(params, "expected");
            for (JsonElement each : list) {
                if (!each.isJsonPrimitive() || !each.getAsJsonPrimitive().isString()) {
                    throw ProtocolError.invalidParams("params.expected must be a list of checkpoint ids.");
                }
                expected.add(each.getAsString());
            }
            if (!expected.equals(newest)) {
                throw new ProtocolError("history_changed", "The newest checkpoints of " + branch + " are "
                        + String.join(", ", newest) + ", not " + (expected.isEmpty() ? "none" : String.join(", ", expected))
                        + "; check the log and undo again.");
            }
        }
        // Every change list is read first, so damaged history fails before anything is written.
        List<List<Change>> changes = new ArrayList<>();
        for (String id : newest) {
            List<Change> list = store.changes(id);
            if (list == null) throw new ProtocolError("history_changed", "Checkpoint " + id + " just left the log; check the log.");
            changes.add(list);
        }
        List<String> undone = new ArrayList<>();
        List<Map<String, Object>> skipped = new ArrayList<>();
        int skippedTotal = 0;
        // A cell put back by two of the checkpoints counts once.
        Set<List<Integer>> restored = new HashSet<>();
        int[] box = null;
        for (int i = 0; i < newest.size(); i++) {
            Restore result;
            try {
                result = world.restore(changes.get(i), SKIPPED_ITEMS - skipped.size());
            } catch (ProtocolError failure) {
                if (undone.isEmpty()) throw failure;
                throw new ProtocolError(failure.code(), "Undid " + String.join(", ", undone) + ", then undoing "
                        + newest.get(i) + " failed: " + failure.getMessage());
            }
            store.remove(newest.get(i));
            undone.add(newest.get(i));
            CellList cells = result.restored();
            for (int c = 0; c < cells.size(); c++) {
                restored.add(List.of(cells.x(c), cells.y(c), cells.z(c)));
                if (box == null) box = new int[] {cells.x(c), cells.y(c), cells.z(c), cells.x(c), cells.y(c), cells.z(c)};
                box[0] = Math.min(box[0], cells.x(c)); box[1] = Math.min(box[1], cells.y(c)); box[2] = Math.min(box[2], cells.z(c));
                box[3] = Math.max(box[3], cells.x(c)); box[4] = Math.max(box[4], cells.y(c)); box[5] = Math.max(box[5], cells.z(c));
            }
            for (Restore.Skipped cell : result.skipped()) {
                if (skipped.size() >= SKIPPED_ITEMS) break;
                Map<String, Object> item = new LinkedHashMap<>();
                item.put("at", List.of(cell.x(), cell.y(), cell.z()));
                item.put("expected", cell.expected());
                item.put("found", cell.found());
                skipped.add(item);
            }
            skippedTotal += result.skippedTotal();
        }
        Map<String, Object> result = new LinkedHashMap<>();
        result.put("undone", undone);
        result.put("restored", restored.size());
        result.put("skipped", Map.of("items", skipped, "total", skippedTotal));
        result.put("box", box == null ? null : List.of(box[0], box[1], box[2], box[3], box[4], box[5]));
        return result;
    }
}
