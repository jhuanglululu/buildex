package com.jhuanglululu.buildex.paper;

import com.jhuanglululu.buildex.protocol.ProtocolError;

import java.lang.reflect.Method;
import org.bukkit.entity.Boat;
import org.bukkit.entity.Entity;

/** Paper 26.3 boundary for the attachment and rotation used by a vanilla boat rider. */
final class ClientBoatRiderData {
    record Capture(double x, double y, double z, float bodyYaw, float headYaw) {}

    // Capture and adapter initialization run only on the server thread.
    private static ClientBoatRiderData adapter;
    private final Method getHandle;
    private final Method passengerPosition;
    private final Method vehicleAttachment;
    private final Method subtract;
    private final Method x;
    private final Method y;
    private final Method z;
    private final Method yaw;
    private final Method wrapDegrees;
    private final Method clamp;

    private ClientBoatRiderData() {
        try {
            Class<?> entity = Class.forName("net.minecraft.world.entity.Entity");
            Class<?> vector = Class.forName("net.minecraft.world.phys.Vec3");
            Class<?> math = Class.forName("net.minecraft.util.Mth");
            getHandle = Class.forName("org.bukkit.craftbukkit.entity.CraftEntity").getMethod("getHandle");
            passengerPosition = entity.getMethod("getPassengerRidingPosition", entity);
            vehicleAttachment = entity.getMethod("getVehicleAttachmentPoint", entity);
            subtract = vector.getMethod("subtract", vector);
            x = vector.getMethod("x");
            y = vector.getMethod("y");
            z = vector.getMethod("z");
            yaw = entity.getMethod("getYRot");
            wrapDegrees = math.getMethod("wrapDegrees", float.class);
            clamp = math.getMethod("clamp", float.class, float.class, float.class);
        } catch (ReflectiveOperationException exception) {
            throw new IllegalStateException("This Paper build lacks the methods boat riders are placed with", exception);
        }
    }

    /** Returns null outside boats, leaving other riding and sleeping behavior unchanged. */
    static Capture capture(Entity entity) {
        if (!(entity.getVehicle() instanceof Boat boat)) return null;
        if (adapter == null) adapter = new ClientBoatRiderData();
        return adapter.capture(entity, boat);
    }

    private Capture capture(Entity entity, Boat boat) {
        try {
            Object rider = getHandle.invoke(entity);
            Object vehicle = getHandle.invoke(boat);
            // Entity.positionRider: the vehicle's passenger point minus the rider's attachment.
            // These methods retain vanilla seat order, raft height, pose and scale handling.
            Object position = subtract.invoke(passengerPosition.invoke(vehicle, rider),
                    vehicleAttachment.invoke(rider, vehicle));
            float bodyYaw = (float) yaw.invoke(vehicle);
            float riderYaw = (float) yaw.invoke(rider);
            // AbstractBoat.clampRotation aligns the body and limits only the head to +/-105 degrees.
            float delta = (float) wrapDegrees.invoke(null, riderYaw - bodyYaw);
            float targetDelta = (float) clamp.invoke(null, delta, -105.0F, 105.0F);
            float headYaw = riderYaw + targetDelta - delta;
            return new Capture((double) x.invoke(position), (double) y.invoke(position),
                    (double) z.invoke(position), bodyYaw, headYaw);
        } catch (ReflectiveOperationException exception) {
            throw new IllegalStateException("Placing a boat rider failed", exception);
        }
    }
}
