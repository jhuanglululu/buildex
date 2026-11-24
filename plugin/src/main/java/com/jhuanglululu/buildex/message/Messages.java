package com.jhuanglululu.buildex.message;

import net.kyori.adventure.text.Component;
import net.kyori.adventure.text.format.NamedTextColor;
import net.kyori.adventure.text.format.TextColor;

/** The parts every chat line shares: the GOLD {@code [Buildex]} prefix and the result icons. */
public final class Messages {
    /** Adventure has no named orange. */
    static final TextColor ORANGE = TextColor.color(0xFF8800);

    private Messages() {}

    public static Component prefix() { return Component.text("[Buildex] ", NamedTextColor.GOLD); }

    /** {@code [Buildex] ✔ } */
    static Component done() { return prefix().append(Component.text("✔ ", NamedTextColor.GREEN)); }

    /** {@code [Buildex] ! } */
    static Component notice() { return prefix().append(Component.text("! ", ORANGE)); }

    /** {@code [Buildex] ✖ } */
    static Component failed() { return prefix().append(Component.text("✖ ", NamedTextColor.RED)); }

    static Component gray(String text) { return Component.text(text, NamedTextColor.GRAY); }

    static Component red(String text) { return Component.text(text, NamedTextColor.RED); }

    static Component name(String name) { return Component.text(name, NamedTextColor.AQUA); }

    static Component number(long value) { return Component.text(value, NamedTextColor.WHITE); }
}
