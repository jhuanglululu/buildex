package com.jhuanglululu.buildex.fake;

import com.google.gson.Gson;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonPrimitive;
import com.google.gson.reflect.TypeToken;
import com.jhuanglululu.buildex.comm.Annotations;
import com.jhuanglululu.buildex.comm.Communication;
import com.jhuanglululu.buildex.comm.LastChanges;
import com.jhuanglululu.buildex.comm.Regions;
import com.jhuanglululu.buildex.history.MemoryHistory;
import com.jhuanglululu.buildex.protocol.ProtocolError;
import com.jhuanglululu.buildex.protocol.ProtocolServer;
import com.jhuanglululu.buildex.transport.BridgeAuth;
import com.jhuanglululu.buildex.worktree.Worktrees;
import com.jhuanglululu.buildex.world.WorldAccess;
import java.net.InetAddress;
import java.net.InetSocketAddress;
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
        System.out.println(
            "Fake Buildex server on ws://127.0.0.1:"
                + server.port()
                + "/buildex, world \"world\" (y -64 to 319)"
        );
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
        if (
            at == null
            || at.size() != 3
            || at.contains(null)
            || state == null
            || !state.startsWith("minecraft:")
        ) {
            throw new ProtocolError(
                "invalid_params",
                "fake_set takes at [x, y, z] and a block state."
            );
        }
        ((FakeWorld) world).set(at.get(0), at.get(1), at.get(2), state);
        return Map.of("at", at, "state", state);
    }

    /**
     * {@code fake_player} with {@code name}, {@code eye} {@code [x, y, z]} and optional
     * {@code yaw} and {@code pitch}: puts a standing player into the world, replacing one of the
     * same name; with {@code remove: true} and only {@code name}, takes the player out. Only this
     * server has it.
     */
    private static Object player(FakePlayers players, JsonObject params) {
        String name = params.get("name") instanceof JsonPrimitive text && text.isString()
            ? text.getAsString()
            : null;
        if (name == null || name.isBlank())
            throw new ProtocolError("invalid_params", "fake_player takes a name.");
        if (
            params.get("remove") instanceof JsonPrimitive remove
            && remove.isBoolean()
            && remove.getAsBoolean()
        ) {
            if (!players.remove(name))
                throw new ProtocolError("player_not_found", "No fake player named " + name + ".");
            return Map.of();
        }
        double[] eye = new double[3];
        try {
            for (int i = 0; i < 3; i++)
                eye[i] = params.getAsJsonArray("eye").get(i).getAsDouble();
        } catch (RuntimeException invalid) {
            throw new ProtocolError("invalid_params", "fake_player takes eye [x, y, z].");
        }
        return Map.of(
            "player",
            players.put(
                name,
                eye[0],
                eye[1],
                eye[2],
                angle(params.get("yaw")),
                angle(params.get("pitch"))
            )
        );
    }

    private static float angle(JsonElement value) {
        return value instanceof JsonPrimitive number && number.isNumber()
            ? number.getAsFloat()
            : 0f;
    }

    /** A loopback server on {@code port} (0 for any free port), started. */
    public static ProtocolServer start(FakeBackend backend, int port) throws Exception {
        MemoryHistory history = new MemoryHistory(200);
        Worktrees worktrees = new Worktrees(null, history, (problem, cause) -> System.err.println(
            problem + ": " + cause
        ));
        Regions regions = new Regions(
            null,
            Instant::now,
            new LastChanges(history, worktrees)::of,
            (problem, cause) -> System.err.println(problem + ": " + cause)
        );
        ProtocolServer server = new ProtocolServer(
            backend,
            new InetSocketAddress(InetAddress.getLoopbackAddress(), port),
            null,
            history,
            worktrees,
            new Communication(regions, new Annotations(Instant::now), backend.players),
            Instant::now,
            new ProtocolServer.Log() {
                @Override
                public void refused(InetAddress peer, BridgeAuth.Verdict verdict) {
                    System.err.println("Refused " + peer + ": " + verdict);
                }
                @Override
                public void connectionError(Exception failure) {
                    System.err.println("Connection error: " + failure);
                }
                @Override
                public void unexpected(String what, Throwable failure) {
                    System.err.println(what + " failed:");
                    failure.printStackTrace();
                }
            },
            Map.of("fake_set", FakeServerMain::set, "fake_player", (world, params) -> player(
                backend.players,
                params
            ))
        );
        server.start();
        return server;
    }
}
