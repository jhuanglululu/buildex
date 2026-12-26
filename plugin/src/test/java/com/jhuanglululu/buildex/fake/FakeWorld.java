package com.jhuanglululu.buildex.fake;

import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import com.jhuanglululu.buildex.protocol.ProtocolError;
import com.jhuanglululu.buildex.world.Block;
import com.jhuanglululu.buildex.world.Captured;
import com.jhuanglululu.buildex.world.CapturedEntity;
import com.jhuanglululu.buildex.world.CellList;
import com.jhuanglululu.buildex.world.Change;
import com.jhuanglululu.buildex.world.Prepared;
import com.jhuanglululu.buildex.world.Restore;
import com.jhuanglululu.buildex.world.SectionContent;
import com.jhuanglululu.buildex.world.SectionPos;
import com.jhuanglululu.buildex.world.SignData;
import com.jhuanglululu.buildex.world.StateLight;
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
 * chiseled bookshelves, and on signs after the checks a server makes ({@link SignData#parse}). Sections show it after a shown field {@code "powered": false}, as a
 * server shows written data after what the renderer draws. Captures give air no lighting and every
 * other state the lighting of stone; entities are records added with {@link #addEntity}.
 */
public final class FakeWorld implements WorldAccess {
    private static final Pattern STATE = Pattern.compile(
        "minecraft:[a-z0-9_./]+(\\[[a-z0-9_]+=[a-z0-9_]+(,[a-z0-9_]+=[a-z0-9_]+)*])?"
    );
    private final String name;
    private final Map<Long, Cell> cells = new HashMap<>();
    private final List<CapturedEntity> entities = new ArrayList<>();
    private static final StateLight AIR =
        new StateLight(1.0f, false, false, 0, 0, false, false, List.of());
    private static final StateLight OPAQUE = new StateLight(
        0.2f,
        true,
        true,
        15,
        0,
        false,
        false,
        List.of(new double[] {0, 0, 0, 1, 1, 1})
    );

    private record Cell(String state, JsonObject data) {}

    public FakeWorld(String name) {
        this.name = name;
    }

    @Override
    public String name() {
        return name;
    }
    @Override
    public int minY() {
        return -64;
    }
    @Override
    public int maxY() {
        return 319;
    }

    private static long key(int x, int y, int z) {
        return ((long) (x + (1 << 25)) << 38) | ((long) (z + (1 << 25)) << 12) | (y + 2048L);
    }

    private Cell cell(int x, int y, int z) {
        Cell cell = cells.get(key(x, y, z));
        return cell != null ? cell : new Cell(y < 0 ? "minecraft:stone" : "minecraft:air", null);
    }

    public synchronized String stateAt(int x, int y, int z) {
        return cell(x, y, z).state;
    }

    /** Changes a block the way a player would, outside any commit. */
    public synchronized void set(int x, int y, int z, String state) {
        set(x, y, z, state, null);
    }

    /** Changes a block and its data (null for none) the way a player would, for example filling a chest. */
    public synchronized void set(int x, int y, int z, String state, JsonObject data) {
        cells.put(key(x, y, z), new Cell(state, data == null ? null : data.deepCopy()));
    }

    private static boolean takesData(String state) {
        String id = state.indexOf('[') < 0 ? state : state.substring(0, state.indexOf('['));
        return id.endsWith("_banner")
            || id.endsWith("_head")
            || id.endsWith("_skull")
            || id.endsWith("_shelf")
            || id.equals("minecraft:chiseled_bookshelf")
            || SignData.isSign(id);
    }

    @Override
    public synchronized List<SectionContent> readSections(List<SectionPos> at) {
        List<SectionContent> result = new ArrayList<>(at.size());
        for (SectionPos position : at) {
            List<String> states = new ArrayList<>();
            Map<String, Integer> index = new HashMap<>();
            int[] values = new int[SectionContent.CELLS];
            TreeMap<Integer, JsonElement> data = new TreeMap<>();
            for (int i = 0; i < values.length; i++) {
                int x = position.x() * 16 + (i & 15),
                    y = position.y() * 16 + (i >> 8),
                    z = position.z() * 16 + ((i >> 4) & 15);
                Cell cell = cell(x, y, z);
                values[i] = index.computeIfAbsent(cell.state, state -> {
                    states.add(state);
                    return states.size() - 1;
                });
                if (cell.data != null)
                    data.put(i, shown(cell.data));
            }
            result.add(new SectionContent(
                states,
                values,
                List.of("minecraft:plains"),
                new int[SectionContent.QUARTS],
                data
            ));
        }
        return result;
    }

    @Override
    public synchronized Captured capture(List<SectionPos> at, int[] box) {
        List<CapturedEntity> inside = new ArrayList<>();
        for (CapturedEntity captured : entities) {
            JsonObject entity = captured.record();
            int x = (int) Math.floor(entity.get("x").getAsDouble()),
                y = (int) Math.floor(entity.get("y").getAsDouble());
            int z = (int) Math.floor(entity.get("z").getAsDouble());
            // As on a server, the entities of the chunks the sections are in.
            boolean listed = at.stream().anyMatch(p -> p.x() == x >> 4 && p.z() == z >> 4);
            if (
                listed
                && x >= box[0]
                && y >= box[1]
                && z >= box[2]
                && x <= box[3]
                && y <= box[4]
                && z <= box[5]
            ) {
                inside.add(new CapturedEntity(entity.deepCopy(), captured.mob(), captured.cells()));
            }
        }
        return new Captured(readSections(at), inside);
    }

    @Override
    public StateLight light(String state) {
        return state.equals("minecraft:air")
                || state.equals("minecraft:cave_air")
                || state.equals("minecraft:void_air")
            ? AIR
            : OPAQUE;
    }

    @Override
    public List<JsonObject> shown(List<Block> blocks) {
        return blocks.stream()
            .map(block -> block.data() == null ? null : shown(block.data()))
            .toList();
    }

    private static JsonObject shown(JsonObject written) {
        JsonObject result = new JsonObject();
        result.addProperty("powered", false);
        written.entrySet()
            .forEach(entry -> result.add(entry.getKey(), entry.getValue().deepCopy()));
        return result;
    }

    /** Adds a non-mob entity record whose only cell is its origin's; it needs numbers {@code x}, {@code y} and {@code z}, its origin. */
    public synchronized void addEntity(JsonObject record) {
        int x = (int) Math.floor(record.get("x").getAsDouble()),
            y = (int) Math.floor(record.get("y").getAsDouble());
        int z = (int) Math.floor(record.get("z").getAsDouble());
        addEntity(record, false, new CapturedEntity.Cells(x, y, z, x, y, z));
    }

    /** Adds an entity record, as {@link #addEntity(JsonObject)}, with whether it is a mob and its cells. */
    public synchronized void addEntity(JsonObject record, boolean mob, CapturedEntity.Cells cells) {
        entities.add(new CapturedEntity(record.deepCopy(), mob, cells));
    }

    @Override
    public Prepared prepare(Write write) {
        for (int i = 0; i < write.states().size(); i++) {
            if (!STATE.matcher(write.states().get(i)).matches())
                throw WriteErrors.unknownState(write, i);
        }
        CellList list = write.cells();
        for (int i : write.data().keySet()) {
            if (!takesData(write.states().get(list.state(i)))) {
                throw WriteErrors.invalidData(
                    list.position(i),
                    "data is only taken by banners, heads, shelves, chiseled bookshelves and signs."
                );
            }
            if (SignData.isSign(write.states().get(list.state(i)))) {
                try {
                    SignData.parse(write.data().get(i));
                } catch (ProtocolError invalid) {
                    throw WriteErrors.invalidData(list.position(i), invalid.getMessage());
                }
            }
        }
        List<Block> blocks = new ArrayList<>(list.size());
        for (int i = 0; i < list.size(); i++)
            blocks.add(new Block(write.states().get(list.state(i)), write.data().get(i)));
        return new Prepared(write.states(), blocks);
    }

    @Override
    public synchronized List<Change> write(Write write) {
        prepare(write);
        CellList list = write.cells();
        CellList reads = write.reads();
        for (int i = 0; i < reads.size(); i++) {
            if (
                !stateAt(reads.x(i), reads.y(i), reads.z(i)).equals(
                    write.states().get(reads.state(i))
                )
            ) {
                throw WriteErrors.worldChanged(reads.position(i));
            }
        }
        List<Change> changes = new ArrayList<>();
        for (int i = 0; i < list.size(); i++) {
            int x = list.x(i), y = list.y(i), z = list.z(i);
            Cell before = cell(x, y, z);
            Cell after = new Cell(write.states().get(list.state(i)), write.data().get(i));
            if (before.equals(after))
                continue;
            cells.put(key(x, y, z), after);
            changes.add(new Change(
                x,
                y,
                z,
                before.state,
                after.state,
                bytes(before.data),
                bytes(after.data)
            ));
        }
        return changes;
    }

    @Override
    public synchronized List<Restore.Result> restore(List<Restore.Move> moves, boolean keep) {
        List<Restore.Result> results = new ArrayList<>(moves.size());
        for (Restore.Move move : moves) {
            Cell current = cell(move.x(), move.y(), move.z());
            Restore.Outcome outcome = current.state.equals(move.expect())
                ? Restore.Outcome.RESTORED
                : current.state.equals(move.target())
                    ? Restore.Outcome.UNCHANGED
                    : keep ? Restore.Outcome.SKIPPED : Restore.Outcome.OVERRIDDEN;
            results.add(new Restore.Result(
                outcome,
                current.state,
                outcome == Restore.Outcome.SKIPPED ? null : bytes(current.data)
            ));
            if (outcome != Restore.Outcome.RESTORED && outcome != Restore.Outcome.OVERRIDDEN)
                continue;
            JsonObject data = move.targetEntity() == null
                ? null
                : JsonParser.parseString(new String(move.targetEntity(), StandardCharsets.UTF_8))
                    .getAsJsonObject();
            cells.put(key(move.x(), move.y(), move.z()), new Cell(move.target(), data));
        }
        return results;
    }

    /** The data of the cell, or null; the world's whole block entity in a real world. */
    public synchronized JsonObject dataAt(int x, int y, int z) {
        return cell(x, y, z).data;
    }

    private static byte[] bytes(JsonObject data) {
        return data == null ? null : data.toString().getBytes(StandardCharsets.UTF_8);
    }

    @Override
    public String toString() {
        return "FakeWorld " + Objects.requireNonNull(name);
    }
}
