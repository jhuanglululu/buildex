package com.jhuanglululu.buildex.paper;

import com.jhuanglululu.buildex.world.SignData;
import java.util.ArrayList;
import java.util.List;
import org.enginehub.linbus.tree.LinByteTag;
import org.enginehub.linbus.tree.LinCompoundTag;
import org.enginehub.linbus.tree.LinListTag;
import org.enginehub.linbus.tree.LinStringTag;
import org.enginehub.linbus.tree.LinTag;
import org.enginehub.linbus.tree.LinTagType;

/**
 * Sign data as the block entity's NBT. Checked against paper-26.3's {@code SignBlockEntity} and
 * {@code SignText}: {@code front_text} and {@code back_text} each hold {@code messages} (four text
 * components; a string tag is a literal text component with no style), {@code color} (a dye name)
 * and {@code has_glowing_text} (a byte), beside {@code is_waxed} (a byte). Vanilla saves a sign
 * placed from these tags with the same tags, and leaves {@code filtered_messages} out when there
 * are none.
 */
final class SignNbt {
    /** How deep reading follows a component's {@code extra}; deeper parts are left out. */
    private static final int MAX_DEPTH = 32;

    private SignNbt() {}

    /** The NBT a sign gets: every line a string tag, so no line has a style, click or hover event. */
    static LinCompoundTag nbt(SignData.Sign sign) {
        return LinCompoundTag.builder()
                .put("front_text", side(sign.front()))
                .put("back_text", side(sign.back()))
                .putByte("is_waxed", (byte) (sign.waxed() ? 1 : 0))
                .build();
    }

    private static LinCompoundTag side(SignData.Side side) {
        LinListTag.Builder<LinStringTag> messages = LinListTag.builder(LinTagType.stringTag());
        for (String line : side.lines()) messages.add(LinStringTag.of(line));
        return LinCompoundTag.builder()
                .put("messages", messages.build())
                .putString("color", side.color())
                .putByte("has_glowing_text", (byte) (side.glowing() ? 1 : 0))
                .build();
    }

    /**
     * The sign a block entity's NBT shows, as plain text: each line's text and that of its
     * {@code extra} parts joined, with styles, click and hover events dropped, then made writable
     * ({@link SignData#writable}). A translated part reads as its fallback, else its key; a key
     * bind as its key; other kinds of part as nothing. {@code filtered_messages} is not read.
     */
    static SignData.Sign read(LinCompoundTag nbt) {
        LinByteTag waxed = nbt.findTag("is_waxed", LinTagType.byteTag());
        return new SignData.Sign(side(nbt.findTag("front_text", LinTagType.compoundTag())),
                side(nbt.findTag("back_text", LinTagType.compoundTag())), waxed != null && waxed.valueAsByte() != 0);
    }

    private static SignData.Side side(LinCompoundTag side) {
        if (side == null) return SignData.EMPTY_SIDE;
        List<String> lines = new ArrayList<>(SignData.LINES);
        LinTag<?> messages = side.value().get("messages");
        if (messages instanceof LinListTag<?> list) {
            for (LinTag<?> message : list.value()) {
                if (lines.size() == SignData.LINES) break;
                StringBuilder text = new StringBuilder();
                plain(message, text, 0);
                lines.add(SignData.writable(text.toString()));
            }
        }
        while (lines.size() < SignData.LINES) lines.add("");
        LinStringTag color = side.findTag("color", LinTagType.stringTag());
        LinByteTag glowing = side.findTag("has_glowing_text", LinTagType.byteTag());
        return new SignData.Side(lines, color != null && SignData.DYES.contains(color.value()) ? color.value() : "black",
                glowing != null && glowing.valueAsByte() != 0);
    }

    /** Appends the plain text of a text component in NBT form. */
    private static void plain(LinTag<?> component, StringBuilder out, int depth) {
        if (depth > MAX_DEPTH || out.length() > 4 * SignData.MAX_LINE) return;
        if (component instanceof LinStringTag text) {
            out.append(text.value());
        } else if (component instanceof LinListTag<?> parts) {
            // A list is its first part with the rest as siblings.
            for (LinTag<?> part : parts.value()) plain(part, out, depth + 1);
        } else if (component instanceof LinCompoundTag compound) {
            var value = compound.value();
            // A list of mixed tags is saved as compounds that wrap each other tag under the empty key.
            if (value.size() == 1 && value.containsKey("")) {
                plain(value.get(""), out, depth + 1);
                return;
            }
            if (value.get("text") instanceof LinStringTag text) {
                out.append(text.value());
            } else if (value.get("translate") instanceof LinStringTag key) {
                out.append(value.get("fallback") instanceof LinStringTag fallback ? fallback.value() : key.value());
            } else if (value.get("keybind") instanceof LinStringTag key) {
                out.append(key.value());
            }
            if (value.get("extra") instanceof LinListTag<?> extra) {
                for (LinTag<?> part : extra.value()) plain(part, out, depth + 1);
            }
        }
    }
}
