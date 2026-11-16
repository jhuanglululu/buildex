package com.jhuanglululu.buildex.fake;

import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import com.jhuanglululu.buildex.world.CellList;
import com.jhuanglululu.buildex.world.Change;
import com.jhuanglululu.buildex.world.Restore;
import com.jhuanglululu.buildex.world.SectionContent;
import com.jhuanglululu.buildex.world.SectionPos;
import com.jhuanglululu.buildex.world.WorldAccess;
import com.jhuanglululu.buildex.world.Write;
import com.jhuanglululu.buildex.world.WriteErrors;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.TreeMap;
import java.util.regex.Pattern;

/**
 * An in-memory world for running the protocol without Minecraft. Below y 0 it is stone, from y 0
 * up air, and plains everywhere. Any state of the form {@code minecraft:id[key=value,...]} is
 * accepted as written; block-entity data is kept as given on banners, heads, skulls, shelves and
 * chiseled bookshelves.
 */
public final class FakeWorld implements WorldAccess {
    private static final Pattern STATE = Pattern.compile("minecraft:[a-z0-9_./]+(\\[[a-z0-9_]+=[a-z0-9_]+(,[a-z0-9_]+=[a-z0-9_]+)*])?");
    private final String name;
    private final Map<Long, Cell> cells = new HashMap<>();

    private record Cell(String state, JsonObject data) {}

    public FakeWorld(String name) { this.name = name; }

    @Override public String name() { return name; }
    @Override public int minY() { return -64; }
    @Override public int maxY() { return 319; }

    private static long key(int x, int y, int z) {
        return ((long) (x + (1 << 25)) << 38) | ((long) (z + (1 << 25)) << 12) | (y + 2048L);
    }

    private Cell cell(int x, int y, int z) {
        Cell cell = cells.get(key(x, y, z));
        return cell != null ? cell : new Cell(y < 0 ? "minecraft:stone" : "minecraft:air", null);
    }

    public synchronized String stateAt(int x, int y, int z) { return cell(x, y, z).state; }

    /** Changes a block the way a player would, outside any commit. */
    public synchronized void set(int x, int y, int z, String state) { cells.put(key(x, y, z), new Cell(state, null)); }

    private static boolean takesData(String state) {
        String id = state.indexOf('[') < 0 ? state : state.substring(0, state.indexOf('['));
        return id.endsWith("_banner") || id.endsWith("_head") || id.endsWith("_skull") || id.endsWith("_shelf")
                || id.equals("minecraft:chiseled_bookshelf");
    }

    @Override public synchronized List<SectionContent> readSections(List<SectionPos> at) {
        List<SectionContent> result = new ArrayList<>(at.size());
        for (SectionPos position : at) {
            List<String> states = new ArrayList<>();
            Map<String, Integer> index = new HashMap<>();
            int[] values = new int[SectionContent.CELLS];
            TreeMap<Integer, JsonElement> data = new TreeMap<>();
            for (int i = 0; i < values.length; i++) {
                int x = position.x() * 16 + (i & 15), y = position.y() * 16 + (i >> 8), z = position.z() * 16 + ((i >> 4) & 15);
                Cell cell = cell(x, y, z);
                values[i] = index.computeIfAbsent(cell.state, state -> {
                    states.add(state);
                    return states.size() - 1;
                });
                if (cell.data != null) data.put(i, cell.data);
            }
            result.add(new SectionContent(states, values, List.of("minecraft:plains"), new int[SectionContent.QUARTS], data));
        }
        return result;
    }

    @Override public synchronized List<Change> write(Write write) {
        for (int i = 0; i < write.states().size(); i++) {
            if (!STATE.matcher(write.states().get(i)).matches()) throw WriteErrors.unknownState(write, i);
        }
        CellList list = write.cells();
        for (int i : write.data().keySet()) {
            if (!takesData(write.states().get(list.state(i)))) {
                throw WriteErrors.invalidData(list.position(i), "data is only taken by banners, heads, shelves and chiseled bookshelves.");
            }
        }
        CellList reads = write.reads();
        for (int i = 0; i < reads.size(); i++) {
            if (!stateAt(reads.x(i), reads.y(i), reads.z(i)).equals(write.states().get(reads.state(i)))) {
                throw WriteErrors.worldChanged(reads.position(i));
            }
        }
        List<Change> changes = new ArrayList<>();
        for (int i = 0; i < list.size(); i++) {
            int x = list.x(i), y = list.y(i), z = list.z(i);
            Cell before = cell(x, y, z);
            Cell after = new Cell(write.states().get(list.state(i)), write.data().get(i));
            if (before.equals(after)) continue;
            cells.put(key(x, y, z), after);
            changes.add(new Change(x, y, z, before.state, after.state, bytes(before.data), bytes(after.data)));
        }
        return changes;
    }

    @Override public synchronized Restore restore(List<Change> changes, int keepSkipped) {
        CellList restored = new CellList();
        List<Restore.Skipped> skipped = new ArrayList<>();
        int skippedTotal = 0;
        for (Change change : changes) {
            String current = stateAt(change.x(), change.y(), change.z());
            if (!current.equals(change.after())) {
                skippedTotal++;
                if (skipped.size() < keepSkipped) {
                    skipped.add(new Restore.Skipped(change.x(), change.y(), change.z(), change.after(), current));
                }
                continue;
            }
            JsonObject data = change.beforeEntity() == null ? null
                    : JsonParser.parseString(new String(change.beforeEntity(), StandardCharsets.UTF_8)).getAsJsonObject();
            cells.put(key(change.x(), change.y(), change.z()), new Cell(change.before(), data));
            restored.add(change.x(), change.y(), change.z(), 0);
        }
        return new Restore(restored, skipped, skippedTotal);
    }

    /** The data of the cell, or null; the world's whole block entity in a real world. */
    public synchronized JsonObject dataAt(int x, int y, int z) { return cell(x, y, z).data; }

    private static byte[] bytes(JsonObject data) { return data == null ? null : data.toString().getBytes(StandardCharsets.UTF_8); }

    @Override public String toString() { return "FakeWorld " + Objects.requireNonNull(name); }
}
