package com.jhuanglululu.buildex.comm;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.util.List;
import org.junit.jupiter.api.Test;

/** Which regions a player sees after a sequence of show and hide. */
class RegionRulesTest {
    private static final RegionTarget HALL = RegionTarget.name("house.hall"),
        HOUSE = RegionTarget.tag("house"),
        SCRIPTS = RegionTarget.tag("from_script");
    private final Region hall = region("house.hall", "house"),
        roof = region("house.roof", "house"),
        gate = region("gate");

    private static Region region(String name, String... tags) {
        return new Region(
            name,
            List.of(0, 0, 0, 1, 1, 1),
            List.of(tags),
            null,
            "",
            null,
            Region.Source.SCRIPT,
            "a.py",
            "main"
        );
    }

    @Test
    void theLastRuleThatMatchesDecides() {
        assertTrue(RegionRules.NONE.shows(hall));
        RegionRules rules = RegionRules.NONE.with(true, HALL).with(false, HOUSE);
        assertFalse(rules.shows(hall));
        assertTrue(rules.shows(gate));
        // Showing it again moves the rule to the end instead of keeping its old place.
        rules = rules.with(true, HALL);
        assertTrue(rules.shows(hall));
        assertFalse(rules.shows(roof));
        // Automatic tags count too.
        assertFalse(rules.with(false, SCRIPTS).shows(hall));
    }

    @Test
    void aRuleForAllForgetsEveryEarlierRule() {
        RegionRules rules = RegionRules.NONE.with(true, HALL).with(false, RegionTarget.ALL);
        assertFalse(rules.shows(hall));
        assertTrue(rules.with(true, HOUSE).shows(hall));
        assertFalse(rules.with(true, HOUSE).shows(gate));
        assertEquals("+all", rules.with(true, RegionTarget.ALL).encode());
    }

    @Test
    void theOldestRulesGoFirstPast256AndTheRestSurvivesBeingStored() {
        RegionRules rules = RegionRules.NONE.with(false, HALL).with(false, HOUSE);
        for (int i = 0; i < 255; i++)
            rules = rules.with(false, RegionTarget.name("r" + i));
        RegionRules read = RegionRules.decode(rules.encode());
        assertFalse(read.shows(region("r254")));
        assertFalse(read.shows(roof));
        // The rule of the hall was the oldest of 257; only the tag's hides it now.
        assertTrue(read.with(true, HOUSE).shows(hall));
        assertEquals(256, read.encode().split(" ", -1).length);
    }

    @Test
    void namesAndTagsWithColonsAndBranchesSurviveBeingStored() {
        RegionRules read = RegionRules.decode(
            RegionRules.NONE.with(false, RegionTarget.name("house:hall+wall"))
                .with(false, RegionTarget.tag("floor:2"))
                .encode()
        );
        assertFalse(read.shows(region("house:hall+wall")));
        assertTrue(read.shows(region("house:hall")));
        assertFalse(read.shows(region("gate", "floor:2")));
    }

    @Test
    void wordsThatAreNoRulesAreLeftOut() {
        assertEquals("-tag:a", RegionRules.decode("  -tag:a +what:b - +name x").encode());
    }
}
