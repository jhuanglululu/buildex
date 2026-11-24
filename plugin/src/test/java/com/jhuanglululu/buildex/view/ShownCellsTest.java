package com.jhuanglululu.buildex.view;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;

import com.google.gson.JsonParser;
import com.jhuanglululu.buildex.world.Block;
import com.jhuanglululu.buildex.worktree.Entry;
import com.jhuanglululu.buildex.worktree.Overlay;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.TreeSet;
import org.junit.jupiter.api.Test;

/**
 * The cells a viewer is shown: which section each cell is in, and what a client must be sent when
 * the cells change: only new and changed cells, and the world's block back where a cell is gone.
 */
class ShownCellsTest {
    private static final Map<String, Integer> IDS = Map.of("minecraft:stone", 1, "minecraft:dirt", 2, "minecraft:grass_block", 3,
            "minecraft:glass", 4, "minecraft:white_banner[rotation=0]", 5);
    private static int id(String state) { return IDS.getOrDefault(state, -1); }

    private static Overlay.Located at(int x, int y, int z, String state) {
        return new Overlay.Located(x, y, z, new Entry(new Block(state, null), new Block("minecraft:air", null)));
    }

    private static Overlay.Edit set(int x, int y, int z, String state, String data) {
        Block block = new Block(state, data == null ? null : JsonParser.parseString(data).getAsJsonObject());
        return new Overlay.Edit(x, y, z, new Entry(block, new Block("minecraft:air", null)));
    }

    /** Each cell of a section as "x y z", sorted. */
    private static Set<String> cells(ShownCells.Section section) {
        Set<String> cells = new TreeSet<>();
        for (int i = 0; i < section.size(); i++) cells.add(section.x(i) + " " + section.y(i) + " " + section.z(i));
        return cells;
    }

    @Test
    void cellsAreFoundInTheirSectionAlsoBelowZero() {
        ShownCells shown = ShownCells.of(List.of(at(-1, -64, -17, "minecraft:stone"), at(0, -64, -17, "minecraft:dirt"),
                at(15, 15, 15, "minecraft:unknown")), ShownCellsTest::id);

        assertEquals(1, shown.id(-1, -64, -17));
        assertEquals(2, shown.id(0, -64, -17));
        // A state the server does not know is left out rather than sent.
        assertEquals(-1, shown.id(15, 15, 15));
        assertEquals(-1, shown.id(-1, -63, -17));
        assertEquals(new TreeSet<>(List.of("-1 -64 -17")), cells(shown.section(-1, -4, -2)));
        assertEquals(new TreeSet<>(List.of("0 -64 -17")), cells(shown.section(0, -4, -2)));
        assertNull(shown.section(0, 0, 0));
        assertEquals(1, shown.chunk(-1, -2, -4, 19).size());
        assertEquals(0, shown.chunk(-1, -1, -4, 19).size());
    }

    @Test
    void changesLeaveTheCellsReadByOtherThreadsAsTheyWere() {
        ShownCells before = ShownCells.of(List.of(at(1, 2, 3, "minecraft:stone"), at(20, 0, 0, "minecraft:glass")), ShownCellsTest::id);

        ShownCells after = before.with(List.of(set(1, 2, 3, "minecraft:dirt", null), new Overlay.Edit(20, 0, 0, null),
                set(5, 5, 5, "minecraft:stone", null), new Overlay.Edit(5, 5, 5, null)), ShownCellsTest::id);

        assertEquals(1, before.id(1, 2, 3));
        assertEquals(4, before.id(20, 0, 0));
        assertEquals(2, after.id(1, 2, 3));
        assertEquals(-1, after.id(20, 0, 0));
        assertEquals(-1, after.id(5, 5, 5));
        assertNull(after.section(1, 0, 0));
    }

    @Test
    void aDiffSendsOnlyNewAndChangedCellsAndRevertsTheOnesGone() {
        ShownCells from = ShownCells.of(List.of(at(1, 2, 3, "minecraft:stone"), at(4, 5, 6, "minecraft:dirt"),
                at(20, 0, 0, "minecraft:glass")), ShownCellsTest::id).with(List.of(set(8, 8, 8, "minecraft:white_banner[rotation=0]",
                "{\"patterns\":[]}")), ShownCellsTest::id);
        ShownCells to = from.with(List.of(set(4, 5, 6, "minecraft:grass_block", null), set(7, 7, 7, "minecraft:glass", null),
                new Overlay.Edit(20, 0, 0, null), set(8, 8, 8, "minecraft:white_banner[rotation=0]",
                "{\"patterns\":[[\"minecraft:stripe_top\",\"red\"]]}")), ShownCellsTest::id);

        List<String> shown = new ArrayList<>(), reverted = new ArrayList<>();
        for (ShownCells.Change change : ShownCells.diff(from, to)) {
            shown.addAll(cells(change.show()));
            for (int i = 0; i < change.revertedCount(); i++) {
                int cell = change.reverted(i);
                reverted.add((change.sx() * 16 + (cell & 15)) + " " + (change.sy() * 16 + (cell >> 8)) + " "
                        + (change.sz() * 16 + ((cell >> 4) & 15)));
            }
        }

        // The stone at 1 2 3 is the same on both sides and is not sent again; the banner's patterns changed.
        assertEquals(new TreeSet<>(List.of("4 5 6", "7 7 7", "8 8 8")), new TreeSet<>(shown));
        assertEquals(List.of("20 0 0"), reverted);
        assertEquals(List.of(), ShownCells.diff(to, to));
    }
}
