package com.jhuanglululu.buildex.paper;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;

import org.junit.jupiter.api.Test;

/** The SNBT a capture sends of an entity: contents removed at every depth, the rest copied unchanged. */
class SnbtFilterTest {
    private static String filtered(String snbt) { return SnbtFilter.without(snbt, SnbtFilter.NOT_SHOWN); }

    @Test
    void anItemDisplayKeepsItsTransformationAndLosesItsItemsContents() {
        String transformation = "transformation:{left_rotation:[0.0f,0.0f,0.0f,1.0f],right_rotation:[0.0f,0.0f,0.0f,1.0f],"
                + "scale:[1.0f,1.0f,1.0f],translation:[0.0f,0.5f,0.0f]}";
        assertEquals("{Rotation:[0.0f,0.0f],UUID:[I;1,-2,3,4],billboard:\"fixed\",item:{components:{"
                        + "\"minecraft:custom_name\":'\"Box\"'},count:1,id:\"minecraft:shulker_box\"},item_display:\"none\","
                        + transformation + "}",
                filtered("{Rotation:[0.0f,0.0f],UUID:[I;1,-2,3,4],billboard:\"fixed\",item:{components:{"
                        + "\"minecraft:container\":[{item:{count:1,id:\"minecraft:diamond\"},slot:0}],"
                        + "\"minecraft:custom_name\":'\"Box\"'},count:1,id:\"minecraft:shulker_box\"},item_display:\"none\","
                        + transformation + "}"));
    }

    @Test
    void aChestMinecartLosesItsItemsLootAndPassengers() {
        assertEquals("{DisplayState:{Name:\"minecraft:chest\",Properties:{facing:\"north\"}},id:\"minecraft:chest_minecart\"}",
                filtered("{DisplayState:{Name:\"minecraft:chest\",Properties:{facing:\"north\"}},"
                        + "Items:[{Slot:0b,count:64,id:\"minecraft:diamond\"}],LootTableSeed:0L,"
                        + "Passengers:[{Items:[{Slot:1b,count:1,id:\"minecraft:emerald\"}],id:\"minecraft:chest_minecart\"}],"
                        + "id:\"minecraft:chest_minecart\"}"));
    }

    @Test
    void equipmentKeepsItsItemsButNotTheirPagesOrCustomData() {
        assertEquals("{Pose:{Head:[1.0f,2.0f,3.0f]},equipment:{mainhand:{components:{},count:1,id:\"minecraft:written_book\"}},"
                        + "CustomName:\"{\\\"text\\\":\\\"a}\\\"}\"}",
                filtered("{Pose:{Head:[1.0f,2.0f,3.0f]},equipment:{mainhand:{components:{"
                        + "\"minecraft:written_book_content\":{author:\"x\",pages:[{raw:\"secret\"}],title:{raw:\"t\"}},"
                        + "'minecraft:custom_data':{key:\"v\"}},count:1,id:\"minecraft:written_book\"}},"
                        + "CustomName:\"{\\\"text\\\":\\\"a}\\\"}\",BukkitValues:{\"plugin:key\":1b}}"));
    }

    @Test
    void unreadableSnbtIsRefused() {
        assertThrows(IllegalArgumentException.class, () -> filtered("{a:"));
        assertThrows(IllegalArgumentException.class, () -> filtered("{a:1}}"));
    }
}
