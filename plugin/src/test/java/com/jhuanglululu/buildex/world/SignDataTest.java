package com.jhuanglululu.buildex.world;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;

import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import com.jhuanglululu.buildex.protocol.ProtocolError;
import java.util.List;
import org.junit.jupiter.api.Test;

/** The sign data a commit accepts: plain lines only, so no written sign can carry a click event. */
class SignDataTest {
    private static final String SIDE = "{\"lines\":[\"a\",\"\",\"\",\"\"],\"color\":\"black\",\"glowing\":false}";

    private static JsonObject sign(String front) {
        return JsonParser.parseString("{\"front\":" + front + ",\"back\":" + SIDE + ",\"waxed\":false}").getAsJsonObject();
    }

    @Test
    void aWellFormedSignIsTakenAsGiven() {
        String line = "🙂".repeat(256); // 256 characters, 512 UTF-16 units
        SignData.Sign sign = SignData.parse(sign("{\"lines\":[\"" + line + "\",\"x\",\"\",\"\"],\"color\":\"light_blue\",\"glowing\":true}"));
        assertEquals(new SignData.Side(List.of(line, "x", "", ""), "light_blue", true), sign.front());
        assertEquals(new SignData.Side(List.of("a", "", "", ""), "black", false), sign.back());
    }

    @Test
    void anythingButPlainTextIsRefused() {
        record Case(JsonObject data, String message) {}
        for (Case each : List.of(
                new Case(JsonParser.parseString("{\"front\":" + SIDE + ",\"back\":" + SIDE + ",\"waxed\":false,\"command\":\"/op\"}")
                        .getAsJsonObject(), "Sign data takes front, back and waxed, not command."),
                new Case(JsonParser.parseString("{\"front\":" + SIDE + ",\"back\":" + SIDE + "}").getAsJsonObject(),
                        "Field waxed must be true or false."),
                new Case(sign("{\"lines\":[{\"text\":\"a\",\"click_event\":{\"action\":\"run_command\",\"command\":\"/op\"}},\"\",\"\",\"\"],"
                        + "\"color\":\"black\",\"glowing\":false}"), "Line 1 of front must be a plain string."),
                new Case(sign("{\"lines\":[\"a\",\"b\",\"c\"],\"color\":\"black\",\"glowing\":false}"),
                        "Field front.lines must be a list of exactly 4 strings."),
                new Case(sign("{\"lines\":[\"a\",\"b\",\"c\",\"d\",\"e\"],\"color\":\"black\",\"glowing\":false}"),
                        "Field front.lines must be a list of exactly 4 strings."),
                new Case(sign("{\"lines\":[\"\",\"§cred\",\"\",\"\"],\"color\":\"black\",\"glowing\":false}"),
                        "Line 2 of front holds the formatting sign §."),
                new Case(sign("{\"lines\":[\"\",\"\",\"a\\nb\",\"\"],\"color\":\"black\",\"glowing\":false}"),
                        "Line 3 of front holds the control character U+000A."),
                new Case(sign("{\"lines\":[\"\",\"\",\"\",\"" + "a".repeat(257) + "\"],\"color\":\"black\",\"glowing\":false}"),
                        "Line 4 of front is longer than 256 characters."),
                new Case(sign("{\"lines\":[\"\",\"\",\"\",\"\"],\"color\":\"Red\",\"glowing\":false}"),
                        "Field front.color must be one of white, orange, magenta, light_blue, yellow, lime, pink, gray, light_gray,"
                                + " cyan, purple, blue, brown, green, red, black; got \"Red\"."),
                new Case(sign("{\"lines\":[\"\",\"\",\"\",\"\"],\"color\":\"red\",\"glowing\":1}"),
                        "Field front.glowing must be true or false."),
                new Case(sign("{\"lines\":[\"\",\"\",\"\",\"\"],\"color\":\"red\",\"glowing\":false,\"bold\":true}"),
                        "Field front takes lines, color and glowing, not bold."))) {
            ProtocolError refused = assertThrows(ProtocolError.class, () -> SignData.parse(each.data()), each.message());
            assertEquals("invalid_data", refused.code());
            assertEquals(each.message(), refused.getMessage());
        }
    }

    @Test
    void textReadFromTheWorldIsMadeWritable() {
        assertEquals("red bold", SignData.writable("§cred §lbold"));
        assertEquals("ab", SignData.writable("a\nb\u0000"));
        String read = SignData.writable("🙂".repeat(300));
        assertEquals(256, read.codePointCount(0, read.length()));
    }
}
