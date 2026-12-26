package com.jhuanglululu.buildex.worktree;

import com.google.gson.JsonObject;
import com.jhuanglululu.buildex.history.DiskHistory;
import com.jhuanglululu.buildex.protocol.Json;
import com.jhuanglululu.buildex.protocol.ProtocolError;
import com.jhuanglululu.buildex.world.Block;
import com.jhuanglululu.buildex.world.Change;
import com.jhuanglululu.buildex.world.WorldAccess;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;

/**
 * One worktree of one world: its name, its overlay, and the {@code main} checkpoint that merged
 * it, if any.
 */
public final class Worktree {
    private final String world, name;
    private final Overlay overlay;
    /** Where {@code worktree.json} is kept, or null in memory. */
    private final Path record;
    private String mergedAt;
    /** The merge checkpoint that was undone on {@code main} and would set {@code mergedAt} again if redone. */
    private String undoneMerge;

    Worktree(
        String world,
        String name,
        Overlay overlay,
        Path record,
        String mergedAt,
        String undoneMerge
    ) {
        this.world = world;
        this.name = name;
        this.overlay = overlay;
        this.record = record;
        this.mergedAt = mergedAt;
        this.undoneMerge = undoneMerge;
    }

    public String world() {
        return world;
    }
    public String name() {
        return name;
    }
    public Overlay overlay() {
        return overlay;
    }
    public synchronized String mergedAt() {
        return mergedAt;
    }

    /** {@code checkpoint} on {@code main} merged the worktree. */
    public synchronized void merged(String checkpoint) {
        save(checkpoint, null);
    }

    /**
     * The worktree's own history changed, so {@code main} may no longer hold its blocks: it is
     * no longer merged, and redoing an earlier undone merge does not make it merged again.
     */
    public synchronized void changed() {
        if (mergedAt != null || undoneMerge != null)
            save(null, null);
    }

    /** Merge {@code checkpoint} was undone on {@code main}; nothing when it is not the worktree's merge. */
    public synchronized void mergeUndone(String checkpoint) {
        if (checkpoint.equals(mergedAt))
            save(null, checkpoint);
    }

    /** Merge {@code checkpoint} was redone on {@code main}; nothing unless it was the one undone last. */
    public synchronized void mergeRedone(String checkpoint) {
        if (checkpoint.equals(undoneMerge))
            save(checkpoint, null);
    }

    /** Saves the merge state before keeping it, so a failure leaves the old state in both places. */
    private void save(String merged, String undone) {
        if (record != null) {
            try {
                saveRecord(record, name, merged, undone);
            } catch (IOException failure) {
                throw new ProtocolError(
                    "write_failed",
                    "Worktree \""
                        + name
                        + "\" could not be saved; nothing was changed. See the server log.",
                    failure
                );
            }
        }
        mergedAt = merged;
        undoneMerge = undone;
    }

    /**
     * Removes the entries at the conflicts' cells in one saved step, so {@code main} shows there,
     * and returns the changes for the checkpoint: each before shows the entry, each after the
     * block {@code main} holds now.
     */
    public List<Change> drop(List<Conflicts.Conflict> cells, WorldAccess main) {
        List<Overlay.Located> dropped = new ArrayList<>(cells.size());
        for (Conflicts.Conflict cell : cells)
            dropped.add(new Overlay.Located(cell.x(), cell.y(), cell.z(), cell.entry()));
        Map<Long, Block> onMain = Conflicts.mainBlocks(dropped, main);
        List<Overlay.Edit> edits = new ArrayList<>(dropped.size());
        List<Change> changes = new ArrayList<>(dropped.size());
        for (Overlay.Located cell : dropped) {
            Block now = onMain.get(Conflicts.key(cell.x(), cell.y(), cell.z()));
            edits.add(new Overlay.Edit(cell.x(), cell.y(), cell.z(), null));
            changes.add(new Change(
                cell.x(),
                cell.y(),
                cell.z(),
                cell.entry().block().state(),
                now.state(),
                WorktreeWorld.side(cell.entry()),
                WorktreeWorld.side(null)
            ));
        }
        overlay.apply(edits);
        return changes;
    }

    /**
     * Makes {@code main}'s current block the base of each conflict's entry, in one saved step.
     * The conflicts are with {@code main}, listed with the worktree first.
     */
    public int rebase(List<Conflicts.Conflict> withMain) {
        List<Overlay.Edit> edits = new ArrayList<>(withMain.size());
        for (Conflicts.Conflict cell : withMain) {
            edits.add(new Overlay.Edit(
                cell.x(),
                cell.y(),
                cell.z(),
                new Entry(cell.entry().block(), cell.b())
            ));
        }
        overlay.apply(edits);
        return edits.size();
    }

    /** The branch as {@code world} reads and writes it: {@code main} under the overlay. */
    public WorldAccess view(WorldAccess main) {
        return new WorktreeWorld(main, this);
    }

    /** {@code worktree.json}: {"name", "merged_at", "undone_merge"}, each id or null, written atomically. */
    static void saveRecord(
        Path file,
        String name,
        String mergedAt,
        String undoneMerge
    ) throws IOException {
        JsonObject json = new JsonObject();
        json.addProperty("name", name);
        json.addProperty("merged_at", mergedAt);
        json.addProperty("undone_merge", undoneMerge);
        DiskHistory.writeAtomically(
            file,
            (Json.GSON.toJson(json) + "\n").getBytes(StandardCharsets.UTF_8)
        );
    }
}
