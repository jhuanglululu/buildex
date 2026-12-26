package com.jhuanglululu.buildex.comm;

import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import com.jhuanglululu.buildex.history.DiskHistory;
import com.jhuanglululu.buildex.protocol.Json;
import com.jhuanglululu.buildex.protocol.ProtocolError;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;
import java.util.function.BiConsumer;
import java.util.regex.Pattern;

/**
 * Named boxes per world, on disk under {@code root} or only in memory. One file per world,
 * {@code <world>/regions.json} {@code {"regions": [{name, box, description}]}}, written
 * atomically before memory changes, and read the first time the world is used. A file that
 * cannot be read is renamed to {@code regions.json.damaged}, named in a warning, and the world
 * starts with no regions. Safe to call from several threads.
 */
public final class Regions {
    /** A region as the protocol shows it: {@code box} is {@code [x1, y1, z1, x2, y2, z2]}, lower corner first. */
    public record Region(String name, List<Integer> box, String description) {}

    private static final Pattern NAME = Pattern.compile("[a-z0-9][a-z0-9_-]{0,31}");
    public static final int MAX_DESCRIPTION = 256;
    private final Path root;
    private final BiConsumer<String, Throwable> warn;
    private final Map<String, Map<String, Region>> worlds = new HashMap<>();

    /** {@code root} is null to keep regions in memory only. */
    public Regions(Path root, BiConsumer<String, Throwable> warn) {
        this.root = root;
        this.warn = warn;
    }

    /** Throws {@code invalid_region_name} unless {@code name} can name a region. */
    public static void checkName(String name) {
        if (name == null || !NAME.matcher(name).matches()) {
            throw new ProtocolError(
                "invalid_region_name",
                "Region name \""
                    + name
                    + "\" is not valid; use 1 to 32 of a-z, 0-9, _"
                    + " and -, starting with a letter or digit."
            );
        }
    }

    /** Whether {@code name} can name a region. */
    public static boolean validName(String name) {
        return name != null && NAME.matcher(name).matches();
    }

    /**
     * Stores the region, replacing one of the same name. {@code box} is lower corner first;
     * {@code description} null for none, stored as an empty text.
     */
    public synchronized Region put(String world, String name, int[] box, String description) {
        checkName(name);
        String text = description == null ? "" : description;
        if (
            text.codePointCount(0, text.length()) > MAX_DESCRIPTION
            || text.codePoints().anyMatch(Character::isISOControl)
        ) {
            throw new ProtocolError(
                "invalid_params",
                "params.description must be at most "
                    + MAX_DESCRIPTION
                    + " characters without control characters."
            );
        }
        Region region =
            new Region(name, List.of(box[0], box[1], box[2], box[3], box[4], box[5]), text);
        Map<String, Region> next = new TreeMap<>(of(world));
        next.put(name, region);
        save(world, next);
        return region;
    }

    /** The region, or null. */
    public synchronized Region get(String world, String name) {
        return of(world).get(name);
    }

    /** The world's regions, by name. */
    public synchronized List<Region> list(String world) {
        return new ArrayList<>(of(world).values());
    }

    /** Throws {@code region_not_found} when there is no such region. */
    public synchronized void remove(String world, String name) {
        Map<String, Region> next = new TreeMap<>(of(world));
        if (next.remove(name) == null) {
            throw new ProtocolError(
                "region_not_found",
                "Region \""
                    + name
                    + "\" not found in world "
                    + world
                    + ProtocolError.existing("regions", List.copyOf(next.keySet()))
            );
        }
        save(world, next);
    }

    private Path file(String world) {
        return root.resolve(DiskHistory.folderName(world)).resolve("regions.json");
    }

    /** Saves {@code regions} and then keeps them; a failed save changes nothing. */
    private void save(String world, Map<String, Region> regions) {
        if (root != null) {
            JsonArray items = new JsonArray();
            for (Region region : regions.values())
                items.add(Json.GSON.toJsonTree(region));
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

    private Map<String, Region> of(String world) {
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
                    regions.put(region.name(), region);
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
        String name = json.get("name").getAsString();
        if (!validName(name))
            throw new IllegalArgumentException("region name " + name);
        JsonArray box = json.getAsJsonArray("box");
        if (box.size() != 6)
            throw new IllegalArgumentException("box of " + name);
        List<Integer> corners = new ArrayList<>(6);
        for (JsonElement corner : box)
            corners.add(corner.getAsInt());
        JsonElement description = json.get("description");
        return new Region(
            name,
            List.copyOf(corners),
            description == null || description.isJsonNull() ? "" : description.getAsString()
        );
    }

    private void setAside(String world, Exception cause) {
        Path file = file(world), aside = file.resolveSibling("regions.json.damaged");
        try {
            Files.move(file, aside, java.nio.file.StandardCopyOption.REPLACE_EXISTING);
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
