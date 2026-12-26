package com.jhuanglululu.buildex.paper;

import com.jhuanglululu.buildex.comm.BlockRay;
import com.jhuanglululu.buildex.comm.PlayerRules;
import com.jhuanglululu.buildex.comm.Players;
import com.jhuanglululu.buildex.comm.RegionTarget;
import com.jhuanglululu.buildex.comm.Teleport;
import com.jhuanglululu.buildex.message.TellMessages;
import com.jhuanglululu.buildex.protocol.ProtocolError;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.List;
import java.util.Locale;
import java.util.concurrent.Callable;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import net.kyori.adventure.text.Component;
import org.bukkit.FluidCollisionMode;
import org.bukkit.Location;
import org.bukkit.World;
import org.bukkit.block.Block;
import org.bukkit.entity.Player;
import org.bukkit.plugin.java.JavaPlugin;
import org.bukkit.util.RayTraceResult;
import org.bukkit.util.Vector;

/** The players of the server's worlds, read and told on the server thread. */
public final class PaperPlayers implements Players {
    /** How far a player's view is followed to find the block they look at. */
    static final double TARGET_DISTANCE = 128;
    private final JavaPlugin plugin;

    private final PlayerRules rules;

    public PaperPlayers(JavaPlugin plugin, PlayerRules rules) {
        this.plugin = plugin;
        this.rules = rules;
    }

    @Override
    public List<Seen> players(String worldName) {
        return onServerThread(() -> {
            World world = world(worldName);
            List<Seen> seen = new ArrayList<>();
            for (Player player : world.getPlayers()) {
                if (RenderEntityData.hidden(player))
                    continue;
                Location eye = player.getEyeLocation(), feet = player.getLocation();
                seen.add(new Seen(
                    player.getName(),
                    List.of(eye.getX(), eye.getY(), eye.getZ()),
                    eye.getYaw(),
                    eye.getPitch(),
                    List.of(feet.getX(), feet.getY(), feet.getZ()),
                    target(player)
                ));
            }
            seen.sort(Comparator.comparing(Seen::name, String.CASE_INSENSITIVE_ORDER));
            return seen;
        });
    }

    /**
     * The block the player looks at within {@link #TARGET_DISTANCE}, hit on its outline as the
     * crosshair picks it; fluids are looked through, as the player sees the block behind them.
     * The ray walks block by block and stops at the first chunk that is not loaded, so it never
     * loads one (the world's own ray trace would).
     */
    private static Target target(Player player) {
        World world = player.getWorld();
        Location eye = player.getEyeLocation();
        Vector direction = eye.getDirection();
        Target[] found = new Target[1];
        BlockRay.walk(
            eye.getX(),
            eye.getY(),
            eye.getZ(),
            direction.getX(),
            direction.getY(),
            direction.getZ(),
            TARGET_DISTANCE,
            (x, y, z) -> {
                // Above or below the world: go on only while the ray heads back into it.
                if (y < world.getMinHeight())
                    return direction.getY() > 0;
                if (y >= world.getMaxHeight())
                    return direction.getY() < 0;
                if (!world.isChunkLoaded(x >> 4, z >> 4))
                    return false;
                Block block = world.getBlockAt(x, y, z);
                if (block.getType().isAir())
                    return true;
                RayTraceResult hit =
                    block.rayTrace(eye, direction, TARGET_DISTANCE, FluidCollisionMode.NEVER);
                if (hit == null || hit.getHitBlockFace() == null)
                    return true;
                found[0] = new Target(
                    List.of(x, y, z),
                    hit.getHitBlockFace().name().toLowerCase(Locale.ROOT),
                    block.getBlockData().getAsString()
                );
                return false;
            }
        );
        return found[0];
    }

    @Override
    public Told tell(String worldName, String text, String player, Teleport teleport) {
        return onServerThread(() -> {
            World world = world(worldName);
            List<Player> recipients = world
                .getPlayers()
                .stream()
                .filter(each -> player == null || each.getName().equalsIgnoreCase(player))
                .toList();
            if (recipients.isEmpty()) {
                if (player != null) {
                    throw new ProtocolError(
                        "player_not_found",
                        "No player named " + player + " is in world " + worldName + "."
                    );
                }
                throw new ProtocolError("no_players", "No players are in world " + worldName + ".");
            }
            boolean blocked =
                teleport != null && blocked(world, teleport, Teleport.STANDING_EYE_HEIGHT);
            Component line = teleport == null || blocked
                ? TellMessages.tell(text)
                : TellMessages.tell(
                    text,
                    teleport.x(),
                    teleport.y(),
                    teleport.z(),
                    teleport.yaw(),
                    teleport.pitch(),
                    audience -> {
                        if (audience instanceof Player clicker)
                            teleport(clicker, worldName, teleport);
                    }
                );
            recipients.forEach(each -> each.sendMessage(line));
            Double standing = blocked
                ? teleport.nearestStanding(
                    Teleport.STANDING_EYE_HEIGHT,
                    world.getMinHeight(),
                    world.getMaxHeight() - 1,
                    y -> world.getBlockAt(teleport.blockX(), y, teleport.blockZ()).isPassable()
                )
                : null;
            return new Told(recipients.stream().map(Player::getName).toList(), blocked, standing);
        });
    }

    @Override
    public List<String> rule(String worldName, boolean show, List<RegionTarget> targets) {
        return onServerThread(() -> {
            List<String> names = new ArrayList<>();
            for (Player player : world(worldName).getPlayers()) {
                rules.set(player, rules.of(player).with(show, targets));
                if (!RenderEntityData.hidden(player))
                    names.add(player.getName());
            }
            names.sort(String.CASE_INSENSITIVE_ORDER);
            return names;
        });
    }

    /**
     * Teleports the player into a region: standing at the center of its box, or in the first free
     * place above that, up to the top of the world. Runs on the server thread.
     */
    public void teleportInto(Player player, String worldName, List<Integer> box) {
        World world = plugin.getServer().getWorld(worldName);
        if (world == null) {
            player.sendMessage(TellMessages.teleportWorldGone(worldName));
            return;
        }
        double eyeHeight = player.getEyeHeight(true);
        double x = (box.get(0) + box.get(3) + 1) / 2.0, z = (box.get(2) + box.get(5) + 1) / 2.0;
        for (
            int feet = Math.floorDiv(box.get(1) + box.get(4) + 1, 2);
            feet < world.getMaxHeight() - 1;
            feet++
        ) {
            Teleport target = new Teleport(x, feet + eyeHeight, z, null, null);
            if (blocked(world, target, eyeHeight))
                continue;
            teleport(player, worldName, target);
            return;
        }
        player.sendMessage(TellMessages.teleportBlocked());
    }

    /** Runs when the button is clicked; the target is checked again, since blocks may have changed since the line was sent. */
    private void teleport(Player clicker, String worldName, Teleport teleport) {
        World world = plugin.getServer().getWorld(worldName);
        if (world == null) {
            clicker.sendMessage(TellMessages.teleportWorldGone(worldName));
            return;
        }
        // Standing eye height for this player's scale, so the eyes end up at the target.
        double eyeHeight = clicker.getEyeHeight(true);
        if (blocked(world, teleport, eyeHeight)) {
            clicker.sendMessage(TellMessages.teleportBlocked());
            return;
        }
        Location here = clicker.getLocation();
        var _ = clicker
            .teleportAsync(new Location(
                world,
                teleport.x(),
                teleport.feetY(eyeHeight),
                teleport.z(),
                teleport.yaw() == null ? here.getYaw() : teleport.yaw(),
                teleport.pitch() == null ? here.getPitch() : teleport.pitch()
            ))
            .whenComplete((moved, failure) -> {
                if (failure != null || !Boolean.TRUE.equals(moved))
                    clicker.sendMessage(TellMessages.teleportFailed());
            });
    }

    /** The feet and head blocks must be inside the world height and passable. Runs on the server thread. */
    static boolean blocked(World world, Teleport teleport, double eyeHeight) {
        if (!teleport.insideHeight(eyeHeight, world.getMinHeight(), world.getMaxHeight() - 1))
            return true;
        int x = teleport.blockX(), y = teleport.feetBlockY(eyeHeight), z = teleport.blockZ();
        return !world.getBlockAt(x, y, z).isPassable()
            || !world.getBlockAt(x, y + 1, z).isPassable();
    }

    private World world(String name) {
        World world = plugin.getServer().getWorld(name);
        if (world == null)
            throw new ProtocolError(
                "world_not_found",
                "World \""
                    + name
                    + "\" is no longer loaded on the server; try again once it is loaded."
            );
        return world;
    }

    /** {@code work}'s result, run on the server thread within 15 s. */
    private <T> T onServerThread(Callable<T> work) {
        try {
            return plugin
                .getServer()
                .getScheduler()
                .callSyncMethod(plugin, work)
                .get(15, TimeUnit.SECONDS);
        } catch (ExecutionException e) {
            if (e.getCause() instanceof ProtocolError error)
                throw error;
            throw new IllegalStateException("A task on the server thread failed", e.getCause());
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            throw new ProtocolError(
                "server_stopping",
                "The server is stopping; reconnect when it is back."
            );
        } catch (TimeoutException e) {
            throw new ProtocolError(
                "timeout",
                "The server thread did not answer within 15 s; retry."
            );
        }
    }
}
