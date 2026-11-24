package com.jhuanglululu.buildex.message;

import java.math.BigDecimal;
import java.math.RoundingMode;
import java.time.Duration;
import net.kyori.adventure.audience.Audience;
import net.kyori.adventure.text.Component;
import net.kyori.adventure.text.event.ClickCallback;
import net.kyori.adventure.text.event.ClickEvent;
import net.kyori.adventure.text.event.HoverEvent;
import net.kyori.adventure.text.format.NamedTextColor;

/** Lines the app sends to players with {@code tell}, and what the {@code [tp]} button answers. */
public final class TellMessages {
    /** How long a {@code [tp]} button works after its line is sent. */
    public static final Duration BUTTON_LIFE = Duration.ofMinutes(30);

    private TellMessages() {}

    /** {@code [Buildex] TEXT} */
    public static Component tell(String text) {
        return Messages.prefix().append(Messages.gray(text));
    }

    /**
     * {@code [Buildex] TEXT [tp]}; the hover shows the eye position and, when given, yaw and
     * pitch. The button works for {@link #BUTTON_LIFE}, any number of times.
     */
    public static Component tell(String text, double x, double y, double z, Float yaw, Float pitch, ClickCallback<Audience> teleport) {
        Component hover = Messages.gray("Eyes at ").append(Component.text(number(x) + ", " + number(y) + ", " + number(z), NamedTextColor.WHITE));
        if (yaw != null) hover = hover.append(Messages.gray("  yaw ")).append(Component.text(number(yaw), NamedTextColor.WHITE));
        if (pitch != null) hover = hover.append(Messages.gray("  pitch ")).append(Component.text(number(pitch), NamedTextColor.WHITE));
        return tell(text).append(Component.text(" [tp]", NamedTextColor.GOLD)
                .hoverEvent(HoverEvent.showText(hover))
                .clickEvent(ClickEvent.callback(teleport, options -> options.uses(ClickCallback.UNLIMITED_USES).lifetime(BUTTON_LIFE))));
    }

    /** {@code [Buildex] ✖ World is not loaded}; the world was unloaded after the line was sent, its name is in the hover. */
    public static Component teleportWorldGone(String world) {
        return Messages.failed().append(Messages.red("World is not loaded").hoverEvent(HoverEvent.showText(Messages.name(world))));
    }

    /** {@code [Buildex] ✖ Teleport target is blocked}: blocks changed after the line was sent. */
    public static Component teleportBlocked() {
        return Messages.failed().append(Messages.red("Teleport target is blocked"));
    }

    /** {@code [Buildex] ✖ Teleport failed}: another plugin cancelled it, or Paper could not complete it. */
    public static Component teleportFailed() {
        return Messages.failed().append(Messages.red("Teleport failed"));
    }

    /** At most two decimals, no trailing zeros. */
    static String number(double value) {
        return BigDecimal.valueOf(value).setScale(2, RoundingMode.HALF_UP).stripTrailingZeros().toPlainString();
    }
}
