package com.jhuanglululu.buildex.world;

import com.google.gson.JsonArray;
import com.google.gson.JsonObject;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.Arrays;
import java.util.HexFormat;
import java.util.List;

/**
 * The block catalog as the {@code catalog} op sends it, {@code blocks} and {@code banner_patterns},
 * with the hash clients keep it under: the first 16 bytes of SHA-256 over that JSON, as hex.
 */
public record Catalog(String hash, JsonObject content) {
    public static Catalog of(JsonArray blocks, List<String> bannerPatterns) {
        JsonObject content = new JsonObject();
        content.add("blocks", blocks);
        JsonArray patterns = new JsonArray();
        bannerPatterns.forEach(patterns::add);
        content.add("banner_patterns", patterns);
        try {
            byte[] digest = MessageDigest.getInstance("SHA-256").digest(content.toString().getBytes(StandardCharsets.UTF_8));
            return new Catalog(HexFormat.of().formatHex(Arrays.copyOf(digest, 16)), content);
        } catch (NoSuchAlgorithmException impossible) {
            throw new IllegalStateException(impossible);
        }
    }
}
