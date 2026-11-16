package com.jhuanglululu.buildex.protocol;

import com.google.gson.JsonObject;
import com.jhuanglululu.buildex.world.CellList;
import java.util.List;
import java.util.Map;

/**
 * The params of a {@code commit}, decoded but not yet checked against a world. {@code data} maps
 * an index into {@code cells} to block-entity data.
 */
record CommitRequest(String branch, String request_id, String kind, String label, List<Integer> origin,
        List<String> states, CellList cells, Map<Integer, JsonObject> data, CellList reads) {}
