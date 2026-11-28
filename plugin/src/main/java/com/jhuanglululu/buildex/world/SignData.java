package com.jhuanglululu.buildex.world;

import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.jhuanglululu.buildex.protocol.ProtocolError;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;
import java.util.Set;

/**
 * The data a commit writes for a sign or hanging sign, and sections show for one:
 * {@code {"front": {"lines": [four strings], "color": dye, "glowing": bool}, "back": {...}, "waxed": bool}}.
 * Lines are plain text only, so a written sign carries no formatting and no click or hover event.
 */
public final class SignData {
    public static final int LINES = 4;
    /** Characters (code points) per line. */
    public static final int MAX_LINE = 256;
    public static final List<String> DYES = List.of("white", "orange", "magenta", "light_blue", "yellow", "lime", "pink",
            "gray", "light_gray", "cyan", "purple", "blue", "brown", "green", "red", "black");
    private static final Set<String> KEYS = Set.of("front", "back", "waxed");
    private static final Set<String> SIDE_KEYS = Set.of("lines", "color", "glowing");

    private SignData() {}

    /** One side of a sign: four lines of plain text, the dye of the text, and whether it glows. */
    public record Side(List<String> lines, String color, boolean glowing) {
        public Side { lines = List.copyOf(lines); }
    }

    public record Sign(Side front, Side back, boolean waxed) {}

    public static final Side EMPTY_SIDE = new Side(List.of("", "", "", ""), "black", false);
    /** A sign as placed with no text: what a sign without block-entity data reads as. */
    public static final Sign EMPTY = new Sign(EMPTY_SIDE, EMPTY_SIDE, false);

    /** Whether a full state or bare block id is a sign, wall sign, hanging sign or wall hanging sign. */
    public static boolean isSign(String state) {
        int bracket = state.indexOf('[');
        return (bracket < 0 ? state : state.substring(0, bracket)).endsWith("_sign");
    }

    /** Whether an object is meant as sign data: it has one of the sign's keys. */
    public static boolean looksLikeSign(JsonObject object) {
        for (String key : KEYS) if (object.has(key)) return true;
        return false;
    }

    /** The sign an object describes, every field required; anything else is {@code invalid_data}. */
    public static Sign parse(JsonObject object) {
        for (String key : object.keySet()) {
            if (!KEYS.contains(key)) throw invalid("Sign data takes front, back and waxed, not " + key + ".");
        }
        return new Sign(side(object, "front"), side(object, "back"), bool(object, "waxed", "waxed"));
    }

    private static Side side(JsonObject sign, String name) {
        JsonElement value = sign.get(name);
        if (value == null || !value.isJsonObject()) throw invalid("Field " + name + " must be an object with lines, color and glowing.");
        JsonObject side = value.getAsJsonObject();
        for (String key : side.keySet()) {
            if (!SIDE_KEYS.contains(key)) throw invalid("Field " + name + " takes lines, color and glowing, not " + key + ".");
        }
        JsonElement lines = side.get("lines");
        if (lines == null || !lines.isJsonArray() || lines.getAsJsonArray().size() != LINES) {
            throw invalid("Field " + name + ".lines must be a list of exactly 4 strings.");
        }
        List<String> text = new ArrayList<>(LINES);
        JsonArray array = lines.getAsJsonArray();
        for (int i = 0; i < LINES; i++) {
            JsonElement line = array.get(i);
            if (!line.isJsonPrimitive() || !line.getAsJsonPrimitive().isString()) {
                throw invalid("Line " + (i + 1) + " of " + name + " must be a plain string.");
            }
            String problem = problem(line.getAsString());
            if (problem != null) throw invalid("Line " + (i + 1) + " of " + name + " " + problem + ".");
            text.add(line.getAsString());
        }
        JsonElement color = side.get("color");
        if (color == null || !color.isJsonPrimitive() || !color.getAsJsonPrimitive().isString()
                || !DYES.contains(color.getAsString())) {
            throw invalid("Field " + name + ".color must be one of " + String.join(", ", DYES) + "; got "
                    + (color == null ? "nothing" : color.toString()) + ".");
        }
        return new Side(text, color.getAsString(), bool(side, "glowing", name + ".glowing"));
    }

    private static boolean bool(JsonObject object, String key, String name) {
        JsonElement value = object.get(key);
        if (value == null || !value.isJsonPrimitive() || !value.getAsJsonPrimitive().isBoolean()) {
            throw invalid("Field " + name + " must be true or false.");
        }
        return value.getAsBoolean();
    }

    /**
     * Why a line cannot be written, or null when it can: it is too long, or holds a control
     * character or the formatting sign {@code §}.
     */
    static String problem(String line) {
        if (line.codePointCount(0, line.length()) > MAX_LINE) return "is longer than " + MAX_LINE + " characters";
        for (int i = 0; i < line.length(); i++) {
            char c = line.charAt(i);
            if (Character.isISOControl(c)) return "holds the control character U+" + String.format(Locale.ROOT, "%04X", (int) c);
            if (c == '§') return "holds the formatting sign §";
        }
        return null;
    }

    /**
     * Text read from the world made writable: formatting codes ({@code §} and the character after
     * it) and control characters removed, and cut to {@link #MAX_LINE} characters.
     */
    public static String writable(String text) {
        StringBuilder result = new StringBuilder(Math.min(text.length(), MAX_LINE));
        int count = 0;
        for (int i = 0; i < text.length() && count < MAX_LINE; ) {
            int c = text.codePointAt(i);
            i += Character.charCount(c);
            if (c == '§') {
                if (i < text.length()) i += Character.charCount(text.codePointAt(i));
                continue;
            }
            if (Character.isISOControl(c)) continue;
            result.appendCodePoint(c);
            count++;
        }
        return result.toString();
    }

    /** The sign in the protocol's form. */
    public static JsonObject json(Sign sign) {
        JsonObject result = new JsonObject();
        result.add("front", json(sign.front()));
        result.add("back", json(sign.back()));
        result.addProperty("waxed", sign.waxed());
        return result;
    }

    private static JsonObject json(Side side) {
        JsonObject result = new JsonObject();
        JsonArray lines = new JsonArray();
        side.lines().forEach(lines::add);
        result.add("lines", lines);
        result.addProperty("color", side.color());
        result.addProperty("glowing", side.glowing());
        return result;
    }

    private static ProtocolError invalid(String message) { return new ProtocolError("invalid_data", message); }
}
