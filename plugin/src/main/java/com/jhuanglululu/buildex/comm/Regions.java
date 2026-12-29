package com.jhuanglululu.buildex.comm;

import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import com.jhuanglululu.buildex.history.DiskHistory;
import com.jhuanglululu.buildex.protocol.Json;
import com.jhuanglululu.buildex.protocol.ProtocolError;
import com.jhuanglululu.buildex.worktree.Worktrees;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.time.Instant;
import java.util.ArrayList;
import java.util.Collection;
import java.util.Comparator;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Set;
import java.util.TreeMap;
import java.util.function.BiConsumer;
import java.util.function.Function;
import java.util.function.Predicate;
import java.util.function.Supplier;
import java.util.regex.Pattern;

/**
 * The regions of every world: the stored ones, on disk under {@code root} or only in memory, and
 * the last changes, which are read from the history each time. One file per world,
 * {@code <world>/regions.json} {@code {"regions": [{name, box, tags, color, description, expires,
 * source, script, branch}]}}, of which files written before protocol 2 have only name, box and
 * description. What a script saved on a worktree is stored as {@code <name>+<worktree>}, so each
 * branch has its own region of a name; earlier versions wrote just the name, and the rest is added
 * when it is read. The file is written atomically before memory changes, and read the first time
 * the world is used. A file that cannot be read is renamed to {@code regions.json.damaged}, named
 * in a warning, and the world starts with no regions. An expired region is gone from every answer
 * at once and from the file at the next change. Safe to call from several threads, but not from
 * the server thread, since files may be read and written.
 */
public final class Regions {
    /** A region to store, without what its source adds; {@code tags}, {@code color} and {@code description} null when not given. */
    public record Draft(
        String name,
        List<Integer> box,
        List<String> tags,
        String color,
        String description
    ) {}

    /** What {@link #saveScript} did: the full names stored, in the order given, and the names gone, sorted. */
    public record Saved(List<String> saved, List<String> removed) {}

    public static final int MAX_PER_BRANCH = 1_024;
    public static final int MAX_TAGS = 16;
    public static final int MAX_DESCRIPTION = 256;
    public static final int MAX_TTL_SECONDS = 86_400;
    private static final Pattern NAME = Pattern.compile("[a-z0-9][a-z0-9_.:-]{0,63}");
    private static final Pattern TAG = Pattern.compile("[a-z0-9][a-z0-9_:-]{0,31}");
    private final Path root;
    private final Supplier<Instant> clock;
    private final Function<String, List<Region>> lastChanges;
    private final BiConsumer<String, Throwable> warn;
    private final Map<String, Map<String, Region>> worlds = new HashMap<>();

    /** {@code root} is null to keep regions in memory only; {@code lastChanges} gives a world's {@link LastChanges}. */
    public Regions(
        Path root,
        Supplier<Instant> clock,
        Function<String, List<Region>> lastChanges,
        BiConsumer<String, Throwable> warn
    ) {
        this.root = root;
        this.clock = clock;
        this.lastChanges = lastChanges;
        this.warn = warn;
    }

    /** What a region saved on {@code branch} has after its name: nothing on {@code main}, else a {@code +}, which no name holds, and the worktree. */
    private static String suffix(String branch) {
        return branch.equals(Worktrees.MAIN) ? "" : "+" + branch;
    }

    /** Whether {@code name} is one of the names kept for last changes. */
    public static boolean reservedName(String name) {
        return name.equals(Region.LAST_CHANGE) || name.startsWith(Region.LAST_CHANGE + ".");
    }

    /** Whether {@code name} can name a stored region. */
    public static boolean validName(String name) {
        return name != null && NAME.matcher(name).matches() && !reservedName(name);
    }

    /** Throws {@code invalid_region_name} unless {@code name} can name a stored region. */
    public static void checkName(String name) {
        if (validName(name))
            return;
        throw new ProtocolError(
            "invalid_region_name",
            name != null && reservedName(name)
                ? "Region name \""
                    + name
                    + "\" is reserved for the last change of a branch; choose another name."
                : "Region name \""
                    + name
                    + "\" is not valid; use 1 to 64 of a-z, 0-9, _, -, . and :, starting with a letter or digit."
        );
    }

    /** Whether {@code tag} has the form of a tag, manual or automatic. */
    public static boolean validTag(String tag) {
        return TAG.matcher(tag).matches();
    }

    /** Whether {@code tag} is of the kind only Buildex sets. */
    public static boolean automaticTag(String tag) {
        return tag.startsWith("from_") || tag.startsWith("script_");
    }

    /** Throws {@code invalid_region} unless {@code tag} has the form of a tag, manual or automatic. */
    public static void checkTag(String tag) {
        if (!validTag(tag)) {
            throw invalid(
                "Tag \""
                    + tag
                    + "\" is not valid; use 1 to 32 of a-z, 0-9, _, - and :, starting with a letter or digit."
            );
        }
    }

    private static void checkManualTag(String tag) {
        checkTag(tag);
        if (automaticTag(tag))
            throw invalid(
                "Tag \""
                    + tag
                    + "\" is set by Buildex; use a tag that does not start with from_ or script_."
            );
    }

    private static void check(Draft draft) {
        checkName(draft.name());
        if (draft.tags() != null) {
            Set<String> seen = new HashSet<>();
            for (String tag : draft.tags()) {
                checkManualTag(tag);
                if (!seen.add(tag))
                    throw invalid("Tag \"" + tag + "\" is given twice; give each tag once.");
            }
            checkTagCount(draft.name(), draft.tags().size());
        }
        if (draft.color() != null && !Annotation.COLORS.contains(draft.color())) {
            throw invalid(
                "Color \""
                    + draft.color()
                    + "\" is not a dye; use one of "
                    + String.join(", ", Annotation.COLORS)
                    + "."
            );
        }
        String text = draft.description();
        if (
            text != null
            && (text.codePointCount(0, text.length()) > MAX_DESCRIPTION
                || text.codePoints().anyMatch(Character::isISOControl))
        ) {
            throw invalid(
                "The description of region \""
                    + draft.name()
                    + "\" must be at most "
                    + MAX_DESCRIPTION
                    + " characters without control characters."
            );
        }
    }

    private static void checkTagCount(String name, int tags) {
        if (tags > MAX_TAGS)
            throw invalid(
                "Region \""
                    + name
                    + "\" would have "
                    + tags
                    + " tags; give it at most "
                    + MAX_TAGS
                    + "."
            );
    }

    private static ProtocolError invalid(String message) {
        return new ProtocolError("invalid_region", message);
    }

    /** Counts what is stored under plain names for {@code main}, and for a worktree what scripts saved on it. */
    private static void checkCount(String world, String branch, Collection<Region> regions) {
        String suffix = suffix(branch);
        long count = regions.stream()
            .map(Region::name)
            .filter(name -> suffix.isEmpty() ? !name.contains("+") : name.endsWith(suffix))
            .count();
        if (count > MAX_PER_BRANCH) {
            throw new ProtocolError(
                "region_limit",
                "World "
                    + world
                    + " would have "
                    + count
                    + " regions on "
                    + branch
                    + "; a branch can hold "
                    + MAX_PER_BRANCH
                    + ", so remove some first."
            );
        }
    }

    /**
     * Stores the region, replacing one of the same name but keeping its tags, color and
     * description where the draft gives none. {@code ttlSeconds} is null for a permanent one.
     */
    public synchronized Region put(
        String world,
        Draft draft,
        Integer ttlSeconds,
        Region.Source source
    ) {
        check(draft);
        if (ttlSeconds != null && (ttlSeconds < 1 || ttlSeconds > MAX_TTL_SECONDS)) {
            throw invalid(
                "The time to live must be 1 to "
                    + MAX_TTL_SECONDS
                    + " seconds; found "
                    + ttlSeconds
                    + "."
            );
        }
        Map<String, Region> next = live(world);
        Region old = next.get(draft.name());
        Region region = new Region(
            draft.name(),
            List.copyOf(draft.box()),
            draft.tags() != null ? List.copyOf(draft.tags()) : old != null ? old.tags() : List.of(),
            draft.color() != null ? draft.color() : old != null ? old.color() : null,
            draft.description() != null
                ? draft.description()
                : old != null ? old.description() : "",
            ttlSeconds == null ? null : clock.get().plusSeconds(ttlSeconds),
            source,
            null,
            null
        );
        next.put(region.name(), region);
        checkCount(world, Worktrees.MAIN, next.values());
        save(world, next);
        return region;
    }

    /** Adds and then removes manual tags of a stored region; tags already there or not there are passed over. */
    public Region tag(String world, String name, List<String> add, List<String> remove) {
        add.forEach(Regions::checkManualTag);
        remove.forEach(Regions::checkManualTag);
        Region found = find(world, List.of(RegionTarget.name(name))).getFirst();
        if (found.isLastChange())
            throw reserved(name);
        synchronized (this) {
            Map<String, Region> next = live(world);
            Region old = next.get(name);
            if (old == null)
                throw notFound(world, name, next.values());
            Set<String> tags = new LinkedHashSet<>(old.tags());
            tags.addAll(add);
            remove.forEach(tags::remove);
            checkTagCount(name, tags.size());
            Region region = new Region(
                name,
                old.box(),
                List.copyOf(tags),
                old.color(),
                old.description(),
                old.expires(),
                old.source(),
                old.script(),
                old.branch()
            );
            next.put(name, region);
            save(world, next);
            return region;
        }
    }

    /** The region, stored or a last change, or null. */
    public Region get(String world, String name) {
        return list(world).stream()
            .filter(region -> region.name().equals(name))
            .findFirst()
            .orElse(null);
    }

    /** The world's stored regions and last changes, by name. */
    public List<Region> list(String world) {
        List<Region> all = new ArrayList<>(lastChanges.apply(world));
        all.addAll(live(world).values());
        all.sort(Comparator.comparing(Region::name));
        return all;
    }

    /**
     * The regions any of {@code targets} matches, by name. Throws {@code region_not_found} when a
     * target names a region that is not there; a tag no region has matches nothing.
     */
    public List<Region> find(String world, List<RegionTarget> targets) {
        List<Region> all = list(world);
        for (RegionTarget target : targets) {
            if (
                target.kind() == RegionTarget.Kind.NAME && all.stream().noneMatch(target::matches)
            ) {
                throw notFound(world, target.value(), all);
            }
        }
        return all.stream()
            .filter(region -> targets.stream().anyMatch(target -> target.matches(region)))
            .toList();
    }

    /**
     * Removes the stored regions {@code targets} match and returns their names, sorted. A last
     * change is {@code region_reserved} by name, and passed over by tag and by all.
     */
    public List<String> remove(String world, List<RegionTarget> targets) {
        List<Region> found = find(world, targets);
        for (Region region : found) {
            if (region.isLastChange() && targets.contains(RegionTarget.name(region.name())))
                throw reserved(region.name());
        }
        return removeIf(
            world,
            region -> targets.stream().anyMatch(target -> target.matches(region))
        );
    }

    /** Removes the regions scripts saved on {@code branch}, when the worktree is removed. */
    public void removeBranch(String world, String branch) {
        removeIf(
            world,
            region -> region.source() == Region.Source.SCRIPT && branch.equals(region.branch())
        );
    }

    private synchronized List<String> removeIf(String world, Predicate<Region> gone) {
        Map<String, Region> next = live(world);
        List<String> removed = next.values().stream().filter(gone).map(Region::name).toList();
        if (removed.isEmpty())
            return removed;
        removed.forEach(next::remove);
        save(world, next);
        return removed;
    }

    /**
     * Replaces, in one step, every region {@code script} saved on {@code branch} with
     * {@code drafts}, and leaves what it saved on other branches. A name that is anyone else's,
     * on the branch or under the plain name, is {@code region_name_taken}, and nothing changes.
     */
    public synchronized Saved saveScript(
        String world,
        String script,
        String branch,
        List<Draft> drafts
    ) {
        Set<String> names = new LinkedHashSet<>();
        for (Draft draft : drafts) {
            check(draft);
            if (!names.add(draft.name()))
                throw invalid(
                    "Region \"" + draft.name() + "\" is saved twice; give each region its own name."
                );
        }
        String suffix = suffix(branch);
        Map<String, Region> next = live(world);
        for (String name : names) {
            // On main these are the same one.
            for (String full : List.of(name, name + suffix)) {
                Region taken = next.get(full);
                if (
                    taken != null
                    && !(taken.source() == Region.Source.SCRIPT && script.equals(taken.script()))
                ) {
                    throw new ProtocolError(
                        "region_name_taken",
                        "Region name \""
                            + full
                            + "\" is taken by a region "
                            + owner(taken)
                            + "; save it under another name, or remove that region first."
                    );
                }
            }
        }
        List<String> before = next.values().stream()
            .filter(
                region -> region.source() == Region.Source.SCRIPT
                    && script.equals(region.script())
                    && branch.equals(region.branch())
            )
            .map(Region::name)
            .toList();
        before.forEach(next::remove);
        List<String> saved = names.stream().map(name -> name + suffix).toList();
        for (Draft draft : drafts) {
            String full = draft.name() + suffix;
            next.put(
                full,
                new Region(
                    full,
                    List.copyOf(draft.box()),
                    draft.tags() == null ? List.of() : List.copyOf(draft.tags()),
                    draft.color(),
                    draft.description() == null ? "" : draft.description(),
                    null,
                    Region.Source.SCRIPT,
                    script,
                    branch
                )
            );
        }
        checkCount(world, branch, next.values());
        if (!before.isEmpty() || !drafts.isEmpty())
            save(world, next);
        return new Saved(saved, before.stream().filter(name -> !saved.contains(name)).toList());
    }

    private static String owner(Region region) {
        return switch (region.source()) {
            case PLAYER -> "a player put in game";
            case AGENT -> "put with the CLI";
            case SCRIPT -> "saved by the script " + region.script();
            case null, default -> "from before regions had an owner";
        };
    }

    private static ProtocolError notFound(String world, String name, Collection<Region> all) {
        return new ProtocolError(
            "region_not_found",
            "Region \""
                + name
                + "\" not found in world "
                + world
                + ProtocolError.existing("regions", all.stream().map(Region::name).toList())
        );
    }

    private static ProtocolError reserved(String name) {
        return new ProtocolError(
            "region_reserved",
            "Region \""
                + name
                + "\" is the last change of a branch, which follows the history; it can only be shown or hidden."
        );
    }

    private Path file(String world) {
        return root.resolve(DiskHistory.folderName(world)).resolve("regions.json");
    }

    /** A copy of the world's stored regions without the expired ones, by name. */
    private synchronized Map<String, Region> live(String world) {
        Map<String, Region> regions = new TreeMap<>(of(world));
        Instant now = clock.get();
        regions.values()
            .removeIf(region -> region.expires() != null && !region.expires().isAfter(now));
        return regions;
    }

    /** Saves {@code regions} and then keeps them; a failed save changes nothing. */
    private synchronized void save(String world, Map<String, Region> regions) {
        if (root != null) {
            JsonArray items = new JsonArray();
            for (Region region : regions.values())
                items.add(Json.GSON.toJsonTree(stored(region)));
            JsonObject file = new JsonObject();
            file.add("regions", items);
            try {
                DiskHistory.writeAtomically(
                    file(world),
                    (Json.GSON.toJson(file) + "\n").getBytes(StandardCharsets.UTF_8)
                );
            } catch (IOException failure) {
                warn.accept(
                    "Could not save the regions of world " + world + " to " + file(world),
                    failure
                );
                throw new ProtocolError(
                    "write_failed",
                    "The regions could not be saved; nothing was changed. See the server log."
                );
            }
        }
        worlds.put(world, regions);
    }

    private static Map<String, Object> stored(Region region) {
        Map<String, Object> json = new LinkedHashMap<>();
        json.put("name", region.name());
        json.put("box", region.box());
        json.put("tags", region.tags());
        json.put("color", region.color());
        json.put("description", region.description());
        json.put("expires", region.expires() == null ? null : region.expires().toString());
        json.put("source", region.source() == null ? null : region.source().id());
        json.put("script", region.script());
        json.put("branch", region.branch());
        json.values().removeIf(Objects::isNull);
        return json;
    }

    private synchronized Map<String, Region> of(String world) {
        Map<String, Region> regions = worlds.get(world);
        if (regions != null)
            return regions;
        regions = new TreeMap<>();
        if (root != null && Files.exists(file(world))) {
            try {
                JsonObject json = JsonParser
                    .parseString(Files.readString(file(world), StandardCharsets.UTF_8))
                    .getAsJsonObject();
                for (JsonElement each : json.getAsJsonArray("regions")) {
                    Region region = read(each.getAsJsonObject());
                    if (reservedName(region.name())) {
                        // Allowed before protocol 2.
                        warn.accept(
                            "Region \""
                                + region.name()
                                + "\" of world "
                                + world
                                + " is left out, since that name is now the last"
                                + " change of a branch; its box was "
                                + region.box(),
                            null
                        );
                    } else {
                        regions.put(region.name(), region);
                    }
                }
            } catch (IOException | RuntimeException damaged) {
                regions = new TreeMap<>();
                setAside(world, damaged);
            }
        }
        worlds.put(world, regions);
        return regions;
    }

    private static Region read(JsonObject json) {
        String source = text(json, "source"),
            script = text(json, "script"),
            branch = text(json, "branch");
        String name = json.get("name").getAsString();
        boolean ofScript = Region.Source.SCRIPT.id().equals(source);
        if (ofScript && (script == null || branch == null))
            throw new IllegalArgumentException("script of " + name);
        String suffix = ofScript ? suffix(branch) : "";
        // Earlier versions wrote only the plain name.
        String plain =
            name.endsWith(suffix) ? name.substring(0, name.length() - suffix.length()) : name;
        if (!NAME.matcher(plain).matches())
            throw new IllegalArgumentException("region name " + name);
        JsonArray box = json.getAsJsonArray("box");
        if (box.size() != 6)
            throw new IllegalArgumentException("box of " + name);
        List<Integer> corners = new ArrayList<>(6);
        for (JsonElement corner : box)
            corners.add(corner.getAsInt());
        List<String> tags = new ArrayList<>();
        if (json.has("tags"))
            json.getAsJsonArray("tags").forEach(tag -> tags.add(tag.getAsString()));
        String color = text(json, "color"),
            description = text(json, "description"),
            expires = text(json, "expires");
        if (color != null && !Annotation.COLORS.contains(color))
            throw new IllegalArgumentException("color of " + name);
        return new Region(
            plain + suffix,
            List.copyOf(corners),
            List.copyOf(tags),
            color,
            description == null ? "" : description,
            expires == null ? null : Instant.parse(expires),
            source == null ? null : Region.Source.of(source),
            script,
            branch
        );
    }

    /** Null when absent or null. */
    private static String text(JsonObject json, String key) {
        JsonElement value = json.get(key);
        return value == null || value.isJsonNull() ? null : value.getAsString();
    }

    private void setAside(String world, Exception cause) {
        Path file = file(world), aside = file.resolveSibling("regions.json.damaged");
        try {
            Files.move(file, aside, StandardCopyOption.REPLACE_EXISTING);
            warn.accept(
                "The regions of world "
                    + world
                    + " could not be read; the file was moved to "
                    + aside,
                cause
            );
        } catch (IOException failure) {
            warn.accept("The regions of world " + world + " could not be read from " + file, cause);
        }
    }
}
