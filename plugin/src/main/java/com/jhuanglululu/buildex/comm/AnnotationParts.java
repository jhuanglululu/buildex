package com.jhuanglululu.buildex.comm;

import java.util.ArrayList;
import java.util.List;

/**
 * The display entities an annotation is drawn with. A label is one text display. A box is thin
 * bars along its twelve edges, each horizontal edge split at chunk borders so every bar is
 * tracked from the chunk it lies in. A line is drawn with particles and has no parts.
 */
public final class AnnotationParts {
    /** Bar thickness in blocks. */
    public static final float EDGE = 0.06f;
    /** Bars one box may use. */
    public static final int MAX_DISPLAYS = 96;

    /**
     * One display at {@code (x, y, z)}: a label ({@code axis} -1), or a bar reaching
     * {@code length} blocks along {@code axis} (0 x, 1 y, 2 z) from {@code start}.
     */
    public record Part(double x, double y, double z, int axis, float start, float length) {}

    private AnnotationParts() {}

    /**
     * The parts of {@code annotation}. For a box, counting stops past {@link #MAX_DISPLAYS},
     * which is too large to draw.
     */
    public static List<Part> of(Annotation annotation) {
        List<Part> parts = new ArrayList<>();
        switch (annotation.kind()) {
            case Annotation.LABEL -> parts.add(new Part(annotation.at().get(0), annotation.at().get(1), annotation.at().get(2), -1, 0, 0));
            case Annotation.BOX -> box(annotation, parts);
            default -> { }
        }
        return parts;
    }

    /** The edges run along the outer faces of the box's blocks: from the lower corner to the upper corner plus one. */
    private static void box(Annotation annotation, List<Part> parts) {
        List<Integer> box = annotation.box();
        double[] low = {box.get(0), box.get(1), box.get(2)}, high = {box.get(3) + 1, box.get(4) + 1, box.get(5) + 1};
        for (int corner = 0; corner < 8; corner++) {
            double[] at = {(corner & 1) == 0 ? low[0] : high[0], (corner & 2) == 0 ? low[1] : high[1], (corner & 4) == 0 ? low[2] : high[2]};
            for (int axis = 0; axis < 3; axis++) {
                if ((corner & (1 << axis)) != 0) continue;
                edge(at, axis, low[axis], high[axis], parts);
                if (parts.size() > MAX_DISPLAYS) return;
            }
        }
    }

    private static void edge(double[] at, int axis, double from, double to, List<Part> parts) {
        // Vertical edges stay in one chunk column; horizontal ones get one bar per chunk.
        double cut = axis == 1 ? Double.POSITIVE_INFINITY : (Math.floor(from / 16) + 1) * 16;
        double start = from;
        while (true) {
            double end = Math.min(to, cut);
            boolean first = start == from, last = end == to;
            double[] position = at.clone();
            position[axis] = start;
            // The outer ends reach half the thickness further, so neighbouring edges close the corners.
            parts.add(new Part(position[0], position[1], position[2], axis, first ? -EDGE / 2 : 0,
                    (float) (end - start) + (first ? EDGE / 2 : 0) + (last ? EDGE / 2 : 0)));
            if (last || parts.size() > MAX_DISPLAYS) return;
            start = end;
            cut += 16;
        }
    }
}
