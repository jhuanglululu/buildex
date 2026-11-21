package com.jhuanglululu.buildex.fake;

import com.jhuanglululu.buildex.history.MemoryHistory;
import com.google.gson.Gson;
import com.google.gson.JsonObject;
import com.google.gson.reflect.TypeToken;
import com.jhuanglululu.buildex.protocol.ProtocolError;
import com.jhuanglululu.buildex.protocol.ProtocolServer;
import com.jhuanglululu.buildex.transport.BridgeAuth;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import com.jhuanglululu.buildex.world.WorldAccess;
import com.jhuanglululu.buildex.worktree.Worktrees;
import java.time.Instant;
import java.util.List;
import java.util.Map;

/**
 * Serves the protocol on loopback over a {@link FakeBackend} until the process is killed.
 * Argument: the port (default 25571).
 */
public final class FakeServerMain {
    private FakeServerMain() {}

    public static void main(String[] args) throws Exception {
        int port = args.length > 0 ? Integer.parseInt(args[0]) : 25571;
        ProtocolServer server = start(new FakeBackend(), port);
        System.out.println("Fake Buildex server on ws://127.0.0.1:" + server.port() + "/buildex, world \"world\" (y -64 to 319)");
        Runtime.getRuntime().addShutdownHook(new Thread(server::close));
        Thread.currentThread().join();
    }

    /**
     * {@code fake_set} with {@code at} {@code [x, y, z]} and {@code state}: changes one block of
     * the in-memory world without a checkpoint, as a player or the game would, after the requests
     * before it. Only this server has it.
     */
    private static Object set(WorldAccess world, JsonObject params) {
        List<Integer> at;
        String state;
        try {
            at = new Gson().fromJson(params.get("at"), new TypeToken<List<Integer>>() {}.getType());
            state = params.get("state").getAsString();
        } catch (RuntimeException invalid) {
            at = null;
            state = null;
        }
        if (at == null || at.size() != 3 || at.contains(null) || state == null || !state.startsWith("minecraft:")) {
            throw new ProtocolError("invalid_params", "fake_set takes at [x, y, z] and a block state.");
        }
        ((FakeWorld) world).set(at.get(0), at.get(1), at.get(2), state);
        return Map.of("at", at, "state", state);
    }

    /** A loopback server on {@code port} (0 for any free port), started. */
    public static ProtocolServer start(FakeBackend backend, int port) throws Exception {
        MemoryHistory history = new MemoryHistory(200);
        ProtocolServer server = new ProtocolServer(backend, new InetSocketAddress(InetAddress.getLoopbackAddress(), port), null,
                history, new Worktrees(null, history, (problem, cause) -> System.err.println(problem + ": " + cause)), Instant::now, new ProtocolServer.Log() {
                    @Override public void refused(InetAddress peer, BridgeAuth.Verdict verdict) { System.err.println("Refused " + peer + ": " + verdict); }
                    @Override public void connectionError(Exception failure) { System.err.println("Connection error: " + failure); }
                    @Override public void unexpected(String what, Throwable failure) {
                        System.err.println(what + " failed:");
                        failure.printStackTrace();
                    }
                }, Map.of("fake_set", FakeServerMain::set));
        server.start();
        return server;
    }
}
