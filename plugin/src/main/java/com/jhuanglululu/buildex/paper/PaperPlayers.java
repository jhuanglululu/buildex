package com.jhuanglululu.buildex.paper;

import com.jhuanglululu.buildex.comm.Players;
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
import org.bukkit.attribute.Attribute;
import org.bukkit.attribute.AttributeInstance;
import org.bukkit.block.Block;
import org.bukkit.entity.Player;
import org.bukkit.plugin.java.JavaPlugin;
import org.bukkit.util.RayTraceResult;

/** The players of the server's worlds, read and told on the server thread. */
public final class PaperPlayers implements Players {
    /** Reach when a player has no block interaction range attribute, as in survival. */
    private static final double DEFAULT_REACH = 4.5;
    private final JavaPlugin plugin;

    public PaperPlayers(JavaPlugin plugin) { this.plugin = plugin; }

    @Override public List<Seen> players(String worldName) {
        return onServerThread(() -> {
            World world = world(worldName);
            List<Seen> seen = new ArrayList<>();
            for (Player player : world.getPlayers()) {
                if (RenderEntityData.hidden(player)) continue;
                Location eye = player.getEyeLocation(), feet = player.getLocation();
                seen.add(new Seen(player.getName(), List.of(eye.getX(), eye.getY(), eye.getZ()), eye.getYaw(), eye.getPitch(),
                        List.of(feet.getX(), feet.getY(), feet.getZ()), target(player)));
            }
            seen.sort(Comparator.comparing(Seen::name, String.CASE_INSENSITIVE_ORDER));
            return seen;
        });
    }

    /** The block in reach the player looks at; fluids are looked through, as the player sees the block behind them. */
    private static Target target(Player player) {
        AttributeInstance range = player.getAttribute(Attribute.BLOCK_INTERACTION_RANGE);
        RayTraceResult hit = player.rayTraceBlocks(range == null ? DEFAULT_REACH : range.getValue(), FluidCollisionMode.NEVER);
        if (hit == null || hit.getHitBlock() == null || hit.getHitBlockFace() == null) return null;
        Block block = hit.getHitBlock();
        return new Target(List.of(block.getX(), block.getY(), block.getZ()), hit.getHitBlockFace().name().toLowerCase(Locale.ROOT),
                block.getBlockData().getAsString());
    }

    @Override public Told tell(String worldName, String text, String player, Teleport teleport) {
        return onServerThread(() -> {
            World world = world(worldName);
            List<Player> recipients = world.getPlayers().stream()
                    .filter(each -> player == null || each.getName().equalsIgnoreCase(player)).toList();
            if (recipients.isEmpty()) {
                if (player != null) {
                    throw new ProtocolError("player_not_found", "No player named " + player + " is in world " + worldName + ".");
                }
                throw new ProtocolError("no_players", "No players are in world " + worldName + ".");
            }
            boolean blocked = teleport != null && blocked(world, teleport, Teleport.STANDING_EYE_HEIGHT);
            Component line = teleport == null || blocked ? TellMessages.tell(text)
                    : TellMessages.tell(text, teleport.x(), teleport.y(), teleport.z(), teleport.yaw(), teleport.pitch(),
                            audience -> {
                                if (audience instanceof Player clicker) teleport(clicker, worldName, teleport);
                            });
            recipients.forEach(each -> each.sendMessage(line));
            return new Told(recipients.stream().map(Player::getName).toList(), blocked);
        });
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
        var _ = clicker.teleportAsync(new Location(world, teleport.x(), teleport.feetY(eyeHeight), teleport.z(),
                        teleport.yaw() == null ? here.getYaw() : teleport.yaw(), teleport.pitch() == null ? here.getPitch() : teleport.pitch()))
                .whenComplete((moved, failure) -> {
                    if (failure != null || !Boolean.TRUE.equals(moved)) clicker.sendMessage(TellMessages.teleportFailed());
                });
    }

    /** The feet and head blocks must be inside the world height and passable. Runs on the server thread. */
    static boolean blocked(World world, Teleport teleport, double eyeHeight) {
        if (!teleport.insideHeight(eyeHeight, world.getMinHeight(), world.getMaxHeight() - 1)) return true;
        int x = teleport.blockX(), y = teleport.feetBlockY(eyeHeight), z = teleport.blockZ();
        return !world.getBlockAt(x, y, z).isPassable() || !world.getBlockAt(x, y + 1, z).isPassable();
    }

    private World world(String name) {
        World world = plugin.getServer().getWorld(name);
        if (world == null) throw new ProtocolError("world_not_found", "World \"" + name + "\" is no longer loaded on the server; try again once it is loaded.");
        return world;
    }

    /** {@code work}'s result, run on the server thread within 15 s. */
    private <T> T onServerThread(Callable<T> work) {
        try {
            return plugin.getServer().getScheduler().callSyncMethod(plugin, work).get(15, TimeUnit.SECONDS);
        } catch (ExecutionException e) {
            if (e.getCause() instanceof ProtocolError error) throw error;
            throw new IllegalStateException("A task on the server thread failed", e.getCause());
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            throw new ProtocolError("server_stopping", "The server is stopping; reconnect when it is back.");
        } catch (TimeoutException e) {
            throw new ProtocolError("timeout", "The server thread did not answer within 15 s; retry.");
        }
    }
}
