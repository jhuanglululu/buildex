package com.jhuanglululu.buildex.paper;

import com.google.gson.JsonElement;
import org.bukkit.entity.Display;
import org.bukkit.entity.Entity;
import org.bukkit.entity.Hanging;
import org.bukkit.entity.Mob;
import org.bukkit.util.BoundingBox;
import org.bukkit.Location;
import java.util.concurrent.Callable;
import java.util.UUID;
import com.jhuanglululu.buildex.world.StateLight;
import com.jhuanglululu.buildex.world.Captured;
import com.jhuanglululu.buildex.world.CapturedEntity;
import com.jhuanglululu.buildex.world.Block;
import com.google.gson.JsonObject;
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
    /** Null when this Paper build lacks what they read; sections then carry written data only. */
    private final BlockEntityVisuals visuals;
    /** Null when this Paper build lacks what it reads; captures then fail. */
    private final StateLights lights;

    PaperWorld(JavaPlugin plugin, String name, int minY, int maxY, FaweEdits edits, Semaphore reading,
            SnapshotChunkLoader.Budget budget, BlockEntityVisuals visuals, StateLights lights) {
        this.plugin = plugin;
        this.name = name;
        this.minY = minY;
        this.maxY = maxY;
        this.edits = edits;
        this.reading = reading;
        this.budget = budget;
        this.visuals = visuals;
        this.lights = lights;
    }

    @Override public String name() { return name; }
    @Override public int minY() { return minY; }
    @Override public int maxY() { return maxY; }

    /** A chunk copied on the server thread, with the block-entity data of the sections asked for, by section y. */
    private record Copied(ChunkSnapshot snapshot, Map<Integer, SortedMap<Integer, JsonElement>> data) {}

    /** What the server thread copied: the chunks, and the entities in the box. */
    private record Copies(Map<SnapshotChunkLoader.ChunkPos, Copied> chunks, List<CapturedEntity> entities) {}

    @Override public List<SectionContent> readSections(List<SectionPos> at) {
        return read(at, null).sections();
    }

    @Override public Captured capture(List<SectionPos> at, int[] box) {
        if (lights == null) throw unavailable();
        return read(at, box.clone());
    }

    @Override public StateLight light(String state) {
        if (lights == null) throw unavailable();
        return lights.of(state);
    }

    /**
     * Each block made outside the world from its state and written data, on the server thread in
     * one call; a block of a state without a block entity shows its written data as it is.
     */
    @Override public List<JsonObject> shown(List<Block> blocks) {
        List<JsonObject> result = new ArrayList<>(blocks.size());
        List<Integer> made = new ArrayList<>();
        for (int i = 0; i < blocks.size(); i++) {
            Block block = blocks.get(i);
            result.add(block.data());
            if (visuals != null && visuals.hasBlockEntity(block.state())) made.add(i);
        }
        if (made.isEmpty()) return result;
        List<JsonObject> shown = onServerThread(() -> {
            List<JsonObject> values = new ArrayList<>(made.size());
            for (int i : made) {
                Block block = blocks.get(i);
                String snbt = edits == null ? null : FaweEdits.snbt(block.state(), block.data());
                values.add(combined(visuals.shown(visuals.detached(block.state(), snbt), false), block.data()));
            }
            return values;
        });
        for (int k = 0; k < made.size(); k++) result.set(made.get(k), shown.get(k));
        return result;
    }

    /** The shown fields, then the written fields; one key order, so equal blocks hash equally. */
    private static JsonObject combined(JsonObject shown, JsonElement written) {
        JsonObject result = shown == null ? new JsonObject() : shown;
        if (written != null && written.isJsonObject()) {
            for (var entry : written.getAsJsonObject().entrySet()) result.add(entry.getKey(), entry.getValue());
        }
        return result.isEmpty() ? null : result;
    }

    private Captured read(List<SectionPos> at, int[] box) {
        if (at.isEmpty()) return new Captured(List.of(), List.of());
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
        Copies copies;
        CompletableFuture<Copies> future = new CompletableFuture<>();
        try {
            new CopyTask(wanted, box, future).runTaskTimer(plugin, 0L, 1L);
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
                    copies.chunks().get(new SnapshotChunkLoader.ChunkPos(key.x(), key.z())), key.y())));
        }
        return new Captured(result, copies.entities());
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
        return onServerThread(() -> {
            World world = plugin.getServer().getWorld(name);
            if (world == null) throw notLoaded();
            return world;
        });
    }

    /** {@code work}'s result, run on the server thread within 15 s. */
    private <T> T onServerThread(Callable<T> work) {
        try {
            return plugin.getServer().getScheduler().callSyncMethod(plugin, work).get(15, TimeUnit.SECONDS);
        } catch (ExecutionException e) {
            if (e.getCause() instanceof ProtocolError error) throw error;
            throw new IllegalStateException("A task on the server thread failed", e.getCause());
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            throw stopping();
        } catch (TimeoutException e) {
            throw new ProtocolError("timeout", "The server thread did not answer within 15 s; retry.");
        }
    }

    private ProtocolError notLoaded() {
        return new ProtocolError("world_not_found", "World \"" + name + "\" is no longer loaded on the server; try again once it is loaded.");
    }

    private static ProtocolError unavailable() {
        return new ProtocolError("capture_unavailable", "This Paper build lacks the internals captures read lighting from;"
                + " see the server log.");
    }

    private static ProtocolError stopping() {
        return new ProtocolError("server_stopping", "The server is stopping; reconnect when it is back.");
    }

    /**
     * Copies the wanted chunks on the server thread: at most four per tick, stopping after about
     * 2 ms. With a box it also records the entities of each chunk whose origin is inside it,
     * waiting up to {@link #ENTITY_TICKS} ticks for a chunk's entities to load.
     */
    private final class CopyTask extends BukkitRunnable {
        private static final int ENTITY_TICKS = 40;
        private final Map<SnapshotChunkLoader.ChunkPos, Set<Integer>> wanted;
        private final List<SnapshotChunkLoader.ChunkPos> order;
        private final int[] box;
        private final CompletableFuture<Copies> future;
        private final Map<SnapshotChunkLoader.ChunkPos, Copied> copies = new HashMap<>();
        private final Map<UUID, CapturedEntity> entities = new LinkedHashMap<>();
        private World world;
        private SnapshotChunkLoader loader;
        private int next, waited;

        CopyTask(Map<SnapshotChunkLoader.ChunkPos, Set<Integer>> wanted, int[] box, CompletableFuture<Copies> future) {
            this.wanted = wanted;
            this.order = List.copyOf(new LinkedHashSet<>(wanted.keySet()));
            this.box = box;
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
                    if (box != null && !chunk.isEntitiesLoaded() && waited++ < ENTITY_TICKS) return;
                    waited = 0;
                    SnapshotChunkLoader.ChunkPos position = order.get(next);
                    copies.put(position, copy(chunk, wanted.get(position)));
                    if (box != null) entities(chunk);
                    loader.copied();
                    next++;
                    copied++;
                }
                if (next == order.size()) {
                    stop();
                    future.complete(new Copies(copies, List.copyOf(entities.values())));
                }
            } catch (RuntimeException exception) {
                stop();
                future.completeExceptionally(exception);
            }
        }

        private Copied copy(Chunk chunk, Set<Integer> sectionYs) {
            Map<Integer, SortedMap<Integer, JsonElement>> data = new HashMap<>();
            for (BlockState tile : chunk.getTileEntities(block -> sectionYs.contains(block.getY() >> 4), true)) {
                String state = tile.getBlockData().getAsString();
                JsonElement written = edits == null ? null : edits.readData(world, tile.getX(), tile.getY(), tile.getZ(), state);
                JsonObject shown = visuals == null ? null : visuals.shown(tile, tile.getBlock().isBlockIndirectlyPowered());
                JsonObject value = combined(shown, written);
                if (value == null) continue;
                data.computeIfAbsent(tile.getY() >> 4, key -> new TreeMap<>())
                        .put(SectionContent.cellIndex(tile.getX(), tile.getY(), tile.getZ()), value);
            }
            return new Copied(chunk.getChunkSnapshot(false, true, false, false), data);
        }

        private void entities(Chunk chunk) {
            for (Entity entity : chunk.getEntities()) {
                if (entity.getScoreboardTags().contains(AnnotationDrawing.TAG)) continue;
                Location location = entity.getLocation();
                if (!RenderEntityData.visible(entity) || entities.containsKey(entity.getUniqueId())
                        || !inside(location.getBlockX(), location.getBlockY(), location.getBlockZ())) continue;
                JsonObject record = BlockEntityVisuals.JSON.toJsonTree(RenderEntityData.capture(entity)).getAsJsonObject();
                entities.put(entity.getUniqueId(), new CapturedEntity(record, entity instanceof Mob, cells(entity)));
            }
        }

        /**
         * The cells of {@code entity}'s bounding box and those that hold it up: the blocks behind
         * a hanging entity, none for a display or a rider, and the blocks under any other entity.
         */
        private static CapturedEntity.Cells cells(Entity entity) {
            BoundingBox box = entity.getBoundingBox();
            if (entity instanceof Hanging hanging) {
                var face = hanging.getAttachedFace();
                return CapturedEntity.hanging(box.getMinX(), box.getMinY(), box.getMinZ(), box.getMaxX(), box.getMaxY(),
                        box.getMaxZ(), face.getModX(), face.getModY(), face.getModZ());
            }
            if (entity instanceof Display || entity.isInsideVehicle()) {
                return CapturedEntity.touched(box.getMinX(), box.getMinY(), box.getMinZ(), box.getMaxX(), box.getMaxY(), box.getMaxZ());
            }
            return CapturedEntity.standing(box.getMinX(), box.getMinY(), box.getMinZ(), box.getMaxX(), box.getMaxY(), box.getMaxZ());
        }

        private boolean inside(int x, int y, int z) {
            return x >= box[0] && y >= box[1] && z >= box[2] && x <= box[3] && y <= box[4] && z <= box[5];
        }

        private void stop() {
            if (loader != null) loader.close();
            cancel();
        }
    }
}
