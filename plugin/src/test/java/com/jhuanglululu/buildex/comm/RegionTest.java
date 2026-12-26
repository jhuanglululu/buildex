package com.jhuanglululu.buildex.comm;

import static org.junit.jupiter.api.Assertions.assertEquals;

import java.util.List;
import org.junit.jupiter.api.Test;

/** The automatic tags and default colors, which the protocol fixes for every server. */
class RegionTest {
    private static Region region(
        List<String> tags,
        String color,
        Region.Source source,
        String script
    ) {
        return new Region(
            "a",
            List.of(0, 0, 0, 1, 1, 1),
            tags,
            color,
            "",
            null,
            source,
            script,
            null
        );
    }

    @Test
    void theFirstManualTagPicksTheColorAndWithoutOneTheSource() {
        // Hashes worked out by hand: -345647545, 3194937 and -151458598, whose floor modulus by 10 is 5, 7 and 2.
        assertEquals(
            "orange",
            region(List.of("tower_base", "hall"), null, Region.Source.AGENT, null).drawnColor()
        );
        assertEquals("red", region(List.of("hall"), null, null, null).drawnColor());
        assertEquals(
            "cyan",
            region(List.of("landing-zone_7"), null, Region.Source.PLAYER, null).drawnColor()
        );
        assertEquals(
            "black",
            region(List.of("hall"), "black", Region.Source.PLAYER, null).drawnColor()
        );
        assertEquals("lime", region(List.of(), null, Region.Source.SCRIPT, "a.py").drawnColor());
        assertEquals("orange", region(List.of(), null, null, null).drawnColor());
    }

    @Test
    void aScriptsTagIsItsCleanedStemCutTo25Characters() {
        assertEquals(
            List.of("hall", "from_script", "script_house"),
            region(List.of("hall"), null, Region.Source.SCRIPT, "house.py").allTags()
        );
        assertEquals("script_my_house_v2_", Region.scriptTag("My House.v2é.py"));
        assertEquals(
            "script_abcdefghijklmnopqrstuvwxy",
            Region.scriptTag("abcdefghijklmnopqrstuvwxyz.py")
        );
    }
}
