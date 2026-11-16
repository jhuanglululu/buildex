package com.jhuanglululu.buildex.protocol;

import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.stream.JsonReader;
import com.google.gson.stream.JsonToken;
import com.jhuanglululu.buildex.world.CellList;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.UUID;

/**
 * Streams a {@code commit} frame into a {@link CommitRequest} without a JSON tree of its cells:
 * strict JSON throughout and no key twice in one object, so the frame reads the same here as in
 * any strict parser. Unknown params are skipped.
 */
final class CommitReader {
    static final int MAX_CELLS = 2_000_000;
    static final int MAX_READS = 2_000_000;

    private CommitReader() {}

    static CommitRequest read(List<ByteBuffer> message) throws ProtocolError {
        JsonReader in = Json.reader(message);
        try {
            CommitRequest result = null;
            Set<String> names = new HashSet<>();
            in.beginObject();
            while (in.hasNext()) {
                String name = in.nextName();
                if (!names.add(name)) throw Json.duplicate(name, "the request");
                if (name.equals("params") && in.peek() == JsonToken.BEGIN_OBJECT) result = params(in);
                else Json.tree(in);
            }
            in.endObject();
            if (in.peek() != JsonToken.END_DOCUMENT) throw Json.notStrict("text follows the request");
            if (result == null) throw ProtocolError.invalidParams("A commit needs params.");
            return result;
        } catch (IOException failure) {
            throw Json.notStrictAt(failure);
        } catch (IllegalStateException failure) {
            throw new ProtocolError("invalid_json", "The request is not strict JSON; nothing was changed.");
        } finally {
            Json.close(in);
        }
    }

    private static CommitRequest params(JsonReader in) throws IOException {
        String branch = null, requestId = null, kind = null, label = null;
        List<Integer> origin = null;
        List<String> states = null;
        CellList cells = null, reads = null;
        Map<Integer, JsonObject> data = Map.of();
        Set<String> names = new HashSet<>();
        in.beginObject();
        while (in.hasNext()) {
            String name = in.nextName();
            if (!names.add(name)) throw Json.duplicate(name, "the params");
            switch (name) {
                case "branch" -> branch = string(in, name);
                case "request_id" -> requestId = string(in, name);
                case "kind" -> kind = string(in, name);
                case "label" -> label = string(in, name);
                case "origin" -> {
                    int[] value = Params.triple(Json.tree(in));
                    if (value == null) throw ProtocolError.invalidParams("params.origin must be [x, y, z] in whole numbers.");
                    origin = List.of(value[0], value[1], value[2]);
                }
                case "states" -> states = states(in);
                case "cells" -> cells = cells(in, name, MAX_CELLS);
                case "reads" -> reads = cells(in, name, MAX_READS);
                case "data" -> data = data(in);
                default -> Json.tree(in);
            }
        }
        in.endObject();
        if (branch == null) throw missing("branch");
        if (requestId == null) throw missing("request_id");
        if (kind == null) throw missing("kind");
        if (label == null) throw missing("label");
        if (origin == null) throw missing("origin");
        if (states == null) throw missing("states");
        if (cells == null) throw missing("cells");
        if (reads == null) throw missing("reads");
        try {
            if (!UUID.fromString(requestId).toString().equalsIgnoreCase(requestId)) throw new IllegalArgumentException();
        } catch (IllegalArgumentException notUuid) {
            throw ProtocolError.invalidParams("params.request_id must be a UUID; found \"" + requestId + "\".");
        }
        if (!kind.equals("run") && !kind.equals("schematic")) {
            throw ProtocolError.invalidParams("params.kind must be \"run\" or \"schematic\"; found \"" + kind + "\".");
        }
        if (label.isBlank() || label.length() > 512) {
            throw ProtocolError.invalidParams("params.label must be 1 to 512 characters, the script or schematic file name.");
        }
        return new CommitRequest(branch, requestId, kind, label, origin, states, cells, data, reads);
    }

    private static ProtocolError missing(String name) { return ProtocolError.invalidParams("Missing params." + name + "."); }

    private static String string(JsonReader in, String name) throws IOException {
        if (in.peek() != JsonToken.STRING) throw ProtocolError.invalidParams("params." + name + " must be a string.");
        return in.nextString();
    }

    private static List<String> states(JsonReader in) throws IOException {
        if (in.peek() != JsonToken.BEGIN_ARRAY) throw ProtocolError.invalidParams("params.states must be a list of block states.");
        List<String> states = new ArrayList<>();
        in.beginArray();
        while (in.hasNext()) {
            if (in.peek() != JsonToken.STRING) {
                throw ProtocolError.invalidParams("params.states[" + states.size() + "] must be a block state string.");
            }
            if (states.size() >= MAX_CELLS) throw limit("states", MAX_CELLS);
            states.add(in.nextString());
        }
        in.endArray();
        return states;
    }

    /** {@code [[x, y, z, state_index], ...]}. */
    private static CellList cells(JsonReader in, String name, int max) throws IOException {
        if (in.peek() != JsonToken.BEGIN_ARRAY) throw ProtocolError.invalidParams("params." + name + " must be a list.");
        CellList cells = new CellList();
        in.beginArray();
        while (in.hasNext()) {
            if (cells.size() >= max) throw limit(name, max);
            String where = "params." + name + "[" + cells.size() + "]";
            if (in.peek() != JsonToken.BEGIN_ARRAY) throw shape(where);
            in.beginArray();
            int[] values = new int[4];
            for (int i = 0; i < 4; i++) {
                if (!in.hasNext() || in.peek() != JsonToken.NUMBER) throw shape(where);
                try {
                    values[i] = in.nextInt();
                } catch (NumberFormatException notInt) {
                    throw shape(where);
                }
            }
            if (in.hasNext()) throw shape(where);
            in.endArray();
            cells.add(values[0], values[1], values[2], values[3]);
        }
        in.endArray();
        return cells;
    }

    private static ProtocolError shape(String where) {
        return ProtocolError.invalidParams(where + " must be [x, y, z, state_index] in whole numbers.");
    }

    private static ProtocolError limit(String name, int max) {
        return new ProtocolError("limit_exceeded", "params." + name + " has more than " + String.format("%,d", max)
                + " entries; split the commit.");
    }

    /** {@code {"<index into cells>": {...}}}. */
    private static Map<Integer, JsonObject> data(JsonReader in) throws IOException {
        JsonElement value = Json.tree(in);
        if (value.isJsonNull()) return Map.of();
        if (!value.isJsonObject()) throw ProtocolError.invalidParams("params.data must be an object.");
        Map<Integer, JsonObject> data = new HashMap<>();
        for (var entry : value.getAsJsonObject().entrySet()) {
            int index;
            try {
                index = Integer.parseInt(entry.getKey());
                if (index < 0 || !Integer.toString(index).equals(entry.getKey())) throw new NumberFormatException();
            } catch (NumberFormatException notIndex) {
                throw ProtocolError.invalidParams("params.data keys must be indices into cells; found \"" + entry.getKey() + "\".");
            }
            if (!entry.getValue().isJsonObject()) {
                throw ProtocolError.invalidParams("params.data[\"" + index + "\"] must be an object.");
            }
            data.put(index, entry.getValue().getAsJsonObject());
        }
        return data;
    }
}
