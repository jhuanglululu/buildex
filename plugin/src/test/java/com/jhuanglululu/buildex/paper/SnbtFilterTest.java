package com.jhuanglululu.buildex.paper;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;

import org.junit.jupiter.api.Test;

/**
 * The SNBT a capture sends: of an entity only the keys the renderer reads, without contents
 * below them; of a block entity everything but the removed keys.
 */
class SnbtFilterTest {
    private static String entity(String snbt) { return SnbtFilter.only(snbt, SnbtFilter.ENTITY_SHOWN, SnbtFilter.HIDDEN_DATA); }

    @Test
    void anEntityKeepsOnlyTheKeysTheRendererReadsAndTheirItemsLoseTheirContents() {
        String transformation = "transformation:{left_rotation:[0.0f,0.0f,0.0f,1.0f],right_rotation:[0.0f,0.0f,0.0f,1.0f],"
                + "scale:[1.0f,1.0f,1.0f],translation:[0.0f,0.5f,0.0f]}";
        assertEquals("{billboard:\"fixed\",item:{components:{\"minecraft:custom_name\":'\"Box\"'},count:1,"
                        + "id:\"minecraft:shulker_box\"},item_display:\"none\"," + transformation + "}",
                entity("{Command:\"say hi\",Tags:[\"a\"],\"Paper.Origin\":[0.0d,64.0d,0.0d],UUID:[I;1,-2,3,4],"
                        + "billboard:\"fixed\",item:{components:{"
                        + "\"minecraft:container\":[{item:{count:1,id:\"minecraft:diamond\"},slot:0}],"
                        + "\"minecraft:custom_name\":'\"Box\"'},count:1,id:\"minecraft:shulker_box\"},item_display:\"none\","
                        + transformation + "}"));
    }

    @Test
    void keysBelowTheOuterCompoundAreKeptUnlessHidden() {
        // Pose's own keys are not in the allowlist, and a book's pages and custom data are hidden.
        assertEquals("{Pose:{Head:[1.0f,2.0f,3.0f]},Item:{components:{},count:1,id:\"minecraft:written_book\"},"
                        + "text:\"{\\\"text\\\":\\\"a}\\\"}\"}",
                entity("{Pose:{Head:[1.0f,2.0f,3.0f]},Item:{components:{"
                        + "\"minecraft:written_book_content\":{author:\"x\",pages:[{raw:\"secret\"}],title:{raw:\"t\"}},"
                        + "'minecraft:custom_data':{key:\"v\"}},count:1,id:\"minecraft:written_book\"},"
                        + "text:\"{\\\"text\\\":\\\"a}\\\"}\",Items:[{Slot:0b,id:\"minecraft:diamond\"}]}"));
    }

    @Test
    void aBlockEntityKeepsItsItemsButNotTheirContentsNorItsCommand() {
        assertEquals("{Items:[{Slot:0b,components:{},count:1,id:\"minecraft:shulker_box\"}],align_items_to_bottom:0b}",
                SnbtFilter.without("{Items:[{Slot:0b,components:{\"minecraft:container\":[{item:{id:\"minecraft:tnt\"},slot:0}]},"
                        + "count:1,id:\"minecraft:shulker_box\"}],LastOutput:'\"x\"',align_items_to_bottom:0b,Command:\"op me\"}",
                        SnbtFilter.BLOCK_HIDDEN));
    }

    @Test
    void unreadableSnbtIsRefused() {
        assertThrows(IllegalArgumentException.class, () -> entity("{a:"));
        assertThrows(IllegalArgumentException.class, () -> entity("{a:1}}"));
        assertThrows(IllegalArgumentException.class, () -> entity("[1,2]"));
    }
}
