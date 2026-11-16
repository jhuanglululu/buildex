package com.jhuanglululu.buildex.world;

import com.google.gson.JsonObject;
import java.util.List;
import java.util.Map;

/**
 * A validated commit for one world. Every state index is inside {@code states}, every position
 * inside the world, each position appears once in {@code cells}, and {@code data} maps an index
 * into {@code cells} to its block-entity data.
 */
public record Write(List<String> states, CellList cells, Map<Integer, JsonObject> data, CellList reads) {
    /** The first cell or read that uses state {@code index}, as messages name it; null when none does. */
    public String firstUse(int index) {
        for (CellList list : List.of(cells, reads)) {
            for (int i = 0; i < list.size(); i++) if (list.state(i) == index) return list.position(i);
        }
        return null;
    }
}
