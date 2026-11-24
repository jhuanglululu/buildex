package com.jhuanglululu.buildex.message;

import com.jhuanglululu.buildex.transport.BridgeAuth;
import java.net.BindException;
import java.net.InetAddress;
import java.nio.file.Path;
import net.kyori.adventure.text.Component;
import net.kyori.adventure.text.format.NamedTextColor;
import net.kyori.adventure.text.logger.slf4j.ComponentLogger;

/**
 * Console lines about client connections. They go through the plugin's logger so failures carry
 * WARN or ERROR; Paper already prints {@code [Buildex]}, so they have no chat prefix.
 */
public final class LifecycleMessages {
    private LifecycleMessages() {}

    private static Component number(long value) {
        return Component.text(value, NamedTextColor.WHITE);
    }

    public static void ready(ComponentLogger log, int port) {
        log.info(Component.text("Ready on port ").append(number(port)));
    }

    /** A remote listener: TLS and the token. */
    public static void readyRemote(ComponentLogger log, InetAddress bind, int port) {
        log.info(Component.text("Ready on ").append(Component.text(bind.getHostAddress(), NamedTextColor.WHITE))
                .append(Component.text(" port ")).append(number(port)).append(Component.text(" with TLS")));
    }

    /** Names where the token is, never the token. */
    public static void tokenGenerated(ComponentLogger log, Path config) {
        log.info(Component.text("Generated bridge.token in " + config));
    }

    public static void certificateGenerated(ComponentLogger log, Path folder) {
        log.info(Component.text("Generated a self-signed certificate in " + folder));
    }

    public static void certificateFingerprint(ComponentLogger log, String fingerprint) {
        log.info(Component.text("Certificate SHA-256 ").append(Component.text(fingerprint, NamedTextColor.WHITE)));
    }

    /** A refused upgrade; nothing for an address already locked out, which would flood the console. */
    public static void refused(ComponentLogger log, InetAddress peer, BridgeAuth.Verdict verdict) {
        Component address = Component.text(peer.getHostAddress(), NamedTextColor.WHITE);
        switch (verdict) {
            case NO_TOKEN -> log.warn(Component.text("Refused ").append(address).append(Component.text(": no token")));
            case WRONG_TOKEN -> log.warn(Component.text("Refused ").append(address).append(Component.text(": wrong token")));
            case LOCKED_OUT -> log.warn(Component.text("Locked out ").append(address)
                    .append(Component.text(" for a minute after repeated failures")));
            case ALL_LOCKED_OUT -> log.warn(Component.text("Locked out failing attempts from every address for a minute"));
            case ADMITTED, LOCKED -> { }
        }
    }

    public static void stopped(ComponentLogger log) {
        log.info(Component.text("Stopped"));
    }

    /** {@code found} is the raw config value, or null when the key is missing. */
    public static void invalidPort(ComponentLogger log, Object found) {
        String shown = found instanceof String text ? "\"" + text + "\"" : String.valueOf(found);
        log.error(Component.text("bridge.port must be a whole number from 1 to 65535; found ")
                .append(Component.text(shown, NamedTextColor.WHITE)));
    }

    /** {@code found} is the raw config value, or null when the key is missing. */
    public static void invalidCheckpointCount(ComponentLogger log, Object found, int max) {
        String shown = found instanceof String text ? "\"" + text + "\"" : String.valueOf(found);
        log.error(Component.text("history.checkpoints-per-branch must be a whole number from 1 to " + max + "; found ")
                .append(Component.text(shown, NamedTextColor.WHITE)));
    }

    /** A history file that was set aside or could not be written; {@code cause} may be null. */
    public static void historyProblem(ComponentLogger log, String problem, Throwable cause) {
        log.warn(Component.text(cause == null ? problem : problem + ": " + describe(cause)));
    }

    /** {@code found} is the raw config value, or null when the key is missing. */
    public static void invalidBindAddress(ComponentLogger log, Object found) {
        String shown = found instanceof String text ? "\"" + text + "\"" : String.valueOf(found);
        log.error(Component.text("bridge.bind-address must be an IP address; found ")
                .append(Component.text(shown, NamedTextColor.WHITE)));
    }

    /** {@code problem} says what is wrong; the token itself is not shown. */
    public static void invalidToken(ComponentLogger log, String problem) {
        log.error(Component.text(problem));
    }

    /** A remote listener that cannot have its token or TLS does not start at all. */
    public static void remoteNotStarted(ComponentLogger log, Throwable failure) {
        log.error(Component.text("Remote connections not started: " + describe(failure)));
    }

    /** Names the root cause: a port already in use, or the deepest message in the cause chain. */
    public static void startFailed(ComponentLogger log, int port, Throwable failure) {
        String reason = null;
        for (Throwable at = failure; at != null; at = at.getCause()) {
            // Other bind failures, such as an address this machine does not have, keep their message.
            if (at instanceof BindException && at.getMessage() != null && at.getMessage().contains("in use")) {
                log.error(Component.text("Port ").append(number(port)).append(Component.text(" is already in use")));
                return;
            }
            if (at.getMessage() != null && !at.getMessage().isBlank()) reason = at.getMessage();
        }
        log.error(Component.text("Could not open port ").append(number(port))
                .append(Component.text(": " + (reason == null ? describe(failure) : reason))));
    }

    public static void commitsNeedFawe(ComponentLogger log) {
        log.warn(Component.text("Commits and block-entity data need FastAsyncWorldEdit"));
    }

    public static void viewingNeedsPacketEvents(ComponentLogger log) {
        log.warn(Component.text("Viewing worktrees in game needs PacketEvents 2.14.0 or later"));
    }

    public static void blockListUnavailable(ComponentLogger log, Throwable cause) {
        log.warn(Component.text("Block list unavailable: " + describe(cause)));
    }

    /** An exception the code did not expect; logged with its stack trace. {@code what} names the step. */
    public static void unexpected(ComponentLogger log, String what, Throwable failure) {
        log.warn(Component.text(what + " failed: " + describe(failure)), failure);
    }

    /** A failure on an open client connection, after startup. */
    public static void connectionError(ComponentLogger log, Throwable failure) {
        log.warn(Component.text("Connection error: " + describe(failure)));
    }

    private static String describe(Throwable failure) {
        String message = failure.getMessage();
        return message == null || message.isBlank() ? failure.getClass().getSimpleName() : message;
    }
}
