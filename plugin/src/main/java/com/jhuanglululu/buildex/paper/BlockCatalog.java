package com.jhuanglululu.buildex.paper;

import com.google.gson.JsonArray;
import com.jhuanglululu.buildex.protocol.Json;
import com.jhuanglululu.buildex.world.Catalog;
import io.papermc.paper.registry.RegistryAccess;
import io.papermc.paper.registry.RegistryKey;
import java.lang.reflect.Method;
import java.util.ArrayList;
import java.util.Collection;
import java.util.Collections;
import java.util.Comparator;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.TreeMap;
import org.bukkit.Bukkit;
import org.bukkit.Material;
import org.bukkit.NamespacedKey;
import org.bukkit.Tag;
import org.bukkit.block.BlockFace;
import org.bukkit.block.BlockSupport;
import org.bukkit.block.data.BlockData;

/** Registry metadata copied on the server thread; requests only read the immutable result. */
final class BlockCatalog {
    /** Mask order: north, east, south, west, up, down. */
    private static final BlockFace[] FACES = {BlockFace.NORTH, BlockFace.EAST, BlockFace.SOUTH, BlockFace.WEST,
            BlockFace.UP, BlockFace.DOWN};

    /**
     * {@code sturdy} is "all", "none", or a map from every state string to its {@link #mask}; {@code cover} is the
     * same for the {@link Cover} mask.
     */
    record Entry(String id, String default_state, Map<String, List<String>> properties, List<String> tags,
                 Object sturdy, Object cover) {}
    /**
     * The catalog: every block, sorted by id, and the banner pattern names.
     *
     * @throws IllegalStateException when the server's registry cannot be read this way
     */
    static Catalog capture() {
        try {
            Class<?> craftData = Class.forName("org.bukkit.craftbukkit.block.data.CraftBlockData");
            Class<?> blockState = Class.forName("net.minecraft.world.level.block.state.BlockState");
            Method getState = craftData.getMethod("getState");
            Method createData = craftData.getMethod("createData", blockState);
            Method getProperties = blockState.getMethod("getProperties");
            Method getBlock = blockState.getMethod("getBlock");
            Method getStateDefinition = Class.forName("net.minecraft.world.level.block.Block").getMethod("getStateDefinition");
            Method getPossibleStates = Class.forName("net.minecraft.world.level.block.state.StateDefinition")
                    .getMethod("getPossibleStates");
            Class<?> propertyClass = Class.forName("net.minecraft.world.level.block.state.properties.Property");
            Method getName = propertyClass.getMethod("getName");
            Method valueName = propertyClass.getMethod("getName", Comparable.class);
            Method possible = propertyClass.getMethod("getPossibleValues");
            Cover cover = Cover.load();
            List<Tag<Material>> tags = new ArrayList<>();
            Bukkit.getTags(Tag.REGISTRY_BLOCKS, Material.class).forEach(tags::add);
            List<Entry> entries = new ArrayList<>();
            for (Material material : Material.values()) {
                if (!material.isBlock() || material.isLegacy()) continue;
                var data = material.createBlockData();
                String state = data.getAsString();
                String id = state.split("\\[", 2)[0];
                Map<String, List<String>> properties = new TreeMap<>();
                Object nms = getState.invoke(data);
                Collection<?> stateProperties = (Collection<?>) getProperties.invoke(nms);
                for (Object property : stateProperties) {
                    List<String> names = new ArrayList<>();
                    for (Object value : (Collection<?>) possible.invoke(property)) {
                        names.add((String) valueName.invoke(property, value));
                    }
                    names.sort(String::compareTo);
                    properties.put((String) getName.invoke(property), List.copyOf(names));
                }
                List<String> blockTags = tags.stream().filter(tag -> tag.isTagged(material))
                        .map(tag -> tag.getKey().asString()).sorted().toList();
                List<BlockData> states = new ArrayList<>();
                Map<String, String> covers = new TreeMap<>();
                for (Object each : (Collection<?>) getPossibleStates.invoke(getStateDefinition.invoke(getBlock.invoke(nms)))) {
                    BlockData possibleState = (BlockData) createData.invoke(null, each);
                    states.add(possibleState);
                    covers.put(possibleState.getAsString(), cover.mask(each));
                }
                // Sorted maps throughout, so the catalog and its hash are the same on every start.
                entries.add(new Entry(id, state, Collections.unmodifiableMap(properties), blockTags, sturdy(states),
                        summary(covers, "xxxxx", "-----")));
            }
            entries.sort(Comparator.comparing(Entry::id));
            JsonArray blocks = Json.GSON.toJsonTree(entries).getAsJsonArray();
            List<String> patterns = RegistryAccess.registryAccess().getRegistry(RegistryKey.BANNER_PATTERN).keyStream()
                    .map(NamespacedKey::asString).sorted().toList();
            return Catalog.of(blocks, patterns);
        } catch (ReflectiveOperationException | RuntimeException exception) {
            throw new IllegalStateException(exception.getMessage() == null ? exception.toString() : exception.getMessage(), exception);
        }
    }

    /** Six characters, {@code x} where the face is a full square ({@link BlockSupport#FULL}), {@code -} otherwise. */
    static String mask(BlockData state) {
        StringBuilder mask = new StringBuilder(FACES.length);
        for (BlockFace face : FACES) mask.append(state.isFaceSturdy(face, BlockSupport.FULL) ? 'x' : '-');
        return mask.toString();
    }

    /** "all" or "none" when every state agrees on it, otherwise every state's mask keyed by its full state string. */
    static Object sturdy(List<? extends BlockData> states) {
        Map<String, String> masks = new TreeMap<>();
        for (BlockData state : states) masks.put(state.getAsString(), mask(state));
        return summary(masks, "xxxxxx", "------");
    }

    /** "all" when every mask is {@code full}, "none" when every mask is {@code empty}, otherwise the masks sorted by state. */
    static Object summary(Map<String, String> masks, String full, String empty) {
        Set<String> distinct = new HashSet<>(masks.values());
        if (distinct.equals(Set.of(full))) return "all";
        if (distinct.equals(Set.of(empty))) return "none";
        return Collections.unmodifiableMap(new TreeMap<>(masks));
    }

    /**
     * Vanilla {@code WallBlock}'s test strips checked against the DOWN face of a state's collision shape, the way
     * {@code WallBlock.isCovered} does: a strip is covered when nothing of it lies outside the face. Mask order is
     * post, north, east, south, west.
     */
    record Cover(Method collisionShape, Method faceShape, Method joinIsNotEmpty, Object getter, Object origin,
                 Object down, Object onlyFirst, List<Object> strips) {
        /** {minX, minZ, maxX, maxZ} in 1/16 units, full height, in mask order. */
        private static final int[][] STRIPS = {{7, 7, 9, 9}, {7, 0, 9, 9}, {7, 7, 16, 9}, {7, 7, 9, 16}, {0, 7, 9, 9}};

        static Cover load() throws ReflectiveOperationException {
            Class<?> shapes = Class.forName("net.minecraft.world.phys.shapes.Shapes");
            Class<?> voxelShape = Class.forName("net.minecraft.world.phys.shapes.VoxelShape");
            Class<?> blockGetter = Class.forName("net.minecraft.world.level.BlockGetter");
            Class<?> blockPos = Class.forName("net.minecraft.core.BlockPos");
            Class<?> direction = Class.forName("net.minecraft.core.Direction");
            Class<?> booleanOp = Class.forName("net.minecraft.world.phys.shapes.BooleanOp");
            Method box = shapes.getMethod("box", double.class, double.class, double.class, double.class, double.class, double.class);
            List<Object> strips = new ArrayList<>();
            for (int[] strip : STRIPS) {
                strips.add(box.invoke(null, strip[0] / 16.0, 0.0, strip[1] / 16.0, strip[2] / 16.0, 1.0, strip[3] / 16.0));
            }
            return new Cover(Class.forName("net.minecraft.world.level.block.state.BlockState")
                    .getMethod("getCollisionShape", blockGetter, blockPos),
                    voxelShape.getMethod("getFaceShape", direction),
                    shapes.getMethod("joinIsNotEmpty", voxelShape, voxelShape, booleanOp),
                    Class.forName("net.minecraft.world.level.EmptyBlockGetter").getField("INSTANCE").get(null),
                    blockPos.getField("ZERO").get(null), direction.getField("DOWN").get(null),
                    booleanOp.getField("ONLY_FIRST").get(null), List.copyOf(strips));
        }

        /** Five characters for an NMS block state, {@code x} where the strip is covered, {@code -} otherwise. */
        String mask(Object state) throws ReflectiveOperationException {
            Object face = faceShape.invoke(collisionShape.invoke(state, getter, origin), down);
            StringBuilder mask = new StringBuilder(strips.size());
            for (Object strip : strips) mask.append((Boolean) joinIsNotEmpty.invoke(null, strip, face, onlyFirst) ? '-' : 'x');
            return mask.toString();
        }
    }
}
