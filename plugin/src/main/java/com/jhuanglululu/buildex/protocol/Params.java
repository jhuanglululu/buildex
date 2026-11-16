package com.jhuanglululu.buildex.protocol;

import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonPrimitive;
import java.math.BigDecimal;

/** Typed reads of a request's params; a missing or wrong value is {@code invalid_params} naming it. */
final class Params {
    private Params() {}

    static String string(JsonObject params, String name) {
        JsonElement value = params.get(name);
        if (value == null || value.isJsonNull()) throw ProtocolError.invalidParams("Missing params." + name + ".");
        if (!(value instanceof JsonPrimitive primitive) || !primitive.isString()) {
            throw ProtocolError.invalidParams("params." + name + " must be a string.");
        }
        return primitive.getAsString();
    }

    /** Null when absent. */
    static String optionalString(JsonObject params, String name) {
        JsonElement value = params.get(name);
        return value == null || value.isJsonNull() ? null : string(params, name);
    }

    static int integer(JsonObject params, String name) {
        JsonElement value = params.get(name);
        if (value == null || value.isJsonNull()) throw ProtocolError.invalidParams("Missing params." + name + ".");
        Integer number = integer(value);
        if (number == null) throw ProtocolError.invalidParams("params." + name + " must be a whole number.");
        return number;
    }

    /** The value as an int, or null when it is not a whole number in range. */
    static Integer integer(JsonElement value) {
        if (!(value instanceof JsonPrimitive primitive) || !primitive.isNumber()) return null;
        try {
            return new BigDecimal(primitive.getAsString()).intValueExact();
        } catch (ArithmeticException | NumberFormatException notWhole) {
            return null;
        }
    }

    static JsonArray array(JsonObject params, String name) {
        JsonElement value = params.get(name);
        if (value == null || value.isJsonNull()) throw ProtocolError.invalidParams("Missing params." + name + ".");
        if (!value.isJsonArray()) throw ProtocolError.invalidParams("params." + name + " must be a list.");
        return value.getAsJsonArray();
    }

    /** {@code [a, b, c]} of whole numbers, or null when the value is not that. */
    static int[] triple(JsonElement value) {
        if (!value.isJsonArray() || value.getAsJsonArray().size() != 3) return null;
        int[] result = new int[3];
        for (int i = 0; i < 3; i++) {
            Integer number = integer(value.getAsJsonArray().get(i));
            if (number == null) return null;
            result[i] = number;
        }
        return result;
    }
}
