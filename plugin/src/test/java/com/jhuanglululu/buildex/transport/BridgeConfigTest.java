package com.jhuanglululu.buildex.transport;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.File;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.PosixFileAttributeView;
import java.nio.file.attribute.PosixFilePermissions;
import java.util.Map;
import org.bukkit.configuration.file.YamlConfiguration;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/** The bridge's settings: which bind addresses make it remote, and the token a remote bridge writes. */
class BridgeConfigTest {
    @Test
    void onlyLoopbackAddressesKeepTheBridgeLocal() {
        Map<String, Boolean> remote = Map.of(
                "127.0.0.1", false,
                "127.0.0.2", false,
                "::1", false,
                " 127.0.0.1 ", false,
                "0.0.0.0", true,
                "::", true,
                "192.168.1.20", true,
                "203.0.113.5", true,
                "2001:db8::1", true);
        remote.forEach((text, expected) -> {
            var address = BridgeConfig.bindAddress(text);
            assertNotNull(address, text);
            assertEquals(expected, BridgeConfig.remote(address), text);
        });
    }

    @Test
    void aBindAddressMustBeAnIpLiteral() {
        for (Object value : new Object[] {"localhost", "example.com", "999.1.1.1", "", "  ", null, 25570}) {
            assertNull(BridgeConfig.bindAddress(value), String.valueOf(value));
        }
    }

    @Test
    void theShippedDefaultIsLoopback() throws Exception {
        YamlConfiguration config = shipped();
        var address = BridgeConfig.bindAddress(config.get("bridge.bind-address"));
        assertNotNull(address);
        assertFalse(BridgeConfig.remote(address));
    }

    @Test
    void aBlankTokenIsGeneratedIntoTheFileAndKeptAfterwards(@TempDir Path folder) throws Exception {
        File file = folder.resolve("config.yml").toFile();
        String original;
        try (InputStream in = resource()) { original = new String(in.readAllBytes(), StandardCharsets.UTF_8); }
        Files.writeString(file.toPath(), original.replace("bind-address: \"127.0.0.1\"", "bind-address: \"0.0.0.0\""));
        readableByAll(file.toPath());
        YamlConfiguration config = YamlConfiguration.loadConfiguration(file);

        BridgeConfig.Token created = BridgeConfig.token(config, file);
        assertTrue(created.generated());
        assertTrue(created.value().matches("[A-Za-z0-9_-]{43}"), created.value());

        String saved = Files.readString(file.toPath());
        YamlConfiguration reread = YamlConfiguration.loadConfiguration(file);
        assertEquals(created.value(), reread.getString("bridge.token"));
        assertEquals(25570, reread.get("bridge.port"));
        assertEquals("0.0.0.0", reread.get("bridge.bind-address"));
        // The comments explaining the settings survive the rewrite.
        String comment = original.lines().filter(line -> line.strip().startsWith("#")).reduce((a, b) -> b).orElseThrow();
        assertTrue(saved.contains(comment.strip()), saved);

        assertOwnerOnly(file.toPath());

        BridgeConfig.Token again = BridgeConfig.token(reread, file);
        assertFalse(again.generated());
        assertEquals(created.value(), again.value());
        assertEquals(saved, Files.readString(file.toPath()), "a set token is not written again");
    }

    @Test
    void aHandWrittenTokenIsKeptAndItsFileMadeOwnerOnly(@TempDir Path folder) throws Exception {
        String token = "a-hand-written-token-of-40-characters-xx";
        Path path = folder.resolve("config.yml");
        Files.writeString(path, "bridge:\n  bind-address: \"0.0.0.0\"\n  token: \"" + token + "\"\n");
        readableByAll(path);
        BridgeConfig.Token kept = BridgeConfig.token(YamlConfiguration.loadConfiguration(path.toFile()), path.toFile());
        assertFalse(kept.generated());
        assertEquals(token, kept.value());
        assertOwnerOnly(path);
    }

    @Test
    void anUnusableTokenIsRefusedWithItsReason(@TempDir Path folder) {
        YamlConfiguration config = new YamlConfiguration();
        config.set("bridge.token", "hunter2");
        File file = folder.resolve("config.yml").toFile();
        var refusal = assertThrows(IllegalArgumentException.class, () -> BridgeConfig.token(config, file));
        assertEquals("bridge.token must be at least 32 characters; empty it to generate one", refusal.getMessage());
        assertFalse(file.exists());
    }

    private static boolean posix(Path file) {
        return Files.getFileAttributeView(file, PosixFileAttributeView.class) != null;
    }

    private static void readableByAll(Path file) throws Exception {
        if (posix(file)) Files.setPosixFilePermissions(file, PosixFilePermissions.fromString("rw-r--r--"));
    }

    private static void assertOwnerOnly(Path file) throws Exception {
        if (posix(file)) assertEquals("rw-------", PosixFilePermissions.toString(Files.getPosixFilePermissions(file)));
    }

    private static InputStream resource() {
        return BridgeConfigTest.class.getClassLoader().getResourceAsStream("config.yml");
    }

    private static YamlConfiguration shipped() throws Exception {
        try (InputStream in = resource()) {
            return YamlConfiguration.loadConfiguration(new java.io.InputStreamReader(in, StandardCharsets.UTF_8));
        }
    }
}
