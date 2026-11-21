package com.jhuanglululu.buildex.world;

import com.google.gson.JsonObject;
import java.util.Objects;

/**
 * A block as the protocol shows it: the full state and its block-entity data in the protocol's
 * form, or null when the block has none Buildex writes.
 */
public record Block(String state, JsonObject data) {
    public Block {
        Objects.requireNonNull(state);
        data = data == null ? null : data.deepCopy();
    }

    @Override public JsonObject data() { return data == null ? null : data.deepCopy(); }
}
