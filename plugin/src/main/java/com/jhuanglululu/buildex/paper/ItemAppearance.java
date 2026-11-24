package com.jhuanglululu.buildex.paper;

import com.jhuanglululu.buildex.protocol.ProtocolError;

import com.google.gson.Gson;
import io.papermc.paper.datacomponent.DataComponentTypes;
import io.papermc.paper.datacomponent.item.PotDecorations;
import io.papermc.paper.registry.RegistryAccess;
import io.papermc.paper.registry.RegistryKey;
import java.util.List;
import java.util.Locale;
import org.bukkit.Color;
import org.bukkit.Material;
import org.bukkit.inventory.ItemStack;

/** Visual item components only; no inventories or arbitrary custom data. */
public record ItemAppearance(List<String> textures, String profile, List<String> sherds,
        String itemModel, boolean modelRemoved, boolean glint, Integer dyedColor, Integer potionColor,
        Integer fireworkColor, String trimMaterial, CustomModelData customModelData,
        int damage, int maxDamage, int count, boolean broken, String chargeType,
        List<BannerPattern> bannerPatterns, String baseColor, String blockState,
        List<String> componentTypes, String trimPattern, ClientMapData.Contents mapContents,
        Float kineticForwardMovement) {
    private static final Gson JSON = new Gson();

    public record CustomModelData(List<Float> floats, List<Boolean> flags,
            List<String> strings, List<Integer> colors) {}
    public record BannerPattern(String pattern, String color) {}

    /** Exact JSON character count with the same escaping and null policy as BridgeServer. */
    public int dataChars() {
        return JSON.toJson(this).length();
    }

    static ItemAppearance capture(ItemStack item) {
        var profile = item.getData(DataComponentTypes.PROFILE);
        var textures = profile == null ? List.<String>of() : profile.properties().stream()
                .filter(property -> property.getName().equals("textures"))
                .map(com.destroystokyo.paper.profile.ProfileProperty::getValue).toList();
        if (textures.size() > 4 || textures.stream().anyMatch(value -> value.length() > 16_384)) {
            throw new ProtocolError("limit_exceeded", "An entity in the box has more visual data than a capture carries.");
        }
        var sherds = sherds(item.getData(DataComponentTypes.POT_DECORATIONS));
        var model = item.getData(DataComponentTypes.ITEM_MODEL);
        var dye = item.getData(DataComponentTypes.DYED_COLOR);
        var potion = item.getData(DataComponentTypes.POTION_CONTENTS);
        var firework = item.getData(DataComponentTypes.FIREWORK_EXPLOSION);
        var trim = item.getData(DataComponentTypes.TRIM);
        var kinetic = item.getData(DataComponentTypes.KINETIC_WEAPON);
        if (kinetic != null && !Float.isFinite(kinetic.forwardMovement())) {
            throw new ProtocolError("limit_exceeded", "An entity in the box has more visual data than a capture carries.");
        }
        var baseColor = item.getData(DataComponentTypes.BASE_COLOR);
        var blockData = item.getData(DataComponentTypes.BLOCK_DATA);
        var patterns = item.getData(DataComponentTypes.BANNER_PATTERNS);
        var projectiles = item.getData(DataComponentTypes.CHARGED_PROJECTILES);
        var bannerPatterns = patterns == null ? List.<BannerPattern>of() : patterns.patterns().stream()
                // Vanilla BannerRenderer only draws the first sixteen pattern layers.
                .limit(16).map(pattern -> new BannerPattern(
                        registryName(RegistryKey.BANNER_PATTERN, pattern.getPattern()),
                        pattern.getColor().name().toLowerCase(Locale.ROOT)))
                .filter(pattern -> pattern.pattern() != null).toList();
        String chargeType = projectiles == null || projectiles.projectiles().isEmpty() ? "none"
                : projectiles.projectiles().stream().anyMatch(projectile -> projectile.getType() == Material.FIREWORK_ROCKET)
                        ? "rocket" : "arrow";
        int damage = item.getDataOrDefault(DataComponentTypes.DAMAGE, 0);
        int maxDamage = item.getDataOrDefault(DataComponentTypes.MAX_DAMAGE, 0);
        boolean broken = maxDamage > 0 && !item.hasData(DataComponentTypes.UNBREAKABLE)
                && item.hasData(DataComponentTypes.DAMAGE) && damage >= maxDamage - 1;
        // Only the two component-presence predicates used by vanilla item definitions.
        var componentTypes = List.of(DataComponentTypes.LODESTONE_TRACKER, DataComponentTypes.DYED_COLOR)
                .stream().filter(item::hasData).map(type -> type.getKey().asString()).toList();
        return new ItemAppearance(textures,
                profile == null ? null : profile.uuid() != null ? profile.uuid().toString() : bounded(profile.name()),
                sherds, model == null ? null : bounded(model.asString()), model == null, glint(item),
                dye == null ? null : dye.color().asRGB(),
                potion == null ? null : potion.computeEffectiveColor().asRGB(),
                firework == null ? null : averageColor(firework.getColors()),
                trim == null ? null : registryName(RegistryKey.TRIM_MATERIAL, trim.armorTrim().getMaterial()), customModelData(item),
                damage, maxDamage, item.getAmount(), broken, chargeType, bannerPatterns,
                baseColor == null ? null : baseColor.name().toLowerCase(Locale.ROOT),
                blockData == null || !item.getType().isBlock() ? null
                        : bounded(blockData.applyTo(item.getType().createBlockData()).getAsString()),
                componentTypes,
                trim == null ? null : registryName(RegistryKey.TRIM_PATTERN, trim.armorTrim().getPattern()),
                ClientMapData.capture(item), kinetic == null ? null : kinetic.forwardMovement());
    }

    private static boolean glint(ItemStack item) {
        Boolean override = item.getData(DataComponentTypes.ENCHANTMENT_GLINT_OVERRIDE);
        if (override != null) return override;
        var enchantments = item.getData(DataComponentTypes.ENCHANTMENTS);
        return (enchantments != null && !enchantments.enchantments().isEmpty())
                || (item.getType() == Material.COMPASS && item.hasData(DataComponentTypes.LODESTONE_TRACKER));
    }

    private static CustomModelData customModelData(ItemStack item) {
        var data = item.getData(DataComponentTypes.CUSTOM_MODEL_DATA);
        if (data == null) return null;
        if (data.floats().size() > 256 || data.flags().size() > 256 || data.strings().size() > 256
                || data.colors().size() > 256 || data.floats().stream().anyMatch(value -> !Float.isFinite(value))) {
            throw new ProtocolError("limit_exceeded", "An entity in the box has more visual data than a capture carries.");
        }
        var strings = data.strings().stream().map(ItemAppearance::bounded).toList();
        if (strings.stream().mapToInt(String::length).sum() > 16_384) {
            throw new ProtocolError("limit_exceeded", "An entity in the box has more visual data than a capture carries.");
        }
        return new CustomModelData(List.copyOf(data.floats()), List.copyOf(data.flags()), strings,
                data.colors().stream().map(Color::asRGB).toList());
    }

    private static Integer averageColor(List<Color> colors) {
        if (colors.isEmpty()) return null;
        long red = 0;
        long green = 0;
        long blue = 0;
        for (Color color : colors) {
            red += color.getRed();
            green += color.getGreen();
            blue += color.getBlue();
        }
        return (int) (red / colors.size()) << 16 | (int) (green / colors.size()) << 8
                | (int) (blue / colors.size());
    }

    private static String bounded(String value) {
        if (value != null && value.length() > 1024) throw new ProtocolError("limit_exceeded", "An entity in the box has more visual data than a capture carries.");
        return value;
    }

    private static <T extends org.bukkit.Keyed> String registryName(RegistryKey<T> registry, T value) {
        var key = RegistryAccess.registryAccess().getRegistry(registry).getKey(value);
        return key == null ? null : bounded(key.asString());
    }

    /** Back, left, right, front; {@code ""} is a side without an item, which vanilla draws plain, like brick. */
    static List<String> sherds(PotDecorations pot) {
        return pot == null ? List.of() : List.of(sherd(pot.back()), sherd(pot.left()), sherd(pot.right()), sherd(pot.front()));
    }

    private static String sherd(org.bukkit.inventory.ItemType item) {
        return item == null ? "" : bounded(item.getKey().asString());
    }
}
