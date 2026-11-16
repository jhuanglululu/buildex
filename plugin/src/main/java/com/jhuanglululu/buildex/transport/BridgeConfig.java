package com.jhuanglululu.buildex.transport;

import java.io.File;
import java.io.IOException;
import java.net.InetAddress;
import org.bukkit.configuration.file.FileConfiguration;

/** The bridge's settings in config.yml: where it listens and, for a remote bridge, its token. */
public final class BridgeConfig {
    private BridgeConfig() {}

    /** A configured token, and whether it was just generated. */
    public record Token(String value, boolean generated) {}

    /** {@code bridge.bind-address} as an IP address, or null when it is not an IP literal. */
    public static InetAddress bindAddress(Object configured) {
        if (!(configured instanceof String text) || text.isBlank()) return null;
        try {
            return InetAddress.ofLiteral(text.strip());
        } catch (IllegalArgumentException notLiteral) {
            return null;
        }
    }

    /**
     * Whether a bridge on this address is remote. Only loopback addresses reach this computer
     * alone; any other address, the wildcard included, needs TLS and the token.
     */
    public static boolean remote(InetAddress bind) {
        return !bind.isLoopbackAddress();
    }

    /**
     * {@code bridge.token}. A blank token is replaced by a new random one, saved to {@code file}
     * before it is returned, so the bridge never expects a token the user cannot read back. The
     * file holds the token either way, so it is made readable and writable by its owner only
     * (where the file system has POSIX permissions), before the token is written and after.
     *
     * @throws IllegalArgumentException when the configured token is unusable; the message says why
     * @throws IOException when the file could not be restricted or a generated token not saved;
     *     the message says which
     */
    public static Token token(FileConfiguration config, File file) throws IOException {
        restrict(file);
        String token = config.getString("bridge.token", "");
        if (token == null || token.isBlank()) {
            String created = BridgeAuth.newToken();
            config.set("bridge.token", created);
            try {
                config.save(file);
            } catch (IOException failure) {
                throw new IOException("could not save bridge.token: " + failure.getMessage(), failure);
            }
            restrict(file); // in case the save created the file
            return new Token(created, true);
        }
        String problem = BridgeAuth.problem(token);
        if (problem != null) throw new IllegalArgumentException("bridge.token " + problem);
        return new Token(token, false);
    }

    private static void restrict(File file) throws IOException {
        if (!file.exists()) return;
        try {
            BridgeTls.ownerOnly(file.toPath());
        } catch (IOException failure) {
            throw new IOException("could not make " + file.getName() + " owner-only: " + failure.getMessage(), failure);
        }
    }
}
