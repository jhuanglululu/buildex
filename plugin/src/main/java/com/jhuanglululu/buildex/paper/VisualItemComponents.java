package com.jhuanglululu.buildex.paper;

import com.jhuanglululu.buildex.protocol.ProtocolError;

import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonPrimitive;
import java.util.ArrayList;
import java.util.Set;
import org.enginehub.linbus.tree.LinByteTag;
import org.enginehub.linbus.tree.LinCompoundTag;
import org.enginehub.linbus.tree.LinIntTag;
import org.enginehub.linbus.tree.LinListTag;
import org.enginehub.linbus.tree.LinNumberTag;
import org.enginehub.linbus.tree.LinStringTag;
import org.enginehub.linbus.tree.LinTag;
import org.enginehub.linbus.tree.LinTagType;

/** Only inert visual components; excludes commands, nested inventories, book text and custom data. */
final class VisualItemComponents {
    static final Set<String> ALLOWED = Set.of("minecraft:profile", "minecraft:dyed_color",
            "minecraft:enchantment_glint_override", "minecraft:item_model", "minecraft:banner_patterns",
            "minecraft:base_color", "minecraft:pot_decorations");

    private static final Set<String> SIDES = Set.of("back", "left", "right", "front");

    private VisualItemComponents() {}

    static JsonObject read(LinCompoundTag item) {
        JsonObject result = new JsonObject();
        var components = item.findTag("components", LinTagType.compoundTag());
        if (components == null) return result;
        for (String key : ALLOWED) {
            LinTag<?> value = components.value().get(key);
            if (value == null) continue;
            JsonElement json = json(value);
            if (key.equals("minecraft:enchantment_glint_override") && value instanceof LinNumberTag<?> number) {
                json = new JsonPrimitive(number.value().intValue() != 0);
            }
            if (key.equals("minecraft:profile") && json.isJsonObject()) {
                // Profile UUID is an NBT int array; name/textures are the script-visible profile identity.
                json.getAsJsonObject().remove("id");
            }
            result.add(key, json);
        }
        validate(result);
        return result;
    }

    static void validate(JsonObject components) {
        if (components == null) return;
        if (components.toString().length() > 16_384 || !ALLOWED.containsAll(components.keySet())) {
            throw new ProtocolError("invalid_data", "Unsupported or oversized visual item components.");
        }
        var profile = components.get("minecraft:profile");
        if (profile != null && profile.isJsonObject()
                && !Set.of("name", "properties").containsAll(profile.getAsJsonObject().keySet())) {
            throw new ProtocolError("invalid_data", "Item profiles take name and properties only.");
        }
        for (var entry : components.entrySet()) {
            JsonElement value = entry.getValue();
            boolean valid = switch (entry.getKey()) {
                case "minecraft:dyed_color" -> value.isJsonPrimitive() && value.getAsJsonPrimitive().isNumber()
                        && value.getAsDouble() >= 0 && value.getAsDouble() <= 0xFFFFFF;
                case "minecraft:enchantment_glint_override" -> value.isJsonPrimitive() && value.getAsJsonPrimitive().isBoolean();
                case "minecraft:item_model", "minecraft:base_color" -> value.isJsonPrimitive() && value.getAsJsonPrimitive().isString();
                case "minecraft:pot_decorations" -> potDecorations(value);
                case "minecraft:banner_patterns" -> value.isJsonArray() && value.getAsJsonArray().size() <= 16;
                case "minecraft:profile" -> value.isJsonObject() || (value.isJsonPrimitive() && value.getAsJsonPrimitive().isString());
                default -> false;
            };
            if (!valid) throw new ProtocolError("invalid_data", "Invalid visual component: " + entry.getKey());
        }
        tag(components, 0);
    }

    /**
     * The 26.3 {@code PotDecorations} codec: optional back, left, right and front sides, each an item id or
     * {@code {id, count}} as vanilla writes it. Nested components are not visual data and are refused.
     */
    private static boolean potDecorations(JsonElement value) {
        if (!value.isJsonObject() || !SIDES.containsAll(value.getAsJsonObject().keySet())) return false;
        for (JsonElement side : value.getAsJsonObject().asMap().values()) {
            JsonElement id = side;
            if (side.isJsonObject()) {
                var template = side.getAsJsonObject();
                id = template.get("id");
                JsonElement count = template.get("count");
                if (!Set.of("id", "count").containsAll(template.keySet()) || (count != null && !(count.isJsonPrimitive()
                        && count.getAsJsonPrimitive().isNumber() && count.getAsDouble() >= 1 && count.getAsDouble() <= 99))) {
                    return false;
                }
            }
            // Item.CODEC itself rejects air and unknown ids when the block entity loads.
            if (id == null || !id.isJsonPrimitive() || !id.getAsJsonPrimitive().isString() || id.getAsString().isBlank()) return false;
        }
        return true;
    }

    static LinCompoundTag nbt(JsonObject components) {
        return (LinCompoundTag) tag(components == null ? new JsonObject() : components, 0);
    }

    private static JsonElement json(LinTag<?> value) {
        if (value instanceof LinCompoundTag compound) {
            JsonObject result = new JsonObject();
            compound.value().forEach((key, entry) -> result.add(key, json(entry)));
            return result;
        }
        if (value instanceof LinListTag<?> list) {
            JsonArray result = new JsonArray();
            list.value().forEach(entry -> result.add(json(entry)));
            return result;
        }
        if (value instanceof LinStringTag text) return new JsonPrimitive(text.value());
        if (value instanceof LinNumberTag<?> number) return new JsonPrimitive(number.value());
        return com.google.gson.JsonNull.INSTANCE;
    }

    private static LinTag<?> tag(JsonElement value, int depth) {
        if (depth > 8 || value == null || value.isJsonNull()) throw new ProtocolError("invalid_data", "Invalid visual item component value.");
        if (value.isJsonObject()) {
            var result = LinCompoundTag.builder();
            value.getAsJsonObject().entrySet().forEach(entry -> result.put(entry.getKey(), tag(entry.getValue(), depth + 1)));
            return result.build();
        }
        if (value.isJsonArray()) {
            var list = new ArrayList<LinTag<?>>();
            for (JsonElement entry : value.getAsJsonArray()) list.add(tag(entry, depth + 1));
            return list(list);
        }
        JsonPrimitive scalar = value.getAsJsonPrimitive();
        if (scalar.isString()) return LinStringTag.of(scalar.getAsString());
        if (scalar.isBoolean()) return LinByteTag.of((byte) (scalar.getAsBoolean() ? 1 : 0));
        try {
            return LinIntTag.of(scalar.getAsBigDecimal().intValueExact());
        } catch (ArithmeticException | NumberFormatException exception) {
            throw new ProtocolError("invalid_data", "Visual component numbers must be 32-bit integers.");
        }
    }

    private static <T extends LinTag<?>> LinListTag<T> typedList(LinTagType<T> type, java.util.List<LinTag<?>> values) {
        var result = LinListTag.builder(type);
        for (LinTag<?> value : values) {
            if (!value.type().equals(type)) throw new ProtocolError("invalid_data", "Visual component lists require one element type.");
            result.add(type.cast(value));
        }
        return result.build();
    }

    private static LinListTag<?> list(java.util.List<LinTag<?>> values) {
        if (values.isEmpty()) return LinListTag.empty(LinTagType.compoundTag());
        return typedList(values.getFirst().type(), values);
    }
}
