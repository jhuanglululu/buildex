package com.jhuanglululu.buildex.paper;

import com.jhuanglululu.buildex.world.StateLight;
import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import org.bukkit.Bukkit;

/**
 * The lighting and collision of block states, read once per state from the server's immutable
 * state objects; safe on any thread. Ported from the old plugin's {@code ClientBlockLightData}.
 */
final class StateLights {
    private final Map<String, StateLight> cache = new ConcurrentHashMap<>();
    private final Method getState;
    private final Method getBlock;
    private final Method dynamicShape;
    private final Method shadeBrightness;
    private final Method collisionFull;
    private final Method solidRender;
    private final Method lightDampening;
    private final Method lightEmission;
    private final Method emissiveRendering;
    private final Method collisionShape;
    private final Method boxes;
    private final List<Field> corners = new ArrayList<>();
    private final Object emptyLevel;
    private final Object zeroPosition;

    StateLights() {
        try {
            Class<?> state = Class.forName("net.minecraft.world.level.block.state.BlockState");
            Class<?> level = Class.forName("net.minecraft.world.level.BlockGetter");
            Class<?> position = Class.forName("net.minecraft.core.BlockPos");
            getState = Class.forName("org.bukkit.craftbukkit.block.data.CraftBlockData")
                .getMethod("getState");
            getBlock = state.getMethod("getBlock");
            dynamicShape =
                Class.forName("net.minecraft.world.level.block.Block").getMethod("hasDynamicShape");
            shadeBrightness = state.getMethod("getShadeBrightness", level, position);
            collisionFull = state.getMethod("isCollisionShapeFullBlock", level, position);
            solidRender = state.getMethod("isSolidRender");
            lightDampening = state.getMethod("getLightDampening");
            lightEmission = state.getMethod("getLightEmission");
            emissiveRendering = state.getMethod("emissiveRendering");
            collisionShape = state.getMethod("getCollisionShape", level, position);
            boxes =
                Class.forName("net.minecraft.world.phys.shapes.VoxelShape").getMethod("toAabbs");
            Class<?> box = Class.forName("net.minecraft.world.phys.AABB");
            for (String corner : List.of("minX", "minY", "minZ", "maxX", "maxY", "maxZ"))
                corners.add(box.getField(corner));
            emptyLevel = Class.forName("net.minecraft.world.level.EmptyBlockGetter")
                .getField("INSTANCE")
                .get(null);
            zeroPosition = position.getField("ZERO").get(null);
        } catch (ReflectiveOperationException exception) {
            throw new IllegalStateException(
                "This Paper build lacks the block-state methods captures read lighting from",
                exception
            );
        }
    }

    StateLight of(String state) {
        return cache.computeIfAbsent(state, this::read);
    }

    private StateLight read(String name) {
        try {
            // The same EmptyBlockGetter and BlockPos.ZERO vanilla's shape cache uses for
            // states whose shape does not depend on the world.
            Object state = getState.invoke(Bukkit.createBlockData(name));
            boolean dynamic = (boolean) dynamicShape.invoke(getBlock.invoke(state));
            Float shade =
                dynamic ? null : (float) shadeBrightness.invoke(state, emptyLevel, zeroPosition);
            Boolean full =
                dynamic ? null : (boolean) collisionFull.invoke(state, emptyLevel, zeroPosition);
            int dampening = (int) lightDampening.invoke(state);
            int emission = (int) lightEmission.invoke(state);
            if (
                (shade != null && (!Float.isFinite(shade) || shade < 0 || shade > 1))
                || dampening < 0
                || dampening > 15
                || emission < 0
                || emission > 15
            ) {
                throw new IllegalStateException(
                    "Block state " + name + " has lighting values out of range"
                );
            }
            return new StateLight(
                shade,
                full,
                (boolean) solidRender.invoke(state),
                dampening,
                emission,
                (boolean) emissiveRendering.invoke(state),
                dynamic,
                collision(state)
            );
        } catch (ReflectiveOperationException exception) {
            throw new IllegalStateException(
                "Reading the lighting of block state " + name + " failed",
                exception
            );
        }
    }

    private List<double[]> collision(Object state) throws ReflectiveOperationException {
        List<double[]> shape = new ArrayList<>();
        for (Object box : (List<?>) boxes.invoke(collisionShape.invoke(
            state,
            emptyLevel,
            zeroPosition
        ))) {
            double[] edges = new double[corners.size()];
            for (int i = 0; i < edges.length; i++)
                edges[i] = corners.get(i).getDouble(box);
            shape.add(edges);
        }
        return shape;
    }
}
