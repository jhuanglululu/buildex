package com.jhuanglululu.buildex.world;

import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import java.util.Set;

/**
 * The two parts of a block's block-entity data in a section. The shown fields are what the
 * renderer draws ({@code clientSnbt}, {@code powered}, {@code animation}, {@code shelfItems});
 * the written fields are what a commit takes and what worktrees store and compare.
 */
public final class BlockEntityFields {
    public static final Set<String> SHOWN = Set.of("clientSnbt", "powered", "animation", "shelfItems");

    private BlockEntityFields() {}

    /**
     * The written fields of section data, or null when it has only shown fields (a chest's, for
     * example). An empty object stays empty, so a commit still refuses it where data is not taken.
     */
    public static JsonObject written(JsonElement data) {
        if (data == null || !data.isJsonObject()) return null;
        JsonObject written = new JsonObject();
        for (var entry : data.getAsJsonObject().entrySet()) {
            if (!SHOWN.contains(entry.getKey())) written.add(entry.getKey(), entry.getValue().deepCopy());
        }
        return written.isEmpty() && !data.getAsJsonObject().isEmpty() ? null : written;
    }
}
