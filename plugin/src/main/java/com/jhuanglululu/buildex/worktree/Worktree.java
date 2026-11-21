package com.jhuanglululu.buildex.worktree;

import com.google.gson.JsonObject;
import com.jhuanglululu.buildex.history.DiskHistory;
import com.jhuanglululu.buildex.protocol.Json;
import com.jhuanglululu.buildex.world.WorldAccess;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;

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

    Worktree(String world, String name, Overlay overlay, Path record, String mergedAt) {
        this.world = world;
        this.name = name;
        this.overlay = overlay;
        this.record = record;
        this.mergedAt = mergedAt;
    }

    public String world() { return world; }
    public String name() { return name; }
    public Overlay overlay() { return overlay; }
    public synchronized String mergedAt() { return mergedAt; }

    /** Records the {@code main} checkpoint that merged the worktree, or null; saved before it is kept. */
    public synchronized void setMergedAt(String checkpoint) throws IOException {
        if (record != null) saveRecord(record, name, checkpoint);
        mergedAt = checkpoint;
    }

    /** The branch as {@code world} reads and writes it: {@code main} under the overlay. */
    public WorldAccess view(WorldAccess main) { return new WorktreeWorld(main, this); }

    /** {@code worktree.json}: {"name": ..., "merged_at": id or null}, written atomically. */
    static void saveRecord(Path file, String name, String mergedAt) throws IOException {
        JsonObject json = new JsonObject();
        json.addProperty("name", name);
        json.addProperty("merged_at", mergedAt);
        DiskHistory.writeAtomically(file, (Json.GSON.toJson(json) + "\n").getBytes(StandardCharsets.UTF_8));
    }
}
