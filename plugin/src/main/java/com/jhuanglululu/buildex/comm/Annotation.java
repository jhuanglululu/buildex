package com.jhuanglululu.buildex.comm;

import java.time.Instant;
import java.time.temporal.ChronoUnit;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * A mark drawn in the world for players to see. {@code box} is set for kind {@code box} (block
 * box, lower corner first), {@code from} and {@code to} for {@code line}, {@code at} for
 * {@code label}; the others are null. Only a label has {@code text}; it is null for a box or line.
 */
public record Annotation(
    String id,
    String kind,
    List<Integer> box,
    List<Double> from,
    List<Double> to,
    List<Double> at,
    String text,
    String color,
    Instant expires
) {
    public static final String BOX = "box", LINE = "line", LABEL = "label";
    /** The 16 dye colors, by their Minecraft names. */
    public static final List<String> COLORS = List.of(
        "white",
        "orange",
        "magenta",
        "light_blue",
        "yellow",
        "lime",
        "pink",
        "gray",
        "light_gray",
        "cyan",
        "purple",
        "blue",
        "brown",
        "green",
        "red",
        "black"
    );

    /** Whether {@code other} looks the same in the world; only {@code expires} may differ. */
    public boolean drawnAs(Annotation other) {
        return other != null
            && kind.equals(other.kind)
            && java.util.Objects.equals(box, other.box)
            && java.util.Objects.equals(from, other.from)
            && java.util.Objects.equals(to, other.to)
            && java.util.Objects.equals(at, other.at)
            && java.util.Objects.equals(text, other.text)
            && color.equals(other.color);
    }

    /** {@code {id, kind, box | from, to | at, text (labels only), color, expires}}, {@code expires} ISO-8601 UTC to the second. */
    public Map<String, Object> record() {
        Map<String, Object> record = new LinkedHashMap<>();
        record.put("id", id);
        record.put("kind", kind);
        switch (kind) {
            case BOX -> record.put("box", box);
            case LINE -> {
                record.put("from", from);
                record.put("to", to);
            }
            default -> record.put("at", at);
        }
        if (kind.equals(LABEL))
            record.put("text", text);
        record.put("color", color);
        record.put("expires", expires.truncatedTo(ChronoUnit.SECONDS).toString());
        return record;
    }
}
