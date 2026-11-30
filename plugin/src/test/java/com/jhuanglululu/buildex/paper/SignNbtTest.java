package com.jhuanglululu.buildex.paper;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;

import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import com.jhuanglululu.buildex.protocol.Json;
import com.jhuanglululu.buildex.protocol.ProtocolError;
import com.jhuanglululu.buildex.world.SignData;
import org.enginehub.linbus.format.snbt.LinStringIO;
import org.enginehub.linbus.tree.LinCompoundTag;
import org.junit.jupiter.api.Test;

/**
 * Sign data and the sign block entity's NBT. The expected NBT is what paper-26.3 saves for a sign
 * loaded from it (checked by loading it into a vanilla {@code SignBlockEntity} outside a server).
 */
class SignNbtTest {
    private static final String WRITTEN = "{\"front\":{\"lines\":[\"Hello\",\"\",\"\",\"x\"],\"color\":\"red\",\"glowing\":true},"
            + "\"back\":{\"lines\":[\"a\",\"b\",\"c\",\"d\"],\"color\":\"black\",\"glowing\":false},\"waxed\":true}";

    private static LinCompoundTag snbt(String text) {
        return LinStringIO.readFromStringUsing(text, LinCompoundTag::readFrom);
    }

    private static JsonObject json(String text) { return JsonParser.parseString(text).getAsJsonObject(); }

    @Test
    void writtenDataBecomesPlainStringMessages() {
        BlockEntityData.Data data = Json.GSON.fromJson(json(WRITTEN), BlockEntityData.Data.class);
        BlockEntityData.validate(BlockEntityData.Kind.SIGN, data);
        assertEquals(snbt("{front_text:{messages:[\"Hello\",\"\",\"\",\"x\"],color:\"red\",has_glowing_text:1b},"
                + "back_text:{messages:[\"a\",\"b\",\"c\",\"d\"],color:\"black\",has_glowing_text:0b},is_waxed:1b}"),
                SignNbt.nbt(data.sign()));
        // Sections show the data read back from that NBT in the same form, so it commits again unchanged.
        assertEquals(data, BlockEntityData.Data.of(SignNbt.read(SignNbt.nbt(data.sign()))));
        assertEquals(json(WRITTEN), Json.GSON.toJsonTree(data));
    }

    /** The text a worktree's sign is made from; Minecraft's parser needs every string quoted. */
    @Test
    void emptyAndNumberLikeLinesAreWrittenAsQuotedStrings() {
        SignData.Sign sign = new SignData.Sign(new SignData.Side(java.util.List.of("", "42", "true", "say \"hi\""), "red", true),
                SignData.EMPTY_SIDE, false);
        assertEquals("{\"front_text\":{\"messages\":[\"\",\"42\",\"true\",\"say \\\"hi\\\"\"],\"color\":\"red\",\"has_glowing_text\":1b},"
                + "\"back_text\":{\"messages\":[\"\",\"\",\"\",\"\"],\"color\":\"black\",\"has_glowing_text\":0b},\"is_waxed\":0b}",
                SnbtWriter.write(SignNbt.nbt(sign)));
    }

    @Test
    void aStyledOrClickableSignReadsAsPlainText() {
        LinCompoundTag world = snbt("{front_text:{color:\"blue\",has_glowing_text:1b,filtered_messages:[\"f\",\"\",\"\",\"\"],messages:["
                + "{bold:1b,click_event:{action:\"run_command\",command:\"/say hi\"},color:\"red\",extra:[{\"\":\" me\"},"
                + "{fallback:\"Stone\",translate:\"block.minecraft.stone\"}],hover_event:{action:\"show_text\",value:\"hi\"},text:\"Click\"},"
                + "{\"\":\"§cred\"},{translate:\"sign.edit\"},{keybind:\"key.jump\"},{text:\"fifth\"}]},is_waxed:0b}");
        assertEquals(json("{\"front\":{\"lines\":[\"Click meStone\",\"red\",\"sign.edit\",\"key.jump\"],\"color\":\"blue\",\"glowing\":true},"
                + "\"back\":{\"lines\":[\"\",\"\",\"\",\"\"],\"color\":\"black\",\"glowing\":false},\"waxed\":false}"),
                Json.GSON.toJsonTree(BlockEntityData.Data.of(SignNbt.read(world))));
    }

    @Test
    void signFieldsAreRefusedOnOtherBlocksAndOtherFieldsOnSigns() {
        BlockEntityData.Data sign = Json.GSON.fromJson(json(WRITTEN), BlockEntityData.Data.class);
        assertEquals("Fields front, back and waxed are only taken by signs.",
                assertThrows(ProtocolError.class, () -> BlockEntityData.validate(BlockEntityData.Kind.BANNER, sign)).getMessage());
        BlockEntityData.Data patterns = Json.GSON.fromJson(json("{\"patterns\":[]}"), BlockEntityData.Data.class);
        assertEquals("Sign data takes front, back and waxed.",
                assertThrows(ProtocolError.class, () -> BlockEntityData.validate(BlockEntityData.Kind.SIGN, patterns)).getMessage());
    }
}
