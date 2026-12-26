package com.jhuanglululu.buildex.message;

import java.util.List;
import net.kyori.adventure.text.Component;
import net.kyori.adventure.text.event.ClickEvent;
import net.kyori.adventure.text.event.HoverEvent;
import net.kyori.adventure.text.format.NamedTextColor;

/** Replies to {@code /region}. Buttons run the namespaced {@code /buildex:region}, which works also when another plugin owns {@code /region}. */
public final class RegionMessages {
    /** Regions on one page of {@code /region list}. */
    public static final int PAGE_SIZE = 8;
    private static final String COMMAND = "/buildex:region";

    private RegionMessages() {}

    /** A region as the list and the replies show it: its name, box and description. */
    public record Shown(String name, List<Integer> box, String description) {}

    private static Component corner(int x, int y, int z) {
        return Component.text(x + ", " + y + ", " + z, NamedTextColor.WHITE);
    }

    private static String size(List<Integer> box) {
        return (box.get(3) - box.get(0) + 1)
            + "×"
            + (box.get(4) - box.get(1) + 1)
            + "×"
            + (box.get(5) - box.get(2) + 1);
    }

    /** The min and max corners, then the description when there is one. */
    private static Component details(Shown region) {
        List<Integer> box = region.box();
        Component hover = Messages.gray("Region ")
            .append(Messages.name(region.name()))
            .append(Component.newline())
            .append(Messages.gray("min "))
            .append(corner(box.get(0), box.get(1), box.get(2)))
            .append(Component.newline())
            .append(Messages.gray("max "))
            .append(corner(box.get(3), box.get(4), box.get(5)));
        if (!region.description().isEmpty())
            hover = hover.append(Component.newline()).append(Messages.gray(region.description()));
        return hover;
    }

    /** {@code [Buildex] ✔ Saved region NAME}, or {@code Replaced region NAME}; the hover holds the box. */
    public static Component saved(Shown region, boolean replaced) {
        return Messages.done()
            .append(Messages.gray(replaced ? "Replaced region " : "Saved region "))
            .append(Messages.name(region.name()).hoverEvent(HoverEvent.showText(details(region))));
    }

    /** {@code [Buildex] ✔ Removed region NAME} */
    public static Component removed(String name) {
        return Messages.done().append(Messages.gray("Removed region ")).append(Messages.name(name));
    }

    /** {@code [Buildex] ✖ No region NAME} */
    public static Component notFound(String name, String world) {
        return Messages.failed()
            .append(Messages.red("No region "))
            .append(Messages.name(name).hoverEvent(HoverEvent.showText(
                Messages.gray("Not in world ").append(Messages.name(world))
            )));
    }

    /** {@code [Buildex] ! No regions in WORLD} */
    public static Component none(String world) {
        return Messages.notice()
            .append(Messages.gray("No regions in "))
            .append(Messages.name(world));
    }

    /**
     * {@code [Buildex] Regions in WORLD (TOTAL)}, up to {@link #PAGE_SIZE} entries, then the page
     * buttons. Hovering an entry shows its box and description; clicking it suggests
     * {@code /buildex:region remove NAME}.
     */
    public static Component page(
        String world,
        List<Shown> regions,
        int page,
        int pages,
        int total
    ) {
        Component lines = Messages.prefix()
            .append(Messages.gray("Regions in "))
            .append(Messages.name(world))
            .append(Messages.gray(" ("))
            .append(Messages.number(total))
            .append(Messages.gray(")"));
        for (Shown region : regions) {
            Component hover = details(region)
                .append(Component.newline())
                .append(Component.text("Click to remove", NamedTextColor.DARK_GRAY));
            lines = lines
                .append(Component.newline())
                .append(Component.text("  "))
                .append(
                    Messages.name(region.name())
                        .hoverEvent(HoverEvent.showText(hover))
                        .clickEvent(ClickEvent.suggestCommand(COMMAND + " remove " + region.name()))
                )
                .append(Component.text(" " + size(region.box()), NamedTextColor.DARK_GRAY));
        }
        return lines.append(Component.newline()).append(pageButtons(page, pages));
    }

    /** {@code [<<] [<] (n/N) [>] [>>]}, always in the same place; a button that would not move is dark gray. */
    private static Component pageButtons(int page, int pages) {
        return button("[<<]", page > 1, 1)
            .append(Component.text(" "))
            .append(button("[<]", page > 1, page - 1))
            .append(Component.text(" "))
            .append(Component.text("(", NamedTextColor.GRAY))
            .append(Messages.number(page))
            .append(Component.text("/", NamedTextColor.GRAY))
            .append(Messages.number(pages))
            .append(Component.text(")", NamedTextColor.GRAY))
            .append(Component.text(" "))
            .append(button("[>]", page < pages, page + 1))
            .append(Component.text(" "))
            .append(button("[>>]", page < pages, pages));
    }

    private static Component button(String label, boolean active, int target) {
        if (!active)
            return Component.text(label, NamedTextColor.DARK_GRAY);
        return Component.text(label, NamedTextColor.GOLD)
            .hoverEvent(HoverEvent.showText(Messages.gray("Page ").append(Messages.number(target))))
            .clickEvent(ClickEvent.runCommand(COMMAND + " list " + target));
    }

    /** {@code [Buildex] ✖ Select a cuboid first} */
    public static Component selectCuboid() {
        return Messages.failed()
            .append(Messages.red("Select a cuboid first").hoverEvent(HoverEvent.showText(
                Messages.gray("Use //pos1 and //pos2 or the wand")
            )));
    }

    /** {@code [Buildex] ✖ Regions need FastAsyncWorldEdit} */
    public static Component needsFawe() {
        return Messages.failed().append(Messages.red("Regions need FastAsyncWorldEdit").hoverEvent(
            HoverEvent.showText(Messages.gray("/region put reads your WorldEdit selection"))
        ));
    }

    /** {@code [Buildex] ✖ Use a-z, 0-9, _ or -}; the hover shows the rule and the rejected name. */
    public static Component invalidName(String name) {
        return Messages.failed()
            .append(Messages.red("Use a-z, 0-9, _ or -").hoverEvent(HoverEvent.showText(
                Messages.name(name)
                    .append(Component.newline())
                    .append(Messages.gray("1 to 32 characters, starting"))
                    .append(Component.newline())
                    .append(Messages.gray("with a letter or digit"))
            )));
    }

    /** {@code [Buildex] ✖ Only players can put regions} */
    public static Component playersOnly() {
        return Messages.failed().append(Messages.red("Only players can put regions"));
    }

    /** {@code [Buildex] ✖ Page N does not exist} */
    public static Component noPage(int page, int pages) {
        return Messages.failed()
            .append(Messages.red("Page "))
            .append(Messages.number(page))
            .append(Messages.red(" does not exist").hoverEvent(HoverEvent.showText(
                Messages.gray("Pages 1 to ").append(Messages.number(pages))
            )));
    }

    /** {@code [Buildex] ✖ Regions need permission} */
    public static Component noPermission() {
        return Messages.failed().append(
            Messages.red("Regions need permission")
                .hoverEvent(HoverEvent.showText(Messages.gray("buildex.region, given to ops")))
        );
    }

    /** {@code [Buildex] ✖ Could not save regions}: the file could not be written; the server log says why. */
    public static Component saveFailed() {
        return Messages.failed().append(
            Messages.red("Could not save regions")
                .hoverEvent(HoverEvent.showText(Messages.gray("See the server log")))
        );
    }

    /** {@code [Buildex] ✖ Selection is outside the world}: it reaches past the world height. */
    public static Component outsideWorld() {
        return Messages.failed().append(Messages.red("Selection is outside the world"));
    }
}
