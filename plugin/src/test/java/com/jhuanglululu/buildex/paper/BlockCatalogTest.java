package com.jhuanglululu.buildex.paper;

import static org.junit.jupiter.api.Assertions.assertEquals;

import java.lang.reflect.Proxy;
import java.util.List;
import java.util.Map;
import java.util.Set;
import org.bukkit.block.BlockFace;
import org.bukkit.block.BlockSupport;
import org.bukkit.block.data.BlockData;
import org.junit.jupiter.api.Test;

class BlockCatalogTest {
    /** A state that reports {@code state} as its string and only {@code full} faces as sturdy under FULL support. */
    private static BlockData state(String state, BlockFace... full) {
        Set<BlockFace> faces = Set.of(full);
        return (BlockData) Proxy.newProxyInstance(BlockData.class.getClassLoader(), new Class<?>[] {BlockData.class},
                (proxy, method, args) -> switch (method.getName()) {
                    case "getAsString" -> state;
                    case "isFaceSturdy" -> args[1] == BlockSupport.FULL && faces.contains((BlockFace) args[0]);
                    default -> throw new UnsupportedOperationException(method.getName());
                });
    }

    @Test
    void maskOrderIsNorthEastSouthWestUpDown() {
        assertEquals("x-----", BlockCatalog.mask(state("a", BlockFace.NORTH)));
        assertEquals("-x----", BlockCatalog.mask(state("a", BlockFace.EAST)));
        assertEquals("--x---", BlockCatalog.mask(state("a", BlockFace.SOUTH)));
        assertEquals("---x--", BlockCatalog.mask(state("a", BlockFace.WEST)));
        assertEquals("----x-", BlockCatalog.mask(state("a", BlockFace.UP)));
        assertEquals("-----x", BlockCatalog.mask(state("a", BlockFace.DOWN)));
    }

    @Test
    void uniformBlocksCollapseToAllOrNone() {
        BlockFace[] six = {BlockFace.NORTH, BlockFace.EAST, BlockFace.SOUTH, BlockFace.WEST, BlockFace.UP, BlockFace.DOWN};
        assertEquals("all", BlockCatalog.sturdy(List.of(state("minecraft:stone", six))));
        assertEquals("all", BlockCatalog.sturdy(List.of(state("minecraft:log[axis=x]", six), state("minecraft:log[axis=y]", six))));
        assertEquals("none", BlockCatalog.sturdy(List.of(state("minecraft:air"))));
        assertEquals("none", BlockCatalog.sturdy(List.of(state("minecraft:fence[north=false]"), state("minecraft:fence[north=true]"))));
    }

    @Test
    void varyingBlocksListEveryStateByItsString() {
        BlockData bottom = state("minecraft:oak_slab[type=bottom,waterlogged=false]", BlockFace.DOWN);
        BlockData top = state("minecraft:oak_slab[type=top,waterlogged=false]", BlockFace.UP);
        BlockData full = state("minecraft:oak_slab[type=double,waterlogged=false]",
                BlockFace.NORTH, BlockFace.EAST, BlockFace.SOUTH, BlockFace.WEST, BlockFace.UP, BlockFace.DOWN);
        assertEquals(Map.of("minecraft:oak_slab[type=bottom,waterlogged=false]", "-----x",
                        "minecraft:oak_slab[type=top,waterlogged=false]", "----x-",
                        "minecraft:oak_slab[type=double,waterlogged=false]", "xxxxxx"),
                BlockCatalog.sturdy(List.of(bottom, top, full)));
        Map<?, ?> slab = (Map<?, ?>) BlockCatalog.sturdy(List.of(top, full, bottom));
        assertEquals(List.of("minecraft:oak_slab[type=bottom,waterlogged=false]",
                "minecraft:oak_slab[type=double,waterlogged=false]",
                "minecraft:oak_slab[type=top,waterlogged=false]"), List.copyOf(slab.keySet()));
        // Only full and empty masks, mixed across states, is still a map.
        BlockData extended = state("minecraft:piston_like[extended=true]");
        BlockData retracted = state("minecraft:piston_like[extended=false]",
                BlockFace.NORTH, BlockFace.EAST, BlockFace.SOUTH, BlockFace.WEST, BlockFace.UP, BlockFace.DOWN);
        assertEquals(Map.of("minecraft:piston_like[extended=true]", "------", "minecraft:piston_like[extended=false]", "xxxxxx"),
                BlockCatalog.sturdy(List.of(extended, retracted)));
        // A block whose only state has some but not all faces full is still a map, not "all"/"none".
        assertEquals(Map.of("minecraft:carpet", "-----x"), BlockCatalog.sturdy(List.of(state("minecraft:carpet", BlockFace.DOWN))));
    }

    @Test
    void coverMasksUseFiveCharacterAllAndNone() {
        assertEquals("all", BlockCatalog.summary(Map.of("minecraft:stone", "xxxxx"), "xxxxx", "-----"));
        assertEquals("none", BlockCatalog.summary(Map.of("minecraft:torch", "-----"), "xxxxx", "-----"));
        // A flower pot covers only the post strip; one state, still a map.
        assertEquals(Map.of("minecraft:flower_pot", "x----"),
                BlockCatalog.summary(Map.of("minecraft:flower_pot", "x----"), "xxxxx", "-----"));
        Map<?, ?> slab = (Map<?, ?>) BlockCatalog.summary(Map.of(
                "minecraft:oak_slab[type=top,waterlogged=false]", "-----",
                "minecraft:oak_slab[type=bottom,waterlogged=false]", "xxxxx",
                "minecraft:oak_slab[type=double,waterlogged=false]", "xxxxx"), "xxxxx", "-----");
        assertEquals(List.of("minecraft:oak_slab[type=bottom,waterlogged=false]",
                "minecraft:oak_slab[type=double,waterlogged=false]",
                "minecraft:oak_slab[type=top,waterlogged=false]"), List.copyOf(slab.keySet()));
        assertEquals("-----", slab.get("minecraft:oak_slab[type=top,waterlogged=false]"));
    }
}
