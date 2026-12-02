package com.jhuanglululu.buildex.protocol;

import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.jhuanglululu.buildex.world.Captured;
import com.jhuanglululu.buildex.world.CapturedEntity;
import com.jhuanglululu.buildex.world.SectionContent;
import com.jhuanglululu.buildex.world.SectionPos;
import com.jhuanglululu.buildex.world.StateLight;
import com.jhuanglululu.buildex.world.WorldAccess;
import java.nio.charset.StandardCharsets;
import java.time.Instant;
import java.time.temporal.ChronoUnit;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.TreeMap;
import java.util.TreeSet;
import java.util.regex.Pattern;

/**
 * {@code capture}: every section the box touches, clipped to the world height, with the lighting
 * of every state they hold and the entities whose origin is inside the box. Chunks are read a
 * batch of columns at a time, so a large capture does not keep other reads waiting throughout.
 */
final class Captures {
    static final int MAX_WIDTH = 400, MAX_HEIGHT = 384;
    static final int MAX_HAVE = 20_000;
    /** Chunk columns read at once; with 24 sections each, about 400 sections. */
    private static final int COLUMNS_PER_READ = 16;
    private static final Pattern HASH = Pattern.compile("[0-9a-f]{32}");

    private Captures() {}

    /** The reply, and the frames that follow it: missing section hashes once each in order of first appearance, entities last. */
    record Result(Map<String, Object> reply, List<byte[]> frames) {}

    /** {@code world} is the branch's view; {@code main} is the world itself, which the entities come from. */
    static Result capture(WorldAccess world, String branch, JsonObject params, Instant now, String minecraftVersion) {
        int[] box = Params.box(params, "box");
        long width = (long) box[3] - box[0] + 1, height = (long) box[4] - box[1] + 1, depth = (long) box[5] - box[2] + 1;
        if (width > MAX_WIDTH || height > MAX_HEIGHT || depth > MAX_WIDTH) {
            throw new ProtocolError("limit_exceeded", "params.box is " + width + " × " + height + " × " + depth
                    + " blocks; a capture box is at most " + MAX_WIDTH + " × " + MAX_HEIGHT + " × " + MAX_WIDTH + ".");
        }
        if (box[4] < world.minY() || box[1] > world.maxY()) {
            throw new ProtocolError("outside_world", "params.box is outside the world height (" + world.minY() + " to "
                    + world.maxY() + ").");
        }
        for (int i : new int[] {0, 2, 3, 5}) {
            if (Math.abs((long) box[i]) > Commits.MAX_COORDINATE) {
                throw new ProtocolError("outside_world", "params.box is outside the world border (x and z within "
                        + Commits.MAX_COORDINATE + ").");
            }
        }
        Set<String> have = have(params);
        String capturedAt = now.truncatedTo(ChronoUnit.SECONDS).toString();

        int lowest = Math.floorDiv(Math.max(box[1], world.minY()), 16), highest = Math.floorDiv(Math.min(box[4], world.maxY()), 16);
        List<int[]> columns = new ArrayList<>();
        for (int sx = Math.floorDiv(box[0], 16); sx <= Math.floorDiv(box[3], 16); sx++) {
            for (int sz = Math.floorDiv(box[2], 16); sz <= Math.floorDiv(box[5], 16); sz++) columns.add(new int[] {sx, sz});
        }
        List<Map<String, Object>> sections = new ArrayList<>();
        Map<String, byte[]> frames = new LinkedHashMap<>();
        Set<String> states = new TreeSet<>();
        List<JsonObject> entities = new ArrayList<>();
        for (int start = 0; start < columns.size(); start += COLUMNS_PER_READ) {
            if (Thread.currentThread().isInterrupted()) {
                throw new ProtocolError("server_stopping", "The server is stopping; reconnect when it is back.");
            }
            List<SectionPos> batch = new ArrayList<>();
            for (int[] column : columns.subList(start, Math.min(columns.size(), start + COLUMNS_PER_READ))) {
                for (int sy = lowest; sy <= highest; sy++) batch.add(new SectionPos(column[0], sy, column[1]));
            }
            Captured captured = world.capture(batch, box);
            for (int i = 0; i < batch.size(); i++) {
                SectionContent content = captured.sections().get(i);
                SectionBytes.Encoded encoded = SectionBytes.encode(content);
                SectionPos at = batch.get(i);
                Map<String, Object> entry = new LinkedHashMap<>();
                entry.put("at", List.of(at.x(), at.y(), at.z()));
                entry.put("hash", encoded.hash());
                sections.add(entry);
                if (!have.contains(encoded.hash()) && !frames.containsKey(encoded.hash())) {
                    frames.put(encoded.hash(), frame(encoded.hash(), encoded.bytes()));
                }
                Set<Integer> used = new HashSet<>();
                for (int cell = 0; cell < SectionContent.CELLS; cell++) {
                    if (used.add(content.cell(cell))) states.add(content.states().get(content.cell(cell)));
                }
            }
            for (CapturedEntity entity : captured.entities()) entities.add(entity.record());
        }
        Map<String, StateLight> lights = new TreeMap<>();
        for (String state : states) lights.put(state, world.light(state));

        Map<String, Object> reply = new LinkedHashMap<>();
        reply.put("world", world.name());
        reply.put("branch", branch);
        reply.put("box", List.of(box[0], box[1], box[2], box[3], box[4], box[5]));
        reply.put("captured_at", capturedAt);
        reply.put("minecraft_version", minecraftVersion);
        reply.put("sections", sections);
        reply.put("states", lights);
        if (!entities.isEmpty()) {
            entities.sort(Comparator.comparing(Captures::id));
            JsonArray array = new JsonArray();
            entities.forEach(array::add);
            byte[] bytes = Json.GSON.toJson(array).getBytes(StandardCharsets.UTF_8);
            String hash = SectionBytes.hash(bytes);
            reply.put("entities", hash);
            if (!have.contains(hash) && !frames.containsKey(hash)) frames.put(hash, frame(hash, bytes));
        }
        reply.put("sent", frames.size());
        return new Result(reply, List.copyOf(frames.values()));
    }

    private static Set<String> have(JsonObject params) {
        JsonArray list = Params.array(params, "have");
        if (list.size() > MAX_HAVE) {
            throw new ProtocolError("limit_exceeded", "params.have has " + list.size() + " hashes; send at most " + MAX_HAVE + ".");
        }
        Set<String> have = new HashSet<>();
        for (int i = 0; i < list.size(); i++) {
            JsonElement value = list.get(i);
            if (!value.isJsonPrimitive() || !value.getAsJsonPrimitive().isString() || !HASH.matcher(value.getAsString()).matches()) {
                throw ProtocolError.invalidParams("params.have[" + i + "] must be a hash of 32 lower-case hex digits.");
            }
            have.add(value.getAsString());
        }
        return have;
    }

    /** An entity record's {@code id}; records sort by it so the same entities give the same bytes. */
    private static String id(JsonObject entity) {
        JsonElement id = entity.get("id");
        return id != null && id.isJsonPrimitive() ? id.getAsString() : "";
    }

    static byte[] frame(String hash, byte[] bytes) {
        byte[] frame = new byte[32 + bytes.length];
        System.arraycopy(hash.getBytes(StandardCharsets.US_ASCII), 0, frame, 0, 32);
        System.arraycopy(bytes, 0, frame, 32, bytes.length);
        return frame;
    }
}
