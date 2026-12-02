package com.jhuanglululu.buildex.paper;

import java.util.HashSet;
import java.util.Set;

/**
 * Filters SNBT: keeps only some keys of the outer compound when asked, and removes keys at every
 * depth below it, in nested compounds and in compounds inside lists. Everything else is copied as
 * written. Reads the SNBT Minecraft writes; anything it cannot read is an
 * {@link IllegalArgumentException}.
 */
final class SnbtFilter {
    /**
     * What no picture needs anywhere: plugin data, and the item components that hold other
     * items, book pages, block-entity or entity data, or custom data.
     */
    static final Set<String> HIDDEN_DATA = Set.of(
            "BukkitValues", "PublicBukkitValues",
            "minecraft:container", "minecraft:bundle_contents", "minecraft:charged_projectiles", "minecraft:container_loot",
            "minecraft:writable_book_content", "minecraft:written_book_content", "minecraft:custom_data",
            "minecraft:block_entity_data", "minecraft:entity_data", "minecraft:bucket_entity_data");

    /**
     * Removed from block-entity SNBT at every depth: {@link #HIDDEN_DATA}, a command block's
     * command and last output, and the mob data of spawners and trial spawners, which the
     * renderer does not draw. Items a block shows (on a shelf or campfire) are kept without
     * {@link #HIDDEN_DATA}.
     */
    static final Set<String> BLOCK_HIDDEN = union(HIDDEN_DATA,
            Set.of("Command", "LastOutput", "SpawnData", "SpawnPotentials", "spawn_data"));

    /**
     * The only keys of an entity's SNBT a capture sends: those the renderer reads. Below them
     * {@link #HIDDEN_DATA} is removed, so an item keeps its id and looks but not its contents.
     */
    static final Set<String> ENTITY_SHOWN = Set.of(
            // Cushions, end crystals, minecarts.
            "color", "ShowBottom", "BeamTarget", "DisplayState",
            // Block, item and text displays.
            "block_state", "item", "item_display", "transformation", "billboard", "brightness",
            "text", "line_width", "text_opacity", "alignment", "shadow", "default_background", "background",
            // Paintings and item frames.
            "variant", "Item", "ItemRotation", "item_rotation", "Invisible",
            // Armor stands and mannequins.
            "Pose", "ShowArms", "NoBasePlate", "Small", "LeftHanded");

    /**
     * The keys of a mob's SNBT a capture sends: {@link #ENTITY_SHOWN} and the saved data that
     * changes how a mob looks. Age, taming and anger are sent as record fields instead, as their
     * saved forms are tick counts or owners. Values that change every tick are left out.
     */
    static final Set<String> MOB_SHOWN = union(ENTITY_SHOWN, Set.of(
            // Variants: cat, wolf, frog, pig, cow, chicken ("variant"); horse, llama, axolotl, parrot, tropical fish ("Variant").
            "Variant", "RabbitType", "Type", "type", "VillagerData", "MainGene", "HiddenGene", "weather_state",
            // Colours and worn or carried things not held in equipment.
            "CollarColor", "Color", "Sheared", "sheared", "Pumpkin", "ChestedHorse", "carriedBlockState",
            "HasLeftHorn", "HasRightHorn", "HasNectar", "HasStung", "has_egg", "powered",
            // Size and shape.
            "Size", "size", "PuffState", "AttachFace", "Peek", "state",
            // Resting states.
            "Sitting", "Sleeping", "Crouching", "BatFlags",
            // Iron golem cracks and wither armour follow health.
            "Health"));

    private static Set<String> union(Set<String> a, Set<String> b) {
        Set<String> all = new HashSet<>(a);
        all.addAll(b);
        return Set.copyOf(all);
    }

    private final String text;
    private final Set<String> removed;
    /** The keys the outer compound keeps, or null for all but {@link #removed}. */
    private Set<String> kept;
    private int at;

    private SnbtFilter(String text, Set<String> kept, Set<String> removed) {
        this.text = text;
        this.kept = kept;
        this.removed = removed;
    }

    /** {@code snbt} without {@code removed} keys at any depth. */
    static String without(String snbt, Set<String> removed) {
        return filter(new SnbtFilter(snbt, null, removed));
    }

    /** The compound {@code snbt} with only its {@code kept} keys, and below them without {@code removed} keys. */
    static String only(String snbt, Set<String> kept, Set<String> removed) {
        SnbtFilter filter = new SnbtFilter(snbt, kept, removed);
        filter.space();
        if (filter.at >= snbt.length() || snbt.charAt(filter.at) != '{') throw filter.unreadable();
        return filter(filter);
    }

    private static String filter(SnbtFilter filter) {
        String result = filter.value();
        filter.space();
        if (filter.at != filter.text.length()) throw filter.unreadable();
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
        Set<String> keep = kept;
        kept = null; // Only the outer compound is limited to its kept keys.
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
            String name = unquoted(key);
            if (keep != null ? keep.contains(name) : !removed.contains(name)) {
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
