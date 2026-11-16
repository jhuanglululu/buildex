package com.jhuanglululu.buildex.protocol;

import com.google.gson.Gson;
import com.google.gson.GsonBuilder;
import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonNull;
import com.google.gson.JsonObject;
import com.google.gson.JsonPrimitive;
import com.google.gson.Strictness;
import com.google.gson.internal.LazilyParsedNumber;
import com.google.gson.stream.JsonReader;
import java.io.IOException;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.util.List;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/** Strict JSON in, compact JSON out. */
public final class Json {
    /** Writes nulls (a checkpoint's {@code box} can be null) and leaves {@code =} and {@code <} unescaped. */
    public static final Gson GSON = new GsonBuilder().serializeNulls().disableHtmlEscaping().create();
    private static final Pattern WHERE = Pattern.compile("line (\\d+) column (\\d+)");

    private Json() {}

    /**
     * A fresh strict-UTF-8, strict-JSON (RFC 8259) reader over the message; each call starts at the
     * beginning. No comments, single quotes, bare words, NaN or trailing commas.
     */
    static JsonReader reader(List<ByteBuffer> message) {
        List<ByteBuffer> parts = message.stream().map(ByteBuffer::asReadOnlyBuffer).toList();
        InputStream input = new InputStream() {
            private int index;
            @Override public int read() {
                byte[] one = new byte[1];
                return read(one, 0, 1) < 0 ? -1 : one[0] & 0xFF;
            }
            @Override public int read(byte[] target, int offset, int length) {
                while (index < parts.size() && !parts.get(index).hasRemaining()) index++;
                if (index == parts.size()) return -1;
                if (length == 0) return 0;
                ByteBuffer part = parts.get(index);
                int count = Math.min(length, part.remaining());
                part.get(target, offset, count);
                return count;
            }
        };
        JsonReader reader = new JsonReader(new InputStreamReader(input, StandardCharsets.UTF_8.newDecoder()));
        reader.setStrictness(Strictness.STRICT);
        return reader;
    }

    /** Closes the reader, which holds no system resource. */
    static void close(JsonReader reader) {
        try { reader.close(); } catch (IOException ignored) { /* In-memory stream. */ }
    }

    /** The value at the reader as a tree, refusing an object that repeats a key at any depth. */
    static JsonElement tree(JsonReader in) throws IOException {
        return switch (in.peek()) {
            case BEGIN_OBJECT -> {
                JsonObject object = new JsonObject();
                in.beginObject();
                while (in.hasNext()) {
                    String name = in.nextName();
                    if (object.has(name)) throw duplicate(name, "an object");
                    object.add(name, tree(in));
                }
                in.endObject();
                yield object;
            }
            case BEGIN_ARRAY -> {
                JsonArray array = new JsonArray();
                in.beginArray();
                while (in.hasNext()) array.add(tree(in));
                in.endArray();
                yield array;
            }
            case STRING -> new JsonPrimitive(in.nextString());
            case NUMBER -> new JsonPrimitive(new LazilyParsedNumber(in.nextString()));
            case BOOLEAN -> new JsonPrimitive(in.nextBoolean());
            case NULL -> {
                in.nextNull();
                yield JsonNull.INSTANCE;
            }
            default -> throw new IOException("Expected a value at " + in.getPath());
        };
    }

    static ProtocolError notStrict(String detail) {
        return new ProtocolError("invalid_json", "The request is not strict JSON (" + detail + "); nothing was changed.");
    }

    static ProtocolError duplicate(String name, String where) {
        return notStrict("the key \"" + name + "\" appears twice in " + where);
    }

    /** A reader failure as a plain sentence: where it stopped, never the reader's own advice. */
    static ProtocolError notStrictAt(IOException failure) {
        if (failure instanceof java.nio.charset.CharacterCodingException) {
            return new ProtocolError("invalid_json", "The request is not UTF-8; nothing was changed.");
        }
        String message = failure.getMessage();
        Matcher where = WHERE.matcher(message == null ? "" : message);
        return new ProtocolError("invalid_json", where.find()
                ? "The request is not strict JSON at line " + where.group(1) + " column " + where.group(2) + "; nothing was changed."
                : "The request is not strict JSON; nothing was changed.");
    }
}
