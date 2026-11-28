package com.jhuanglululu.buildex.paper;

import com.google.gson.Gson;
import com.google.gson.GsonBuilder;
import com.google.gson.JsonObject;
import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.util.Locale;
import java.util.Map;
import java.util.TreeMap;
import java.util.concurrent.ConcurrentHashMap;
import org.bukkit.Bukkit;
import org.bukkit.block.BlockState;
import org.bukkit.block.Shelf;
import org.bukkit.block.TileState;

/**
 * What the renderer draws of a block entity, in the old plugin's capture format: the SNBT Paper
 * sends a vanilla client, whether the block is powered, the open or ringing state of chests,
 * shulker boxes and bells, and the items on a shelf. Values that change every tick without a
 * block change are left out, so a section's hash changes only when what it shows does.
 */
final class BlockEntityVisuals {
    /** The old plugin's JSON: null fields are left out. */
    static final Gson JSON = new GsonBuilder().disableHtmlEscaping().create();

    /**
     * The old {@code Animation} record; {@code openProgress}, {@code openingState} and
     * {@code ticks} change every tick and are always null here.
     */
    record Animation(String kind, Float openProgress, Boolean openTarget, String openingState,
            Boolean shaking, Integer ticks, String direction) {}

    /** The old {@code Tile} record without its position and state, which the section holds. */
    record Shown(String clientSnbt, boolean powered, Animation animation, Map<String, ItemAppearance> shelfItems) {}

    private final Method updateNbt;
    private final Method blockEntity;
    private final Method getTag;
    private final Method removeTag;
    private final Method nmsState;
    private final Method hasBlockEntity;
    private final Method parseSnbt;
    private final Method detachedState;
    private final Method containsTag;
    private final Method putString;
    private final Method entityType;
    private final Method typeHolder;
    private final Method holderKey;
    private final Method keyIdentifier;
    private final Class<?> compound;
    private final Class<?> chest;
    private final Class<?> enderChest;
    private final Class<?> shulker;
    private final Class<?> bell;
    private final Class<?> spawner;
    private final Class<?> gateway;
    private final Class<?> vault;
    private final Field chestCounter;
    private final Field enderChestCounter;
    private final Method openerCount;
    private final Field forcedOpen;
    private final Method shulkerStatus;
    private final Field bellShaking;
    private final Field bellDirection;
    private final Map<String, Boolean> hasEntity = new ConcurrentHashMap<>();
    /** The block-entity type id of each state {@link #detached} was asked for, such as {@code minecraft:banner}. */
    private final Map<String, String> typeIds = new ConcurrentHashMap<>();

    BlockEntityVisuals() {
        try {
            Class<?> state = Class.forName("org.bukkit.craftbukkit.block.CraftBlockEntityState");
            updateNbt = state.getMethod("getUpdateNBT");
            blockEntity = state.getMethod("getBlockEntity");
            compound = Class.forName("net.minecraft.nbt.CompoundTag");
            getTag = compound.getMethod("get", String.class);
            removeTag = compound.getMethod("remove", String.class);
            Class<?> nms = Class.forName("net.minecraft.world.level.block.state.BlockState");
            nmsState = Class.forName("org.bukkit.craftbukkit.block.data.CraftBlockData").getMethod("getState");
            hasBlockEntity = nms.getMethod("hasBlockEntity");
            parseSnbt = Class.forName("net.minecraft.nbt.TagParser").getMethod("parseCompoundFully", String.class);
            detachedState = Class.forName("org.bukkit.craftbukkit.block.CraftBlockStates").getMethod("getBlockState", nms, compound);
            containsTag = compound.getMethod("contains", String.class);
            putString = compound.getMethod("putString", String.class, String.class);
            entityType = Class.forName("net.minecraft.world.level.block.entity.BlockEntity").getMethod("getType");
            typeHolder = Class.forName("net.minecraft.world.level.block.entity.BlockEntityType").getMethod("builtInRegistryHolder");
            holderKey = Class.forName("net.minecraft.core.Holder$Reference").getMethod("key");
            keyIdentifier = Class.forName("net.minecraft.resources.ResourceKey").getMethod("identifier");
            chest = Class.forName("net.minecraft.world.level.block.entity.ChestBlockEntity");
            enderChest = Class.forName("net.minecraft.world.level.block.entity.EnderChestBlockEntity");
            shulker = Class.forName("net.minecraft.world.level.block.entity.ShulkerBoxBlockEntity");
            bell = Class.forName("net.minecraft.world.level.block.entity.BellBlockEntity");
            spawner = Class.forName("net.minecraft.world.level.block.entity.SpawnerBlockEntity");
            gateway = Class.forName("net.minecraft.world.level.block.entity.TheEndGatewayBlockEntity");
            vault = Class.forName("net.minecraft.world.level.block.entity.vault.VaultBlockEntity");
            chestCounter = chest.getField("openersCounter");
            enderChestCounter = enderChest.getField("openersCounter");
            Class<?> counter = Class.forName("net.minecraft.world.level.block.entity.ContainerOpenersCounter");
            openerCount = counter.getMethod("getOpenerCount");
            forcedOpen = counter.getField("opened");
            shulkerStatus = shulker.getMethod("getAnimationStatus");
            bellShaking = bell.getField("shaking");
            bellDirection = bell.getField("clickDirection");
        } catch (ReflectiveOperationException exception) {
            throw new IllegalStateException("This Paper build lacks the block-entity fields captures read", exception);
        }
    }

    /** The shown fields of a block entity in the world, or of one made by {@link #detached}. On the server thread. */
    JsonObject shown(BlockState tile, boolean powered) {
        try {
            Object live = blockEntity.invoke(tile);
            Object tag = updateNbt.invoke(tile);
            // Counted down every tick while a player is near, or while the gateway exists.
            if (spawner.isInstance(live)) removeTag.invoke(tag, "Delay");
            if (gateway.isInstance(live)) removeTag.invoke(tag, "Age");
            if (vault.isInstance(live)) {
                // The vault cycles the item it shows while a player is near.
                Object shared = getTag.invoke(tag, "shared_data");
                if (compound.isInstance(shared)) removeTag.invoke(shared, "display_item");
            }
            String snbt;
            try {
                snbt = SnbtFilter.without(tag.toString(), SnbtFilter.BLOCK_HIDDEN);
            } catch (IllegalArgumentException unreadable) {
                snbt = "{}"; // Unfiltered data must not leave the server.
            }
            return JSON.toJsonTree(new Shown(snbt, powered, animation(live), shelfItems(tile))).getAsJsonObject();
        } catch (ReflectiveOperationException exception) {
            throw new IllegalStateException("Reading a block entity's client data failed", exception);
        }
    }

    /** Whether blocks of this state have a block entity; any thread. */
    boolean hasBlockEntity(String state) {
        return hasEntity.computeIfAbsent(state, key -> {
            try {
                return (boolean) hasBlockEntity.invoke(nmsState.invoke(Bukkit.createBlockData(key)));
            } catch (IllegalArgumentException unknown) {
                return false;
            } catch (ReflectiveOperationException exception) {
                throw new IllegalStateException("Reading whether a block state has a block entity failed", exception);
            }
        });
    }

    /**
     * A block entity outside any world, of {@code state} with the saved data {@code snbt} (null
     * for none), as the block would be right after it is placed. On the server thread.
     */
    BlockState detached(String state, String snbt) {
        try {
            Object nms = nmsState.invoke(Bukkit.createBlockData(state));
            Object tag = null;
            if (snbt != null) {
                tag = parseSnbt.invoke(null, snbt);
                // BlockEntity.loadStatic reads the type from "id". Without it, it logs "Skipping block entity with
                // invalid type: null" and loads nothing, and the block gets an empty block entity instead. Saved data
                // as WorldEdit places it has no id, since placing into the world sets the type from the block.
                if (!(boolean) containsTag.invoke(tag, "id")) putString.invoke(tag, "id", typeId(state, nms));
            }
            BlockState result = (BlockState) detachedState.invoke(null, nms, tag);
            if (!(result instanceof TileState)) throw new IllegalStateException("State " + state + " has no block entity");
            return result;
        } catch (ReflectiveOperationException exception) {
            throw new IllegalStateException("Making a block entity for " + state + " failed", exception);
        }
    }

    /** The id of the block-entity type blocks of {@code state} have, from an empty one made for it. */
    private String typeId(String state, Object nms) {
        String known = typeIds.get(state);
        if (known != null) return known;
        try {
            Object empty = blockEntity.invoke(detachedState.invoke(null, nms, null));
            String id = keyIdentifier.invoke(holderKey.invoke(typeHolder.invoke(entityType.invoke(empty)))).toString();
            typeIds.put(state, id);
            return id;
        } catch (ReflectiveOperationException exception) {
            throw new IllegalStateException("Reading the block-entity type of " + state + " failed", exception);
        }
    }

    private static Map<String, ItemAppearance> shelfItems(BlockState state) {
        if (!(state instanceof Shelf container)) return null;
        Map<String, ItemAppearance> result = new TreeMap<>();
        for (int slot = 0; slot < Math.min(3, container.getSnapshotInventory().getSize()); slot++) {
            var item = container.getSnapshotInventory().getItem(slot);
            if (item != null && !item.isEmpty()) result.put(Integer.toString(slot), ItemAppearance.capture(item));
        }
        return Map.copyOf(result);
    }

    private Animation animation(Object live) throws ReflectiveOperationException {
        if (chest.isInstance(live) || enderChest.isInstance(live)) {
            Object counter = (chest.isInstance(live) ? chestCounter : enderChestCounter).get(live);
            boolean open = (int) openerCount.invoke(counter) > 0 || forcedOpen.getBoolean(counter);
            return new Animation("chest", null, open, null, null, null, null);
        }
        if (shulker.isInstance(live)) {
            String status = shulkerStatus.invoke(live).toString();
            return new Animation("shulker", null, status.equals("OPENING") || status.equals("OPENED"), null, null, null, null);
        }
        if (bell.isInstance(live)) {
            Object direction = bellDirection.get(live);
            return new Animation("bell", null, null, null, bellShaking.getBoolean(live), null,
                    direction == null ? null : direction.toString().toUpperCase(Locale.ROOT));
        }
        return null;
    }
}
