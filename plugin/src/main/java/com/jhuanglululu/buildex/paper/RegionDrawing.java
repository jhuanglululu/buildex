package com.jhuanglululu.buildex.paper;

import com.jhuanglululu.buildex.comm.PlayerRules;
import com.jhuanglululu.buildex.comm.Region;
import com.jhuanglululu.buildex.comm.RegionParts;
import com.jhuanglululu.buildex.comm.RegionParts.Look;
import com.jhuanglululu.buildex.comm.RegionParts.Part;
import com.jhuanglululu.buildex.comm.RegionRules;
import com.jhuanglululu.buildex.comm.Regions;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.UUID;
import java.util.function.BiConsumer;
import net.kyori.adventure.text.Component;
import net.kyori.adventure.text.format.TextColor;
import org.bukkit.Color;
import org.bukkit.DyeColor;
import org.bukkit.Location;
import org.bukkit.Material;
import org.bukkit.Server;
import org.bukkit.World;
import org.bukkit.entity.BlockDisplay;
import org.bukkit.entity.Display;
import org.bukkit.entity.Player;
import org.bukkit.entity.TextDisplay;
import org.bukkit.plugin.IllegalPluginAccessException;
import org.bukkit.plugin.java.JavaPlugin;
import org.bukkit.scheduler.BukkitTask;
import org.bukkit.util.Transformation;
import org.joml.AxisAngle4f;
import org.joml.Vector3f;

/**
 * Draws each player the regions their rules show, every half second. The regions are read and the
 * parts chosen off the server thread, since that may read files or wait for a commit being saved;
 * then the server thread spawns, shows, hides and removes displays to match.
 *
 * <p>A part is one entity however many players see it. It is hidden by default and shown to the
 * players who need it, so nothing of a region reaches the client of a player who hides it.
 * Displays are never saved with the world, carry {@link AnnotationDrawing#TAG} so captures leave
 * them out, and are spawned only into chunks that are already loaded; one that goes with its
 * chunk comes back once the chunk loads again.
 */
public final class RegionDrawing implements AutoCloseable {
    /** Displays spawned in one pass; the rest follow in the next ones, so many new regions do not stall a tick. */
    private static final int SPAWNS_PER_PASS = 256;

    /** A player as the choosing sees them. */
    private record Viewer(UUID id, String world, double x, double y, double z, RegionRules rules) {}

    /** What is spawned for a part, and the players it was shown to. */
    private record Drawn(Display display, Set<UUID> viewers) {}

    private final JavaPlugin plugin;
    private final Regions regions;
    private final PlayerRules rules;
    private final BiConsumer<String, Throwable> unexpected;
    /** By world name. Server thread. */
    private final Map<String, Map<Part, Drawn>> drawn = new HashMap<>();
    private final BukkitTask task;
    /** Whether parts are being chosen; the next pass waits for it. Server thread. */
    private boolean choosing;
    private volatile boolean closed;

    public RegionDrawing(
        JavaPlugin plugin,
        Regions regions,
        PlayerRules rules,
        BiConsumer<String, Throwable> unexpected
    ) {
        this.plugin = plugin;
        this.regions = regions;
        this.rules = rules;
        this.unexpected = unexpected;
        task = plugin.getServer().getScheduler().runTaskTimer(plugin, this::pass, 10, 10);
    }

    private void pass() {
        if (choosing)
            return;
        List<Viewer> viewers = new ArrayList<>();
        for (Player player : plugin.getServer().getOnlinePlayers()) {
            Location eye = player.getEyeLocation();
            viewers.add(new Viewer(
                player.getUniqueId(),
                player.getWorld().getName(),
                eye.getX(),
                eye.getY(),
                eye.getZ(),
                rules.of(player)
            ));
        }
        if (viewers.isEmpty() && drawn.isEmpty())
            return;
        choosing = true;
        plugin.getServer().getScheduler().runTaskAsynchronously(plugin, () -> {
            Map<String, Map<Part, Set<UUID>>> wanted = null;
            try {
                wanted = choose(viewers);
            } catch (RuntimeException failure) {
                unexpected.accept("Drawing regions", failure);
            }
            Map<String, Map<Part, Set<UUID>>> chosen = wanted;
            if (closed)
                return;
            try {
                plugin.getServer().getScheduler().runTask(plugin, () -> {
                    choosing = false;
                    if (chosen != null && !closed)
                        show(chosen);
                });
            } catch (IllegalPluginAccessException disabledMeanwhile) {
                // The plugin stopped between the check and the call.
            }
        });
    }

    /** The parts to draw in each world and who sees them, nearest to a player first. */
    private Map<String, Map<Part, Set<UUID>>> choose(List<Viewer> viewers) {
        Map<String, List<Region>> byWorld = new HashMap<>();
        Map<String, Map<Part, Set<UUID>>> wanted = new HashMap<>();
        for (Viewer viewer : viewers) {
            List<Look> looks = byWorld
                .computeIfAbsent(viewer.world(), regions::list)
                .stream()
                .filter(viewer.rules()::shows)
                .map(Look::of)
                .toList();
            Map<Part, Set<UUID>> ofWorld =
                wanted.computeIfAbsent(viewer.world(), key -> new LinkedHashMap<>());
            for (Part part : RegionParts.near(looks, viewer.x(), viewer.y(), viewer.z())) {
                ofWorld.computeIfAbsent(part, key -> new HashSet<>()).add(viewer.id());
            }
        }
        return wanted;
    }

    /** Makes the worlds' displays match {@code wanted}. */
    private void show(Map<String, Map<Part, Set<UUID>>> wanted) {
        Server server = plugin.getServer();
        for (
            Iterator<Map.Entry<String, Map<Part, Drawn>>> worlds = drawn.entrySet().iterator();
            worlds.hasNext();
        ) {
            Map.Entry<String, Map<Part, Drawn>> world = worlds.next();
            Map<Part, Set<UUID>> kept = wanted.getOrDefault(world.getKey(), Map.of());
            world.getValue().entrySet().removeIf(entry -> {
                if (kept.containsKey(entry.getKey()) && entry.getValue().display().isValid())
                    return false;
                entry.getValue().display().remove();
                return true;
            });
            if (world.getValue().isEmpty())
                worlds.remove();
        }
        int spawns = SPAWNS_PER_PASS;
        for (Map.Entry<String, Map<Part, Set<UUID>>> each : wanted.entrySet()) {
            World world = server.getWorld(each.getKey());
            if (world == null)
                continue;
            Map<Part, Drawn> ofWorld = drawn.computeIfAbsent(each.getKey(), key -> new HashMap<>());
            for (Map.Entry<Part, Set<UUID>> entry : each.getValue().entrySet()) {
                Part part = entry.getKey();
                Drawn current = ofWorld.get(part);
                if (current == null) {
                    if (
                        spawns == 0
                        || !world.isChunkLoaded(
                            (int) Math.floor(part.x()) >> 4,
                            (int) Math.floor(part.z()) >> 4
                        )
                    )
                        continue;
                    spawns--;
                    current = new Drawn(
                        part.axis() == RegionParts.NAME ? name(world, part) : bar(world, part),
                        new HashSet<>()
                    );
                    ofWorld.put(part, current);
                }
                showTo(server, world, current, entry.getValue());
            }
        }
    }

    /** Shows the display to exactly {@code viewers}, of those still in {@code world}. */
    private void showTo(Server server, World world, Drawn drawn, Set<UUID> viewers) {
        drawn.viewers().removeIf(id -> {
            Player player = server.getPlayer(id);
            if (player != null && viewers.contains(id) && player.getWorld().equals(world))
                return false;
            if (player != null)
                player.hideEntity(plugin, drawn.display());
            return true;
        });
        for (UUID id : viewers) {
            Player player = server.getPlayer(id);
            // Asked of the player, not of the viewers kept here: one who left and came back sees nothing yet.
            if (
                player == null || !player.getWorld().equals(world) || player.canSee(drawn.display())
            )
                continue;
            player.showEntity(plugin, drawn.display());
            drawn.viewers().add(id);
        }
    }

    private static Color color(Look look) {
        return DyeColor.valueOf(look.color().toUpperCase(Locale.ROOT)).getColor();
    }

    private static void common(Display display) {
        display.setPersistent(false);
        display.setVisibleByDefault(false);
        display.addScoreboardTag(AnnotationDrawing.TAG);
        // The client hides displays past 64 blocks times this factor; the tracking range still applies.
        display.setViewRange(16f);
    }

    /** A thin glowing bar of the color's concrete along one edge piece. */
    private static BlockDisplay bar(World world, Part part) {
        Vector3f scale = new Vector3f(RegionParts.EDGE);
        scale.setComponent(part.axis(), (float) (part.to() - part.from()));
        Vector3f translation = new Vector3f(-RegionParts.EDGE / 2);
        translation.setComponent(part.axis(), (float) part.from());
        Material concrete =
            Material.valueOf(part.look().color().toUpperCase(Locale.ROOT) + "_CONCRETE");
        return world.spawn(
            new Location(world, part.x(), part.y(), part.z()),
            BlockDisplay.class,
            entity -> {
                common(entity);
                entity.setBlock(concrete.createBlockData());
                entity.setTransformation(new Transformation(
                    translation,
                    new AxisAngle4f(),
                    scale,
                    new AxisAngle4f()
                ));
                entity.setBrightness(new Display.Brightness(15, 15));
                entity.setGlowing(true);
                entity.setGlowColorOverride(color(part.look()));
            }
        );
    }

    /** The region's name, facing the player and seen through blocks. */
    private static TextDisplay name(World world, Part part) {
        float scale = RegionParts.nameScale(part.look().box());
        return world
            .spawn(
                new Location(world, part.x(), part.y(), part.z()),
                TextDisplay.class,
                entity -> {
                    common(entity);
                    entity.setBillboard(Display.Billboard.CENTER);
                    entity.setSeeThrough(true);
                    // One line: the longest name is wider than the default 200 pixels.
                    entity.setLineWidth(1_000);
                    entity.setBrightness(new Display.Brightness(15, 15));
                    // Text stands on its position; half its height of a quarter block puts its middle there.
                    entity.setTransformation(new Transformation(
                        new Vector3f(0, -0.125f * scale, 0),
                        new AxisAngle4f(),
                        new Vector3f(scale),
                        new AxisAngle4f()
                    ));
                    entity.text(Component.text(
                        part.look().name(),
                        TextColor.color(color(part.look()).asRGB())
                    ));
                }
            );
    }

    /** Stops drawing and removes every display. */
    @Override
    public void close() {
        closed = true;
        task.cancel();
        drawn.values()
            .forEach(ofWorld -> ofWorld.values().forEach(each -> each.display().remove()));
        drawn.clear();
    }
}
