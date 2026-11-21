package com.jhuanglululu.buildex.world;

import java.util.List;

/**
 * A write checked the way the world checks it, without writing: {@code states} has the world's
 * own name for each of the write's states, as reads are compared, and {@code cells} has, for
 * each cell, the block the world would store.
 */
public record Prepared(List<String> states, List<Block> cells) {}
