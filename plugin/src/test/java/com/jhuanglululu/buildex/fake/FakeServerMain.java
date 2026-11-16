package com.jhuanglululu.buildex.fake;

import com.jhuanglululu.buildex.history.MemoryCheckpointStore;
import com.jhuanglululu.buildex.protocol.ProtocolServer;
import com.jhuanglululu.buildex.transport.BridgeAuth;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.time.Instant;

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

    /** A loopback server on {@code port} (0 for any free port), started. */
    public static ProtocolServer start(FakeBackend backend, int port) throws Exception {
        ProtocolServer server = new ProtocolServer(backend, new InetSocketAddress(InetAddress.getLoopbackAddress(), port), null,
                world -> new MemoryCheckpointStore(), Instant::now, new ProtocolServer.Log() {
                    @Override public void refused(InetAddress peer, BridgeAuth.Verdict verdict) { System.err.println("Refused " + peer + ": " + verdict); }
                    @Override public void connectionError(Exception failure) { System.err.println("Connection error: " + failure); }
                    @Override public void unexpected(String what, Throwable failure) {
                        System.err.println(what + " failed:");
                        failure.printStackTrace();
                    }
                });
        server.start();
        return server;
    }
}
