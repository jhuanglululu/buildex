package com.jhuanglululu.buildex.protocol;

import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonPrimitive;
import com.jhuanglululu.buildex.comm.Annotation;
import com.jhuanglululu.buildex.comm.AnnotationParts;
import com.jhuanglululu.buildex.comm.Annotations;
import com.jhuanglululu.buildex.comm.Players;
import com.jhuanglululu.buildex.comm.Regions;
import com.jhuanglululu.buildex.comm.Teleport;
import com.jhuanglululu.buildex.world.WorldAccess;
import java.time.Duration;
import java.time.Instant;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.regex.Pattern;

/** {@code players}, {@code region_*}, {@code annotation_*} and {@code tell}. */
final class CommunicationOps {
    static final Pattern ANNOTATION_ID = Pattern.compile("[A-Za-z0-9_-]{1,64}");
    static final int MAX_ANNOTATION_TEXT = 256;
    static final int MAX_TELL_TEXT = 45;
    static final int DEFAULT_TTL_SECONDS = 1_800;
    static final int MAX_TTL_SECONDS = 86_400;
    static final String DEFAULT_COLOR = "orange";
    private static final Map<String, Set<String>> SHAPES = Map.of(
        Annotation.BOX,
        Set.of("box"),
        Annotation.LINE,
        Set.of("from", "to"),
        Annotation.LABEL,
        Set.of("at")
    );

    private CommunicationOps() {}

    static Map<String, Object> players(Players players, WorldAccess world, JsonObject params) {
        HistoryOps.Page page = HistoryOps.Page.of(params);
        List<Players.Seen> seen = players.players(world.name());
        return list(page.of(seen).stream().map(CommunicationOps::player).toList(), seen.size());
    }

    /** {@code {name, eye, yaw, pitch, feet, target?}}. */
    private static Map<String, Object> player(Players.Seen seen) {
        Map<String, Object> record = new LinkedHashMap<>();
        record.put("name", seen.name());
        record.put("eye", seen.eye());
        record.put("yaw", seen.yaw());
        record.put("pitch", seen.pitch());
        record.put("feet", seen.feet());
        if (seen.target() != null)
            record.put("target", seen.target());
        return record;
    }

    static Map<String, Object> regionPut(Regions regions, WorldAccess world, JsonObject params) {
        String name = Params.string(params, "name");
        Regions.checkName(name);
        int[] box = Params.box(params, "box");
        String problem = outside(box, world);
        if (problem != null)
            throw new ProtocolError("outside_world", "params.box is " + problem + ".");
        return Map.of(
            "region",
            regions.put(world.name(), name, box, Params.optionalString(params, "description"))
        );
    }

    static Map<String, Object> regionList(Regions regions, WorldAccess world, JsonObject params) {
        HistoryOps.Page page = HistoryOps.Page.of(params);
        List<Regions.Region> all = regions.list(world.name());
        return list(page.of(all), all.size());
    }

    static Map<String, Object> regionRemove(Regions regions, WorldAccess world, JsonObject params) {
        regions.remove(world.name(), Params.string(params, "name"));
        return Map.of();
    }

    static Map<String, Object> annotationPut(
        Annotations annotations,
        WorldAccess world,
        JsonObject params
    ) {
        Annotation annotation = annotation(params, world, annotations.now());
        return Map.of("annotation", annotations.put(world.name(), annotation).record());
    }

    static Map<String, Object> annotationList(
        Annotations annotations,
        WorldAccess world,
        JsonObject params
    ) {
        HistoryOps.Page page = HistoryOps.Page.of(params);
        List<Annotation> all = annotations.list(world.name());
        return list(page.of(all).stream().map(Annotation::record).toList(), all.size());
    }

    static Map<String, Object> annotationRemove(
        Annotations annotations,
        WorldAccess world,
        JsonObject params
    ) {
        annotations.remove(world.name(), Params.string(params, "id"));
        return Map.of();
    }

    /**
     * Checks an {@code annotation_put} request against {@code world} and returns the annotation
     * it makes, expiring {@code ttl_seconds} after {@code now}. Any problem is
     * {@code invalid_annotation}, except a box too large to draw, which is {@code limit_exceeded}.
     */
    static Annotation annotation(JsonObject params, WorldAccess world, Instant now) {
        String id = text(params, "id");
        if (id == null || !ANNOTATION_ID.matcher(id).matches()) {
            throw invalid("params.id must be 1 to 64 of A-Z, a-z, 0-9, _ and -.");
        }
        String kind = text(params, "kind");
        if (kind == null || !SHAPES.containsKey(kind))
            throw invalid("params.kind must be box, line or label.");
        for (Map.Entry<String, Set<String>> shape : SHAPES.entrySet()) {
            for (String key : shape.getValue()) {
                boolean wanted = shape.getKey().equals(kind),
                    given = params.has(key) && !params.get(key).isJsonNull();
                if (given && !wanted)
                    throw invalid(
                        "A "
                            + kind
                            + " annotation takes "
                            + describe(SHAPES.get(kind))
                            + ", not "
                            + key
                            + "."
                    );
                if (wanted && !given)
                    throw invalid("A " + kind + " annotation needs params." + key + ".");
            }
        }
        boolean hasText = params.has("text") && !params.get("text").isJsonNull();
        if (hasText && !kind.equals(Annotation.LABEL)) {
            throw invalid(
                "A "
                    + kind
                    + " annotation has no text; put a caption as a separate label annotation."
            );
        }
        String text = hasText ? text(params, "text") : "";
        if (
            text == null
            || text.codePointCount(0, text.length()) > MAX_ANNOTATION_TEXT
            || text.codePoints().anyMatch(c -> (Character.isISOControl(c) && c != '\n') || c == '§')
        ) {
            throw invalid(
                "params.text must be text of at most "
                    + MAX_ANNOTATION_TEXT
                    + " characters, without control characters other than new lines, or §."
            );
        }
        if (kind.equals(Annotation.LABEL) && text.isBlank())
            throw invalid("A label annotation needs params.text.");
        if (!kind.equals(Annotation.LABEL))
            text = null;
        String color = params.has("color") && !params.get("color").isJsonNull()
            ? text(params, "color")
            : DEFAULT_COLOR;
        if (color == null || !Annotation.COLORS.contains(color)) {
            throw invalid(
                "params.color must be one of " + String.join(", ", Annotation.COLORS) + "."
            );
        }
        int ttl = DEFAULT_TTL_SECONDS;
        if (params.has("ttl_seconds") && !params.get("ttl_seconds").isJsonNull()) {
            Integer given = Params.integer(params.get("ttl_seconds"));
            if (given == null || given < 1 || given > MAX_TTL_SECONDS) {
                throw invalid(
                    "params.ttl_seconds must be a whole number from 1 to " + MAX_TTL_SECONDS + "."
                );
            }
            ttl = given;
        }
        Instant expires = now.plus(Duration.ofSeconds(ttl));
        Annotation annotation = switch (kind) {
            case Annotation.BOX -> {
                int[] box;
                try {
                    box = Params.box(params, "box");
                } catch (ProtocolError wrong) {
                    throw invalid(wrong.getMessage());
                }
                String problem = outside(box, world);
                if (problem != null)
                    throw invalid("params.box is " + problem + ".");
                yield new Annotation(
                    id,
                    kind,
                    List.of(box[0], box[1], box[2], box[3], box[4], box[5]),
                    null,
                    null,
                    null,
                    text,
                    color,
                    expires
                );
            }
            case Annotation.LINE -> new Annotation(
                id,
                kind,
                null,
                point(params, "from", world),
                point(params, "to", world),
                null,
                text,
                color,
                expires
            );
            default -> new Annotation(
                id,
                kind,
                null,
                null,
                null,
                point(params, "at", world),
                text,
                color,
                expires
            );
        };
        int parts = AnnotationParts.of(annotation).size();
        if (parts > AnnotationParts.MAX_DISPLAYS) {
            List<Integer> box = annotation.box();
            throw new ProtocolError(
                "limit_exceeded",
                "This box needs more than "
                    + AnnotationParts.MAX_DISPLAYS
                    + " edge displays to draw (each edge takes one per chunk it crosses); "
                    + (box.get(3) - box.get(0) + 1)
                    + " × "
                    + (box.get(4) - box.get(1) + 1)
                    + " × "
                    + (box.get(5) - box.get(2) + 1)
                    + " blocks is too large."
            );
        }
        return annotation;
    }

    static Map<String, Object> tell(Players players, WorldAccess world, JsonObject params) {
        String text = Params.string(params, "text");
        if (
            text.isBlank()
            || text.codePointCount(0, text.length()) > MAX_TELL_TEXT
            || text.codePoints().anyMatch(c -> Character.isISOControl(c) || c == '§')
        ) {
            throw ProtocolError.invalidParams(
                "params.text must be 1 to "
                    + MAX_TELL_TEXT
                    + " characters without control characters or §."
            );
        }
        String player = Params.optionalString(params, "player");
        Teleport teleport = params.has("teleport") && !params.get("teleport").isJsonNull()
            ? teleport(params.get("teleport"))
            : null;
        Players.Told told = players.tell(world.name(), text, player, teleport);
        Map<String, Object> result = new LinkedHashMap<>();
        result.put("delivered", told.delivered());
        if (told.blocked())
            result.put("blocked", true);
        return result;
    }

    /** {@code {eye, yaw?, pitch?}}: eyes inside the world border, yaw within ±360 and pitch within ±90. */
    static Teleport teleport(JsonElement value) {
        if (!(value instanceof JsonObject teleport))
            throw ProtocolError.invalidParams("params.teleport must be {eye, yaw?, pitch?}.");
        double[] eye = numbers(teleport.get("eye"));
        if (eye == null)
            throw ProtocolError.invalidParams("params.teleport.eye must be [x, y, z].");
        if (
            Math.abs(eye[0]) > Commits.MAX_COORDINATE || Math.abs(eye[2]) > Commits.MAX_COORDINATE
        ) {
            throw ProtocolError.invalidParams(
                "params.teleport.eye is outside the world border (x and z within "
                    + Commits.MAX_COORDINATE
                    + ")."
            );
        }
        Float yaw = angle(teleport, "yaw", 360), pitch = angle(teleport, "pitch", 90);
        return new Teleport(eye[0], eye[1], eye[2], yaw, pitch);
    }

    private static Float angle(JsonObject teleport, String name, int limit) {
        JsonElement value = teleport.get(name);
        if (value == null || value.isJsonNull())
            return null;
        if (
            !(value instanceof JsonPrimitive primitive)
            || !primitive.isNumber()
            || !(Math.abs(primitive.getAsDouble()) <= limit)
        ) {
            throw ProtocolError.invalidParams(
                "params.teleport."
                    + name
                    + " must be a number from -"
                    + limit
                    + " to "
                    + limit
                    + "."
            );
        }
        return primitive.getAsFloat();
    }

    /** A point inside the world border whose y is from the world's lowest block to the top of its highest. */
    private static List<Double> point(JsonObject params, String name, WorldAccess world) {
        double[] point = numbers(params.get(name));
        if (point == null)
            throw invalid("params." + name + " must be [x, y, z].");
        if (
            Math.abs(point[0]) > Commits.MAX_COORDINATE
            || Math.abs(point[2]) > Commits.MAX_COORDINATE
            || point[1] < world.minY()
            || point[1] > world.maxY() + 1
        ) {
            throw invalid(
                "params."
                    + name
                    + " is outside the world (y "
                    + world.minY()
                    + " to "
                    + (world.maxY() + 1)
                    + ", x and z within "
                    + Commits.MAX_COORDINATE
                    + ")."
            );
        }
        return List.of(point[0], point[1], point[2]);
    }

    /** {@code [x, y, z]} of finite numbers, or null. */
    private static double[] numbers(JsonElement value) {
        if (value == null || !value.isJsonArray())
            return null;
        JsonArray array = value.getAsJsonArray();
        if (array.size() != 3)
            return null;
        double[] result = new double[3];
        for (int i = 0; i < 3; i++) {
            if (!(array.get(i) instanceof JsonPrimitive primitive) || !primitive.isNumber())
                return null;
            result[i] = primitive.getAsDouble();
            if (!Double.isFinite(result[i]))
                return null;
        }
        return result;
    }

    /** Why {@code box} is outside {@code world}, or null when it is inside. */
    private static String outside(int[] box, WorldAccess world) {
        if (box[1] < world.minY() || box[4] > world.maxY()) {
            return "outside the world height (" + world.minY() + " to " + world.maxY() + ")";
        }
        for (int i : new int[] {0, 2, 3, 5}) {
            if (Math.abs((long) box[i]) > Commits.MAX_COORDINATE) {
                return "outside the world border (x and z within " + Commits.MAX_COORDINATE + ")";
            }
        }
        return null;
    }

    private static String text(JsonObject params, String name) {
        JsonElement value = params.get(name);
        return value instanceof JsonPrimitive primitive && primitive.isString()
            ? primitive.getAsString()
            : null;
    }

    private static String describe(Set<String> keys) {
        return keys.size() == 1 ? keys.iterator().next() : "from and to";
    }

    private static ProtocolError invalid(String message) {
        return new ProtocolError("invalid_annotation", message);
    }

    private static Map<String, Object> list(List<?> items, int total) {
        Map<String, Object> result = new LinkedHashMap<>();
        result.put("items", items);
        result.put("total", total);
        return result;
    }
}
