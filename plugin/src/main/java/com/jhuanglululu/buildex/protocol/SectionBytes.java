package com.jhuanglululu.buildex.protocol;

import com.google.gson.JsonElement;
import com.jhuanglululu.buildex.world.SectionContent;
import java.io.ByteArrayOutputStream;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HexFormat;
import java.util.List;
import java.util.Map;

/**
 * The bytes of one section, which are also a section file on disk. All numbers are unsigned
 * little-endian:
 *
 * <pre>
 * "BXS1"
 * u16 state_count, then each state as (u16 byte length, UTF-8), in order of first occurrence
 * 4,096 × u16 state index                 omitted when state_count is 1
 * u16 biome_count, then each biome name as (u16 byte length, UTF-8), in order of first occurrence
 * 64 × u16 biome index                    omitted when biome_count is 1
 * u32 byte length, then UTF-8 JSON {"&lt;cell index&gt;": data}, keys in ascending cell order; "{}" when none
 * </pre>
 *
 * The hash is the first 16 bytes of SHA-256 over these bytes, as 32 lower-case hex digits.
 */
public final class SectionBytes {
    private static final byte[] MAGIC = "BXS1".getBytes(StandardCharsets.US_ASCII);

    private SectionBytes() {}

    /** The bytes and their hash. */
    @SuppressWarnings("ArrayRecordComponent") // Transport only; no equality is taken.
    public record Encoded(String hash, byte[] bytes) {}

    public static Encoded encode(SectionContent section) {
        ByteArrayOutputStream out = new ByteArrayOutputStream(64);
        out.writeBytes(MAGIC);
        int[] cells = new int[SectionContent.CELLS];
        for (int i = 0; i < cells.length; i++) cells[i] = section.cell(i);
        palette(out, section.states(), cells);
        int[] biomes = new int[SectionContent.QUARTS];
        for (int i = 0; i < biomes.length; i++) biomes[i] = section.biome(i);
        palette(out, section.biomeNames(), biomes);
        StringBuilder json = new StringBuilder("{");
        for (Map.Entry<Integer, JsonElement> entry : section.data().entrySet()) {
            if (json.length() > 1) json.append(',');
            json.append('"').append(entry.getKey()).append("\":").append(Json.GSON.toJson(entry.getValue()));
        }
        byte[] data = json.append('}').toString().getBytes(StandardCharsets.UTF_8);
        u32(out, data.length);
        out.writeBytes(data);
        byte[] bytes = out.toByteArray();
        return new Encoded(hash(bytes), bytes);
    }

    /** The names in order of first use, then the indices into that list unless there is only one name. */
    private static void palette(ByteArrayOutputStream out, List<String> names, int[] values) {
        int[] local = new int[names.size()];
        Arrays.fill(local, -1);
        List<String> used = new ArrayList<>();
        for (int value : values) {
            if (local[value] < 0) {
                local[value] = used.size();
                used.add(names.get(value));
            }
        }
        u16(out, used.size());
        for (String name : used) {
            byte[] bytes = name.getBytes(StandardCharsets.UTF_8);
            u16(out, bytes.length);
            out.writeBytes(bytes);
        }
        if (used.size() == 1) return;
        for (int value : values) u16(out, local[value]);
    }

    private static void u16(ByteArrayOutputStream out, int value) {
        if (value < 0 || value > 0xFFFF) throw new IllegalArgumentException("not a u16: " + value);
        out.write(value);
        out.write(value >>> 8);
    }

    private static void u32(ByteArrayOutputStream out, int value) {
        for (int i = 0; i < 4; i++) out.write(value >>> (8 * i));
    }

    /** The first 16 bytes of SHA-256 over {@code bytes}, as hex. */
    static String hash(byte[] bytes) {
        try {
            return HexFormat.of().formatHex(Arrays.copyOf(MessageDigest.getInstance("SHA-256").digest(bytes), 16));
        } catch (NoSuchAlgorithmException impossible) {
            throw new IllegalStateException(impossible);
        }
    }
}
