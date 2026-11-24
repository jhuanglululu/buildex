package com.jhuanglululu.buildex.view;

import io.papermc.paper.event.player.PlayerFailMoveEvent;
import io.papermc.paper.event.player.PlayerItemFrameChangeEvent;
import java.util.Set;
import org.bukkit.block.Block;
import org.bukkit.damage.DamageType;
import org.bukkit.entity.Entity;
import org.bukkit.entity.Player;
import org.bukkit.entity.Projectile;
import org.bukkit.event.Cancellable;
import org.bukkit.event.EventHandler;
import org.bukkit.event.EventPriority;
import org.bukkit.event.Listener;
import org.bukkit.event.block.BlockBreakEvent;
import org.bukkit.event.block.BlockDamageEvent;
import org.bukkit.event.block.BlockPlaceEvent;
import org.bukkit.event.block.BlockReceiveGameEvent;
import org.bukkit.event.block.SignChangeEvent;
import org.bukkit.event.entity.EntityChangeBlockEvent;
import org.bukkit.event.entity.EntityCombustByBlockEvent;
import org.bukkit.event.entity.EntityDamageByEntityEvent;
import org.bukkit.event.entity.EntityDamageEvent;
import org.bukkit.event.entity.EntityPickupItemEvent;
import org.bukkit.event.entity.EntityPlaceEvent;
import org.bukkit.event.entity.ProjectileLaunchEvent;
import org.bukkit.event.hanging.HangingBreakByEntityEvent;
import org.bukkit.event.hanging.HangingPlaceEvent;
import org.bukkit.event.player.PlayerArmorStandManipulateEvent;
import org.bukkit.event.player.PlayerBucketEmptyEvent;
import org.bukkit.event.player.PlayerBucketEntityEvent;
import org.bukkit.event.player.PlayerBucketFillEvent;
import org.bukkit.event.player.PlayerDropItemEvent;
import org.bukkit.event.player.PlayerInteractEntityEvent;
import org.bukkit.event.player.PlayerInteractEvent;
import org.bukkit.event.vehicle.VehicleDamageEvent;
import org.bukkit.event.vehicle.VehicleDestroyEvent;

/**
 * Keeps viewers from changing {@code main}: everything a viewing player does to blocks and
 * entities is cancelled, the server accepts the moves their client makes against the blocks it
 * shows, and the world's blocks they stand in do not hurt them.
 */
public final class ReadOnly implements Listener {
    /** Damage from the world's blocks where the viewer is, which their client may not show. */
    private static final Set<DamageType> FROM_BLOCKS = Set.of(DamageType.IN_WALL, DamageType.CACTUS, DamageType.SWEET_BERRY_BUSH,
            DamageType.HOT_FLOOR, DamageType.LAVA, DamageType.IN_FIRE, DamageType.ON_FIRE, DamageType.CAMPFIRE, DamageType.FREEZE,
            DamageType.DROWN);

    private final Views views;

    public ReadOnly(Views views) { this.views = views; }

    private boolean viewer(Entity entity) {
        if (entity instanceof Projectile projectile && projectile.getShooter() instanceof Entity shooter) entity = shooter;
        return entity instanceof Player player && views.isViewing(player);
    }

    /** Cancels and tells the player, at most once every few seconds. */
    private void refuse(Cancellable event, Player player) {
        event.setCancelled(true);
        views.toldReadOnly(player);
    }

    /** As {@link #refuse}, and sends the cell and its neighbours again after the server's own answer. */
    private void refuse(Cancellable event, Player player, Block block) {
        refuse(event, player);
        if (block != null) views.refreshNextTick(player, block.getX(), block.getY(), block.getZ());
    }

    // ---- Blocks

    @EventHandler(priority = EventPriority.LOWEST)
    public void onInteract(PlayerInteractEvent event) {
        if (!viewer(event.getPlayer())) return;
        // Stepping on plates, farmland and tripwire is not worth a chat line.
        if (event.getAction() == org.bukkit.event.block.Action.PHYSICAL) {
            event.setCancelled(true);
            return;
        }
        boolean onBlock = event.getAction() == org.bukkit.event.block.Action.RIGHT_CLICK_BLOCK
                || event.getAction() == org.bukkit.event.block.Action.LEFT_CLICK_BLOCK;
        if (onBlock) refuse(event, event.getPlayer(), event.getClickedBlock()); else event.setCancelled(true);
    }

    /** Also {@code BlockMultiPlaceEvent}, which is fired through this event's handlers. */
    @EventHandler(priority = EventPriority.LOWEST)
    public void onPlace(BlockPlaceEvent event) {
        if (viewer(event.getPlayer())) refuse(event, event.getPlayer(), event.getBlockAgainst());
    }

    @EventHandler(priority = EventPriority.LOWEST)
    public void onBreak(BlockBreakEvent event) {
        if (viewer(event.getPlayer())) refuse(event, event.getPlayer(), event.getBlock());
    }

    @EventHandler(priority = EventPriority.LOWEST)
    public void onDamageBlock(BlockDamageEvent event) {
        if (viewer(event.getPlayer())) refuse(event, event.getPlayer(), event.getBlock());
    }

    @EventHandler(priority = EventPriority.LOWEST)
    public void onBucketEmpty(PlayerBucketEmptyEvent event) {
        if (viewer(event.getPlayer())) refuse(event, event.getPlayer(), event.getBlockClicked());
    }

    @EventHandler(priority = EventPriority.LOWEST)
    public void onBucketFill(PlayerBucketFillEvent event) {
        if (viewer(event.getPlayer())) refuse(event, event.getPlayer(), event.getBlockClicked());
    }

    @EventHandler(priority = EventPriority.LOWEST)
    public void onSign(SignChangeEvent event) {
        if (viewer(event.getPlayer())) refuse(event, event.getPlayer(), event.getBlock());
    }

    /** Blocks a viewer changes by being there: dripleaf, powder snow, redstone ore and others. */
    @EventHandler(priority = EventPriority.LOWEST)
    public void onChangeBlock(EntityChangeBlockEvent event) {
        if (viewer(event.getEntity())) event.setCancelled(true);
    }

    /** Sculk sensors and shriekers hearing a viewer. */
    @EventHandler(priority = EventPriority.LOWEST)
    public void onGameEvent(BlockReceiveGameEvent event) {
        if (event.getEntity() != null && viewer(event.getEntity())) event.setCancelled(true);
    }

    // ---- Entities

    /** Also {@code PlayerInteractAtEntityEvent}, which is fired through this event's handlers. */
    @EventHandler(priority = EventPriority.LOWEST)
    public void onInteractEntity(PlayerInteractEntityEvent event) {
        if (viewer(event.getPlayer())) refuse(event, event.getPlayer());
    }

    @EventHandler(priority = EventPriority.LOWEST)
    public void onArmorStand(PlayerArmorStandManipulateEvent event) {
        if (viewer(event.getPlayer())) refuse(event, event.getPlayer());
    }

    @EventHandler(priority = EventPriority.LOWEST)
    public void onItemFrame(PlayerItemFrameChangeEvent event) {
        if (viewer(event.getPlayer())) refuse(event, event.getPlayer());
    }

    @EventHandler(priority = EventPriority.LOWEST)
    public void onBucketEntity(PlayerBucketEntityEvent event) {
        if (viewer(event.getPlayer())) refuse(event, event.getPlayer());
    }

    @EventHandler(priority = EventPriority.LOWEST)
    public void onHangingPlace(HangingPlaceEvent event) {
        if (event.getPlayer() != null && viewer(event.getPlayer())) refuse(event, event.getPlayer(), event.getBlock());
    }

    @EventHandler(priority = EventPriority.LOWEST)
    public void onHangingBreak(HangingBreakByEntityEvent event) {
        if (event.getRemover() != null && viewer(event.getRemover())) event.setCancelled(true);
    }

    /** Boats, minecarts, armor stands and end crystals. */
    @EventHandler(priority = EventPriority.LOWEST)
    public void onEntityPlace(EntityPlaceEvent event) {
        if (event.getPlayer() != null && viewer(event.getPlayer())) refuse(event, event.getPlayer(), event.getBlock());
    }

    @EventHandler(priority = EventPriority.LOWEST)
    public void onVehicleDamage(VehicleDamageEvent event) {
        if (event.getAttacker() != null && viewer(event.getAttacker())) event.setCancelled(true);
    }

    @EventHandler(priority = EventPriority.LOWEST)
    public void onVehicleDestroy(VehicleDestroyEvent event) {
        if (event.getAttacker() != null && viewer(event.getAttacker())) event.setCancelled(true);
    }

    @EventHandler(priority = EventPriority.LOWEST)
    public void onLaunch(ProjectileLaunchEvent event) {
        if (viewer(event.getEntity()) && event.getEntity().getShooter() instanceof Player player) refuse(event, player);
    }

    @EventHandler(priority = EventPriority.LOWEST)
    public void onDrop(PlayerDropItemEvent event) {
        if (viewer(event.getPlayer())) refuse(event, event.getPlayer());
    }

    @EventHandler(priority = EventPriority.LOWEST)
    public void onPickup(EntityPickupItemEvent event) {
        if (viewer(event.getEntity())) event.setCancelled(true);
    }

    // ---- The viewer's body

    /** A viewer hits nothing, and the world's blocks do not hurt them. */
    @EventHandler(priority = EventPriority.LOWEST)
    public void onDamage(EntityDamageEvent event) {
        if (event instanceof EntityDamageByEntityEvent byEntity && viewer(byEntity.getDamager())) {
            event.setCancelled(true);
            return;
        }
        if (FROM_BLOCKS.contains(event.getDamageSource().getDamageType()) && viewer(event.getEntity())) event.setCancelled(true);
    }

    @EventHandler(priority = EventPriority.LOWEST)
    public void onCombust(EntityCombustByBlockEvent event) {
        if (viewer(event.getEntity())) event.setCancelled(true);
    }

    /**
     * The server checks moves against the world's blocks, the client against the worktree's:
     * a viewer's move into or through a block only the world has is accepted.
     */
    @EventHandler(priority = EventPriority.HIGHEST)
    public void onFailMove(PlayerFailMoveEvent event) {
        if (!views.isViewing(event.getPlayer())) return;
        if (event.getFailReason() == PlayerFailMoveEvent.FailReason.CLIPPED_INTO_BLOCK
                || event.getFailReason() == PlayerFailMoveEvent.FailReason.MOVED_WRONGLY) {
            event.setAllowed(true);
            event.setLogWarning(false);
        }
    }
}
