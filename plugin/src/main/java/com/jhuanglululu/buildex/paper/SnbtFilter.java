package com.jhuanglululu.buildex.paper;

import java.util.HashSet;
import java.util.Set;

/**
 * Removes keys from SNBT at every depth: in the compound itself, in nested compounds, and in
 * compounds inside lists. Everything else is copied as written. Reads the SNBT Minecraft writes;
 * anything it cannot read is an {@link IllegalArgumentException}.
 */
final class SnbtFilter {
    /**
     * What no picture needs anywhere: plugin data, and the item components that hold other
     * items, book pages, block-entity or entity data, or custom data. Removed from block-entity
     * SNBT, where items a block shows (on a shelf or campfire) are kept without these.
     */
    static final Set<String> HIDDEN_DATA = Set.of(
            "BukkitValues", "PublicBukkitValues",
            "minecraft:container", "minecraft:bundle_contents", "minecraft:charged_projectiles", "minecraft:container_loot",
            "minecraft:writable_book_content", "minecraft:written_book_content", "minecraft:custom_data",
            "minecraft:block_entity_data", "minecraft:entity_data", "minecraft:bucket_entity_data");

    /**
     * What an entity's SNBT carries that no picture needs: {@link #HIDDEN_DATA}, the contents of
     * containers (chest and hopper minecarts, chest boats) and their loot tables, and passengers,
     * which a capture records as entities of their own.
     */
    static final Set<String> NOT_SHOWN = union(HIDDEN_DATA,
            Set.of("Items", "Inventory", "EnderItems", "LootTable", "LootTableSeed", "Passengers"));

    private static Set<String> union(Set<String> a, Set<String> b) {
        Set<String> all = new HashSet<>(a);
        all.addAll(b);
        return Set.copyOf(all);
    }

    private final String text;
    private final Set<String> removed;
    private int at;

    private SnbtFilter(String text, Set<String> removed) {
        this.text = text;
        this.removed = removed;
    }

    /** {@code snbt} without {@code removed} keys at any depth. */
    static String without(String snbt, Set<String> removed) {
        SnbtFilter filter = new SnbtFilter(snbt, removed);
        String result = filter.value();
        filter.space();
        if (filter.at != snbt.length()) throw filter.unreadable();
        return result;
    }

    private String value() {
        space();
        if (at >= text.length()) throw unreadable();
        char c = text.charAt(at);
        if (c == '{') return compound();
        if (c == '[') return list();
        if (c == '"' || c == '\'') return quoted();
        return bare();
    }

    private String compound() {
        StringBuilder out = new StringBuilder("{");
        at++;
        space();
        if (peek() == '}') {
            at++;
            return "{}";
        }
        while (true) {
            space();
            String key = peek() == '"' || peek() == '\'' ? quoted() : bare();
            space();
            if (peek() != ':') throw unreadable();
            at++;
            String value = value();
            if (!removed.contains(unquoted(key))) {
                if (out.length() > 1) out.append(',');
                out.append(key).append(':').append(value);
            }
            space();
            char next = peek();
            at++;
            if (next == '}') return out.append('}').toString();
            if (next != ',') throw unreadable();
        }
    }

    private String list() {
        StringBuilder out = new StringBuilder("[");
        at++;
        space();
        // A typed array: [B;...], [I;...] or [L;...].
        if (at + 1 < text.length() && text.charAt(at + 1) == ';' && "BIL".indexOf(text.charAt(at)) >= 0) {
            out.append(text, at, at + 2);
            at += 2;
        }
        space();
        if (peek() == ']') {
            at++;
            return out.append(']').toString();
        }
        while (true) {
            out.append(value());
            space();
            char next = peek();
            at++;
            if (next == ']') return out.append(']').toString();
            if (next != ',') throw unreadable();
            out.append(',');
        }
    }

    private String quoted() {
        char quote = text.charAt(at);
        int start = at++;
        while (at < text.length() && text.charAt(at) != quote) at += text.charAt(at) == '\\' ? 2 : 1;
        if (at >= text.length()) throw unreadable();
        at++;
        return text.substring(start, at);
    }

    private String bare() {
        int start = at;
        while (at < text.length() && ",:]}[{ \t\r\n".indexOf(text.charAt(at)) < 0) at++;
        if (at == start) throw unreadable();
        return text.substring(start, at);
    }

    /** A key without its quotes and escapes. */
    private static String unquoted(String key) {
        if (key.isEmpty() || (key.charAt(0) != '"' && key.charAt(0) != '\'')) return key;
        StringBuilder out = new StringBuilder();
        for (int i = 1; i < key.length() - 1; i++) {
            char c = key.charAt(i);
            if (c == '\\' && i + 1 < key.length() - 1) c = key.charAt(++i);
            out.append(c);
        }
        return out.toString();
    }

    private char peek() {
        if (at >= text.length()) throw unreadable();
        return text.charAt(at);
    }

    private void space() {
        while (at < text.length() && Character.isWhitespace(text.charAt(at))) at++;
    }

    private IllegalArgumentException unreadable() {
        return new IllegalArgumentException("SNBT cannot be read at character " + at);
    }
}
