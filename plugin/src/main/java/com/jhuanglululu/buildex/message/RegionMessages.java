package com.jhuanglululu.buildex.message;

import com.jhuanglululu.buildex.comm.Region;
import com.jhuanglululu.buildex.comm.RegionTarget;
import com.mojang.brigadier.arguments.StringArgumentType;
import java.time.temporal.ChronoUnit;
import java.util.List;
import java.util.Locale;
import net.kyori.adventure.audience.Audience;
import net.kyori.adventure.text.Component;
import net.kyori.adventure.text.event.ClickCallback;
import net.kyori.adventure.text.event.ClickEvent;
import net.kyori.adventure.text.event.HoverEvent;
import net.kyori.adventure.text.format.NamedTextColor;
import net.kyori.adventure.text.format.TextColor;
import org.bukkit.DyeColor;

/** Replies to {@code /region}. Buttons run the namespaced {@code /buildex:region}, which works also when another plugin owns {@code /region}. */
public final class RegionMessages {
    /** Regions on one page of {@code /region list}. */
    public static final int PAGE_SIZE = 8;
    private static final String COMMAND = "/buildex:region";

    private RegionMessages() {}

    /** Characters of a name or tag in a chat line; a longer one is cut, and whole in the hover. */
    private static final int NAME_SHOWN = 23, TAG_SHOWN = 20;

    /** What a list line offers a player: whether they see the region now, and the teleport into it; null for the console. */
    public record Buttons(boolean visible, ClickCallback<Audience> teleport) {}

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

    private static TextColor dye(Region region) {
        return TextColor.color(
            DyeColor.valueOf(region.drawnColor().toUpperCase(Locale.ROOT)).getColor().asRGB()
        );
    }

    /** The corners and size, then the tags, the description and the expiry when there are any. */
    private static Component details(Region region) {
        List<Integer> box = region.box();
        Component hover = Messages.gray("Region ")
            .append(Messages.name(region.name()))
            .append(Component.newline())
            .append(Messages.gray("min "))
            .append(corner(box.get(0), box.get(1), box.get(2)))
            .append(Component.newline())
            .append(Messages.gray("max "))
            .append(corner(box.get(3), box.get(4), box.get(5)))
            .append(Component.newline())
            .append(Messages.gray("size "))
            .append(Component.text(size(box), NamedTextColor.WHITE));
        if (!region.allTags().isEmpty())
            hover = hover.append(Component.newline()).append(tags(region.allTags()));
        if (!region.description().isEmpty())
            hover = hover.append(Component.newline()).append(Messages.gray(region.description()));
        if (region.expires() != null) {
            hover = hover
                .append(Component.newline())
                .append(Messages.gray("until "))
                .append(Component.text(
                    region.expires().truncatedTo(ChronoUnit.SECONDS).toString(),
                    NamedTextColor.WHITE
                ));
        }
        return hover;
    }

    private static Component tags(List<String> tags) {
        return Messages.name("#" + String.join(" #", tags));
    }

    private static Component named(Region region) {
        return Messages.name(shortened(region.name()))
            .hoverEvent(HoverEvent.showText(details(region)));
    }

    private static String shortened(String name) {
        return cut(name, NAME_SHOWN);
    }

    private static String cut(String text, int most) {
        return text.length() <= most ? text : text.substring(0, most - 1) + "…";
    }

    /** {@code #TAG}, whole in the hover. */
    private static Component hashed(String tag) {
        return Messages.name("#" + cut(tag, TAG_SHOWN))
            .hoverEvent(HoverEvent.showText(Messages.name("#" + tag)));
    }

    /** {@code [Buildex] ✔ Saved NAME}, or {@code Replaced NAME}; the hover holds the box and tags. */
    public static Component saved(Region region, boolean replaced) {
        return Messages.done()
            .append(Messages.gray(replaced ? "Replaced " : "Saved "))
            .append(named(region));
    }

    /** {@code [Buildex] NAME has N tags}, or {@code NAME has no tags}; the hover holds the tags. */
    public static Component tagsOf(Region region) {
        List<String> tags = region.allTags();
        Component line = Messages.prefix().append(named(region));
        if (tags.isEmpty())
            return line.append(Messages.gray(" has no tags"));
        return line.append(
            Messages.gray(tags.size() == 1 ? " has 1 tag" : " has " + tags.size() + " tags")
                .hoverEvent(HoverEvent.showText(tags(tags)))
        );
    }

    /** {@code [Buildex] ✔ Tagged NAME}; the hover holds the tags it has now. */
    public static Component tagged(Region region) {
        return Messages.done().append(Messages.gray("Tagged ")).append(named(region));
    }

    /**
     * {@code [Buildex] ✔ Showing TARGET}, or {@code Hiding TARGET}, {@code TARGET} being
     * {@code NAME}, {@code #TAG} or {@code all regions}; the hover counts the regions it matches now.
     */
    public static Component ruled(boolean show, RegionTarget target, int matches) {
        Component named = switch (target.kind()) {
            case NAME -> Messages.name(shortened(target.value()));
            case TAG -> hashed(target.value());
            case ALL -> Messages.gray("all regions");
        };
        String whole =
            target.kind() == RegionTarget.Kind.TAG ? "#" + target.value() : target.value();
        Component hover = (whole.isEmpty()
            ? Component.empty()
            : Messages.name(whole).append(Component.newline()))
            .append(Messages.number(matches))
            .append(Messages.gray(matches == 1 ? " region now," : " regions now,"))
            .append(Component.newline())
            .append(Messages.gray("for you only"));
        return Messages.done()
            .append(Messages.gray(show ? "Showing " : "Hiding "))
            .append(named.hoverEvent(HoverEvent.showText(hover)));
    }

    /** {@code [Buildex] ✔ Removed NAME} */
    public static Component removed(String name) {
        return Messages.done().append(Messages.gray("Removed ")).append(
            Messages.name(shortened(name)).hoverEvent(HoverEvent.showText(Messages.name(name)))
        );
    }

    /** {@code [Buildex] ✖ No region NAME} */
    public static Component notFound(String name, String world) {
        return Messages.failed()
            .append(Messages.red("No region "))
            .append(Messages.name(shortened(name)).hoverEvent(HoverEvent.showText(
                Messages.name(name)
                    .append(Component.newline())
                    .append(Messages.gray("Not in world "))
                    .append(Messages.name(world))
            )));
    }

    /** {@code [Buildex] ! No regions in WORLD} */
    public static Component none(String world) {
        return Messages.notice()
            .append(Messages.gray("No regions in "))
            .append(Messages.name(world));
    }

    /** {@code [Buildex] ! Nothing has #TAG} */
    public static Component noneTagged(String tag) {
        return Messages.notice().append(Messages.gray("Nothing has ")).append(hashed(tag));
    }

    /** {@code [Buildex] ! You are in no region} */
    public static Component noneHere() {
        return Messages.notice().append(Messages.gray("You are in no region"));
    }

    /** {@code Regions in WORLD}, the head of {@code /region list}. */
    public static Component listHead(String world) {
        return Messages.gray("Regions in ").append(Messages.name(world));
    }

    /** {@code Tagged #TAG}, the head of {@code /region list #TAG}. */
    public static Component tagHead(String tag) {
        return Messages.gray("Tagged ").append(hashed(tag));
    }

    /** {@code Regions here}, the head of {@code /region here}. */
    public static Component hereHead() {
        return Messages.gray("Regions here");
    }

    /**
     * {@code [Buildex] HEAD (TOTAL)}, up to {@link #PAGE_SIZE} lines {@code ■ NAME [hide] [tp]} with
     * the square in the region's color, then the page buttons, which run {@code list} with a page
     * number after it, such as {@code list #tower}. Hovering a name shows the region; clicking it
     * suggests {@code /buildex:region tag NAME}. {@code buttons} follows {@code regions}; a null
     * one leaves its line without buttons.
     */
    public static Component page(
        Component head,
        String list,
        List<Region> regions,
        List<Buttons> buttons,
        int page,
        int pages,
        int total
    ) {
        Component lines = Messages.prefix()
            .append(head)
            .append(Messages.gray(" ("))
            .append(Messages.number(total))
            .append(Messages.gray(")"));
        for (int i = 0; i < regions.size(); i++) {
            Region region = regions.get(i);
            Component name = named(region);
            if (!region.isLastChange())
                name = name.clickEvent(ClickEvent.suggestCommand(
                    COMMAND + " tag " + StringArgumentType.escapeIfRequired(region.name()) + " "
                ));
            lines = lines
                .append(Component.newline())
                .append(Component.text("  "))
                .append(Component.text("■ ", dye(region)))
                .append(name);
            Buttons offered = buttons.get(i);
            if (offered == null)
                continue;
            String rule = offered.visible() ? "hide" : "show";
            lines = lines
                .append(
                    Component.text(" [" + rule + "]", NamedTextColor.GOLD)
                        .hoverEvent(HoverEvent.showText(Messages.gray(
                            offered.visible() ? "Hide it for you" : "Show it to you"
                        )))
                        .clickEvent(ClickEvent.runCommand(
                            COMMAND + " " + rule + " " + region.name()
                        ))
                )
                .append(
                    Component.text(" [tp]", NamedTextColor.GOLD)
                        .hoverEvent(HoverEvent.showText(Messages.gray(
                            "Go to its center, or above"
                        )))
                        .clickEvent(ClickEvent.callback(
                            offered.teleport(),
                            options -> options
                                .uses(ClickCallback.UNLIMITED_USES)
                                .lifetime(TellMessages.BUTTON_LIFE)
                        ))
                );
        }
        return lines.append(Component.newline()).append(pageButtons(list, page, pages));
    }

    /** {@code [<<] [<] (n/N) [>] [>>]}, always in the same place; a button that would not move is dark gray. */
    private static Component pageButtons(String list, int page, int pages) {
        return button(list, "[<<]", page > 1, 1)
            .append(Component.text(" "))
            .append(button(list, "[<]", page > 1, page - 1))
            .append(Component.text(" "))
            .append(Component.text("(", NamedTextColor.GRAY))
            .append(Messages.number(page))
            .append(Component.text("/", NamedTextColor.GRAY))
            .append(Messages.number(pages))
            .append(Component.text(")", NamedTextColor.GRAY))
            .append(Component.text(" "))
            .append(button(list, "[>]", page < pages, page + 1))
            .append(Component.text(" "))
            .append(button(list, "[>>]", page < pages, pages));
    }

    private static Component button(String list, String label, boolean active, int target) {
        if (!active)
            return Component.text(label, NamedTextColor.DARK_GRAY);
        return Component.text(label, NamedTextColor.GOLD)
            .hoverEvent(HoverEvent.showText(Messages.gray("Page ").append(Messages.number(target))))
            .clickEvent(ClickEvent.runCommand(COMMAND + " " + list + " " + target));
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

    /** {@code [Buildex] ✖ Use a-z, 0-9, _, -, . or :}; the hover shows the rule and the rejected name. */
    public static Component invalidName(String name) {
        return Messages.failed()
            .append(Messages.red("Use a-z, 0-9, _, -, . or :").hoverEvent(HoverEvent.showText(
                Messages.name(name)
                    .append(Component.newline())
                    .append(Messages.gray("1 to 64 characters, starting"))
                    .append(Component.newline())
                    .append(Messages.gray("with a letter or digit"))
            )));
    }

    /** {@code [Buildex] ✖ That name is for last changes} */
    public static Component reservedName(String name) {
        return Messages.failed()
            .append(Messages.red("That name is for last changes").hoverEvent(HoverEvent.showText(
                Messages.name(name)
                    .append(Component.newline())
                    .append(Messages.gray("Buildex sets last_change itself"))
            )));
    }

    /** {@code [Buildex] ✖ Last changes can only be hidden}: they follow the history. */
    public static Component lastChange(String name) {
        return Messages.failed().append(Messages.red("Last changes can only be hidden").hoverEvent(
            HoverEvent.showText(Messages.gray("/region hide ").append(Messages.name(name)))
        ));
    }

    /** {@code [Buildex] ✖ Tags use a-z, 0-9, _, - or :}; the hover shows the rule and the rejected tag. */
    public static Component invalidTag(String tag) {
        return Messages.failed()
            .append(Messages.red("Tags use a-z, 0-9, _, - or :").hoverEvent(HoverEvent.showText(
                Messages.name(tag)
                    .append(Component.newline())
                    .append(Messages.gray("1 to 32 characters, starting"))
                    .append(Component.newline())
                    .append(Messages.gray("with a letter or digit"))
            )));
    }

    /** {@code [Buildex] ✖ Buildex sets that tag itself}: it starts with {@code from_} or {@code script_}. */
    public static Component automaticTag(String tag) {
        return Messages.failed().append(
            Messages.red("Buildex sets that tag itself")
                .hoverEvent(HoverEvent.showText(Messages.name("#" + tag)))
        );
    }

    /** {@code [Buildex] ✖ At most 16 tags per region} */
    public static Component tooManyTags(int most) {
        return Messages.failed()
            .append(Messages.red("At most "))
            .append(Messages.number(most))
            .append(Messages.red(" tags per region"));
    }

    /** {@code [Buildex] ✖ At most 1024 regions per branch} */
    public static Component tooManyRegions(int most) {
        return Messages.failed()
            .append(Messages.red("At most "))
            .append(Messages.number(most))
            .append(Messages.red(" regions per branch"));
    }

    /** {@code [Buildex] ✖ Give #tags and one color}: a word after {@code /region put NAME} is neither. */
    public static Component invalidOption(String word) {
        return Messages.failed().append(Messages.red("Give #tags and one color").hoverEvent(
            HoverEvent.showText(Messages.name(word).append(Messages.gray(" is not a dye color")))
        ));
    }

    /** {@code [Buildex] ✖ Give +tag or -tag}: a word after {@code /region tag NAME} has no sign. */
    public static Component unsignedTag(String word) {
        return Messages.failed().append(
            Messages.red("Give +tag or -tag").hoverEvent(HoverEvent.showText(Messages.name(word)))
        );
    }

    /** {@code [Buildex] ✖ Give one #tag and a page}: what follows {@code /region list} is not that. */
    public static Component invalidFilter(String text) {
        return Messages.failed().append(
            Messages.red("Give one #tag and a page")
                .hoverEvent(HoverEvent.showText(Messages.name(text)))
        );
    }

    /** {@code [Buildex] ✖ Only players can do that} */
    public static Component playersOnly() {
        return Messages.failed().append(Messages.red("Only players can do that"));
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
