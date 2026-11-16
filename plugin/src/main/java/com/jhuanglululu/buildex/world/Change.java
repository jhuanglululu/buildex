package com.jhuanglululu.buildex.world;

import com.google.gson.JsonElement;

/**
 * One cell a write changed: the state and block-entity data before and after. Data is null for a
 * block without the data Buildex reads and writes.
 */
public record Change(int x, int y, int z, String before, String after, JsonElement beforeData, JsonElement afterData) {}
