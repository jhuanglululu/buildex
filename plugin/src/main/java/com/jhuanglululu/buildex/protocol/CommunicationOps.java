package com.jhuanglululu.buildex.protocol;

import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonPrimitive;
import com.jhuanglululu.buildex.comm.Annotation;
import com.jhuanglululu.buildex.comm.Annotations;
import com.jhuanglululu.buildex.comm.Communication;
import com.jhuanglululu.buildex.comm.Players;
import com.jhuanglululu.buildex.comm.Region;
import com.jhuanglululu.buildex.comm.RegionTarget;
import com.jhuanglululu.buildex.comm.Regions;
import com.jhuanglululu.buildex.comm.Teleport;
import com.jhuanglululu.buildex.world.WorldAccess;
import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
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
    static final int MAX_SCRIPT = 255;
    static final int DEFAULT_TTL_SECONDS = 1_800;
    static final int MAX_TTL_SECONDS = 86_400;
    static final String DEFAULT_COLOR = "orange";
    private static final Map<String, Set<String>> SHAPES =
        Map.of(Annotation.LINE, Set.of("from", "to"), Annotation.LABEL, Set.of("at"));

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

    /** Puts a region with the CLI as its source, permanent unless {@code ttl_seconds} is given. */
    static Map<String, Object> regionPut(Regions regions, WorldAccess world, JsonObject params) {
        Regions.Draft draft = draft(params, world);
        Integer ttl = null;
        if (given(params, "ttl_seconds")) {
            ttl = Params.integer(params.get("ttl_seconds"));
            if (ttl == null)
                throw invalidRegion(
                    "params.ttl_seconds must be a whole number from 1 to "
                        + Regions.MAX_TTL_SECONDS
                        + "."
                );
        }
        return Map.of(
            "region",
            regions.put(world.name(), draft, ttl, Region.Source.AGENT).record()
        );
    }

    /** {@code {name, box, tags?, color?, description?}}; the values themselves are checked when the region is stored. */
    private static Regions.Draft draft(JsonObject params, WorldAccess world) {
        String name = Params.string(params, "name");
        Regions.checkName(name);
        int[] box = Params.box(params, "box");
        String problem = outside(box, world);
        if (problem != null)
            throw new ProtocolError("outside_world", "params.box is " + problem + ".");
        for (String key : List.of("color", "description")) {
            if (given(params, key) && text(params, key) == null)
                throw invalidRegion("params." + key + " must be a string.");
        }
        return new Regions.Draft(
            name,
            List.of(box[0], box[1], box[2], box[3], box[4], box[5]),
            given(params, "tags") ? tags(params, "tags") : null,
            text(params, "color"),
            text(params, "description")
        );
    }

    static Map<String, Object> regionTag(Regions regions, WorldAccess world, JsonObject params) {
        String name = Params.string(params, "name");
        List<String> add = given(params, "add") ? tags(params, "add") : List.of();
        List<String> remove = given(params, "remove") ? tags(params, "remove") : List.of();
        return Map.of("region", regions.tag(world.name(), name, add, remove).record());
    }

    static Map<String, Object> regionList(Regions regions, WorldAccess world, JsonObject params) {
        HistoryOps.Page page = HistoryOps.Page.of(params);
        List<String> tags = given(params, "tags") ? tags(params, "tags") : List.of();
        List<Region> all = tags.isEmpty()
            ? regions.list(world.name())
            : regions.find(world.name(), tags.stream().map(RegionTarget::tag).toList());
        return list(page.of(all).stream().map(Region::record).toList(), all.size());
    }

    static Map<String, Object> regionRemove(Regions regions, WorldAccess world, JsonObject params) {
        return Map.of("removed", regions.remove(world.name(), targets(params)));
    }

    /** {@code region_show} and {@code region_hide}: a rule per target for every player in the world. */
    static Map<String, Object> regionRule(
        Communication communication,
        WorldAccess world,
        boolean show,
        JsonObject params
    ) {
        List<RegionTarget> targets = targets(params);
        // Throws when a named region is not there, before any player gets a rule.
        communication.regions().find(world.name(), targets);
        return Map.of("players", communication.players().rule(world.name(), show, targets));
    }

    static Map<String, Object> regionSaveScript(
        Regions regions,
        WorldAccess world,
        String branch,
        JsonObject params
    ) {
        String script = Params.string(params, "script");
        if (
            script.isBlank()
            || script.length() > MAX_SCRIPT
            || script.codePoints().anyMatch(c -> Character.isISOControl(c) || c == '/')
        ) {
            throw ProtocolError.invalidParams(
                "params.script must be a file name of at most "
                    + MAX_SCRIPT
                    + " characters, without a folder."
            );
        }
        JsonArray given = Params.array(params, "regions");
        List<Regions.Draft> drafts = new ArrayList<>(given.size());
        for (int i = 0; i < given.size(); i++) {
            String at = "params.regions[" + i + "]";
            if (!(given.get(i) instanceof JsonObject region)) {
                throw ProtocolError.invalidParams(
                    at + " must be {name, box, tags?, color?, description?}."
                );
            }
            try {
                drafts.add(draft(region, world));
            } catch (ProtocolError wrong) {
                String message = wrong.getMessage();
                boolean param =
                    message.startsWith("params.") || message.startsWith("Missing params.");
                throw new ProtocolError(
                    wrong.code(),
                    param ? message.replaceFirst("params", at) : message
                );
            }
        }
        Regions.Saved saved = regions.saveScript(world.name(), script, branch, drafts);
        Map<String, Object> result = new LinkedHashMap<>();
        result.put("saved", saved.saved());
        result.put("removed", saved.removed());
        return result;
    }

    /** Exactly one of {@code names}, {@code tags} and {@code all: true}. */
    static List<RegionTarget> targets(JsonObject params) {
        boolean names = given(params, "names"),
            tags = given(params, "tags"),
            all = given(params, "all");
        if (
            all
            && !(params.get("all") instanceof JsonPrimitive flag
                && flag.isBoolean()
                && flag.getAsBoolean())
        ) {
            throw ProtocolError.invalidParams("params.all must be true when it is given.");
        }
        if ((names ? 1 : 0) + (tags ? 1 : 0) + (all ? 1 : 0) != 1) {
            throw ProtocolError.invalidParams(
                "Give exactly one of params.names, params.tags and params.all."
            );
        }
        if (all)
            return List.of(RegionTarget.ALL);
        List<String> values = names ? strings(params, "names") : tags(params, "tags");
        if (values == null || values.isEmpty()) {
            throw ProtocolError.invalidParams(
                "params." + (names ? "names" : "tags") + " must be a list of at least one string."
            );
        }
        if (values.size() > Regions.MAX_PER_BRANCH) {
            throw new ProtocolError(
                "limit_exceeded",
                "params."
                    + (names ? "names" : "tags")
                    + " has "
                    + values.size()
                    + " entries; give at most "
                    + Regions.MAX_PER_BRANCH
                    + "."
            );
        }
        return values.stream().map(names ? RegionTarget::name : RegionTarget::tag).toList();
    }

    private static boolean given(JsonObject params, String name) {
        return params.has(name) && !params.get(name).isJsonNull();
    }

    /** A list of tags, manual or automatic; anything else is {@code invalid_region}. */
    private static List<String> tags(JsonObject params, String name) {
        List<String> tags = strings(params, name);
        if (tags == null)
            throw invalidRegion("params." + name + " must be a list of tags.");
        tags.forEach(Regions::checkTag);
        return tags;
    }

    /** The list of strings, or null when the value is not that. */
    private static List<String> strings(JsonObject params, String name) {
        if (!(params.get(name) instanceof JsonArray array))
            return null;
        List<String> strings = new ArrayList<>(array.size());
        for (JsonElement each : array) {
            if (!(each instanceof JsonPrimitive primitive) || !primitive.isString())
                return null;
            strings.add(primitive.getAsString());
        }
        return strings;
    }

    private static ProtocolError invalidRegion(String message) {
        return new ProtocolError("invalid_region", message);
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
     * {@code invalid_annotation}.
     */
    static Annotation annotation(JsonObject params, WorldAccess world, Instant now) {
        String id = text(params, "id");
        if (id == null || !ANNOTATION_ID.matcher(id).matches()) {
            throw invalid("params.id must be 1 to 64 of A-Z, a-z, 0-9, _ and -.");
        }
        String kind = text(params, "kind");
        if ("box".equals(kind))
            throw invalid(
                "Annotations are lines and labels; put a box as a region, with region_put."
            );
        if (kind == null || !SHAPES.containsKey(kind))
            throw invalid("params.kind must be line or label.");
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
        return switch (kind) {
            case Annotation.LINE -> new Annotation(
                id,
                kind,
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
                point(params, "at", world),
                text,
                color,
                expires
            );
        };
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
        if (told.standing() != null)
            result.put("standing", told.standing());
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
