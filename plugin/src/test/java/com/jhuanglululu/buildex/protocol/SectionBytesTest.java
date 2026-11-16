package com.jhuanglululu.buildex.protocol;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;

import com.google.gson.JsonElement;
import com.google.gson.JsonParser;
import com.jhuanglululu.buildex.world.SectionContent;
import java.util.Arrays;
import java.util.HexFormat;
import java.util.List;
import java.util.TreeMap;
import org.junit.jupiter.api.Test;

/**
 * The section bytes are a contract with the client and with files on disk; the hash must match
 * one computed by any other implementation of the format.
 */
class SectionBytesTest {
    @Test
    void anAirSectionIsTheSmallVectorWrittenOutByHand() {
        SectionContent air = new SectionContent(List.of("minecraft:air"), new int[SectionContent.CELLS],
                List.of("minecraft:plains"), new int[SectionContent.QUARTS], new TreeMap<>());
        SectionBytes.Encoded encoded = SectionBytes.encode(air);
        // "BXS1", 1 state "minecraft:air" (no indices), 1 biome "minecraft:plains" (no indices), u32 2, "{}".
        assertArrayEquals(HexFormat.of().parseHex("42585331" + "0100" + "0d00" + "6d696e6563726166743a616972"
                + "0100" + "1000" + "6d696e6563726166743a706c61696e73" + "02000000" + "7b7d"), encoded.bytes());
        // shasum -a 256 over those 47 bytes, first 16 bytes.
        assertEquals("19b8853fd5a7b060c12205e4471cc07b", encoded.hash());
    }

    @Test
    void aMixedSectionMatchesAnIndependentEncoder() {
        // The world's own palette order (air first) and unused names do not reach the bytes.
        int[] cells = new int[SectionContent.CELLS];
        cells[0] = 2;
        int[] biomes = new int[SectionContent.QUARTS];
        Arrays.fill(biomes, 1);
        biomes[0] = 2;
        TreeMap<Integer, JsonElement> data = new TreeMap<>();
        data.put(300, JsonParser.parseString("{\"b\":\"x=y\"}"));
        data.put(5, JsonParser.parseString("{\"a\":1}"));
        SectionContent section = new SectionContent(List.of("minecraft:air", "minecraft:dirt", "minecraft:stone"), cells,
                List.of("minecraft:ocean", "minecraft:plains", "minecraft:desert"), biomes, data);
        SectionBytes.Encoded encoded = SectionBytes.encode(section);
        // From an independent Python encoder of the same content: stone then air, desert then plains,
        // data keys in ascending cell order and "=" unescaped.
        assertEquals(8431, encoded.bytes().length);
        assertEquals("e39fcb72fde988ab215983a1ae5b3155", encoded.hash());
    }
}
