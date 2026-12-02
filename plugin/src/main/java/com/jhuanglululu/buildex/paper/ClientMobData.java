package com.jhuanglululu.buildex.paper;

import java.lang.reflect.Method;
import org.bukkit.entity.Mob;

/** Paper 26.3 boundary for the head yaw a client draws a mob with; Paper's API gives only the body's. */
final class ClientMobData {
    // Capture and adapter initialization run only on the server thread.
    private static ClientMobData adapter;
    private final Method getHandle;
    private final Method headYaw;

    private ClientMobData() {
        try {
            getHandle = Class.forName("org.bukkit.craftbukkit.entity.CraftEntity").getMethod("getHandle");
            headYaw = Class.forName("net.minecraft.world.entity.Entity").getMethod("getYHeadRot");
        } catch (ReflectiveOperationException exception) {
            throw new IllegalStateException("This Paper build lacks the method a mob's head yaw is read with", exception);
        }
    }

    /** The mob's head yaw in Minecraft degrees, as the server sends it to clients. */
    static float headYaw(Mob mob) {
        if (adapter == null) adapter = new ClientMobData();
        try {
            return (float) adapter.headYaw.invoke(adapter.getHandle.invoke(mob));
        } catch (ReflectiveOperationException exception) {
            throw new IllegalStateException("Reading a mob's head yaw failed", exception);
        }
    }
}
