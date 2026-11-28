package com.jhuanglululu.buildex.fake;

import com.google.gson.JsonParser;
import com.jhuanglululu.buildex.world.Backend;
import com.jhuanglululu.buildex.world.Catalog;
import com.jhuanglululu.buildex.world.WorldAccess;
import java.util.List;

/** One {@link FakeWorld} named {@code world} and a catalog of a few blocks. */
public final class FakeBackend implements Backend {
    private static final String BLOCKS = """
            [{"id":"minecraft:air","default_state":"minecraft:air","properties":{},"tags":["minecraft:air"],"sturdy":"none","cover":"none"},
             {"id":"minecraft:oak_stairs","default_state":"minecraft:oak_stairs[facing=north,half=bottom,shape=straight,waterlogged=false]",
              "properties":{"facing":["east","north","south","west"],"half":["bottom","top"],
                "shape":["inner_left","inner_right","outer_left","outer_right","straight"],"waterlogged":["false","true"]},
              "tags":["minecraft:stairs","minecraft:wooden_stairs"],"sturdy":"none","cover":"none"},
             {"id":"minecraft:stone","default_state":"minecraft:stone","properties":{},"tags":["minecraft:base_stone_overworld"],
              "sturdy":"all","cover":"all"},
             {"id":"minecraft:oak_sign","default_state":"minecraft:oak_sign[rotation=0,waterlogged=false]",
              "properties":{"rotation":["0","1","2","3","4","5","6","7","8","9","10","11","12","13","14","15"],"waterlogged":["false","true"]},
              "tags":["minecraft:signs","minecraft:standing_signs"],"sturdy":"none","cover":"none"},
             {"id":"minecraft:oak_wall_sign","default_state":"minecraft:oak_wall_sign[facing=north,waterlogged=false]",
              "properties":{"facing":["north","south","west","east"],"waterlogged":["false","true"]},
              "tags":["minecraft:signs","minecraft:wall_signs"],"sturdy":"none","cover":"none"},
             {"id":"minecraft:oak_hanging_sign","default_state":"minecraft:oak_hanging_sign[attached=false,rotation=0,waterlogged=false]",
              "properties":{"attached":["false","true"],"rotation":["0","1","2","3","4","5","6","7","8","9","10","11","12","13","14","15"],
                "waterlogged":["false","true"]},
              "tags":["minecraft:all_hanging_signs","minecraft:ceiling_hanging_signs"],"sturdy":"none","cover":"none"}]""";
    public final FakeWorld world = new FakeWorld("world");
    public final FakePlayers players = new FakePlayers(this);
    private final Catalog catalog = Catalog.of(JsonParser.parseString(BLOCKS).getAsJsonArray(),
            List.of("minecraft:base", "minecraft:stripe_top"));

    @Override public String pluginVersion() { return "0.1.0-fake"; }
    @Override public String minecraftVersion() { return "26.3"; }
    @Override public List<WorldAccess> worlds() { return List.of(world); }
    @Override public Catalog catalog() { return catalog; }
}
