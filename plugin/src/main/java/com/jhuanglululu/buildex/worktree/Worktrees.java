package com.jhuanglululu.buildex.worktree;

import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import com.jhuanglululu.buildex.history.DiskHistory;
import com.jhuanglululu.buildex.history.History;
import com.jhuanglululu.buildex.protocol.ProtocolError;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.DirectoryStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;
import java.util.function.BiConsumer;
import java.util.function.Function;
import java.util.regex.Pattern;

/**
 * The worktrees of every world, on disk under {@code root} or only in memory:
 *
 * <pre>
 * &lt;world&gt;/&lt;name&gt;/worktree.json   {"name", "merged_at", "undone_merge"}, written last when created
 * &lt;world&gt;/&lt;name&gt;/overlay.bxo     the overlay snapshot
 * &lt;world&gt;/&lt;name&gt;/overlay.log     the overlay journal
 * </pre>
 *
 * A worktree is removed by renaming its folder to {@code <name>.removed}, deleting its history,
 * then deleting the folder; one found at start is finished then. A folder without a readable
 * {@code worktree.json} is a create that never finished and is deleted. Safe to call from
 * several threads; the protocol calls the methods that change worktrees in its per-world order.
 */
public final class Worktrees {
    public static final String MAIN = "main";
    private static final Pattern NAME = Pattern.compile("[a-z0-9][a-z0-9_-]{0,31}");
    private final Path root;
    private final History history;
    private final BiConsumer<String, Throwable> warn;
    private final Map<String, Map<String, Worktree>> worlds = new HashMap<>();
    private volatile Listener listener = NOT_LISTENING;

    /**
     * Told every change to a worktree's overlay and every removal, on the thread that made it.
     * Both calls must return quickly: {@code changed} runs while the overlay is locked.
     */
    public interface Listener {
        /** {@code edits} were applied to {@code worktree}'s overlay, in this order. */
        void changed(Worktree worktree, List<Overlay.Edit> edits);

        /** {@code worktree} was removed. */
        void removed(Worktree worktree);
    }

    private static final Listener NOT_LISTENING = new Listener() {
        @Override
        public void changed(Worktree worktree, List<Overlay.Edit> edits) {}
        @Override
        public void removed(Worktree worktree) {}
    };

    /** Replaces the listener told of overlay changes and removals; null stops telling. */
    public void listen(Listener listener) {
        this.listener = listener == null ? NOT_LISTENING : listener;
    }

    /** {@code root} is null to keep worktrees in memory only. */
    public Worktrees(Path root, History history, BiConsumer<String, Throwable> warn) {
        this.root = root;
        this.history = history;
        this.warn = warn;
    }

    /** Throws {@code invalid_worktree_name} unless {@code name} can name a worktree. */
    public static void checkName(String name) {
        if (MAIN.equals(name)) {
            throw new ProtocolError(
                "invalid_worktree_name",
                "\"main\" is the world itself and cannot name a worktree; choose another name."
            );
        }
        if (name == null || !NAME.matcher(name).matches()) {
            throw new ProtocolError(
                "invalid_worktree_name",
                "Worktree name \""
                    + name
                    + "\" is not valid; use 1 to 32 of a-z, 0-9, _"
                    + " and -, starting with a letter or digit."
            );
        }
    }

    /** The worktree, or null. */
    public synchronized Worktree get(String world, String name) {
        return of(world).get(name);
    }

    /** The world's worktrees by name. */
    public synchronized List<Worktree> list(String world) {
        return new ArrayList<>(of(world).values());
    }

    /** What {@code read} makes of each of the world's worktrees, by name, while none can be created or removed. */
    public synchronized <T> List<T> each(String world, Function<Worktree, T> read) {
        List<T> result = new ArrayList<>();
        for (Worktree worktree : of(world).values())
            result.add(read.apply(worktree));
        return result;
    }

    public synchronized Worktree create(String world, String name) {
        checkName(name);
        Map<String, Worktree> worktrees = of(world);
        if (worktrees.containsKey(name)) {
            throw new ProtocolError(
                "worktree_exists",
                "Worktree \""
                    + name
                    + "\" already exists in world "
                    + world
                    + "; choose another name."
            );
        }
        Worktree worktree;
        if (root == null) {
            history.delete(world, name);
            worktree =
                new Worktree(world, name, new Overlay(null, List.of(), warn), null, null, null);
        } else {
            Path folder = worldFolder(world).resolve(name);
            if (Files.exists(folder.resolve("worktree.json"))) {
                throw new ProtocolError(
                    "worktree_exists",
                    "Worktree \""
                        + name
                        + "\" exists in world "
                        + world
                        + " but its files cannot be read; see the server log, or choose another name."
                );
            }
            // History left by a worktree of the same name whose removal did not finish.
            history.delete(world, name);
            try {
                DiskHistory.deleteTree(folder);
                Files.createDirectories(folder);
                Worktree.saveRecord(folder.resolve("worktree.json"), name, null, null);
            } catch (IOException failure) {
                warn.accept("Could not create the worktree folder " + folder, failure);
                throw new ProtocolError(
                    "write_failed",
                    "Worktree \"" + name + "\" could not be saved; see the server log."
                );
            }
            worktree = new Worktree(
                world,
                name,
                new Overlay(new OverlayFiles(folder), List.of(), warn),
                folder.resolve("worktree.json"),
                null,
                null
            );
        }
        worktrees.put(name, wired(worktree));
        return worktree;
    }

    private Worktree wired(Worktree worktree) {
        worktree.overlay().onApply(edits -> listener.changed(worktree, edits));
        return worktree;
    }

    /** Deletes the worktree, its overlay and its history. */
    public synchronized void remove(String world, String name) {
        Map<String, Worktree> worktrees = of(world);
        Worktree gone = worktrees.remove(name);
        if (gone == null)
            return;
        if (root == null) {
            history.delete(world, name);
            listener.removed(gone);
            return;
        }
        Path folder = worldFolder(world).resolve(name),
            removed = worldFolder(world).resolve(name + ".removed");
        try {
            DiskHistory.deleteTree(removed);
            Files.move(folder, removed, StandardCopyOption.ATOMIC_MOVE);
            DiskHistory.syncFolder(worldFolder(world));
        } catch (IOException failure) {
            worktrees.put(name, gone);
            warn.accept("Could not remove the worktree folder " + folder, failure);
            throw new ProtocolError(
                "write_failed",
                "Worktree \"" + name + "\" could not be removed; see the server log."
            );
        }
        listener.removed(gone);
        finishRemoval(world, name, removed);
    }

    private void finishRemoval(String world, String name, Path removed) {
        history.delete(world, name);
        try {
            DiskHistory.deleteTree(removed);
        } catch (IOException failure) {
            warn.accept(
                "Could not delete " + removed + "; it is deleted again at the next start",
                failure
            );
        }
    }

    private Path worldFolder(String world) {
        return root.resolve(DiskHistory.folderName(world));
    }

    /** The world's worktrees, sorted by name, read from disk the first time. */
    private Map<String, Worktree> of(String world) {
        Map<String, Worktree> worktrees = worlds.get(world);
        if (worktrees != null)
            return worktrees;
        worktrees = new TreeMap<>();
        worlds.put(world, worktrees);
        if (root == null || !Files.isDirectory(worldFolder(world)))
            return worktrees;
        try (DirectoryStream<Path> folders = Files.newDirectoryStream(worldFolder(world))) {
            for (Path folder : folders) {
                String name = folder.getFileName().toString();
                if (!Files.isDirectory(folder))
                    continue;
                if (name.endsWith(".removed")) {
                    finishRemoval(
                        world,
                        name.substring(0, name.length() - ".removed".length()),
                        folder
                    );
                    continue;
                }
                Worktree worktree = load(world, folder);
                if (worktree != null)
                    worktrees.put(name, worktree);
            }
        } catch (IOException failure) {
            warn.accept("Could not read the worktree folder " + worldFolder(world), failure);
        }
        return worktrees;
    }

    /** The worktree saved in {@code folder}, or null when there is none to load. */
    private Worktree load(String world, Path folder) {
        String name = folder.getFileName().toString();
        Path record = folder.resolve("worktree.json");
        String mergedAt, undoneMerge;
        if (!Files.exists(record)) {
            // Created but never confirmed: worktree.json is the last thing a create writes.
            try {
                DiskHistory.deleteTree(folder);
            } catch (IOException failure) {
                warn.accept("Could not delete the unfinished worktree folder " + folder, failure);
            }
            return null;
        }
        try {
            JsonObject json = JsonParser
                .parseString(Files.readString(record, StandardCharsets.UTF_8))
                .getAsJsonObject();
            if (!name.equals(json.get("name").getAsString()) || !NAME.matcher(name).matches())
                throw new IOException("the name does not match");
            JsonElement merged = json.get("merged_at");
            mergedAt = merged == null || merged.isJsonNull() ? null : merged.getAsString();
            JsonElement undone = json.get("undone_merge");
            undoneMerge = undone == null || undone.isJsonNull() ? null : undone.getAsString();
        } catch (IOException | RuntimeException damaged) {
            warn.accept(
                "Worktree \""
                    + name
                    + "\" of world "
                    + world
                    + " cannot be read and is left out; its files are in "
                    + folder,
                damaged
            );
            return null;
        }
        OverlayFiles files = new OverlayFiles(folder);
        try {
            return wired(new Worktree(
                world,
                name,
                new Overlay(files, files.load(), warn),
                record,
                mergedAt,
                undoneMerge
            ));
        } catch (IOException | RuntimeException damaged) {
            warn.accept(
                "Worktree \""
                    + name
                    + "\" of world "
                    + world
                    + " cannot be read and is left out; its files are in "
                    + folder,
                damaged
            );
            return null;
        }
    }
}
