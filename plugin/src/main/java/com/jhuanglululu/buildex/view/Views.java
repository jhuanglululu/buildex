package com.jhuanglululu.buildex.view;

import com.jhuanglululu.buildex.message.ViewMessages;
import com.jhuanglululu.buildex.paper.ClientBlocks;
import com.jhuanglululu.buildex.worktree.Overlay;
import com.jhuanglululu.buildex.worktree.Worktree;
import com.jhuanglululu.buildex.worktree.Worktrees;
import io.papermc.paper.event.packet.PlayerChunkLoadEvent;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.UUID;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ConcurrentLinkedQueue;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.function.BiConsumer;
import org.bukkit.Chunk;
import org.bukkit.World;
import org.bukkit.block.TileState;
import org.bukkit.entity.Player;
import org.bukkit.event.EventHandler;
import org.bukkit.event.EventPriority;
import org.bukkit.event.Listener;
import org.bukkit.event.player.PlayerChangedWorldEvent;
import org.bukkit.event.player.PlayerGameModeChangeEvent;
import org.bukkit.event.player.PlayerJoinEvent;
import org.bukkit.event.player.PlayerQuitEvent;
import org.bukkit.plugin.java.JavaPlugin;

/**
 * Who views which worktree, and what their clients are shown. A view is held in memory only;
 * the world is never changed for it. The worktree's cells are sent when the view starts, again
 * for every chunk the client loads, and as the overlay changes; the cells it shows are sent back
 * as the world holds them when it ends. Packet threads read {@link #viewing} and the cells it
 * holds; everything else runs on the server thread.
 */
public final class Views implements Listener, Worktrees.Listener {
    /** Who may view, and run {@code /worktree} at all; op by default. */
    public static final String PERMISSION = "buildex.worktree.view";
    /** At most one read-only line per player in this many milliseconds. */
    private static final long READ_ONLY_LINE_MS = 5000;

    /** One player's view. The cells are its worktree's, shared by all its viewers. */
    static final class View {
        final UUID player;
        final UUID world;
        /** The world's lowest and highest section y. */
        final int minSy, maxSy;
        final Shown shown;
        /** Block entity packets of our own at shown cells, by cell, which the packet filter lets through. */
        private final Map<Long, Integer> passes = new ConcurrentHashMap<>();
        long toldReadOnlyAt;
        /** The server tick each chunk with shown cells was last loaded at; server thread only. */
        final Map<Long, Integer> loadedAt = new HashMap<>();

        View(UUID player, World world, Shown shown) {
            this.player = player;
            this.world = world.getUID();
            this.minSy = world.getMinHeight() >> 4;
            this.maxSy = (world.getMaxHeight() - 1) >> 4;
            this.shown = shown;
        }

        /** The cells the client is shown now; never null once the view exists. */
        ShownCells cells() { return shown.cells; }

        void expectEntity(int x, int y, int z) { passes.merge(cellKey(x, y, z), 1, Integer::sum); }

        /** Whether a block entity packet at a cell is one of ours, which it then uses up. */
        boolean ownEntity(int x, int y, int z) {
            long key = cellKey(x, y, z);
            while (true) {
                Integer left = passes.get(key);
                if (left == null) return false;
                if (left == 1 ? passes.remove(key, 1) : passes.replace(key, left, left - 1)) return true;
            }
        }
    }

    /** One worktree's shown cells; null while they are being read for the first viewer. */
    static final class Shown {
        final Worktree worktree;
        volatile ShownCells cells;
        /** Changes that arrived while the cells were being read; applied when they are ready. */
        final List<List<Overlay.Edit>> early = new ArrayList<>();
        /** Players waiting for the cells, in the order they asked. */
        final Set<UUID> waiting = new LinkedHashSet<>();

        Shown(Worktree worktree) { this.worktree = worktree; }
    }

    /** A change from a protocol thread, applied on the server thread in order. */
    private record Pending(Worktree worktree, List<Overlay.Edit> edits) {}

    private final JavaPlugin plugin;
    private final Worktrees worktrees;
    /** Null when viewing cannot run. */
    private final ClientBlocks blocks;
    private final boolean packets;
    private final ViewStart start;
    private final BiConsumer<String, Throwable> unexpected;
    private final Map<UUID, View> views = new ConcurrentHashMap<>();
    private final Map<Worktree, Shown> shown = new HashMap<>();
    private final ConcurrentLinkedQueue<Pending> pending = new ConcurrentLinkedQueue<>();
    private final AtomicBoolean drainScheduled = new AtomicBoolean();
    /** Worktrees removed so far; Worktree keeps identity equality. Told at once, before the queue reaches them. */
    private final Set<Worktree> gone = ConcurrentHashMap.newKeySet();
    private volatile boolean closed;

    /**
     * {@code blocks} is null when this Paper build cannot send them, and {@code packets} says
     * whether PacketEvents keeps the views; without both, viewing is refused, but a start kept
     * by an earlier view is still put back at join.
     */
    public Views(JavaPlugin plugin, Worktrees worktrees, ClientBlocks blocks, boolean packets, BiConsumer<String, Throwable> unexpected) {
        this.plugin = plugin;
        this.worktrees = worktrees;
        this.blocks = blocks;
        this.packets = packets;
        this.start = new ViewStart(plugin);
        this.unexpected = unexpected;
    }

    static long cellKey(int x, int y, int z) {
        return ((long) x & 0x3FFFFFF) << 38 | ((long) z & 0x3FFFFFF) << 12 | (y & 0xFFF);
    }

    /** The player's view, or null; any thread. */
    View viewing(UUID player) { return views.get(player); }

    boolean isViewing(Player player) { return views.containsKey(player.getUniqueId()); }

    /** Worktree names of {@code world}, for completion; any thread. */
    public List<String> names(String world) {
        return worktrees.list(world).stream().map(Worktree::name).toList();
    }

    // ---- Commands

    /** {@code /worktree view <name>}: starts or switches the player's view, or leaves it for {@code main}. */
    public void view(Player player, String name) {
        if (!player.hasPermission(PERMISSION)) {
            player.sendMessage(ViewMessages.noPermission());
            return;
        }
        if (!packets) {
            player.sendMessage(ViewMessages.needsPacketEvents());
            return;
        }
        if (blocks == null) {
            player.sendMessage(ViewMessages.unavailable());
            return;
        }
        if (Worktrees.MAIN.equals(name)) {
            leave(player);
            return;
        }
        World world = player.getWorld();
        UUID id = player.getUniqueId();
        // The first look at a world reads its worktrees from disk, so it stays off the server thread.
        async(() -> {
            Worktree worktree = worktrees.get(world.getName(), name);
            List<String> names = worktree == null ? names(world.getName()) : List.of();
            sync(() -> {
                Player online = plugin.getServer().getPlayer(id);
                if (online == null || !online.getWorld().equals(world)) return;
                stopWaiting(id);
                if (worktree == null || gone.contains(worktree)) {
                    online.sendMessage(ViewMessages.notFound(name, world.getName(), names));
                    return;
                }
                View current = views.get(id);
                if (current != null && current.shown.worktree == worktree) {
                    online.sendMessage(ViewMessages.alreadyViewing(name, current.cells().size()));
                    return;
                }
                Shown cells = shown.get(worktree);
                if (cells != null && cells.cells != null) {
                    begin(online, cells);
                    return;
                }
                if (cells == null) {
                    cells = new Shown(worktree);
                    shown.put(worktree, cells);
                    read(cells);
                }
                cells.waiting.add(id);
            });
        });
    }

    /** The player no longer waits for any worktree's cells: a later request replaces an earlier one. */
    private void stopWaiting(UUID id) {
        for (Shown each : List.copyOf(shown.values())) {
            if (each.waiting.remove(id)) forgetIfUnused(each);
        }
    }

    /** Reads the worktree's cells off the server thread, then starts the views waiting for them. */
    private void read(Shown target) {
        async(() -> {
            ShownCells cells = ShownCells.of(target.worktree.overlay().entries(), blocks::stateId);
            sync(() -> {
                if (shown.get(target.worktree) != target || gone.contains(target.worktree)) return; // Removed meanwhile.
                ShownCells ready = cells;
                for (List<Overlay.Edit> edits : target.early) ready = ready.with(edits, blocks::stateId);
                target.early.clear();
                target.cells = ready;
                for (UUID id : List.copyOf(target.waiting)) {
                    Player player = plugin.getServer().getPlayer(id);
                    if (player != null && player.getWorld().getName().equals(target.worktree.world())) begin(player, target);
                }
                target.waiting.clear();
                forgetIfUnused(target);
            });
        });
    }

    /** Starts or switches the player's view to {@code target}, whose cells are ready. */
    private void begin(Player player, Shown target) {
        if (!player.hasPermission(PERMISSION)) {
            player.sendMessage(ViewMessages.noPermission());
            return;
        }
        View old = views.get(player.getUniqueId());
        start.keep(player);
        View view = new View(player.getUniqueId(), player.getWorld(), target);
        // The filter sees the new cells before anything is sent for them.
        views.put(player.getUniqueId(), view);
        if (old == null) {
            for (ShownCells.Section section : target.cells.sections()) show(player, view, section);
        } else {
            apply(player, view, ShownCells.diff(old.cells(), target.cells));
            forgetIfUnused(old.shown);
        }
        player.sendMessage(ViewMessages.viewing(target.worktree.name(), target.cells.size()));
    }

    /** {@code /worktree leave}. */
    public void leave(Player player) {
        stopWaiting(player.getUniqueId());
        View view = views.get(player.getUniqueId());
        if (view == null) {
            player.sendMessage(ViewMessages.notViewing());
            return;
        }
        end(player, view, true, true);
        player.sendMessage(ViewMessages.left(view.shown.worktree.name()));
    }

    /**
     * Ends a view: the player's client is shown the world again at the view's cells when
     * {@code revert}, and the player is put back where the view started, with the flight they
     * had then. The kept start is forgotten when {@code forget}.
     */
    private void end(Player player, View view, boolean revert, boolean forget) {
        views.remove(player.getUniqueId(), view);
        if (revert) {
            World world = player.getWorld();
            for (ShownCells.Section section : view.cells().sections()) {
                if (!sent(player, world, section.sx(), section.sz())) continue;
                short[] cells = new short[section.size()];
                for (int i = 0; i < cells.length; i++) cells[i] = (short) section.cell(i);
                revert(player, world, section.sx(), section.sy(), section.sz(), cells, cells.length);
            }
        }
        forgetIfUnused(view.shown);
        try {
            start.restore(player, forget);
        } catch (RuntimeException failure) {
            unexpected.accept("Putting a player back where their worktree view started", failure);
        }
    }

    /** Ends every view, as the plugin stops. */
    public void close() {
        closed = true;
        for (View view : List.copyOf(views.values())) {
            Player player = plugin.getServer().getPlayer(view.player);
            if (player == null) continue;
            end(player, view, true, true);
            player.sendMessage(ViewMessages.stopped(view.shown.worktree.name()));
        }
        views.clear();
        shown.clear();
    }

    /** Throttled: whether to tell the player that viewing is read-only now. */
    void toldReadOnly(Player player) {
        View view = views.get(player.getUniqueId());
        if (view == null) return;
        long now = System.currentTimeMillis();
        if (now - view.toldReadOnlyAt < READ_ONLY_LINE_MS) return;
        view.toldReadOnlyAt = now;
        player.sendMessage(ViewMessages.readOnly());
    }

    /**
     * Sends the shown block, or the world's block, at a cell and its six neighbours next tick,
     * after the server's own answer to an interaction it cancelled: the client may have drawn a
     * change there that the server does not send back, such as the other half of a door.
     */
    void refreshNextTick(Player player, int x, int y, int z) {
        UUID id = player.getUniqueId();
        sync(() -> {
            Player online = plugin.getServer().getPlayer(id);
            View view = views.get(id);
            if (online == null || view == null) return;
            World world = online.getWorld();
            int[][] around = {{0, 0, 0}, {1, 0, 0}, {-1, 0, 0}, {0, 1, 0}, {0, -1, 0}, {0, 0, 1}, {0, 0, -1}};
            ShownCells cells = view.cells();
            for (int[] d : around) {
                int cx = x + d[0], cy = y + d[1], cz = z + d[2];
                if (cy < world.getMinHeight() || cy >= world.getMaxHeight() || !sent(online, world, cx >> 4, cz >> 4)) continue;
                int shownId = cells.id(cx, cy, cz);
                short[] one = {(short) ShownCells.index(cx, cy, cz)};
                if (shownId < 0) {
                    revert(online, world, cx >> 4, cy >> 4, cz >> 4, one, 1);
                } else {
                    ShownCells.Section section = cells.section(cx >> 4, cy >> 4, cz >> 4);
                    blocks.sendSection(online, cx >> 4, cy >> 4, cz >> 4, one, new int[] {shownId}, 1);
                    for (int i = 0; i < section.size(); i++) {
                        if (section.cell(i) == one[0]) entity(online, view, world, section, i);
                    }
                }
            }
        });
    }

    // ---- Sending

    private static boolean sent(Player player, World world, int cx, int cz) {
        return world.isChunkLoaded(cx, cz) && player.isChunkSent(Chunk.getChunkKey(cx, cz));
    }

    /** Sends every cell of {@code section}, with block entities, when the player has its chunk. */
    private void show(Player player, View view, ShownCells.Section section) {
        World world = player.getWorld();
        if (section.size() == 0 || !sent(player, world, section.sx(), section.sz())) return;
        sendCells(player, view, world, section);
    }

    private void sendCells(Player player, View view, World world, ShownCells.Section section) {
        short[] cells = new short[section.size()];
        int[] ids = new int[section.size()];
        for (int i = 0; i < cells.length; i++) {
            cells[i] = (short) section.cell(i);
            ids[i] = section.stateId(i);
        }
        try {
            blocks.sendSection(player, section.sx(), section.sy(), section.sz(), cells, ids, cells.length);
            for (int i = 0; i < section.size(); i++) entity(player, view, world, section, i);
        } catch (RuntimeException failure) {
            unexpected.accept("Showing worktree blocks to " + player.getName(), failure);
        }
    }

    /** Sends the block entity of the section's {@code i}th cell, when its block has one. */
    private void entity(Player player, View view, World world, ShownCells.Section section, int i) {
        if (!blocks.hasBlockEntity(section.block(i).state())) return;
        TileState tile;
        try {
            tile = blocks.overlayEntity(section.block(i));
        } catch (RuntimeException failure) {
            unexpected.accept("Making the block entity of " + section.block(i).state(), failure);
            return;
        }
        if (tile == null) return;
        int x = section.x(i), y = section.y(i), z = section.z(i);
        view.expectEntity(x, y, z);
        ClientBlocks.sendEntity(player, world, x, y, z, tile);
    }

    /** Sends the world's blocks, and their block entities, at {@code count} cells of one section. */
    private void revert(Player player, World world, int sx, int sy, int sz, short[] cells, int count) {
        if (count == 0) return;
        try {
            int[] ids = new int[count];
            for (int i = 0; i < count; i++) {
                int cell = cells[i];
                ids[i] = blocks.realStateId(world, sx * 16 + (cell & 15), sy * 16 + (cell >> 8), sz * 16 + ((cell >> 4) & 15));
            }
            blocks.sendSection(player, sx, sy, sz, cells, ids, count);
            for (int i = 0; i < count; i++) {
                int cell = cells[i];
                int x = sx * 16 + (cell & 15), y = sy * 16 + (cell >> 8), z = sz * 16 + ((cell >> 4) & 15);
                if (!blocks.realHasBlockEntity(world, x, y, z)) continue;
                TileState tile = ClientBlocks.realEntity(world, x, y, z);
                if (tile != null) ClientBlocks.sendEntity(player, world, x, y, z, tile);
            }
        } catch (RuntimeException failure) {
            unexpected.accept("Showing the world's blocks to " + player.getName(), failure);
        }
    }

    /** Sends a client what {@code changes} say: new and changed cells shown, others back to the world's. */
    private void apply(Player player, View view, List<ShownCells.Change> changes) {
        World world = player.getWorld();
        for (ShownCells.Change change : changes) {
            if (!sent(player, world, change.sx(), change.sz())) continue;
            if (change.show().size() > 0) sendCells(player, view, world, change.show());
            short[] cells = new short[change.revertedCount()];
            for (int i = 0; i < cells.length; i++) cells[i] = (short) change.reverted(i);
            revert(player, world, change.sx(), change.sy(), change.sz(), cells, cells.length);
        }
    }

    // ---- Overlay changes, from protocol threads

    @Override public void changed(Worktree worktree, List<Overlay.Edit> edits) {
        pending.add(new Pending(worktree, edits));
        scheduleDrain();
    }

    @Override public void removed(Worktree worktree) {
        gone.add(worktree);
        pending.add(new Pending(worktree, null));
        scheduleDrain();
    }

    private void scheduleDrain() {
        if (closed || !drainScheduled.compareAndSet(false, true)) return;
        if (!sync(this::drain)) drainScheduled.set(false);
    }

    private void drain() {
        drainScheduled.set(false);
        Pending next;
        while ((next = pending.poll()) != null) {
            Shown target = shown.get(next.worktree());
            if (target == null) continue;
            if (next.edits() == null) {
                removed(target);
            } else if (target.cells == null) {
                target.early.add(next.edits());
            } else {
                ShownCells before = target.cells;
                target.cells = before.with(next.edits(), blocks::stateId);
                List<ShownCells.Change> changes = ShownCells.diff(before, target.cells);
                if (changes.isEmpty()) continue;
                for (View view : List.copyOf(views.values())) {
                    if (view.shown != target) continue;
                    Player player = plugin.getServer().getPlayer(view.player);
                    if (player != null) apply(player, view, changes);
                }
            }
        }
    }

    /** The worktree is gone: its viewers are back on {@code main}. */
    private void removed(Shown target) {
        shown.remove(target.worktree);
        for (UUID id : target.waiting) {
            Player player = plugin.getServer().getPlayer(id);
            if (player != null) player.sendMessage(ViewMessages.removed(target.worktree.name()));
        }
        target.waiting.clear();
        for (View view : List.copyOf(views.values())) {
            if (view.shown != target) continue;
            Player player = plugin.getServer().getPlayer(view.player);
            if (player == null) continue;
            end(player, view, true, true);
            player.sendMessage(ViewMessages.removed(target.worktree.name()));
        }
    }

    private void forgetIfUnused(Shown target) {
        if (!target.waiting.isEmpty()) return;
        for (View view : views.values()) if (view.shown == target) return;
        if (shown.get(target.worktree) == target) shown.remove(target.worktree);
    }

    // ---- Player events

    /** The chunk packet is queued before this event, so the cells sent here arrive after it. */
    @EventHandler(priority = EventPriority.MONITOR)
    public void onChunkLoad(PlayerChunkLoadEvent event) {
        View view = views.get(event.getPlayer().getUniqueId());
        if (view == null || !event.getWorld().getUID().equals(view.world)) return;
        World world = event.getWorld();
        List<ShownCells.Section> sections = view.cells().chunk(event.getChunk().getX(), event.getChunk().getZ(), view.minSy, view.maxSy);
        if (sections.isEmpty()) return;
        view.loadedAt.put(event.getChunk().getChunkKey(), plugin.getServer().getCurrentTick());
        for (ShownCells.Section section : sections) sendCells(event.getPlayer(), view, world, section);
    }

    /**
     * A chunk with shown cells was sent to the player outside the usual loading, which reveals
     * the world's blocks there: its cells are sent again next tick. From a packet thread.
     */
    void chunkResent(UUID id, int cx, int cz) {
        int seenAt = plugin.getServer().getCurrentTick();
        sync(() -> {
            Player player = plugin.getServer().getPlayer(id);
            View view = views.get(id);
            if (player == null || view == null) return;
            // The usual loading already sent the cells right after this chunk.
            Integer loaded = view.loadedAt.get(Chunk.getChunkKey(cx, cz));
            if (loaded != null && loaded >= seenAt - 1) return;
            World world = player.getWorld();
            if (!world.getUID().equals(view.world) || !sent(player, world, cx, cz)) return;
            for (ShownCells.Section section : view.cells().chunk(cx, cz, view.minSy, view.maxSy)) sendCells(player, view, world, section);
        });
    }

    @EventHandler(priority = EventPriority.MONITOR)
    public void onWorldChange(PlayerChangedWorldEvent event) {
        View view = views.get(event.getPlayer().getUniqueId());
        if (view == null) return;
        // The client has dropped the old world, so nothing is sent back; the player goes back to the start.
        end(event.getPlayer(), view, false, true);
        event.getPlayer().sendMessage(ViewMessages.worldChanged(view.shown.worktree.name()));
    }

    @EventHandler(priority = EventPriority.MONITOR, ignoreCancelled = true)
    public void onGameModeChange(PlayerGameModeChangeEvent event) {
        if (!isViewing(event.getPlayer())) return;
        UUID id = event.getPlayer().getUniqueId();
        // The new game mode sets flight after this event.
        sync(() -> {
            Player player = plugin.getServer().getPlayer(id);
            if (player != null && views.containsKey(id)) ViewStart.keepFlying(player);
        });
    }

    @EventHandler(priority = EventPriority.MONITOR)
    public void onQuit(PlayerQuitEvent event) {
        stopWaiting(event.getPlayer().getUniqueId());
        View view = views.get(event.getPlayer().getUniqueId());
        // Put back now, so the saved position is the start; the start stays kept, so the next
        // join puts it back again should this teleport not hold for a leaving player.
        if (view != null) end(event.getPlayer(), view, false, false);
    }

    /** Puts back the start of a view that a quit, a crash or a stop without this plugin ended. */
    @EventHandler(priority = EventPriority.MONITOR)
    public void onJoin(PlayerJoinEvent event) {
        if (!start.kept(event.getPlayer())) return;
        try {
            start.restore(event.getPlayer(), true);
        } catch (RuntimeException failure) {
            unexpected.accept("Putting a player back where their worktree view started", failure);
            return;
        }
        event.getPlayer().sendMessage(ViewMessages.endedBeforeJoin());
    }

    // ---- Threads

    private void async(Runnable work) {
        plugin.getServer().getScheduler().runTaskAsynchronously(plugin, () -> {
            try {
                work.run();
            } catch (RuntimeException failure) {
                unexpected.accept("Preparing a worktree view", failure);
            }
        });
    }

    /** Runs {@code work} on the server thread next tick; false when the plugin no longer runs tasks. */
    private boolean sync(Runnable work) {
        if (closed) return false;
        try {
            plugin.getServer().getScheduler().runTask(plugin, () -> {
                if (closed) return;
                try {
                    work.run();
                } catch (RuntimeException failure) {
                    unexpected.accept("Updating worktree views", failure);
                }
            });
            return true;
        } catch (IllegalStateException disabled) {
            return false;
        }
    }
}
