package com.jhuanglululu.buildex.comm;

import java.time.Instant;
import java.time.temporal.ChronoUnit;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;

/**
 * A named box of a world. {@code name} is unique in it: of what a script saved on a worktree it is
 * {@code <name>+<worktree>}. {@code box} is {@code [x1, y1, z1, x2, y2, z2]}, lower corner first.
 * {@code tags} are the manual ones only; {@code color} is null when none was given;
 * {@code expires} is null for a permanent region; {@code source} is null for a region saved
 * before protocol 2. {@code script} and {@code branch} are set on script regions, {@code branch}
 * alone on a last change, and are null otherwise.
 */
public record Region(
    String name,
    List<Integer> box,
    List<String> tags,
    String color,
    String description,
    Instant expires,
    Source source,
    String script,
    String branch
) {
    /** Who made a region, which gives its automatic tags and its color when nothing else does. */
    public enum Source {
        PLAYER("orange"),
        AGENT("yellow"),
        SCRIPT("lime"),
        RUN("light_blue");

        private final String color;

        Source(String color) {
            this.color = color;
        }

        /** The name in {@code from_<id>} and in the regions file. */
        public String id() {
            return name().toLowerCase(Locale.ROOT);
        }

        static Source of(String id) {
            return valueOf(id.toUpperCase(Locale.ROOT));
        }
    }

    /** The name of the last change of {@code main}; a worktree's is this, a dot and the worktree. */
    public static final String LAST_CHANGE = "last_change";
    private static final int MAX_STEM = 25;
    private static final List<String> TAG_COLORS = List.of(
        "yellow",
        "lime",
        "cyan",
        "magenta",
        "light_blue",
        "orange",
        "pink",
        "red",
        "purple",
        "green"
    );

    /** Made from the history, not stored; it can only be shown and hidden. */
    public boolean isLastChange() {
        return source == Source.RUN;
    }

    /** The manual tags in the order given, then the automatic ones. */
    public List<String> allTags() {
        List<String> all = new ArrayList<>(tags);
        if (source != null)
            all.add("from_" + source.id());
        if (source == Source.SCRIPT)
            all.add(scriptTag(script));
        return all;
    }

    /** {@code script_<stem>}: the file name without its extension, lower case, other characters as {@code _}. */
    static String scriptTag(String script) {
        int dot = script.lastIndexOf('.');
        String stem = (dot > 0 ? script.substring(0, dot) : script)
            .toLowerCase(Locale.ROOT)
            .replaceAll("[^a-z0-9_-]", "_");
        return "script_" + stem.substring(0, Math.min(MAX_STEM, stem.length()));
    }

    /** The color given, else the one of the first manual tag, else the one of the source. */
    public String drawnColor() {
        if (color != null)
            return color;
        if (!tags.isEmpty())
            return TAG_COLORS.get(Math.floorMod(tags.getFirst().hashCode(), TAG_COLORS.size()));
        return source == null ? Source.PLAYER.color : source.color;
    }

    /** Whether the block is inside the box. */
    public boolean contains(int x, int y, int z) {
        return x >= box.get(0)
            && y >= box.get(1)
            && z >= box.get(2)
            && x <= box.get(3)
            && y <= box.get(4)
            && z <= box.get(5);
    }

    /** {@code {name, box, tags, color, description, expires?, script?, branch?}} as the protocol shows it. */
    public Map<String, Object> record() {
        Map<String, Object> record = new LinkedHashMap<>();
        record.put("name", name);
        record.put("box", box);
        record.put("tags", allTags());
        record.put("color", drawnColor());
        record.put("description", description);
        if (expires != null)
            record.put("expires", expires.truncatedTo(ChronoUnit.SECONDS).toString());
        if (script != null)
            record.put("script", script);
        if (branch != null)
            record.put("branch", branch);
        return record;
    }
}
