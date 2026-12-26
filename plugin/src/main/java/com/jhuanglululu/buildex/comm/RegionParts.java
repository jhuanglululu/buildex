package com.jhuanglululu.buildex.comm;

import java.util.ArrayList;
import java.util.Collection;
import java.util.Comparator;
import java.util.List;

/**
 * Chooses the display entities one player needs to see regions: the pieces of the edges near them
 * and the names at the centers near them. Each of a box's twelve edges is cut into pieces of
 * {@link #PIECE} blocks from its lower end, so a box up to that size is always twelve pieces and
 * a piece is the same for every player who sees it.
 */
public final class RegionParts {
    /** Bar thickness in blocks. */
    public static final float EDGE = 0.06f;
    /** Length of an edge piece in blocks; the last piece of an edge may be shorter. */
    public static final int PIECE = 32;
    /**
     * Horizontal distance from the player, in blocks, within which a part is drawn. The server
     * sends displays by horizontal distance too, up to 128 blocks by default, so a farther one
     * would not reach the player.
     */
    public static final double RANGE = 128;
    /** Parts one player gets; the nearest are kept. */
    public static final int MAX_PER_PLAYER = 1_024;
    /** {@link Part#axis} of a name. */
    public static final int NAME = -1;

    /** How a region is drawn. */
    public record Look(String name, List<Integer> box, String color) {
        public static Look of(Region region) {
            return new Look(region.name(), region.box(), region.drawnColor());
        }
    }

    /**
     * One display at {@code (x, y, z)}: a name centered there ({@code axis} {@link #NAME}), or a bar
     * along {@code axis} (0 x, 1 y, 2 z) that reaches from {@code from} to {@code to} blocks past
     * that point. Equal for every player who needs it.
     */
    public record Part(Look look, double x, double y, double z, int axis, double from, double to) {}

    private RegionParts() {}

    /** The parts within {@link #RANGE} of a player with eyes at {@code (x, y, z)}, nearest first, at most {@link #MAX_PER_PLAYER}. */
    public static List<Part> near(Collection<Look> looks, double x, double y, double z) {
        double[] eye = {x, y, z};
        List<Part> parts = new ArrayList<>();
        for (Look look : looks) {
            List<Integer> box = look.box();
            double[] low = {box.get(0), box.get(1), box.get(2)},
                high = {box.get(3) + 1.0, box.get(4) + 1.0, box.get(5) + 1.0};
            add(
                new Part(
                    look,
                    (low[0] + high[0]) / 2,
                    (low[1] + high[1]) / 2,
                    (low[2] + high[2]) / 2,
                    NAME,
                    0,
                    0
                ),
                eye,
                parts
            );
            for (int corner = 0; corner < 8; corner++) {
                for (int axis = 0; axis < 3; axis++) {
                    if ((corner & (1 << axis)) == 0)
                        edge(look, low, high, corner, axis, eye, parts);
                }
            }
        }
        parts.sort(Comparator.comparingDouble(
            part -> square(part.x() - x) + square(part.y() - y) + square(part.z() - z)
        ));
        return parts.size() <= MAX_PER_PLAYER
            ? parts
            : List.copyOf(parts.subList(0, MAX_PER_PLAYER));
    }

    /** The near pieces of the edge along {@code axis} that starts at {@code corner}, whose bits pick the high side of x, y and z. */
    private static void edge(
        Look look,
        double[] low,
        double[] high,
        int corner,
        int axis,
        double[] eye,
        List<Part> parts
    ) {
        double[] at = {
            (corner & 1) == 0 ? low[0] : high[0],
            (corner & 2) == 0 ? low[1] : high[1],
            (corner & 4) == 0 ? low[2] : high[2],
        };
        double length = high[axis] - low[axis];
        int first = 0, last = (int) Math.ceil(length / PIECE) - 1;
        if (axis != 1) {
            // Only pieces that can be in range are looked at, however long the edge is.
            first = (int) Math.max(first, Math.floor((eye[axis] - RANGE - low[axis]) / PIECE) - 1);
            last = (int) Math.min(last, Math.ceil((eye[axis] + RANGE - low[axis]) / PIECE));
        }
        for (int piece = first; piece <= last; piece++) {
            double start = (double) piece * PIECE,
                end = Math.min(length, start + PIECE),
                middle = (start + end) / 2;
            at[axis] = low[axis] + middle;
            // The ends of the edge reach half the thickness further, so the edges close the corners.
            add(
                new Part(
                    look,
                    at[0],
                    at[1],
                    at[2],
                    axis,
                    start - middle - (start == 0 ? EDGE / 2 : 0),
                    end - middle + (end == length ? EDGE / 2 : 0)
                ),
                eye,
                parts
            );
        }
    }

    private static void add(Part part, double[] eye, List<Part> parts) {
        if (square(part.x() - eye[0]) + square(part.z() - eye[2]) <= RANGE * RANGE)
            parts.add(part);
    }

    private static double square(double value) {
        return value * value;
    }

    /** Size of a name, 1 for a small box to 10 for one of 200 blocks or more, so it can be read from about as far as the box is wide. */
    public static float nameScale(List<Integer> box) {
        int longest = Math.max(
            box.get(3) - box.get(0),
            Math.max(box.get(4) - box.get(1), box.get(5) - box.get(2))
        )
            + 1;
        return Math.clamp(longest / 20f, 1f, 10f);
    }
}
