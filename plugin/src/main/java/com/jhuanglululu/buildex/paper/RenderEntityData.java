package com.jhuanglululu.buildex.paper;

import com.jhuanglululu.buildex.protocol.ProtocolError;

import io.papermc.paper.registry.RegistryAccess;
import io.papermc.paper.registry.RegistryKey;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import net.kyori.adventure.text.serializer.plain.PlainTextComponentSerializer;
import org.bukkit.GameMode;
import org.bukkit.Location;
import org.bukkit.entity.Ageable;
import org.bukkit.entity.ArmorStand;
import org.bukkit.entity.Bee;
import org.bukkit.entity.Boat;
import org.bukkit.entity.Cushion;
import org.bukkit.entity.Display;
import org.bukkit.entity.EnderCrystal;
import org.bukkit.entity.Entity;
import org.bukkit.entity.ItemFrame;
import org.bukkit.entity.LivingEntity;
import org.bukkit.entity.Mannequin;
import org.bukkit.entity.Minecart;
import org.bukkit.entity.Mob;
import org.bukkit.entity.Painting;
import org.bukkit.entity.Player;
import org.bukkit.entity.Strider;
import org.bukkit.entity.Tameable;
import org.bukkit.entity.Wolf;
import org.bukkit.inventory.EquipmentSlot;

/**
 * Immutable, bounded rendering data; captured only on the server thread. {@code name} is the
 * label drawn above a player or a mannequin, null for other entities and for a mannequin whose
 * custom name is not shown. For a mob, {@code yaw} is the head's yaw and {@code pitch} the head's
 * pitch; {@code bodyYaw} is the body's yaw.
 *
 * <p>{@code vehicle} is the id of the entity this one rides and {@code passengers} the ids of
 * those riding it, in the game's seat order; each is null when there is none or the capture
 * leaves it out (a hidden player, an unsupported entity). The mob fields are null for other
 * entities: {@code baby} for every mob that grows up, {@code tame} for every tameable mob,
 * {@code angry} for wolves and bees, {@code cold} for striders, {@code invisible} for every mob.
 */
public record RenderEntityData(String id, String type, String name, double x, double y, double z,
        float yaw, float pitch, float bodyYaw, String pose, String snbt,
        List<String> textures, Map<String, String> equipment, String displayBlock, Integer displayOffset,
        FrameAppearance frame, boolean riding, String bedFacing, String mainArm,
        Map<String, ItemAppearance> equipmentAppearance, String displayItem, ItemAppearance displayAppearance,
        ClientHumanoidData.Appearance playerAppearance, ClientHumanoidData.Animation animation,
        String vehicle, List<String> passengers, Boolean baby, Boolean tame, Boolean angry, Boolean cold,
        Boolean invisible) {
    public record FrameAppearance(String item, boolean invisible, int rotation, String facing,
            ItemAppearance appearance) {}

    /**
     * Whether a capture records the entity: a supported type, and for a player one another
     * player would see (not a spectator, not invisible, not vanished) and not riding an
     * unsupported vehicle.
     */
    static boolean visible(Entity entity) {
        if (!supported(entity)) return false;
        if (!(entity instanceof Player player)) return true;
        return !hidden(player) && (player.getVehicle() == null || supported(player.getVehicle()));
    }

    /** A spectator, an invisible player or one a vanish plugin hid; captures and the players list leave them out. */
    static boolean hidden(Player player) {
        return player.getGameMode() == GameMode.SPECTATOR || player.isInvisible() || vanished(player);
    }

    /** The {@code vanished} metadata vanish plugins set on a hidden player. */
    @SuppressWarnings("deprecation") // Paper deprecates metadata, but vanish plugins still mark players with it.
    private static boolean vanished(Player player) {
        for (var value : player.getMetadata("vanished")) if (value.asBoolean()) return true;
        return false;
    }

    /**
     * A player's name; a mannequin's custom name as plain text when it is set and always shown,
     * as the game then draws it; otherwise null.
     */
    private static String name(Entity entity) {
        if (entity instanceof Player player) return player.getName();
        if (entity instanceof Mannequin && entity.isCustomNameVisible() && entity.customName() != null) {
            String name = PlainTextComponentSerializer.plainText().serialize(entity.customName());
            return name.codePointCount(0, name.length()) > 256 ? name.substring(0, name.offsetByCodePoints(0, 256)) : name;
        }
        return null;
    }

    static boolean supported(Entity entity) {
        return entity instanceof Display || entity instanceof ArmorStand || entity instanceof ItemFrame
                || entity instanceof Painting || entity instanceof Player || entity instanceof Mannequin
                || entity instanceof Boat || entity instanceof Minecart || entity instanceof EnderCrystal
                || entity instanceof Cushion || entity instanceof Mob;
    }

    static RenderEntityData capture(Entity entity) {
        Location location = entity.getLocation();
        var rider = ClientBoatRiderData.capture(entity);
        // Player NBT includes unrelated personal state; only public appearance is needed.
        String snbt = entity instanceof Player ? "{}" : entity.getAsString();
        if (snbt == null) snbt = "{}";
        if (entity instanceof Cushion cushion && cushion.getColor() != null) {
            snbt = withString(snbt, "color", cushion.getColor().name().toLowerCase(Locale.ROOT));
        }
        if (entity instanceof Painting painting) {
            // An inline datapack variant has no key; vanilla then writes no variant either.
            var variant = RegistryAccess.registryAccess().getRegistry(RegistryKey.PAINTING_VARIANT).getKey(painting.getArt());
            if (variant != null) snbt = withString(snbt, "variant", variant.asString());
        }
        try {
            snbt = SnbtFilter.only(snbt, entity instanceof Mob ? SnbtFilter.MOB_SHOWN : SnbtFilter.ENTITY_SHOWN, SnbtFilter.HIDDEN_DATA);
        } catch (IllegalArgumentException unreadable) {
            // Unfiltered data must not leave the server; the entity is drawn without it.
            snbt = "{}";
        }
        if (snbt.length() > 65_536) throw new ProtocolError("limit_exceeded", "An entity in the box has more visual data than a capture carries.");
        List<String> textures = List.of();
        if (entity instanceof Player player) {
            textures = player.getPlayerProfile().getProperties().stream()
                    .filter(property -> property.getName().equals("textures"))
                    .map(com.destroystokyo.paper.profile.ProfileProperty::getValue).toList();
        } else if (entity instanceof Mannequin mannequin) {
            textures = mannequin.getProfile().properties().stream()
                    .filter(property -> property.getName().equals("textures"))
                    .map(com.destroystokyo.paper.profile.ProfileProperty::getValue).toList();
        }
        if (textures.size() > 4 || textures.stream().anyMatch(value -> value.length() > 16_384)) {
            throw new ProtocolError("limit_exceeded", "An entity in the box has more visual data than a capture carries.");
        }
        var humanoid = ClientHumanoidData.capture(entity, textures);
        Map<String, String> equipment = new LinkedHashMap<>();
        Map<String, ItemAppearance> equipmentAppearance = new LinkedHashMap<>();
        if (entity instanceof LivingEntity living && living.getEquipment() != null) {
            for (EquipmentSlot slot : entity instanceof Mob ? MOB_SLOTS : SLOTS) {
                var item = living.getEquipment().getItem(slot);
                if (!item.getType().isAir()) {
                    equipment.put(slot.name(), item.getType().getKey().asString());
                    equipmentAppearance.put(slot.name(), ItemAppearance.capture(item));
                }
            }
        }
        return new RenderEntityData(entity.getUniqueId().toString(), entity.getType().getKey().asString(), name(entity),
                rider == null ? location.getX() : rider.x(), rider == null ? location.getY() : rider.y(),
                rider == null ? location.getZ() : rider.z(),
                rider != null ? rider.headYaw() : entity instanceof Mob mob ? ClientMobData.headYaw(mob) : location.getYaw(),
                location.getPitch(),
                rider != null ? rider.bodyYaw() : entity instanceof LivingEntity living ? living.getBodyYaw() : location.getYaw(),
                entity.getPose().name(), snbt, textures, Map.copyOf(equipment),
                entity instanceof Minecart cart ? cart.getDisplayBlockData().getAsString() : null,
                entity instanceof Minecart cart ? cart.getDisplayBlockOffset() : null,
                entity instanceof ItemFrame frame ? new FrameAppearance(
                        frame.getItem().getType().getKey().asString(), !frame.isVisible(),
                        switch (frame.getRotation()) {
                            case NONE -> 0;
                            case CLOCKWISE_45 -> 1;
                            case CLOCKWISE -> 2;
                            case CLOCKWISE_135 -> 3;
                            case FLIPPED -> 4;
                            case FLIPPED_45 -> 5;
                            case COUNTER_CLOCKWISE -> 6;
                            case COUNTER_CLOCKWISE_45 -> 7;
                        }, frame.getFacing().name(), ItemAppearance.capture(frame.getItem())) : null,
                entity.isInsideVehicle(), bedFacing(entity),
                entity instanceof org.bukkit.entity.HumanEntity human ? human.getMainHand().name()
                        : entity instanceof Mannequin mannequin ? mannequin.getMainHand().name()
                        : entity instanceof org.bukkit.entity.Mob mob && mob.isLeftHanded() ? "LEFT" : "RIGHT",
                Map.copyOf(equipmentAppearance),
                entity instanceof org.bukkit.entity.ItemDisplay display ? display.getItemStack().getType().getKey().asString() : null,
                entity instanceof org.bukkit.entity.ItemDisplay display ? ItemAppearance.capture(display.getItemStack()) : null,
                humanoid == null ? null : humanoid.appearance(), humanoid == null ? null : humanoid.animation(),
                entity.getVehicle() != null && visible(entity.getVehicle()) ? entity.getVehicle().getUniqueId().toString() : null,
                passengers(entity),
                entity instanceof Ageable ageable ? !ageable.isAdult() : null,
                entity instanceof Tameable tameable ? tameable.isTamed() : null,
                entity instanceof Wolf wolf ? wolf.isAngry() : entity instanceof Bee bee ? bee.getAnger() > 0 : null,
                entity instanceof Strider strider ? strider.isShivering() : null,
                entity instanceof Mob mob ? mob.isInvisible() : null);
    }

    private static final List<EquipmentSlot> SLOTS = List.of(EquipmentSlot.HEAD, EquipmentSlot.CHEST, EquipmentSlot.LEGS,
            EquipmentSlot.FEET, EquipmentSlot.HAND, EquipmentSlot.OFF_HAND);
    /** A mob also wears body armour (horse and wolf armour, llama carpets, harnesses) and a saddle. */
    private static final List<EquipmentSlot> MOB_SLOTS = List.of(EquipmentSlot.HEAD, EquipmentSlot.CHEST, EquipmentSlot.LEGS,
            EquipmentSlot.FEET, EquipmentSlot.HAND, EquipmentSlot.OFF_HAND, EquipmentSlot.BODY, EquipmentSlot.SADDLE);

    /** The ids of the riders a capture records, in seat order; null when there are none. */
    private static List<String> passengers(Entity entity) {
        List<String> ids = entity.getPassengers().stream().filter(RenderEntityData::visible)
                .map(passenger -> passenger.getUniqueId().toString()).toList();
        return ids.isEmpty() ? null : ids;
    }

    /**
     * Paper's getAsString saves without position, and BlockAttachedEntity then skips its subclasses' fields, so
     * the SNBT of a cushion, painting or item frame lacks e.g. the {@code color} or {@code variant} vanilla saves.
     * This adds one such field in the vanilla form; the value must be an identifier or a lowercase name.
     */
    static String withString(String snbt, String key, String value) {
        if (!snbt.startsWith("{")) return snbt;
        String rest = snbt.substring(1);
        return "{" + key + ":\"" + value + "\"" + (rest.startsWith("}") ? "" : ",") + rest;
    }

    private static String bedFacing(Entity entity) {
        if (entity instanceof Player player && player.isSleeping()
                && player.getBedLocation().getBlock().getBlockData() instanceof org.bukkit.block.data.type.Bed bed) {
            return bed.getFacing().name();
        }
        return null;
    }
}
