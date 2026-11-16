package com.jhuanglululu.buildex.world;

import java.util.List;

/** What the protocol server serves: the worlds, the block catalog and the versions. */
public interface Backend {
    String pluginVersion();

    String minecraftVersion();

    /** The worlds now, in a stable order; safe to call on any thread. */
    List<WorldAccess> worlds();

    /** Null when the catalog could not be read. */
    Catalog catalog();
}
