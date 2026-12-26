package com.jhuanglululu.buildex.protocol;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;

import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import com.jhuanglululu.buildex.fake.FakeWorld;
import com.jhuanglululu.buildex.history.MemoryHistory;
import com.jhuanglululu.buildex.worktree.Worktrees;
import com.jhuanglululu.buildex.world.CapturedEntity;
import com.jhuanglululu.buildex.world.CellList;
import com.jhuanglululu.buildex.world.SectionPos;
import java.nio.charset.StandardCharsets;
import java.time.Instant;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import org.junit.jupiter.api.Test;

/** {@code capture} over the in-memory world: which sections, which frames, which states. */
class CaptureTest {
    private static final String AIR = "minecraft:air",
        DIRT = "minecraft:dirt",
        STONE = "minecraft:stone";
    private final FakeWorld main = new FakeWorld("world");
    private final MemoryHistory history = new MemoryHistory(200);
    private final Worktrees worktrees = new Worktrees(null, history, (problem, cause) -> {
        throw new AssertionError(problem, cause);
    });

    private static JsonObject json(String text) {
        return JsonParser.parseString(text).getAsJsonObject();
    }

    private Captures.Result capture(String branch, String box, String have) {
        return Captures.capture(
            Branches.view(worktrees, main, branch),
            branch,
            json("{\"box\":" + box + ",\"have\":" + have + "}"),
            Instant.parse("2026-11-16T06:31:00.750Z"),
            "26.3"
        );
    }

    private static JsonObject reply(Captures.Result result) {
        return Json.GSON.toJsonTree(result.reply()).getAsJsonObject();
    }

    /** The hash of every section in the manifest, by position. */
    private static String hashAt(Captures.Result result, int sx, int sy, int sz) {
        for (JsonElement entry : reply(result).getAsJsonArray("sections")) {
            if (
                entry
                    .getAsJsonObject()
                    .get("at")
                    .equals(JsonParser.parseString("[" + sx + "," + sy + "," + sz + "]"))
            ) {
                return entry.getAsJsonObject().get("hash").getAsString();
            }
        }
        throw new AssertionError("no section " + sx + ", " + sy + ", " + sz);
    }

    private static List<String> frameHashes(Captures.Result result) {
        List<String> hashes = new ArrayList<>();
        for (byte[] frame : result.frames())
            hashes.add(new String(frame, 0, 32, StandardCharsets.US_ASCII));
        return hashes;
    }

    private void commit(String branch, String state, int x, int y, int z) {
        CellList cells = new CellList();
        cells.add(x, y, z, 0);
        WorktreeOps.commit(
            worktrees,
            history,
            main,
            new CommitRequest(
                branch,
                UUID.randomUUID().toString(),
                "run",
                "a.py",
                List.of(0, 0, 0),
                List.of(state),
                cells,
                Map.of(),
                new CellList()
            ),
            () -> Instant.EPOCH
        );
    }

    @Test
    void aSectionTheWorktreeNeverWroteHasOneHashInEveryCaptureAndRead() {
        worktrees.create("world", "w");
        main.set(20, 70, 0, DIRT);
        commit("w", STONE, 0, 70, 0);
        Captures.Result onMain = capture("main", "[0,70,0,31,70,0]", "[]");
        Captures.Result onWorktree = capture("w", "[0,70,0,31,70,0]", "[]");
        String read = SectionBytes
            .encode(main.readSections(List.of(new SectionPos(1, 4, 0))).getFirst())
            .hash();
        assertEquals(read, hashAt(onMain, 1, 4, 0));
        assertEquals(read, hashAt(onWorktree, 1, 4, 0));
        assertNotEquals(hashAt(onMain, 0, 4, 0), hashAt(onWorktree, 0, 4, 0));
    }

    /** Sections 0 and 2 along x are all air, section 1 holds dirt; one entity is in the box, two are not. */
    private void airDirtAir() {
        main.set(20, 70, 0, DIRT);
        main.addEntity(json("{\"id\":\"b\",\"x\":5.5,\"y\":70.25,\"z\":0.5}"));
        main.addEntity(json("{\"id\":\"a\",\"x\":40,\"y\":64,\"z\":0}"));
        main.addEntity(json("{\"id\":\"c\",\"x\":5,\"y\":90,\"z\":0}"));
        main.addEntity(json("{\"id\":\"d\",\"x\":100,\"y\":70,\"z\":0}"));
    }

    @Test
    void eachMissingHashIsSentOnceInOrderOfFirstAppearanceWithTheEntitiesLast() {
        airDirtAir();
        Captures.Result result = capture("main", "[0,64,0,47,79,0]", "[]");
        JsonObject reply = reply(result);
        assertEquals(
            JsonParser.parseString("[[0,4,0],[1,4,0],[2,4,0]]"),
            JsonParser.parseString(Arrays.toString(
                reply
                    .getAsJsonArray("sections")
                    .asList()
                    .stream()
                    .map(entry -> entry.getAsJsonObject().get("at"))
                    .toArray()
            ))
        );
        String air = hashAt(result, 0, 4, 0), dirt = hashAt(result, 1, 4, 0);
        assertEquals(air, hashAt(result, 2, 4, 0));
        String entities = reply.get("entities").getAsString();
        assertEquals(List.of(air, dirt, entities), frameHashes(result));
        assertEquals(3, reply.get("sent").getAsInt());
        // The records whose origin is in the box, sorted by id.
        byte[] last = result.frames().get(2);
        assertEquals(
            JsonParser
                .parseString(
                    "[{\"id\":\"a\",\"x\":40,\"y\":64,\"z\":0},{\"id\":\"b\",\"x\":5.5,\"y\":70.25,\"z\":0.5}]"
                ),
            JsonParser.parseString(new String(last, 32, last.length - 32, StandardCharsets.UTF_8))
        );
        assertEquals("2026-11-16T06:31:00Z", reply.get("captured_at").getAsString());
    }

    @Test
    void haveLeavesOutExactlyTheListedSectionsAndEntities() {
        airDirtAir();
        Captures.Result first = capture("main", "[0,64,0,47,79,0]", "[]");
        String air = hashAt(first, 0, 4, 0),
            dirt = hashAt(first, 1, 4, 0),
            entities = reply(first).get("entities").getAsString();

        Captures.Result withAir =
            capture("main", "[0,64,0,47,79,0]", "[\"" + air + "\",\"" + "0".repeat(32) + "\"]");
        assertEquals(List.of(dirt, entities), frameHashes(withAir));
        Captures.Result withEntities =
            capture("main", "[0,64,0,47,79,0]", "[\"" + entities + "\",\"" + dirt + "\"]");
        assertEquals(List.of(air), frameHashes(withEntities));
        assertEquals(1, reply(withEntities).get("sent").getAsInt());
        // The manifest still lists everything.
        assertEquals(3, reply(withEntities).getAsJsonArray("sections").size());
        assertEquals(entities, reply(withEntities).get("entities").getAsString());
    }

    /** The ids in the capture's entities frame, in order; empty when it has none. */
    private static List<String> entityIds(Captures.Result result) {
        JsonObject reply = reply(result);
        if (!reply.has("entities"))
            return List.of();
        String hash = reply.get("entities").getAsString();
        for (byte[] frame : result.frames()) {
            if (!new String(frame, 0, 32, StandardCharsets.US_ASCII).equals(hash))
                continue;
            return JsonParser
                .parseString(new String(frame, 32, frame.length - 32, StandardCharsets.UTF_8))
                .getAsJsonArray()
                .asList()
                .stream()
                .map(entity -> entity.getAsJsonObject().get("id").getAsString())
                .toList();
        }
        throw new AssertionError("no entities frame");
    }

    @Test
    void aWorktreeCaptureHasNoMobsAndNoEntityWhoseCellsTheWorktreeChanged() {
        worktrees.create("world", "w");
        main.addEntity(
            json("{\"id\":\"cow\",\"x\":2.5,\"y\":70,\"z\":0.5}"),
            true,
            new CapturedEntity.Cells(2, 69, 0, 2, 71, 0)
        );
        // Hangs on the block at (5, 70, 1), which the worktree changes.
        main.addEntity(
            json("{\"id\":\"frame\",\"x\":5.5,\"y\":70.5,\"z\":0.97}"),
            false,
            new CapturedEntity.Cells(5, 70, 0, 5, 70, 1)
        );
        // Stands on the block at (8, 69, 0), which the worktree changes.
        main.addEntity(
            json("{\"id\":\"stand\",\"x\":8.5,\"y\":70,\"z\":0.5}"),
            false,
            new CapturedEntity.Cells(8, 69, 0, 8, 71, 0)
        );
        // Its box reaches (15, 70, 0), which the worktree changes.
        main.addEntity(
            json("{\"id\":\"cart\",\"x\":14.9,\"y\":70,\"z\":0.5}"),
            false,
            new CapturedEntity.Cells(14, 70, 0, 15, 70, 0)
        );
        // The worktree changes (11, 70, 2), next to its cells but not in them.
        main.addEntity(
            json("{\"id\":\"painting\",\"x\":11.5,\"y\":70.5,\"z\":0.97}"),
            false,
            new CapturedEntity.Cells(11, 70, 0, 11, 70, 1)
        );
        commit("w", STONE, 5, 70, 1);
        commit("w", STONE, 8, 69, 0);
        commit("w", STONE, 15, 70, 0);
        commit("w", STONE, 11, 70, 2);
        assertEquals(
            List.of("cart", "cow", "frame", "painting", "stand"),
            entityIds(capture("main", "[0,64,0,31,79,15]", "[]"))
        );
        assertEquals(List.of("painting"), entityIds(capture("w", "[0,64,0,31,79,15]", "[]")));
    }

    @Test
    void theBoxTakesWholeSectionsClippedToTheWorldHeight() {
        // Corners in either order; y 300 to 400 meets sections 18 and 19, the world ends at y 319.
        JsonObject reply = reply(capture("main", "[20,400,15,5,300,-1]", "[]"));
        assertEquals(JsonParser.parseString("[5,300,-1,20,400,15]"), reply.get("box"));
        List<JsonElement> at = reply
            .getAsJsonArray("sections")
            .asList()
            .stream()
            .map(entry -> entry.getAsJsonObject().get("at"))
            .toList();
        assertEquals(
            JsonParser
                .parseString(
                    "[[0,18,-1],[0,19,-1],[0,18,0],[0,19,0],[1,18,-1],[1,19,-1],[1,18,0],[1,19,0]]"
                )
                .getAsJsonArray()
                .asList(),
            at
        );
        assertFalse(reply.has("entities"));
        assertEquals(
            "outside_world",
            assertThrows(ProtocolError.class, () -> capture("main", "[0,320,0,1,330,1]", "[]"))
                .code()
        );
    }

    @Test
    void aBoxIsAtMost400By384By400AndHaveAtMost20000Hashes() {
        assertEquals(
            26,
            reply(capture("main", "[8,0,0,407,0,0]", "[]")).getAsJsonArray("sections").size()
        );
        assertEquals(
            "limit_exceeded",
            assertThrows(ProtocolError.class, () -> capture("main", "[0,0,0,400,0,0]", "[]")).code()
        );
        assertEquals(
            "limit_exceeded",
            assertThrows(ProtocolError.class, () -> capture("main", "[0,0,0,0,0,400]", "[]")).code()
        );
        assertEquals(
            "limit_exceeded",
            assertThrows(ProtocolError.class, () -> capture("main", "[0,-64,0,0,320,0]", "[]"))
                .code()
        );
        JsonArray have = new JsonArray();
        for (int i = 0; i < 20_001; i++)
            have.add(String.format("%032x", i));
        assertEquals(
            "limit_exceeded",
            assertThrows(ProtocolError.class, () -> capture(
                "main",
                "[0,0,0,0,0,0]",
                have.toString()
            ))
            .code()
        );
        assertEquals(
            "invalid_params",
            assertThrows(ProtocolError.class, () -> capture("main", "[0,0,0,0,0,0]", "[\"ABC\"]"))
                .code()
        );
    }

    @Test
    void statesListEveryStateTheSectionsHoldAndNoOther() {
        worktrees.create("world", "w");
        main.set(1, 70, 1, "minecraft:oak_planks");
        // The worktree's dirt replaces the section's only planks.
        commit("w", DIRT, 1, 70, 1);
        JsonObject states =
            reply(capture("w", "[0,-1,0,15,70,15]", "[]")).getAsJsonObject("states");
        assertEquals(List.of(AIR, DIRT, STONE), new ArrayList<>(states.keySet()));
        assertEquals(
            json(
                "{\"shade_brightness\":1.0,\"collision_full\":false,\"solid_render\":false,\"light_dampening\":0,"
                    + "\"light_emission\":0,\"emissive_rendering\":false,\"dynamic_shape\":false,\"collision\":[]}"
            ),
            states.get(AIR)
        );
    }
}
