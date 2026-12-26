package com.jhuanglululu.buildex.comm;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.jhuanglululu.buildex.comm.RegionParts.Look;
import com.jhuanglululu.buildex.comm.RegionParts.Part;
import java.util.List;
import java.util.stream.IntStream;
import org.junit.jupiter.api.Test;

/** Which edge pieces and names one player gets. */
class RegionPartsTest {
    private static Look look(String name, Integer... box) {
        return new Look(name, List.of(box), "lime");
    }

    private static List<Part> bars(List<Part> parts) {
        return parts.stream().filter(part -> part.axis() != RegionParts.NAME).toList();
    }

    @Test
    void aSmallBoxIsTwelveBarsAroundItsBlocksAndANameAtItsCenter() {
        List<Part> parts = RegionParts.near(List.of(look("hall", -5, 64, 10, 4, 69, 12)), 0, 70, 0);
        assertEquals(12, bars(parts).size());
        // The blocks reach from -5 to 5, 64 to 70 and 10 to 13.
        Part name = parts.stream()
            .filter(part -> part.axis() == RegionParts.NAME)
            .findFirst()
            .orElseThrow();
        assertEquals(List.of(0.0, 67.0, 11.5), List.of(name.x(), name.y(), name.z()));
        for (int axis = 0; axis < 3; axis++) {
            int along = axis;
            List<Part> edges = bars(parts).stream().filter(part -> part.axis() == along).toList();
            assertEquals(4, edges.size());
            for (Part edge : edges) {
                double middle = List.of(edge.x(), edge.y(), edge.z()).get(axis);
                assertEquals(List.of(-5.0, 64.0, 10.0).get(axis), middle + edge.from(), 0.05);
                assertEquals(List.of(5.0, 70.0, 13.0).get(axis), middle + edge.to(), 0.05);
            }
        }
    }

    @Test
    void ofABoxOfAnySizeOnlyThePiecesNearThePlayerAreChosenAndTheyJoin() {
        Look terrain = look("terrain", -200, 0, -100, 183, 187, 235);
        // By the corner at (-200, 0, -100): three edges leave it, and the far ends are out of reach.
        List<Part> parts = RegionParts.near(List.of(terrain), -200, 10, -100);
        assertTrue(
            parts.stream().allMatch(part -> Math.hypot(part.x() + 200, part.z() + 100) <= 128),
            parts.toString()
        );
        List<Part> alongX = parts.stream()
            .filter(part -> part.axis() == 0 && part.y() == 0 && part.z() == -100)
            .sorted(java.util.Comparator.comparingDouble(Part::x))
            .toList();
        assertEquals(List.of(-184.0, -152.0, -120.0, -88.0), alongX.stream().map(Part::x).toList());
        for (int i = 1; i < alongX.size(); i++) {
            assertEquals(
                alongX.get(i - 1).x() + alongX.get(i - 1).to(),
                alongX.get(i).x() + alongX.get(i).from(),
                1e-9
            );
        }
        // In the middle no edge is within 128 blocks sideways, only the name.
        List<Part> middle = RegionParts.near(List.of(terrain), -8, 100, 68);
        assertEquals(List.of(RegionParts.NAME), middle.stream().map(Part::axis).toList());
        // Far outside there is nothing.
        assertEquals(List.of(), RegionParts.near(List.of(terrain), 5000, 10, 0));
    }

    @Test
    void twoPlayersNearTheSameEdgeShareItsPieces() {
        List<Look> wall = List.of(look("wall", 0, 64, 0, 999, 80, 0));
        List<Part> here = RegionParts.near(wall, 400, 70, 5),
            there = RegionParts.near(wall, 450, 70, -5);
        assertTrue(
            here.stream().filter(there::contains).count() >= here.size() / 2,
            here.size() + " and " + there.size()
        );
    }

    @Test
    void withTooManyPartsTheNearestAreKept() {
        List<Look> rooms = IntStream.range(0, 200)
            .mapToObj(i -> look("r" + i, i / 2, 64, 0, i / 2, 66, 2))
            .toList();
        List<Part> parts = RegionParts.near(rooms, 0, 65, 0);
        assertEquals(1024, parts.size());
        assertTrue(parts.stream().anyMatch(part -> part.look().name().equals("r0")));
        assertTrue(parts.stream().noneMatch(part -> part.look().name().equals("r199")));
    }
}
