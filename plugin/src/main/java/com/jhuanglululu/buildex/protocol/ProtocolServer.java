package com.jhuanglululu.buildex.protocol;

import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonNull;
import com.google.gson.JsonObject;
import com.jhuanglululu.buildex.comm.Communication;
import com.jhuanglululu.buildex.history.Checkpoint;
import com.jhuanglululu.buildex.history.History;
import com.jhuanglululu.buildex.transport.BridgeAuth;
import com.jhuanglululu.buildex.transport.BridgeSocket;
import com.jhuanglululu.buildex.worktree.Worktrees;
import com.jhuanglululu.buildex.world.Backend;
import com.jhuanglululu.buildex.world.Catalog;
import com.jhuanglululu.buildex.world.SectionContent;
import com.jhuanglululu.buildex.world.SectionPos;
import com.jhuanglululu.buildex.world.WorldAccess;
import java.io.IOException;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.nio.ByteBuffer;
import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.RejectedExecutionException;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicLong;
import java.util.function.Supplier;
import org.java_websocket.WebSocket;
import org.java_websocket.exceptions.WebsocketNotConnectedException;

/**
 * The protocol over one WebSocket listener: JSON text requests {@code {"id", "op", "params"}},
 * JSON text replies {@code {"id", "ok", "result" | "error"}}, and binary frames only for section
 * and entity data, right after the reply that announces them.
 *
 * <p>{@code hello} is answered on the listener's thread, so the world it selects holds for every
 * later request of the connection. Commits join their world's queue as they arrive and run one at
 * a time in that order; reads run on a small pool.
 */
public final class ProtocolServer implements AutoCloseable {
    public static final int PROTOCOL = 2;
    /** Largest request; a commit with 2,000,000 cells and 2,000,000 reads is about 100 MiB. */
    static final int MAX_REQUEST_BYTES = 256 * 1024 * 1024;
    static final int MAX_SECTIONS = 4096;
    /** Commit frames held by queued commits together; past this a commit is refused as busy. */
    static final long MAX_QUEUED_COMMIT_BYTES = 512L * 1024 * 1024;

    /** Where the server reports what the console should show. */
    public interface Log {
        void refused(InetAddress peer, BridgeAuth.Verdict verdict);
        void connectionError(Exception failure);
        /** A request failed in a way the code did not expect; {@code what} names the step. */
        void unexpected(String what, Throwable failure);
    }

    /** An extra op that changes the world, run on the world's queue; {@code run} returns the result. */
    public interface WorldOp {
        Object run(WorldAccess world, JsonObject params);
    }

    private final Backend backend;
    private final History history;
    private final Worktrees worktrees;
    private final Communication communication;
    private final Map<String, WorldOp> worldOps;
    private final Supplier<Instant> clock;
    private final Log log;
    private final BridgeSocket socket;
    private final Map<WebSocket, Session> sessions = new ConcurrentHashMap<>();
    private final Map<String, ExecutorService> worldQueues = new ConcurrentHashMap<>();
    private final ExecutorService reads = Executors.newFixedThreadPool(
        4,
        Thread.ofPlatform().name("buildex-reads-", 0).daemon().factory()
    );
    private final AtomicLong queuedCommitBytes = new AtomicLong();
    private volatile boolean closed;

    /** One connection: the world {@code hello} selected, and the lock that keeps a reply and its frames together. */
    private static final class Session {
        final WebSocket connection;
        volatile String world;
        Session(WebSocket connection) {
            this.connection = connection;
        }
    }

    /** {@code remote} is null for a loopback listener: plain WebSocket, no token. */
    public ProtocolServer(
        Backend backend,
        InetSocketAddress address,
        BridgeSocket.Remote remote,
        History history,
        Worktrees worktrees,
        Communication communication,
        Supplier<Instant> clock,
        Log log
    ) {
        this(backend, address, remote, history, worktrees, communication, clock, log, Map.of());
    }

    /** As above, also serving {@code worldOps}, which the in-memory server uses to change its world. */
    public ProtocolServer(
        Backend backend,
        InetSocketAddress address,
        BridgeSocket.Remote remote,
        History history,
        Worktrees worktrees,
        Communication communication,
        Supplier<Instant> clock,
        Log log,
        Map<String, WorldOp> worldOps
    ) {
        this.worktrees = worktrees;
        this.communication = communication;
        this.worldOps = Map.copyOf(worldOps);
        this.backend = backend;
        this.history = history;
        this.clock = clock;
        this.log = log;
        socket = new BridgeSocket(
            address,
            MAX_REQUEST_BYTES,
            remote,
            BridgeSocket.ADMISSION_DEADLINE,
            this::onText,
            new BridgeSocket.Events() {
                @Override
                public void refused(InetAddress peer, BridgeAuth.Verdict verdict) {
                    log.refused(peer, verdict);
                }
                @Override
                public void connectionError(Exception failure) {
                    log.connectionError(failure);
                }
                @Override
                public void closed(WebSocket connection) {
                    sessions.remove(connection);
                }
            }
        );
    }

    public void start() throws IOException {
        socket.start();
        socket.awaitStart(Duration.ofSeconds(5));
    }

    /** The bound port, also when the address asked for port 0. */
    public int port() {
        return socket.getPort();
    }

    private void onText(WebSocket connection, List<ByteBuffer> message) {
        Session session = sessions.computeIfAbsent(connection, Session::new);
        Envelope envelope;
        try {
            envelope = Envelope.peek(message);
        } catch (ProtocolError failure) {
            reply(session, JsonNull.INSTANCE, null, failure, List.of());
            return;
        }
        JsonElement id = envelope.id();
        String op = envelope.op() == null ? "" : envelope.op();
        if (closed) {
            reply(session, id, null, stopping(), List.of());
            return;
        }
        switch (op) {
            case "hello" -> guarded(session, id, () -> reply(
                session,
                id,
                hello(session, Envelope.params(message)),
                null,
                List.of()
            ));
            case "catalog" -> onPool(session, id, () -> {
                world(session);
                reply(session, id, catalog(Envelope.params(message)), null, List.of());
            });
            case "get_sections" -> onPool(session, id, () -> sections(
                session,
                id,
                Envelope.params(message)
            ));
            case "capture" -> onPool(session, id, () -> {
                WorldAccess world = world(session);
                JsonObject params = Envelope.params(message);
                String branch = branch(world, params);
                Captures.Result result = Captures.capture(
                    Branches.view(worktrees, world, branch),
                    branch,
                    params,
                    clock.get(),
                    backend.minecraftVersion()
                );
                reply(session, id, result.reply(), null, result.frames());
            });
            case "commit" -> guarded(session, id, () -> commit(session, id, message));
            case "log" -> onPool(session, id, () -> {
                WorldAccess world = world(session);
                JsonObject params = Envelope.params(message);
                String branch = branch(world, params);
                reply(
                    session,
                    id,
                    HistoryOps.log(history.store(world.name(), branch), params),
                    null,
                    List.of()
                );
            });
            case "diff" -> onPool(session, id, () -> {
                WorldAccess world = world(session);
                JsonObject params = Envelope.params(message);
                String branch = branch(world, params);
                reply(
                    session,
                    id,
                    HistoryOps.diff(history.store(world.name(), branch), branch, params),
                    null,
                    List.of()
                );
            });
            case "undo" -> guarded(session, id, () -> onQueue(
                session,
                id,
                message,
                (world, params) -> {
                    String branch = branch(world, params);
                    return HistoryOps.undo(
                        Branches.view(worktrees, world, branch),
                        history.store(world.name(), branch),
                        branch,
                        params,
                        hooks(world, branch)
                    );
                }
            ));
            case "redo" -> guarded(session, id, () -> onQueue(
                session,
                id,
                message,
                (world, params) -> {
                    String branch = branch(world, params);
                    return HistoryOps.redo(
                        Branches.view(worktrees, world, branch),
                        history.store(world.name(), branch),
                        branch,
                        params,
                        hooks(world, branch)
                    );
                }
            ));
            case "worktree_create" -> guarded(session, id, () -> onQueue(
                session,
                id,
                message,
                (world, params) -> WorktreeOps.create(worktrees, history, world, params)
            ));
            case "worktree_list" -> guarded(session, id, () -> onQueue(
                session,
                id,
                message,
                (world, params) -> WorktreeOps.list(worktrees, history, world)
            ));
            case "worktree_remove" -> guarded(session, id, () -> onQueue(
                session,
                id,
                message,
                (world, params) -> WorktreeOps.remove(
                    worktrees,
                    communication.regions(),
                    world,
                    params
                )
            ));
            case "worktree_conflicts" -> guarded(session, id, () -> onQueue(
                session,
                id,
                message,
                (world, params) -> WorktreeOps.conflicts(worktrees, world, params)
            ));
            case "worktree_yield" -> guarded(session, id, () -> onQueue(
                session,
                id,
                message,
                (world, params) -> WorktreeOps.yieldTo(worktrees, history, world, params, clock)
            ));
            case "worktree_sync" -> guarded(session, id, () -> onQueue(
                session,
                id,
                message,
                (world, params) -> WorktreeOps.sync(worktrees, world, params)
            ));
            case "worktree_merge" -> guarded(session, id, () -> onQueue(
                session,
                id,
                message,
                (world, params) -> WorktreeOps.merge(worktrees, history, world, params, clock)
            ));
            case "players" -> onPool(session, id, () -> reply(
                session,
                id,
                CommunicationOps.players(
                    communication.players(),
                    world(session),
                    Envelope.params(message)
                ),
                null,
                List.of()
            ));
            case "region_put" -> guarded(session, id, () -> onQueue(
                session,
                id,
                message,
                (world, params) -> CommunicationOps.regionPut(
                    communication.regions(),
                    world,
                    params
                )
            ));
            case "region_tag" -> guarded(session, id, () -> onQueue(
                session,
                id,
                message,
                (world, params) -> CommunicationOps.regionTag(
                    communication.regions(),
                    world,
                    params
                )
            ));
            case "region_list" -> onPool(session, id, () -> reply(
                session,
                id,
                CommunicationOps.regionList(
                    communication.regions(),
                    world(session),
                    Envelope.params(message)
                ),
                null,
                List.of()
            ));
            case "region_remove" -> guarded(session, id, () -> onQueue(
                session,
                id,
                message,
                (world, params) -> CommunicationOps.regionRemove(
                    communication.regions(),
                    world,
                    params
                )
            ));
            case "region_show", "region_hide" -> guarded(session, id, () -> onQueue(
                session,
                id,
                message,
                (world, params) -> CommunicationOps.regionRule(
                    communication,
                    world,
                    op.equals("region_show"),
                    params
                )
            ));
            case "region_save_script" -> guarded(session, id, () -> onQueue(
                session,
                id,
                message,
                (world, params) -> CommunicationOps.regionSaveScript(
                    communication.regions(),
                    world,
                    branch(world, params),
                    params
                )
            ));
            case "annotation_put" -> guarded(session, id, () -> onQueue(
                session,
                id,
                message,
                (world, params) -> CommunicationOps.annotationPut(
                    communication.annotations(),
                    world,
                    params
                )
            ));
            case "annotation_list" -> onPool(session, id, () -> reply(
                session,
                id,
                CommunicationOps.annotationList(
                    communication.annotations(),
                    world(session),
                    Envelope.params(message)
                ),
                null,
                List.of()
            ));
            case "annotation_remove" -> guarded(session, id, () -> onQueue(
                session,
                id,
                message,
                (world, params) -> CommunicationOps.annotationRemove(
                    communication.annotations(),
                    world,
                    params
                )
            ));
            case "tell" -> onPool(session, id, () -> reply(
                session,
                id,
                CommunicationOps.tell(
                    communication.players(),
                    world(session),
                    Envelope.params(message)
                ),
                null,
                List.of()
            ));
            case "" -> reply(
                session,
                id,
                null,
                new ProtocolError("invalid_request", "A request needs an \"op\" string."),
                List.of()
            );
            default -> {
                WorldOp extra = worldOps.get(op);
                if (extra != null) {
                    guarded(session, id, () -> onQueue(session, id, message, extra));
                } else {
                    reply(
                        session,
                        id,
                        null,
                        new ProtocolError(
                            "unknown_op",
                            "Unknown op \""
                                + op
                                + "\"; the client is likely newer than this plugin ("
                                + backend.pluginVersion()
                                + "), so update the plugin."
                        ),
                        List.of()
                    );
                }
            }
        }
    }

    private Map<String, Object> hello(Session session, JsonObject params) {
        int protocol = Params.integer(params, "protocol");
        if (protocol != PROTOCOL) {
            throw new ProtocolError(
                "protocol_mismatch",
                "The client speaks protocol "
                    + protocol
                    + " and this plugin speaks protocol "
                    + PROTOCOL
                    + "; update the older side."
            );
        }
        String name = Params.string(params, "world");
        List<WorldAccess> worlds = backend.worlds();
        WorldAccess world = worlds.stream()
            .filter(each -> each.name().equals(name))
            .findFirst()
            .orElseThrow(() -> worldNotFound(name, worlds));
        session.world = world.name();
        Map<String, Object> result = new LinkedHashMap<>();
        result.put("plugin_version", backend.pluginVersion());
        result.put("minecraft_version", backend.minecraftVersion());
        Map<String, Object> selected = new LinkedHashMap<>();
        selected.put("name", world.name());
        selected.put("min_y", world.minY());
        selected.put("max_y", world.maxY());
        result.put("world", selected);
        result.put("worlds", worlds.stream().map(WorldAccess::name).toList());
        Map<String, Object> limits = new LinkedHashMap<>();
        limits.put("sections_per_request", MAX_SECTIONS);
        limits.put("cells_per_commit", CommitReader.MAX_CELLS);
        limits.put("reads_per_commit", CommitReader.MAX_READS);
        limits.put("request_bytes", MAX_REQUEST_BYTES);
        result.put("limits", limits);
        return result;
    }

    private Object catalog(JsonObject params) {
        Catalog catalog = backend.catalog();
        if (catalog == null) {
            throw new ProtocolError(
                "catalog_unavailable",
                "The server's block list could not be read; see the server log."
            );
        }
        String have = Params.optionalString(params, "have");
        if (catalog.hash().equals(have))
            return Map.of("hash", catalog.hash(), "unchanged", true);
        JsonObject result = new JsonObject();
        result.addProperty("hash", catalog.hash());
        catalog.content().entrySet().forEach(entry -> result.add(entry.getKey(), entry.getValue()));
        return result;
    }

    private void sections(Session session, JsonElement id, JsonObject params) {
        WorldAccess world = world(session);
        world = Branches.view(worktrees, world, branch(world, params));
        JsonArray at = Params.array(params, "at");
        if (at.size() > MAX_SECTIONS) {
            throw new ProtocolError(
                "limit_exceeded",
                "params.at has "
                    + at.size()
                    + " positions; ask for at most "
                    + MAX_SECTIONS
                    + " per request."
            );
        }
        int lowest = Math.floorDiv(world.minY(), 16), highest = Math.floorDiv(world.maxY(), 16);
        int farthest = Math.floorDiv(Commits.MAX_COORDINATE, 16);
        List<SectionPos> positions = new ArrayList<>(at.size());
        for (int i = 0; i < at.size(); i++) {
            int[] value = Params.triple(at.get(i));
            if (value == null)
                throw ProtocolError.invalidParams(
                    "params.at[" + i + "] must be [sx, sy, sz] in whole numbers."
                );
            SectionPos position = new SectionPos(value[0], value[1], value[2]);
            if (value[1] < lowest || value[1] > highest) {
                throw new ProtocolError(
                    "outside_world",
                    "Section "
                        + position
                        + " is outside the world height (sections "
                        + lowest
                        + " to "
                        + highest
                        + ")."
                );
            }
            if (Math.abs((long) value[0]) > farthest || Math.abs((long) value[2]) > farthest) {
                throw new ProtocolError(
                    "outside_world",
                    "Section " + position + " is outside the world border."
                );
            }
            positions.add(position);
        }
        List<SectionContent> contents = world.readSections(positions);
        List<byte[]> frames = new ArrayList<>(contents.size());
        for (SectionContent content : contents) {
            SectionBytes.Encoded encoded = SectionBytes.encode(content);
            frames.add(Captures.frame(encoded.hash(), encoded.bytes()));
        }
        reply(session, id, Map.of("sent", frames.size()), null, frames);
    }

    private void commit(Session session, JsonElement id, List<ByteBuffer> message) {
        WorldAccess world = world(session);
        long bytes = message.stream().mapToLong(ByteBuffer::remaining).sum();
        // One commit alone always fits: a request is at most half the budget.
        if (queuedCommitBytes.addAndGet(bytes) > MAX_QUEUED_COMMIT_BYTES) {
            queuedCommitBytes.addAndGet(-bytes);
            throw new ProtocolError(
                "busy",
                "Other commits are waiting with too much data; resend this one in a moment."
            );
        }
        Runnable work = () -> {
            try {
                guarded(session, id, () -> {
                    if (closed)
                        throw stopping();
                    CommitRequest request = CommitReader.read(message);
                    Checkpoint checkpoint =
                        WorktreeOps.commit(worktrees, history, world, request, clock);
                    // A commit that changed nothing answers {"checkpoint": null}.
                    Map<String, Object> result = new LinkedHashMap<>();
                    result.put("checkpoint", checkpoint);
                    reply(session, id, result, null, List.of());
                });
            } finally {
                queuedCommitBytes.addAndGet(-bytes);
            }
        };
        try {
            queue(world).execute(work);
        } catch (RejectedExecutionException stopping) {
            queuedCommitBytes.addAndGet(-bytes);
            throw stopping();
        }
    }

    /** Undo, redo, worktree, region and annotation changes wait their turn on the world's queue like a commit. */
    private void onQueue(Session session, JsonElement id, List<ByteBuffer> message, WorldOp work) {
        WorldAccess world = world(session);
        JsonObject params = Envelope.params(message);
        try {
            queue(world).execute(() -> guarded(session, id, () -> {
                if (closed)
                    throw stopping();
                reply(session, id, work.run(world, params), null, List.of());
            }));
        } catch (RejectedExecutionException stopping) {
            throw stopping();
        }
    }

    /** The queue that applies the world's changes one at a time, in arrival order. */
    private ExecutorService queue(WorldAccess world) {
        return worldQueues.computeIfAbsent(world.name(), name -> Executors.newSingleThreadExecutor(
            Thread.ofPlatform().name("buildex-commits-" + name).daemon().factory()
        ));
    }

    /** How undo and redo on {@code branch} keep worktrees' {@code merged_at} true. */
    private HistoryOps.Hooks hooks(WorldAccess world, String branch) {
        return Branches.MAIN.equals(branch)
            ? WorktreeOps.mainHooks(worktrees, world)
            : WorktreeOps.worktreeHooks(Branches.worktree(worktrees, world, branch));
    }

    /** {@code params.branch}, checked to be {@code main} or a worktree of {@code world}. */
    private String branch(WorldAccess world, JsonObject params) {
        String branch = Params.string(params, "branch");
        if (!Branches.MAIN.equals(branch))
            Branches.worktree(worktrees, world, branch);
        return branch;
    }

    /** The world {@code hello} selected, as the backend has it now. */
    private WorldAccess world(Session session) {
        String name = session.world;
        if (name == null)
            throw new ProtocolError(
                "hello_required",
                "This connection has not chosen a world yet; choose the protocol and world first."
            );
        List<WorldAccess> worlds = backend.worlds();
        return worlds.stream()
            .filter(each -> each.name().equals(name))
            .findFirst()
            .orElseThrow(() -> worldNotFound(name, worlds));
    }

    private static ProtocolError worldNotFound(String name, List<WorldAccess> worlds) {
        return new ProtocolError(
            "world_not_found",
            "World \""
                + name
                + "\" not found; this server has "
                + String.join(", ", worlds.stream().map(WorldAccess::name).toList())
                + "."
        );
    }

    private static ProtocolError stopping() {
        return new ProtocolError(
            "server_stopping",
            "The server is stopping; reconnect when it is back."
        );
    }

    private void onPool(Session session, JsonElement id, Runnable work) {
        try {
            reads.execute(() -> guarded(session, id, work));
        } catch (RejectedExecutionException stopping) {
            reply(session, id, null, stopping(), List.of());
        }
    }

    private void guarded(Session session, JsonElement id, Runnable work) {
        try {
            work.run();
        } catch (ProtocolError failure) {
            reply(session, id, null, failure, List.of());
        } catch (RuntimeException failure) {
            log.unexpected("Request " + id, failure);
            reply(
                session,
                id,
                null,
                new ProtocolError(
                    "internal_error",
                    "The plugin failed on this request; see the server log."
                ),
                List.of()
            );
        }
    }

    /** Sends the reply and then {@code frames}, with nothing else of this connection between them. */
    private static void reply(
        Session session,
        JsonElement id,
        Object result,
        ProtocolError error,
        List<byte[]> frames
    ) {
        JsonObject reply = new JsonObject();
        reply.add("id", id);
        reply.addProperty("ok", error == null);
        if (error == null) {
            reply.add("result", Json.GSON.toJsonTree(result));
        } else {
            JsonObject body = new JsonObject();
            body.addProperty("code", error.code());
            body.addProperty("message", error.getMessage());
            error.details().forEach((key, value) -> body.add(key, Json.GSON.toJsonTree(value)));
            reply.add("error", body);
        }
        String text = Json.GSON.toJson(reply);
        synchronized (session) {
            if (!session.connection.isOpen())
                return;
            try {
                session.connection.send(text);
                for (byte[] frame : frames)
                    session.connection.send(frame);
            } catch (WebsocketNotConnectedException closedMeanwhile) {
                // The client left; nothing waits for this reply.
            }
        }
    }

    @Override
    public void close() {
        closed = true;
        try {
            socket.stop(1000);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        }
        reads.shutdownNow();
        // A running commit sees the interrupt, undoes its edit and stops; queued ones never start.
        worldQueues.values().forEach(ExecutorService::shutdownNow);
        for (ExecutorService queue : worldQueues.values()) {
            try {
                if (!queue.awaitTermination(10, TimeUnit.SECONDS))
                    log.unexpected(
                        "Stopping",
                        new IllegalStateException("A commit did not stop within 10 s")
                    );
            } catch (InterruptedException e) {
                Thread.currentThread().interrupt();
                return;
            }
        }
    }
}
