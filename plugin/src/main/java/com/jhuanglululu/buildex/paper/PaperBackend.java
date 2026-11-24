package com.jhuanglululu.buildex.paper;

import com.jhuanglululu.buildex.world.Backend;
import com.jhuanglululu.buildex.world.Catalog;
import com.jhuanglululu.buildex.world.WorldAccess;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.Semaphore;
import java.util.function.BiConsumer;
import java.util.function.Consumer;
import java.util.function.Supplier;
import org.bukkit.World;
import org.bukkit.plugin.java.JavaPlugin;
import org.bukkit.scheduler.BukkitTask;

/**
 * The server's worlds and block catalog. Both are copied on the server thread, the world list
 * every second, so requests on other threads read only immutable copies.
 */
public final class PaperBackend implements Backend, AutoCloseable {
    private final JavaPlugin plugin;
    private final FaweEdits edits;
    private final Consumer<Throwable> catalogFailed;
    private final String pluginVersion;
    private final String minecraftVersion;
    private final Semaphore reading = new Semaphore(1, true);
    private final SnapshotChunkLoader.Budget budget = new SnapshotChunkLoader.Budget();
    private final Map<String, PaperWorld> known = new HashMap<>();
    private final BlockEntityVisuals visuals;
    private final StateLights lights;
    private volatile List<WorldAccess> worlds = List.of();
    private volatile Catalog catalog;
    private boolean catalogAttempted;
    private BukkitTask refresh;

    /**
     * {@code fawe} says whether FastAsyncWorldEdit is enabled; {@code log} receives unexpected
     * failures and {@code catalogFailed} the reason the catalog could not be read. On the server thread.
     */
    public PaperBackend(JavaPlugin plugin, boolean fawe, BiConsumer<String, Throwable> log, Consumer<Throwable> catalogFailed) {
        this.plugin = plugin;
        this.edits = fawe ? new FaweEdits(log) : null;
        this.catalogFailed = catalogFailed;
        pluginVersion = plugin.getPluginMeta().getVersion();
        minecraftVersion = plugin.getServer().getMinecraftVersion();
        // Without these, sections carry only written block-entity data, and captures fail.
        visuals = orNull("Preparing block-entity visuals for sections", BlockEntityVisuals::new, log);
        lights = orNull("Preparing block-state lighting for captures", StateLights::new, log);
        refreshWorlds();
        refresh = plugin.getServer().getScheduler().runTaskTimer(plugin, this::refreshWorlds, 20L, 20L);
    }

    /** {@code make}'s result, or null after logging why it failed. */
    private static <T> T orNull(String what, Supplier<T> make, BiConsumer<String, Throwable> log) {
        try {
            return make.get();
        } catch (IllegalStateException failure) {
            log.accept(what, failure);
            return null;
        }
    }

    private void refreshWorlds() {
        Map<String, PaperWorld> current = new HashMap<>();
        List<WorldAccess> list = plugin.getServer().getWorlds().stream().map(world -> (WorldAccess) current.computeIfAbsent(
                world.getName(), name -> reuse(world))).toList();
        known.clear();
        known.putAll(current);
        worlds = list;
        if (!catalogAttempted) {
            catalogAttempted = true;
            try {
                catalog = BlockCatalog.capture();
            } catch (RuntimeException failure) {
                catalogFailed.accept(failure.getCause() == null ? failure : failure.getCause());
            }
        }
    }

    /** The same object while the world keeps its name and height. */
    private PaperWorld reuse(World world) {
        PaperWorld old = known.get(world.getName());
        int minY = world.getMinHeight(), maxY = world.getMaxHeight() - 1;
        if (old != null && old.minY() == minY && old.maxY() == maxY) return old;
        return new PaperWorld(plugin, world.getName(), minY, maxY, edits, reading, budget, visuals, lights);
    }

    @Override public String pluginVersion() { return pluginVersion; }
    @Override public String minecraftVersion() { return minecraftVersion; }
    @Override public List<WorldAccess> worlds() { return worlds; }
    @Override public Catalog catalog() { return catalog; }

    @Override public void close() {
        if (refresh != null) refresh.cancel();
    }
}
