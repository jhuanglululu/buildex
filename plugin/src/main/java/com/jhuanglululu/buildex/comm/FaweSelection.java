package com.jhuanglululu.buildex.comm;

import com.sk89q.worldedit.IncompleteRegionException;
import com.sk89q.worldedit.LocalSession;
import com.sk89q.worldedit.WorldEdit;
import com.sk89q.worldedit.bukkit.BukkitAdapter;
import com.sk89q.worldedit.math.BlockVector3;
import com.sk89q.worldedit.regions.CuboidRegion;
import com.sk89q.worldedit.regions.Region;
import com.sk89q.worldedit.world.World;
import java.util.List;
import org.bukkit.entity.Player;

/** Reads a player's WorldEdit selection. Only loaded once FastAsyncWorldEdit is known to be enabled. */
final class FaweSelection {
    /** A cuboid of block corners, inclusive. */
    record Cuboid(String world, int minX, int minY, int minZ, int maxX, int maxY, int maxZ) {
        /** {@code [x1, y1, z1, x2, y2, z2]}, lower corner first. */
        List<Integer> box() {
            return List.of(minX, minY, minZ, maxX, maxY, maxZ);
        }
    }

    private FaweSelection() {}

    /** The complete cuboid selection and its world, or null when there is none or it is another shape. */
    static Cuboid of(Player player) {
        LocalSession session =
            WorldEdit.getInstance().getSessionManager().getIfPresent(BukkitAdapter.adapt(player));
        if (session == null)
            return null;
        World world = session.getSelectionWorld();
        if (world == null)
            return null;
        Region region;
        try {
            region = session.getSelection(world);
        } catch (IncompleteRegionException incomplete) {
            return null;
        }
        if (!(region instanceof CuboidRegion))
            return null;
        BlockVector3 min = region.getMinimumPoint(), max = region.getMaximumPoint();
        return new Cuboid(world.getName(), min.x(), min.y(), min.z(), max.x(), max.y(), max.z());
    }
}
