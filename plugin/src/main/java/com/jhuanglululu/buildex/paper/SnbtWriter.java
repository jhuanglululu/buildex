package com.jhuanglululu.buildex.paper;

import java.util.Map;
import org.enginehub.linbus.tree.LinByteArrayTag;
import org.enginehub.linbus.tree.LinByteTag;
import org.enginehub.linbus.tree.LinCompoundTag;
import org.enginehub.linbus.tree.LinDoubleTag;
import org.enginehub.linbus.tree.LinFloatTag;
import org.enginehub.linbus.tree.LinIntArrayTag;
import org.enginehub.linbus.tree.LinIntTag;
import org.enginehub.linbus.tree.LinListTag;
import org.enginehub.linbus.tree.LinLongArrayTag;
import org.enginehub.linbus.tree.LinLongTag;
import org.enginehub.linbus.tree.LinShortTag;
import org.enginehub.linbus.tree.LinStringTag;
import org.enginehub.linbus.tree.LinTag;

/**
 * Writes NBT as SNBT that Minecraft reads back as the same tags. Every string and key is quoted:
 * lin-bus's own writer leaves the quotes off strings it takes for safe, so an empty string is
 * written as nothing, which Minecraft cannot read, and a string such as {@code 42} or
 * {@code true} is read back as a number.
 */
final class SnbtWriter {
    private SnbtWriter() {}

    static String write(LinCompoundTag tag) {
        StringBuilder out = new StringBuilder();
        value(tag, out);
        return out.toString();
    }

    private static void value(LinTag<?> tag, StringBuilder out) {
        switch (tag) {
            case LinCompoundTag compound -> {
                out.append('{');
                boolean first = true;
                for (Map.Entry<String, ? extends LinTag<?>> entry : compound.value().entrySet()) {
                    if (!first) out.append(',');
                    first = false;
                    quoted(entry.getKey(), out);
                    out.append(':');
                    value(entry.getValue(), out);
                }
                out.append('}');
            }
            case LinListTag<?> list -> {
                out.append('[');
                boolean first = true;
                for (LinTag<?> element : list.value()) {
                    if (!first) out.append(',');
                    first = false;
                    value(element, out);
                }
                out.append(']');
            }
            case LinStringTag string -> quoted(string.value(), out);
            case LinByteTag number -> out.append(number.valueAsByte()).append('b');
            case LinShortTag number -> out.append(number.valueAsShort()).append('s');
            case LinIntTag number -> out.append(number.valueAsInt());
            case LinLongTag number -> out.append(number.valueAsLong()).append('L');
            case LinFloatTag number -> out.append(number.valueAsFloat()).append('f');
            case LinDoubleTag number -> out.append(number.valueAsDouble()).append('d');
            case LinByteArrayTag array -> {
                out.append("[B;");
                byte[] values = array.value();
                for (int i = 0; i < values.length; i++) out.append(i == 0 ? "" : ",").append(values[i]).append('b');
                out.append(']');
            }
            case LinIntArrayTag array -> {
                out.append("[I;");
                int[] values = array.value();
                for (int i = 0; i < values.length; i++) out.append(i == 0 ? "" : ",").append(values[i]);
                out.append(']');
            }
            case LinLongArrayTag array -> {
                out.append("[L;");
                long[] values = array.value();
                for (int i = 0; i < values.length; i++) out.append(i == 0 ? "" : ",").append(values[i]).append('L');
                out.append(']');
            }
            default -> throw new IllegalArgumentException("No SNBT for " + tag.type().name());
        }
    }

    private static void quoted(String text, StringBuilder out) {
        out.append('"');
        for (int i = 0; i < text.length(); i++) {
            char c = text.charAt(i);
            if (c == '"' || c == '\\') out.append('\\');
            out.append(c);
        }
        out.append('"');
    }
}
