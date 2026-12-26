package com.jhuanglululu.buildex.comm;

import org.bukkit.NamespacedKey;
import org.bukkit.entity.Player;
import org.bukkit.persistence.PersistentDataType;
import org.bukkit.plugin.Plugin;

/** Each player's {@link RegionRules}, kept in the player's persistent data. Server thread. */
public final class PlayerRules {
    private final NamespacedKey key;

    public PlayerRules(Plugin plugin) {
        key = new NamespacedKey(plugin, "region_rules");
    }

    public RegionRules of(Player player) {
        String kept = player.getPersistentDataContainer().get(key, PersistentDataType.STRING);
        return kept == null ? RegionRules.NONE : RegionRules.decode(kept);
    }

    public void set(Player player, RegionRules rules) {
        player.getPersistentDataContainer().set(key, PersistentDataType.STRING, rules.encode());
    }
}
