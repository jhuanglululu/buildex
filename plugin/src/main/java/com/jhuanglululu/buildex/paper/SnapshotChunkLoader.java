package com.jhuanglululu.buildex.paper;

import com.jhuanglululu.buildex.protocol.ProtocolError;
import java.util.ArrayDeque;
import java.util.Deque;
import java.util.Iterator;
import java.util.List;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.CompletionException;
import java.util.function.BooleanSupplier;
import org.bukkit.Chunk;
import org.bukkit.World;
import org.bukkit.plugin.Plugin;

/** Server-thread-only rolling window of chunks awaiting snapshot copies, in the order given. */
final class SnapshotChunkLoader implements AutoCloseable {
    private static final int WINDOW = 8;

    /** A chunk column, in chunk coordinates. */
    record ChunkPos(int x, int z) {}

    // Shared across reads: cancelled Paper requests may still be generating terrain.
    static final class Budget { private int pending; }

    private static final class Entry {
        final int x, z;
        CompletableFuture<Chunk> future;
        boolean ticket;
        Entry(int x, int z) { this.x = x; this.z = z; }
    }

    private final World world;
    private final Plugin plugin;
    private final BooleanSupplier stopped;
    private final Budget budget;
    private final Iterator<ChunkPos> next;
    private final Deque<Entry> queue = new ArrayDeque<>();
    private boolean closed;

    SnapshotChunkLoader(World world, Plugin plugin, List<ChunkPos> chunks, BooleanSupplier stopped, Budget budget) {
        this.world = world;
        this.plugin = plugin;
        this.stopped = stopped;
        this.budget = budget;
        next = chunks.iterator();
    }

    private static ProtocolError failed(Entry entry) {
        return new ProtocolError("chunk_load_failed", "Chunk [" + entry.x + ", " + entry.z
                + "] could not be loaded; see the server log and retry.");
    }

    /** The next chunk once it is loaded, or null while it is still loading. */
    Chunk peek() {
        if (closed || stopped.getAsBoolean()) return null;
        while (queue.size() < WINDOW && budget.pending < WINDOW && next.hasNext()) {
            ChunkPos position = next.next();
            Entry entry = new Entry(position.x(), position.z());
            queue.addLast(entry);
            budget.pending++;
            CompletableFuture<Chunk> loading;
            try {
                loading = world.getChunkAtAsync(entry.x, entry.z, true, false);
            } catch (RuntimeException exception) {
                budget.pending--;
                throw failed(entry);
            }
            // Paper completes chunk futures on the server thread. Pin immediately, before
            // returning control to Paper; the next tick can safely copy this chunk.
            entry.future = loading.handle((chunk, failure) -> {
                budget.pending--;
                if (closed || stopped.getAsBoolean()) return null;
                if (failure != null || chunk == null) throw failed(entry);
                entry.ticket = world.addPluginChunkTicket(entry.x, entry.z, plugin);
                return chunk;
            });
        }
        Entry entry = queue.peekFirst();
        if (entry == null || !entry.future.isDone()) return null;
        try {
            return entry.future.join(); // Never waits for disk IO or generation on the server thread.
        } catch (CompletionException exception) {
            throw failed(entry);
        }
    }

    void copied() {
        release(queue.removeFirst());
    }

    private void release(Entry entry) {
        if (entry.ticket) {
            world.removePluginChunkTicket(entry.x, entry.z, plugin);
            entry.ticket = false;
        }
    }

    @Override public void close() {
        closed = true;
        queue.forEach(this::release);
        queue.clear();
        // Do not cancel Paper's futures: their completion releases the shared load budget.
        // Late completions see closed/stopped and never acquire new tickets.
    }
}
