package com.jhuanglululu.buildex.protocol;

import com.google.gson.JsonElement;
import com.google.gson.JsonNull;
import com.google.gson.JsonObject;
import com.google.gson.JsonPrimitive;
import com.google.gson.internal.LazilyParsedNumber;
import com.google.gson.stream.JsonReader;
import com.google.gson.stream.JsonToken;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.util.HashSet;
import java.util.List;
import java.util.Set;

/**
 * A request frame {@code {"id", "op", "params"}}. The id is a number or a string and is echoed back
 * as it came. A reply to a frame whose id cannot be read carries {@code "id": null}.
 */
record Envelope(JsonElement id, String op) {
    /** Reads only as far as the id and op, so a large commit is not parsed twice here. */
    static Envelope peek(List<ByteBuffer> message) throws ProtocolError {
        JsonReader in = Json.reader(message);
        try {
            if (in.peek() != JsonToken.BEGIN_OBJECT) throw new ProtocolError("invalid_request", "A request must be a JSON object.");
            JsonElement id = null;
            String op = null;
            in.beginObject();
            while ((id == null || op == null) && in.hasNext()) {
                switch (in.nextName()) {
                    case "id" -> id = switch (in.peek()) {
                        case NUMBER -> new JsonPrimitive(new LazilyParsedNumber(in.nextString()));
                        case STRING -> new JsonPrimitive(in.nextString());
                        default -> {
                            in.skipValue();
                            yield JsonNull.INSTANCE;
                        }
                    };
                    case "op" -> op = in.peek() == JsonToken.STRING ? in.nextString() : "";
                    default -> in.skipValue();
                }
            }
            if (id == null || id.isJsonNull()) {
                throw new ProtocolError("invalid_request", "A request needs an \"id\" that is a number or a string.");
            }
            return new Envelope(id, op);
        } catch (IOException failure) {
            throw Json.notStrictAt(failure);
        } catch (IllegalStateException | NumberFormatException failure) {
            throw new ProtocolError("invalid_json", "The request is not strict JSON; nothing was changed.");
        } finally {
            Json.close(in);
        }
    }

    /** The whole frame read strictly; returns its {@code params}, empty when absent. */
    static JsonObject params(List<ByteBuffer> message) throws ProtocolError {
        JsonReader in = Json.reader(message);
        try {
            JsonObject params = new JsonObject();
            Set<String> names = new HashSet<>();
            in.beginObject();
            while (in.hasNext()) {
                String name = in.nextName();
                if (!names.add(name)) throw Json.duplicate(name, "the request");
                JsonElement value = Json.tree(in);
                if (!name.equals("params") || value.isJsonNull()) continue;
                if (!value.isJsonObject()) throw ProtocolError.invalidParams("\"params\" must be an object.");
                params = value.getAsJsonObject();
            }
            in.endObject();
            if (in.peek() != JsonToken.END_DOCUMENT) throw Json.notStrict("text follows the request");
            return params;
        } catch (IOException failure) {
            throw Json.notStrictAt(failure);
        } catch (IllegalStateException | NumberFormatException failure) {
            throw new ProtocolError("invalid_json", "The request is not strict JSON; nothing was changed.");
        } finally {
            Json.close(in);
        }
    }
}
