package com.jhuanglululu.buildex.paper;

import com.jhuanglululu.buildex.protocol.ProtocolError;

import com.google.gson.JsonParseException;
import com.google.gson.JsonParser;
import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.nio.charset.StandardCharsets;
import java.util.Base64;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import org.bukkit.entity.Entity;
import org.bukkit.entity.Mannequin;
import org.bukkit.entity.Player;

/** Read-only Paper 26.3 appearance/action state, captured on the server thread. */
final class ClientHumanoidData {
    record Appearance(int skinLayers, String capeTexture) {}
    record Animation(float age, float attackTime, String attackArm, boolean swinging,
            int swingTime, Integer swingDuration, String swingAnimationType,
            boolean usingItem, float useTicks, float useDuration, String useAnimation, String useHand,
            Float walkPosition, Float walkSpeed, float swimAmount, float fallFlyingTicks,
            boolean crouching, boolean swimming, boolean fallFlying, List<Double> velocity,
            Float crossbowChargeDuration) {}
    record Capture(Appearance appearance, Animation animation) {}

    private static ClientHumanoidData adapter;
    private final Method getHandle;
    private final Map<String, Method> methods = new HashMap<>();
    private final Map<String, Field> fields = new HashMap<>();
    private final Field swingState;
    private final Field swingTicks;
    private final Method swingHand;
    private final Method swingAnimation;
    private final Method swingDuration;
    private final Method swingType;
    private final Method useDuration;
    private final Method useAnimation;
    private final Method crossbowChargeDuration;
    private final Object[] modelParts;
    private final Method partMask;
    private final Method partShown;
    private final Method vectorX;
    private final Method vectorY;
    private final Method vectorZ;

    private ClientHumanoidData() {
        try {
            Class<?> living = Class.forName("net.minecraft.world.entity.LivingEntity");
            Class<?> avatar = Class.forName("net.minecraft.world.entity.Avatar");
            Class<?> item = Class.forName("net.minecraft.world.item.ItemStack");
            Class<?> part = Class.forName("net.minecraft.world.entity.player.PlayerModelPart");
            Class<?> vector = Class.forName("net.minecraft.world.phys.Vec3");
            getHandle = Class.forName("org.bukkit.craftbukkit.entity.CraftEntity").getMethod("getHandle");
            for (String name : List.of("getMainArm", "isUsingItem", "getTicksUsingItem", "getUseItem",
                    "getUsedItemHand", "getFallFlyingTicks", "isCrouching", "isVisuallySwimming",
                    "isFallFlying", "getKnownMovement", "getCurrentSwing")) {
                methods.put(name, living.getMethod(name));
            }
            methods.put("getSwingAnimation", living.getMethod("getSwingAnimation", float.class));
            methods.put("getSwimAmount", living.getMethod("getSwimAmount", float.class));
            fields.put("tickCount", living.getField("tickCount"));
            // SwingState keeps its tick counter private; SwingDescription carries hand, animation and duration.
            swingState = living.getDeclaredField("swingState");
            swingState.setAccessible(true);
            swingTicks = Class.forName("net.minecraft.world.entity.LivingEntity$SwingState").getDeclaredField("ticks");
            swingTicks.setAccessible(true);
            Class<?> swing = Class.forName("net.minecraft.world.entity.LivingEntity$SwingDescription");
            swingHand = swing.getMethod("hand");
            swingAnimation = swing.getMethod("animation");
            swingDuration = swing.getMethod("durationTicks");
            swingType = Class.forName("net.minecraft.world.item.component.SwingAnimation").getMethod("type");
            useDuration = item.getMethod("getUseDuration", living);
            useAnimation = item.getMethod("getUseAnimation");
            crossbowChargeDuration = Class.forName("net.minecraft.world.item.CrossbowItem")
                    .getMethod("getChargeDuration", item, living);
            modelParts = part.getEnumConstants();
            partMask = part.getMethod("getMask");
            partShown = avatar.getMethod("isModelPartShown", part);
            vectorX = vector.getMethod("x");
            vectorY = vector.getMethod("y");
            vectorZ = vector.getMethod("z");
        } catch (ReflectiveOperationException exception) {
            throw new IllegalStateException("This Paper build lacks the fields humanoid animation is read from", exception);
        }
    }

    static Capture capture(Entity entity, List<String> textures) {
        if (!(entity instanceof Player) && !(entity instanceof Mannequin)) return null;
        if (adapter == null) adapter = new ClientHumanoidData();
        return adapter.captureHumanoid(entity, textures);
    }

    private Capture captureHumanoid(Entity entity, List<String> textures) {
        try {
            Object handle = getHandle.invoke(entity);
            int skinLayers = 0;
            for (Object part : modelParts) {
                if ((boolean) partShown.invoke(handle, part)) skinLayers |= (int) partMask.invoke(part);
            }
            // A swing exists only while it plays; without one the hand is the main hand and the
            // duration and type of a swing that has not started are unknown.
            Object swing = call("getCurrentSwing", handle);
            String attackArm = call("getMainArm", handle).toString();
            if (swing != null && swingHand.invoke(swing).toString().equals("OFF_HAND")) {
                attackArm = attackArm.equals("LEFT") ? "RIGHT" : "LEFT";
            }
            Object usedItem = call("getUseItem", handle);
            boolean using = (boolean) call("isUsingItem", handle);
            String action = using ? useAnimation.invoke(usedItem).toString() : "NONE";
            Object movement = call("getKnownMovement", handle);
            List<Double> velocity = List.of(finite((double) vectorX.invoke(movement)),
                    finite((double) vectorY.invoke(movement)), finite((double) vectorZ.invoke(movement)));
            Animation animation = new Animation(fields.get("tickCount").getInt(handle),
                    finite((float) call("getSwingAnimation", handle, 1.0F)), attackArm, swing != null,
                    // 26.2's swingTime ran from -1 with progress swingTime / duration; SwingState starts
                    // ticks at 0 and computes progress from ticks before incrementing them, so subtract 1.
                    swing == null ? 0 : swingTicks.getInt(swingState.get(handle)) - 1,
                    swing == null ? null : (Integer) swingDuration.invoke(swing),
                    swing == null ? null : swingType.invoke(swingAnimation.invoke(swing)).toString(),
                    using, using ? (int) call("getTicksUsingItem", handle) : 0,
                    using ? (int) useDuration.invoke(usedItem, handle) : 0,
                    action,
                    call("getUsedItemHand", handle).toString(),
                    // LivingEntity.calculateEntityAnimation only runs on clients. Do not expose
                    // the server's unmaintained walk accumulator as a captured client phase.
                    null, null, finite((float) call("getSwimAmount", handle, 1.0F)),
                    (int) call("getFallFlyingTicks", handle), (boolean) call("isCrouching", handle),
                    (boolean) call("isVisuallySwimming", handle), (boolean) call("isFallFlying", handle), velocity,
                    action.equals("CROSSBOW") ? (float) (int) crossbowChargeDuration.invoke(null, usedItem, handle) : null);
            return new Capture(new Appearance(skinLayers, capeTexture(textures)), animation);
        } catch (ReflectiveOperationException exception) {
            throw new IllegalStateException("Reading a humanoid animation failed", exception);
        }
    }

    private Object call(String method, Object target, Object... arguments) throws ReflectiveOperationException {
        return methods.get(method).invoke(target, arguments);
    }

    private static float finite(float value) {
        if (!Float.isFinite(value)) throw new ProtocolError("limit_exceeded", "An entity in the box has more visual data than a capture carries.");
        return value;
    }

    private static double finite(double value) {
        if (!Double.isFinite(value)) throw new ProtocolError("limit_exceeded", "An entity in the box has more visual data than a capture carries.");
        return value;
    }

    private static String capeTexture(List<String> textures) {
        for (String value : textures) {
            try {
                var json = JsonParser.parseString(new String(Base64.getDecoder().decode(value), StandardCharsets.UTF_8));
                if (!json.isJsonObject()) continue;
                var textureData = json.getAsJsonObject().get("textures");
                if (textureData == null || !textureData.isJsonObject()) continue;
                var cape = textureData.getAsJsonObject().get("CAPE");
                if (cape == null || !cape.isJsonObject()) continue;
                var url = cape.getAsJsonObject().get("url");
                if (url != null && url.isJsonPrimitive() && url.getAsJsonPrimitive().isString()) {
                    String result = url.getAsString();
                    if (result.length() > 2048) throw new ProtocolError("limit_exceeded", "An entity in the box has more visual data than a capture carries.");
                    return result;
                }
            } catch (IllegalArgumentException | JsonParseException ignored) {
                // An invalid optional texture property has no usable cape reference.
            }
        }
        return null;
    }
}
