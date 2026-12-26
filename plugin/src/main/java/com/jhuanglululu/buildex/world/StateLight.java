package com.jhuanglululu.buildex.world;

import java.util.List;

/**
 * How a block state takes part in lighting and meshing, and what players collide with, as a
 * capture's {@code states} entry.
 * {@code shade_brightness} (0 to 1) and {@code collision_full} are null when {@code dynamic_shape}
 * is true; the two light values are 0 to 15. {@code collision} lists boxes
 * {@code [x1, y1, z1, x2, y2, z2]} in blocks from the block's lowest corner; a fence's reach above 1.
 */
public record StateLight(
    Float shade_brightness,
    Boolean collision_full,
    boolean solid_render,
    int light_dampening,
    int light_emission,
    boolean emissive_rendering,
    boolean dynamic_shape,
    List<double[]> collision
) {}
