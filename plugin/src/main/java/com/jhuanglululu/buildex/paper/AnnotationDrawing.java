package com.jhuanglululu.buildex.paper;

import com.jhuanglululu.buildex.comm.Annotation;
import com.jhuanglululu.buildex.comm.Annotations;
import java.util.HashMap;
import java.util.Iterator;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import net.kyori.adventure.text.Component;
import net.kyori.adventure.text.format.TextColor;
import org.bukkit.Color;
import org.bukkit.DyeColor;
import org.bukkit.Location;
import org.bukkit.Particle;
import org.bukkit.World;
import org.bukkit.entity.Display;
import org.bukkit.entity.TextDisplay;
import org.bukkit.plugin.java.JavaPlugin;
import org.bukkit.scheduler.BukkitTask;

/**
 * Draws {@link Annotations} every half second on the server thread. Labels are display entities
 * that are never saved with the world, carry {@link #TAG} so captures leave them out, and are
 * spawned only into chunks that are already loaded; lines are forced dust particles, seen up to
 * 512 blocks away. Displays go when their annotation is removed, replaced or expires,
 * when their chunk unloads (they come back once it loads again) and when the plugin stops.
 */
public final class AnnotationDrawing implements AutoCloseable {
    /** The scoreboard tag of every display that marks something: labels here, and regions in {@link RegionDrawing}. */
    public static final String TAG = "buildex_annotation";
    /** Dust particles per tick for all lines together, at most this many per line. */
    private static final int PARTICLE_BUDGET = 4096, MAX_STEPS = 96;

    /** {@code label} is null for a line, and until the label's chunk has loaded. */
    private record Drawn(Annotation annotation, TextDisplay label) {}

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
                if (gone && entry.getValue().label() != null)
                    entry.getValue().label().remove();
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
                if (annotation.kind().equals(Annotation.LINE)) {
                    line(world, annotation, steps);
                    continue;
                }
                Drawn current = ofWorld.get(annotation.id());
                if (current == null || current.label() == null || !current.label().isValid()) {
                    ofWorld.put(annotation.id(), new Drawn(annotation, label(world, annotation)));
                }
            }
        }
    }

    private static DyeColor dye(Annotation annotation) {
        return DyeColor.valueOf(annotation.color().toUpperCase(Locale.ROOT));
    }

    /** The label's display, or null while its chunk is not loaded. */
    private static TextDisplay label(World world, Annotation annotation) {
        Location at = new Location(
            world,
            annotation.at().get(0),
            annotation.at().get(1),
            annotation.at().get(2)
        );
        if (!world.isChunkLoaded(at.getBlockX() >> 4, at.getBlockZ() >> 4))
            return null;
        Color color = dye(annotation).getColor();
        return world.spawn(at, TextDisplay.class, entity -> {
            entity.setPersistent(false);
            entity.addScoreboardTag(TAG);
            entity.setBillboard(Display.Billboard.CENTER);
            entity.setSeeThrough(true);
            entity.text(Component.text(annotation.text(), TextColor.color(color.asRGB())));
        });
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
        drawn.values().forEach(ofWorld -> ofWorld.values().forEach(each -> {
            if (each.label() != null)
                each.label().remove();
        }));
        drawn.clear();
    }
}
