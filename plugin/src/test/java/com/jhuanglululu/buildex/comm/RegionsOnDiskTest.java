package com.jhuanglululu.buildex.comm;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.jhuanglululu.buildex.protocol.ProtocolError;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Instant;
import java.util.ArrayList;
import java.util.List;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/** Regions on disk: what a restart reads back, files from before protocol 2, expiry, and which names are allowed. */
class RegionsOnDiskTest {
    private static final List<Integer> BOX = List.of(0, 64, 0, 9, 90, 9);
    @TempDir
    Path root;
    private final List<String> warnings = new ArrayList<>();
    private Instant now = Instant.parse("2026-12-26T12:00:00Z");

    private Regions open() {
        return new Regions(root, () -> now, world -> List.of(), (problem, cause) -> warnings.add(
            problem
        ));
    }

    private static Regions.Draft draft(String name) {
        return draft(name, BOX);
    }

    private static Regions.Draft draft(String name, List<Integer> box) {
        return new Regions.Draft(name, box, null, null, null);
    }

    private static List<String> names(Regions regions) {
        return regions.list("world").stream().map(Region::name).toList();
    }

    private void file(String text) throws Exception {
        Path file = root.resolve("world").resolve("regions.json");
        Files.createDirectories(file.getParent());
        Files.writeString(file, text, StandardCharsets.UTF_8);
    }

    @Test
    void everyKindOfRegionSurvivesAReopenPerWorld() {
        Regions regions = open();
        regions.put(
            "world",
            new Regions.Draft(
                "tower",
                BOX,
                List.of("tower_base", "north"),
                "blue",
                "the north tower"
            ),
            60,
            Region.Source.AGENT
        );
        regions.put("world", draft("gate"), null, Region.Source.PLAYER);
        regions.put("world", draft("old"), null, Region.Source.PLAYER);
        regions.saveScript("world", "house.py", "wall", List.of(draft("house.hall")));
        regions.put("world_nether", draft("gate"), null, Region.Source.AGENT);
        regions.remove("world", List.of(RegionTarget.name("old")));

        Regions reopened = open();
        assertEquals(List.of("gate", "house.hall+wall", "tower"), names(reopened));
        assertEquals(regions.list("world"), reopened.list("world"));
        assertEquals(regions.list("world_nether"), reopened.list("world_nether"));
        assertTrue(warnings.isEmpty(), warnings.toString());
    }

    @Test
    void aFileFromBeforeProtocolTwoReadsWithoutTagsColorOrSource() throws Exception {
        file(
            """
                {"regions":[{"name":"gate","box":[20,64,0,24,70,2],"description":"south"},
                            {"name":"last_change","box":[0,0,0,1,1,1],"description":""}]}"""
        );
        Regions regions = open();
        assertEquals(
            List.of(new Region(
                "gate",
                List.of(20, 64, 0, 24, 70, 2),
                List.of(),
                null,
                "south",
                null,
                null,
                null,
                null
            )),
            regions.list("world")
        );
        assertEquals("orange", regions.get("world", "gate").drawnColor());
        assertEquals(List.of(), regions.get("world", "gate").allTags());
        // The name of a last change was free then and is not now.
        assertEquals(1, warnings.size(), warnings.toString());
        // A script may not take it: nobody knows whose it is.
        assertEquals(
            "region_name_taken",
            assertThrows(ProtocolError.class, () -> regions.saveScript(
                "world",
                "a.py",
                "main",
                List.of(draft("gate"))
            ))
            .code()
        );
    }

    @Test
    void aScriptHasItsOwnRegionOfANameOnEachBranch() {
        List<Integer> there = List.of(20, 64, 20, 24, 70, 24);
        Regions regions = open();
        regions.saveScript("world", "spots.py", "main", List.of(draft("gate"), draft("well")));
        assertEquals(
            new Regions.Saved(List.of("gate+other"), List.of()),
            regions.saveScript("world", "spots.py", "other", List.of(draft("gate", there)))
        );
        assertEquals(BOX, regions.get("world", "gate").box());
        assertEquals(there, regions.get("world", "gate+other").box());

        // A run replaces only what the script saved on that branch.
        assertEquals(
            new Regions.Saved(List.of("well+other"), List.of("gate+other")),
            regions.saveScript("world", "spots.py", "other", List.of(draft("well")))
        );
        assertEquals(List.of("gate", "well", "well+other"), names(regions));

        regions.removeBranch("world", "other");
        assertEquals(List.of("gate", "well"), names(regions));
        assertEquals(BOX, regions.get("world", "gate").box());
    }

    @Test
    void onAWorktreeAScriptMayNotSaveANameOfAnyoneElseThere() {
        Regions regions = open();
        regions.put("world", draft("mine"), null, Region.Source.PLAYER);
        regions.saveScript("world", "a.py", "main", List.of(draft("on_main")));
        regions.saveScript("world", "a.py", "wall", List.of(draft("on_wall")));
        for (String taken : List.of("mine", "on_main", "on_wall")) {
            assertEquals(
                "region_name_taken",
                assertThrows(
                    ProtocolError.class,
                    () -> regions.saveScript("world", "b.py", "wall", List.of(draft(taken))),
                    taken
                )
                .code()
            );
        }
        // What is on another worktree does not matter.
        regions.saveScript("world", "b.py", "other", List.of(draft("on_wall")));
        assertEquals(List.of("mine", "on_main", "on_wall+other", "on_wall+wall"), names(regions));
    }

    @Test
    void aWorktreesRegionUnderAPlainNameGetsTheOneOfItsBranchWhenRead() throws Exception {
        file(
            """
                {"regions":[{"name":"gate","box":[0,64,0,9,90,9],"tags":["a"],"description":"",
                             "source":"script","script":"spots.py","branch":"other"},
                            {"name":"well","box":[0,64,0,9,90,9],"tags":[],"description":"",
                             "source":"script","script":"spots.py","branch":"main"}]}"""
        );
        assertEquals(List.of("gate+other", "well"), names(open()));
        // Reading the file this version writes does not add the branch again.
        open().saveScript("world", "spots.py", "main", List.of(draft("gate")));
        Regions reopened = open();
        assertEquals(List.of("gate", "gate+other"), names(reopened));
        assertEquals(List.of("a"), reopened.get("world", "gate+other").tags());
        assertTrue(warnings.isEmpty(), warnings.toString());
    }

    @Test
    void anUnreadableFileIsSetAsideAndTheWorldStartsEmpty() throws Exception {
        file("{\"regions\": [{\"name\": \"Bad Name\", \"box\": [0, 0, 0, 1, 1, 1]}]}");

        Regions regions = open();
        assertEquals(List.of(), regions.list("world"));
        assertEquals(1, warnings.size(), warnings.toString());
        assertTrue(Files.exists(root.resolve("world").resolve("regions.json.damaged")));
        assertFalse(Files.exists(root.resolve("world").resolve("regions.json")));
        // The next put writes a fresh file that reads back.
        regions.put("world", draft("keep"), null, Region.Source.AGENT);
        assertEquals(1, open().list("world").size());
    }

    @Test
    void anExpiredRegionIsGoneFromEveryAnswerAndFromTheNextFile() throws Exception {
        Regions regions = open();
        regions.put(
            "world",
            new Regions.Draft("short", BOX, List.of("a"), null, null),
            10,
            Region.Source.AGENT
        );
        now = now.plusSeconds(9);
        assertEquals(1, regions.list("world").size());
        now = now.plusSeconds(1);
        assertEquals(List.of(), regions.list("world"));
        assertEquals(
            "region_not_found",
            assertThrows(ProtocolError.class, () -> regions.remove(
                "world",
                List.of(RegionTarget.name("short"))
            ))
            .code()
        );
        // Its tags are not kept by a new region of the name.
        assertEquals(
            List.of(),
            regions.put("world", draft("short"), null, Region.Source.AGENT).tags()
        );
        assertFalse(
            Files.readString(root.resolve("world").resolve("regions.json")).contains("expires")
        );
    }

    @Test
    void aBranchHoldsAtMost1024StoredRegionsAndReplacingDoesNotCount() {
        Regions regions = new Regions(
            null,
            () -> now,
            world -> List.of(),
            (problem, cause) -> warnings.add(problem)
        );
        regions.saveScript(
            "world",
            "a.py",
            "main",
            java.util.stream.IntStream.range(0, 1024).mapToObj(i -> draft("r" + i)).toList()
        );
        assertEquals(
            "region_limit",
            assertThrows(ProtocolError.class, () -> regions.put(
                "world",
                draft("extra"),
                null,
                Region.Source.AGENT
            ))
            .code()
        );
        regions.put("world", draft("r0"), null, Region.Source.AGENT);
        assertEquals(1024, regions.list("world").size());
        // Each worktree counts by itself.
        List<Regions.Draft> full =
            java.util.stream.IntStream.range(0, 1024).mapToObj(i -> draft("w" + i)).toList();
        regions.saveScript("world", "a.py", "wall", full);
        assertEquals(2048, regions.list("world").size());
        assertEquals(
            "region_limit",
            assertThrows(ProtocolError.class, () -> regions.saveScript(
                "world",
                "b.py",
                "wall",
                List.of(draft("extra"))
            ))
            .code()
        );
    }

    @Test
    void namesMayHaveDotsAndColonsAndLastChangesAreReserved() {
        for (String good : List.of(
            "a",
            "9",
            "north-wall_2",
            "house.upper.room2",
            "house:upper:room2",
            "a:",
            "last_changes",
            "a".repeat(64)
        )) {
            assertTrue(Regions.validName(good), good);
        }
        for (String bad : List.of(
            "",
            "-a",
            "_a",
            ".a",
            ":a",
            "a+wall",
            "North",
            "a b",
            "a/b",
            "a".repeat(65),
            "é",
            "last_change",
            "last_change.wall"
        )) {
            assertEquals(
                "invalid_region_name",
                assertThrows(
                    ProtocolError.class,
                    () -> open().put("world", draft(bad), null, Region.Source.AGENT),
                    bad
                )
                .code()
            );
        }
    }

    @Test
    void manualTagsMayHaveColonsButNotStartWithOne() {
        Regions regions = open();
        regions.put("world", draft("gate"), null, Region.Source.AGENT);
        assertEquals(
            List.of("floor:2"),
            regions.tag("world", "gate", List.of("floor:2"), List.of()).tags()
        );
        for (String bad : List.of(":a", "from_:a", "a.b", "a".repeat(33))) {
            assertEquals(
                "invalid_region",
                assertThrows(
                    ProtocolError.class,
                    () -> regions.tag("world", "gate", List.of(bad), List.of()),
                    bad
                )
                .code()
            );
        }
    }
}
