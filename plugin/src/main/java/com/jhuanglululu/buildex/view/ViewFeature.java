package com.jhuanglululu.buildex.view;

import com.jhuanglululu.buildex.paper.ClientBlocks;
import com.jhuanglululu.buildex.worktree.Worktrees;
import io.papermc.paper.plugin.lifecycle.event.types.LifecycleEvents;
import java.util.function.BiConsumer;
import org.bukkit.plugin.java.JavaPlugin;

/**
 * Viewing a worktree in game: the {@code /worktree} command, the views, the read-only rules
 * and, when PacketEvents is installed, the packet rewriting that keeps the views.
 */
public final class ViewFeature implements AutoCloseable {
    private final Worktrees worktrees;
    private final Views views;
    private final Runnable stopPackets;

    private ViewFeature(Worktrees worktrees, Views views, Runnable stopPackets) {
        this.worktrees = worktrees;
        this.views = views;
        this.stopPackets = stopPackets;
    }

    /**
     * Registers the command and listeners; on the server thread in {@code onEnable}. Without
     * PacketEvents, or when this Paper build lacks what viewing sends, the command refuses to
     * view, and flight kept by an earlier view is still given back at join.
     */
    public static ViewFeature enable(JavaPlugin plugin, Worktrees worktrees, boolean fawe, boolean packetEvents,
            BiConsumer<String, Throwable> unexpected) {
        ClientBlocks blocks;
        try {
            blocks = new ClientBlocks(fawe);
        } catch (IllegalStateException missing) {
            unexpected.accept("Preparing worktree viewing", missing);
            blocks = null;
        }
        Views views = new Views(plugin, worktrees, blocks, packetEvents, unexpected);
        plugin.getServer().getPluginManager().registerEvents(views, plugin);
        plugin.getServer().getPluginManager().registerEvents(new ReadOnly(views), plugin);
        plugin.getLifecycleManager().registerEventHandler(LifecycleEvents.COMMANDS, event ->
                event.registrar().register(WorktreeCommand.build(views), "View a worktree in place of the world"));
        Runnable stop = () -> { };
        if (packetEvents && blocks != null) {
            stop = ViewPackets.start(views);
            worktrees.listen(views);
        }
        return new ViewFeature(worktrees, views, stop);
    }

    /** Ends every view and stops rewriting; on the server thread in {@code onDisable}. */
    @Override public void close() {
        worktrees.listen(null);
        views.close();
        stopPackets.run();
    }
}
