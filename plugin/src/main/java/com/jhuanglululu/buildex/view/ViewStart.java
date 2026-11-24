package com.jhuanglululu.buildex.view;

import java.util.UUID;
import org.bukkit.GameMode;
import org.bukkit.Location;
import org.bukkit.NamespacedKey;
import org.bukkit.World;
import org.bukkit.entity.Player;
import org.bukkit.event.player.PlayerTeleportEvent;
import org.bukkit.persistence.PersistentDataContainer;
import org.bukkit.persistence.PersistentDataType;
import org.bukkit.plugin.Plugin;

/**
 * What a player had when their view started: flight, game mode, and the exact location and
 * rotation. Viewing gives flight and lets the player move through the world's blocks, so a view
 * that ends puts both back. It is kept in the player's persistent data while they view, so a
 * crash, a quit, or a stop without this plugin puts it back at the next join. Server thread.
 */
final class ViewStart {
    /** Keeps one view's start: {@code allowFlight flying gameMode world x y z yaw pitch}, space separated. */
    private final NamespacedKey key;

    ViewStart(Plugin plugin) { key = new NamespacedKey(plugin, "view_start"); }

    /** Keeps the player's flight, game mode and location, unless a view already kept them, and gives flight. */
    void keep(Player player) {
        PersistentDataContainer data = player.getPersistentDataContainer();
        if (!data.has(key, PersistentDataType.STRING)) {
            Location at = player.getLocation();
            data.set(key, PersistentDataType.STRING, String.join(" ", player.getAllowFlight() ? "1" : "0",
                    player.isFlying() ? "1" : "0", player.getGameMode().name(), at.getWorld().getUID().toString(),
                    Double.toString(at.getX()), Double.toString(at.getY()), Double.toString(at.getZ()),
                    Float.toString(at.getYaw()), Float.toString(at.getPitch())));
        }
        player.setAllowFlight(true);
    }

    /** Flight again after a game mode change took it, while viewing. */
    static void keepFlying(Player player) {
        if (!player.getAllowFlight()) player.setAllowFlight(true);
    }

    boolean kept(Player player) { return player.getPersistentDataContainer().has(key, PersistentDataType.STRING); }

    /**
     * Puts the player back where the view started, with the flight they had then (after a game
     * mode change while viewing: the new mode's default flight), and forgets the start unless
     * {@code forget} is false. Returns false when nothing was kept. When the start's world is
     * no longer loaded, the player goes to the spawn of the world they are in.
     */
    boolean restore(Player player, boolean forget) {
        PersistentDataContainer data = player.getPersistentDataContainer();
        String kept = data.get(key, PersistentDataType.STRING);
        if (kept == null) return false;
        if (forget) data.remove(key);
        String[] parts = kept.split(" ", -1);
        Location start = null;
        boolean allowed, flying;
        if (parts.length == 9 && parts[2].equals(player.getGameMode().name())) {
            allowed = parts[0].equals("1");
            flying = parts[1].equals("1");
        } else {
            allowed = player.getGameMode() == GameMode.CREATIVE || player.getGameMode() == GameMode.SPECTATOR;
            flying = player.getGameMode() == GameMode.SPECTATOR;
        }
        if (parts.length == 9) {
            try {
                World world = player.getServer().getWorld(UUID.fromString(parts[3]));
                if (world != null) {
                    start = new Location(world, Double.parseDouble(parts[4]), Double.parseDouble(parts[5]),
                            Double.parseDouble(parts[6]), Float.parseFloat(parts[7]), Float.parseFloat(parts[8]));
                }
            } catch (IllegalArgumentException unreadable) {
                start = null;
            }
        }
        if (start == null) start = player.getWorld().getSpawnLocation();
        player.setAllowFlight(allowed);
        if (allowed) player.setFlying(flying);
        player.setFallDistance(0);
        player.teleport(start, PlayerTeleportEvent.TeleportCause.PLUGIN);
        player.setFallDistance(0);
        return true;
    }
}
