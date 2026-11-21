package com.jhuanglululu.buildex.paper;

import com.google.gson.JsonElement;
import com.jhuanglululu.buildex.protocol.ProtocolError;
import com.jhuanglululu.buildex.world.Change;
import com.jhuanglululu.buildex.world.Prepared;
import com.jhuanglululu.buildex.world.Restore;
import com.jhuanglululu.buildex.world.SectionContent;
import com.jhuanglululu.buildex.world.SectionPos;
import com.jhuanglululu.buildex.world.WorldAccess;
import com.jhuanglululu.buildex.world.Write;
import java.util.ArrayList;
import java.util.Collections;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.SortedMap;
import java.util.TreeMap;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.Semaphore;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import org.bukkit.Chunk;
import org.bukkit.ChunkSnapshot;
import org.bukkit.World;
import org.bukkit.block.BlockState;
import org.bukkit.plugin.java.JavaPlugin;
import org.bukkit.scheduler.BukkitRunnable;

/**
 * A server world. Section reads copy chunks on the server thread, a few per tick, loading them
 * as needed, and decode the copies on the calling thread. Writes go through FAWE.
 */
final class PaperWorld implements WorldAccess {
    private static final long READ_SECONDS = 300;
    private final JavaPlugin plugin;
    private final String name;
    private final int minY, maxY;
    /** Null without FAWE. */
    private final FaweEdits edits;
    /** One read at a time across worlds, so two reads never share a chunk ticket. */
    private final Semaphore reading;
    private final SnapshotChunkLoader.Budget budget;

    PaperWorld(JavaPlugin plugin, String name, int minY, int maxY, FaweEdits edits, Semaphore reading,
            SnapshotChunkLoader.Budget budget) {
        this.plugin = plugin;
        this.name = name;
        this.minY = minY;
        this.maxY = maxY;
        this.edits = edits;
        this.reading = reading;
        this.budget = budget;
    }

    @Override public String name() { return name; }
    @Override public int minY() { return minY; }
    @Override public int maxY() { return maxY; }

    /** A chunk copied on the server thread, with the block-entity data of the sections asked for, by section y. */
    private record Copied(ChunkSnapshot snapshot, Map<Integer, SortedMap<Integer, JsonElement>> data) {}

    @Override public List<SectionContent> readSections(List<SectionPos> at) {
        if (at.isEmpty()) return List.of();
        Map<SnapshotChunkLoader.ChunkPos, Set<Integer>> wanted = new LinkedHashMap<>();
        for (SectionPos position : at) {
            wanted.computeIfAbsent(new SnapshotChunkLoader.ChunkPos(position.x(), position.z()), key -> new HashSet<>())
                    .add(position.y());
        }
        try {
            reading.acquire();
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            throw stopping();
        }
        Map<SnapshotChunkLoader.ChunkPos, Copied> copies;
        CompletableFuture<Map<SnapshotChunkLoader.ChunkPos, Copied>> future = new CompletableFuture<>();
        try {
            new CopyTask(wanted, future).runTaskTimer(plugin, 0L, 1L);
            copies = future.get(READ_SECONDS, TimeUnit.SECONDS);
        } catch (TimeoutException e) {
            throw new ProtocolError("timeout", "Loading the chunks took over " + READ_SECONDS + " s; ask for fewer sections.");
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            throw stopping();
        } catch (ExecutionException e) {
            if (e.getCause() instanceof ProtocolError error) throw error;
            throw new IllegalStateException("Chunk copy failed", e.getCause());
        } finally {
            future.cancel(false);
            reading.release();
        }
        ClientSnapshotSections sections = new ClientSnapshotSections();
        Map<SectionPos, SectionContent> decoded = new HashMap<>();
        List<SectionContent> result = new ArrayList<>(at.size());
        for (SectionPos position : at) {
            result.add(decoded.computeIfAbsent(position, key -> decode(sections,
                    copies.get(new SnapshotChunkLoader.ChunkPos(key.x(), key.z())), key.y())));
        }
        return result;
    }

    private static SectionContent decode(ClientSnapshotSections sections, Copied copied, int sectionY) {
        ClientSnapshotSections.RawSection raw = sections.raw(copied.snapshot(), sectionY);
        List<String> states = new ArrayList<>();
        Map<Integer, Integer> local = new HashMap<>();
        int[] cells = new int[SectionContent.CELLS];
        for (int i = 0; i < cells.length; i++) {
            int id = raw.ids()[i];
            Integer index = local.get(id);
            if (index == null) {
                index = states.size();
                states.add(sections.name(sections.state(raw, id)));
                local.put(id, index);
            }
            cells[i] = index;
        }
        List<String> biomeNames = new ArrayList<>();
        int[] biomes = new int[SectionContent.QUARTS];
        for (int q = 0; q < biomes.length; q++) {
            String biome = copied.snapshot().getBiome((q & 3) * 4, sectionY * 16 + (q >> 4) * 4, ((q >> 2) & 3) * 4)
                    .getKey().asString();
            int index = biomeNames.indexOf(biome);
            if (index < 0) {
                index = biomeNames.size();
                biomeNames.add(biome);
            }
            biomes[q] = index;
        }
        SortedMap<Integer, JsonElement> data = copied.data().get(sectionY);
        return new SectionContent(states, cells, biomeNames, biomes,
                data == null ? Collections.emptySortedMap() : Collections.unmodifiableSortedMap(data));
    }

    @Override public List<Change> write(Write write) {
        if (edits == null) throw new ProtocolError("fawe_required", "Commits need FastAsyncWorldEdit on the server.");
        return edits.write(world(), write);
    }

    @Override public Prepared prepare(Write write) {
        if (edits == null) throw new ProtocolError("fawe_required", "Commits need FastAsyncWorldEdit on the server.");
        return edits.prepare(write);
    }

    @Override public List<Restore.Result> restore(List<Restore.Move> moves, boolean keep) {
        if (edits == null) throw new ProtocolError("fawe_required", "Undo and redo need FastAsyncWorldEdit on the server.");
        return edits.restore(world(), moves, keep);
    }

    /** The Bukkit world, looked up on the server thread. */
    private World world() {
        try {
            return plugin.getServer().getScheduler().callSyncMethod(plugin, () -> {
                World world = plugin.getServer().getWorld(name);
                if (world == null) throw notLoaded();
                return world;
            }).get(15, TimeUnit.SECONDS);
        } catch (ExecutionException e) {
            if (e.getCause() instanceof ProtocolError error) throw error;
            throw new IllegalStateException("World lookup failed", e.getCause());
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            throw stopping();
        } catch (TimeoutException e) {
            throw new ProtocolError("timeout", "The server thread did not answer within 15 s; retry.");
        }
    }

    private ProtocolError notLoaded() {
        return new ProtocolError("world_not_found", "World \"" + name + "\" is no longer loaded; send hello again.");
    }

    private static ProtocolError stopping() {
        return new ProtocolError("server_stopping", "The server is stopping; reconnect when it is back.");
    }

    /** Copies the wanted chunks on the server thread: at most four per tick, stopping after about 2 ms. */
    private final class CopyTask extends BukkitRunnable {
        private final Map<SnapshotChunkLoader.ChunkPos, Set<Integer>> wanted;
        private final List<SnapshotChunkLoader.ChunkPos> order;
        private final CompletableFuture<Map<SnapshotChunkLoader.ChunkPos, Copied>> future;
        private final Map<SnapshotChunkLoader.ChunkPos, Copied> copies = new HashMap<>();
        private World world;
        private SnapshotChunkLoader loader;
        private int next;

        CopyTask(Map<SnapshotChunkLoader.ChunkPos, Set<Integer>> wanted,
                CompletableFuture<Map<SnapshotChunkLoader.ChunkPos, Copied>> future) {
            this.wanted = wanted;
            this.order = List.copyOf(new LinkedHashSet<>(wanted.keySet()));
            this.future = future;
        }

        @SuppressWarnings("ReferenceEquality") // Reloading the world under the same name invalidates this read.
        @Override public void run() {
            if (future.isDone()) { stop(); return; }
            try {
                if (world == null) {
                    world = plugin.getServer().getWorld(name);
                    if (world == null) throw notLoaded();
                    loader = new SnapshotChunkLoader(world, plugin, order, future::isDone, budget);
                }
                if (plugin.getServer().getWorld(world.getUID()) != world) throw notLoaded();
                long deadline = System.nanoTime() + 2_000_000L;
                int copied = 0;
                while (next < order.size() && copied < 4 && System.nanoTime() < deadline) {
                    Chunk chunk = loader.peek();
                    if (chunk == null) return; // Resume after asynchronous loading, never block the tick.
                    SnapshotChunkLoader.ChunkPos position = order.get(next);
                    copies.put(position, copy(chunk, wanted.get(position)));
                    loader.copied();
                    next++;
                    copied++;
                }
                if (next == order.size()) {
                    stop();
                    future.complete(copies);
                }
            } catch (RuntimeException exception) {
                stop();
                future.completeExceptionally(exception);
            }
        }

        private Copied copy(Chunk chunk, Set<Integer> sectionYs) {
            Map<Integer, SortedMap<Integer, JsonElement>> data = new HashMap<>();
            if (edits != null) {
                for (BlockState tile : chunk.getTileEntities(block -> sectionYs.contains(block.getY() >> 4), false)) {
                    JsonElement value = edits.readData(world, tile.getX(), tile.getY(), tile.getZ(), tile.getBlockData().getAsString());
                    if (value == null) continue;
                    data.computeIfAbsent(tile.getY() >> 4, key -> new TreeMap<>())
                            .put(SectionContent.cellIndex(tile.getX(), tile.getY(), tile.getZ()), value);
                }
            }
            return new Copied(chunk.getChunkSnapshot(false, true, false, false), data);
        }

        private void stop() {
            if (loader != null) loader.close();
            cancel();
        }
    }
}
