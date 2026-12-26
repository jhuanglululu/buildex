package com.jhuanglululu.buildex.paper;

import com.jhuanglululu.buildex.comm.Annotation;
import com.jhuanglululu.buildex.comm.AnnotationParts;
import com.jhuanglululu.buildex.comm.Annotations;
import java.util.ArrayList;
import java.util.Collections;
import java.util.HashMap;
import java.util.Iterator;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import net.kyori.adventure.text.Component;
import net.kyori.adventure.text.format.TextColor;
import org.bukkit.Color;
import org.bukkit.DyeColor;
import org.bukkit.Location;
import org.bukkit.Material;
import org.bukkit.Particle;
import org.bukkit.World;
import org.bukkit.entity.BlockDisplay;
import org.bukkit.entity.Display;
import org.bukkit.entity.TextDisplay;
import org.bukkit.plugin.java.JavaPlugin;
import org.bukkit.scheduler.BukkitTask;
import org.bukkit.util.Transformation;
import org.joml.AxisAngle4f;
import org.joml.Vector3f;

/**
 * Draws {@link Annotations} every half second on the server thread. Boxes and labels are display
 * entities that are never saved with the world, carry {@link #TAG} so captures leave them out,
 * and are spawned only into chunks that are already loaded; lines are forced dust particles,
 * seen up to 512 blocks away. Displays go when their annotation is removed, replaced or expires,
 * when their chunk unloads (they come back once it loads again) and when the plugin stops.
 */
public final class AnnotationDrawing implements AutoCloseable {
    /** The scoreboard tag of every annotation display. */
    public static final String TAG = "buildex_annotation";
    /** Dust particles per tick for all lines together, at most this many per line. */
    private static final int PARTICLE_BUDGET = 4096, MAX_STEPS = 96;

    /** {@code displays} parallels {@code parts}; an element is null until its chunk has loaded. */
    private record Drawn(
        Annotation annotation,
        List<AnnotationParts.Part> parts,
        List<Display> displays
    ) {}

    private final JavaPlugin plugin;
    private final Annotations annotations;
    private final Map<String, Map<String, Drawn>> drawn = new HashMap<>();
    private final BukkitTask task;

    public AnnotationDrawing(JavaPlugin plugin, Annotations annotations) {
        this.plugin = plugin;
        this.annotations = annotations;
        task = plugin.getServer().getScheduler().runTaskTimer(plugin, this::draw, 10, 10);
    }

    private void draw() {
        Map<String, List<Annotation>> wanted = annotations.all();
        int lines = wanted.values().stream()
            .mapToInt(
                each -> (int) each.stream().filter(a -> a.kind().equals(Annotation.LINE)).count()
            )
            .sum();
        int steps = Math.max(1, Math.min(MAX_STEPS, PARTICLE_BUDGET / Math.max(1, lines) - 1));
        for (
            Iterator<Map.Entry<String, Map<String, Drawn>>> worlds = drawn.entrySet().iterator();
            worlds.hasNext();
        ) {
            Map.Entry<String, Map<String, Drawn>> world = worlds.next();
            List<Annotation> kept = wanted.getOrDefault(world.getKey(), List.of());
            world.getValue().entrySet().removeIf(entry -> {
                boolean gone = kept.stream().noneMatch(
                    annotation -> annotation.id().equals(entry.getKey())
                        && annotation.drawnAs(entry.getValue().annotation())
                );
                if (gone)
                    despawn(entry.getValue());
                return gone;
            });
            if (world.getValue().isEmpty())
                worlds.remove();
        }
        for (Map.Entry<String, List<Annotation>> each : wanted.entrySet()) {
            World world = plugin.getServer().getWorld(each.getKey());
            if (world == null)
                continue;
            Map<String, Drawn> ofWorld =
                drawn.computeIfAbsent(each.getKey(), key -> new HashMap<>());
            for (Annotation annotation : each.getValue()) {
                Drawn current = ofWorld.computeIfAbsent(annotation.id(), id -> {
                    List<AnnotationParts.Part> parts = AnnotationParts.of(annotation);
                    return new Drawn(
                        annotation,
                        parts,
                        new ArrayList<>(Collections.nCopies(parts.size(), null))
                    );
                });
                spawnMissing(world, current);
                if (annotation.kind().equals(Annotation.LINE))
                    line(world, annotation, steps);
            }
        }
    }

    /** Spawns each display whose chunk is loaded and which is not there, without loading or keeping chunks loaded. */
    private void spawnMissing(World world, Drawn drawn) {
        for (int slot = 0; slot < drawn.displays().size(); slot++) {
            Display current = drawn.displays().get(slot);
            if (current != null && current.isValid())
                continue;
            AnnotationParts.Part part = drawn.parts().get(slot);
            if (
                !world.isChunkLoaded(
                    (int) Math.floor(part.x()) >> 4,
                    (int) Math.floor(part.z()) >> 4
                )
            )
                continue;
            drawn.displays().set(
                slot,
                part.axis() < 0
                    ? label(world, part, drawn.annotation())
                    : bar(world, part, drawn.annotation())
            );
        }
    }

    private static void despawn(Drawn drawn) {
        drawn.displays().stream().filter(Objects::nonNull).forEach(Display::remove);
    }

    private static DyeColor dye(Annotation annotation) {
        return DyeColor.valueOf(annotation.color().toUpperCase(Locale.ROOT));
    }

    /** A thin glowing bar of the color's concrete along one edge piece. */
    private static BlockDisplay bar(World world, AnnotationParts.Part part, Annotation annotation) {
        Vector3f scale = new Vector3f(AnnotationParts.EDGE);
        scale.setComponent(part.axis(), part.length());
        Vector3f translation = new Vector3f(-AnnotationParts.EDGE / 2);
        translation.setComponent(part.axis(), part.start());
        Material concrete =
            Material.valueOf(annotation.color().toUpperCase(Locale.ROOT) + "_CONCRETE");
        return world
            .spawn(
                new Location(world, part.x(), part.y(), part.z()),
                BlockDisplay.class,
                entity -> {
                    entity.setPersistent(false);
                    entity.addScoreboardTag(TAG);
                    entity.setBlock(concrete.createBlockData());
                    entity.setTransformation(new Transformation(
                        translation,
                        new AxisAngle4f(),
                        scale,
                        new AxisAngle4f()
                    ));
                    entity.setBrightness(new Display.Brightness(15, 15));
                    // The client hides displays past 64 blocks times this factor; the tracking range still applies.
                    entity.setViewRange(16f);
                    entity.setGlowing(true);
                    entity.setGlowColorOverride(dye(annotation).getColor());
                }
            );
    }

    private static TextDisplay label(
        World world,
        AnnotationParts.Part part,
        Annotation annotation
    ) {
        Color color = dye(annotation).getColor();
        return world.spawn(
            new Location(world, part.x(), part.y(), part.z()),
            TextDisplay.class,
            entity -> {
                entity.setPersistent(false);
                entity.addScoreboardTag(TAG);
                entity.setBillboard(Display.Billboard.CENTER);
                entity.setSeeThrough(true);
                entity.text(Component.text(annotation.text(), TextColor.color(color.asRGB())));
            }
        );
    }

    private static void line(World world, Annotation annotation, int stepLimit) {
        List<Double> a = annotation.from(), b = annotation.to();
        double dx = b.get(0) - a.get(0), dy = b.get(1) - a.get(1), dz = b.get(2) - a.get(2);
        int steps = Math.max(
            1,
            (int) Math.min(stepLimit, Math.ceil(Math.sqrt(dx * dx + dy * dy + dz * dz) * 3))
        );
        Particle.DustOptions dust = new Particle.DustOptions(dye(annotation).getColor(), 1.2f);
        for (int i = 0; i <= steps; i++) {
            double t = (double) i / steps;
            world.spawnParticle(
                Particle.DUST,
                a.get(0) + dx * t,
                a.get(1) + dy * t,
                a.get(2) + dz * t,
                1,
                0,
                0,
                0,
                0,
                dust,
                true
            );
        }
    }

    /** Stops drawing and removes every display; the annotations themselves are forgotten by the caller. */
    @Override
    public void close() {
        task.cancel();
        drawn.values().forEach(ofWorld -> ofWorld.values().forEach(AnnotationDrawing::despawn));
        drawn.clear();
    }
}
