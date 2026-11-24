package com.jhuanglululu.buildex.message;

import java.util.List;
import net.kyori.adventure.text.Component;
import net.kyori.adventure.text.event.ClickEvent;
import net.kyori.adventure.text.event.HoverEvent;
import net.kyori.adventure.text.format.NamedTextColor;

/** Chat lines of {@code /worktree view} and {@code /worktree leave}. */
public final class ViewMessages {
    /** Worktree names listed in a hover before the rest are counted. */
    private static final int NAMES_SHOWN = 8;

    private ViewMessages() {}

    private static Component newline() { return Component.newline(); }

    /** {@code [leave]}, which runs {@code /worktree leave}. */
    private static Component leaveButton() {
        return Component.text(" [leave]", NamedTextColor.GOLD)
                .hoverEvent(HoverEvent.showText(Messages.gray("Back to main")))
                .clickEvent(ClickEvent.runCommand("/worktree leave"));
    }

    private static Component worktree(String name, int cells) {
        return Messages.name(name).hoverEvent(HoverEvent.showText(Messages.gray("Worktree ").append(Messages.name(name))
                .append(newline()).append(Messages.number(cells)).append(Messages.gray(cells == 1 ? " changed cell" : " changed cells"))
                .append(newline()).append(Messages.gray("Read-only while viewing"))));
    }

    /** {@code [Buildex] ✔ Viewing NAME [leave]} */
    public static Component viewing(String name, int cells) {
        return Messages.done().append(Messages.gray("Viewing ")).append(worktree(name, cells)).append(leaveButton());
    }

    /** {@code [Buildex] ! Already viewing NAME [leave]} */
    public static Component alreadyViewing(String name, int cells) {
        return Messages.notice().append(Messages.gray("Already viewing ")).append(worktree(name, cells)).append(leaveButton());
    }

    /** {@code [Buildex] ✔ Back on main} */
    public static Component left(String name) {
        return Messages.done().append(Messages.gray("Back on main").hoverEvent(HoverEvent.showText(Messages.gray("Stopped viewing ")
                .append(Messages.name(name)).append(newline()).append(Messages.gray("Back where the view started")))));
    }

    /** {@code [Buildex] ! Not viewing a worktree} */
    public static Component notViewing() {
        return Messages.notice().append(Messages.gray("Not viewing a worktree"));
    }

    /** {@code [Buildex] ✖ No worktree NAME}; the hover lists the world's worktrees. */
    public static Component notFound(String name, String world, List<String> names) {
        Component hover;
        if (names.isEmpty()) {
            hover = Messages.gray("World ").append(Messages.name(world)).append(Messages.gray(" has no worktrees"));
        } else {
            hover = Messages.gray("Worktrees in ").append(Messages.name(world)).append(Messages.gray(":"));
            for (String each : names.subList(0, Math.min(NAMES_SHOWN, names.size()))) {
                hover = hover.append(newline()).append(Messages.name(each));
            }
            if (names.size() > NAMES_SHOWN) {
                hover = hover.append(newline()).append(Messages.gray("and ")).append(Messages.number(names.size() - NAMES_SHOWN))
                        .append(Messages.gray(" more"));
            }
        }
        return Messages.failed().append(Messages.red("No worktree ").hoverEvent(HoverEvent.showText(hover)))
                .append(Messages.name(name).hoverEvent(HoverEvent.showText(hover)));
    }

    /** {@code [Buildex] ✖ Viewing needs PacketEvents} */
    public static Component needsPacketEvents() {
        return Messages.failed().append(Messages.red("Viewing needs PacketEvents")
                .hoverEvent(HoverEvent.showText(Messages.gray("Install the PacketEvents plugin, 2.14.0 or later"))));
    }

    /** {@code [Buildex] ✖ Viewing is unavailable}: this Paper build lacks what viewing sends. */
    public static Component unavailable() {
        return Messages.failed().append(Messages.red("Viewing is unavailable")
                .hoverEvent(HoverEvent.showText(Messages.gray("See the server log"))));
    }

    /** {@code [Buildex] ✖ Only players can view} */
    public static Component playersOnly() {
        return Messages.failed().append(Messages.red("Only players can view"));
    }

    /** {@code [Buildex] ! Worktree removed; back on main} */
    public static Component removed(String name) {
        return Messages.notice().append(Messages.gray("Worktree removed; back on main")
                .hoverEvent(HoverEvent.showText(Messages.name(name).append(Messages.gray(" was removed")))));
    }

    /** {@code [Buildex] ! View ended on world change} */
    public static Component worldChanged(String name) {
        return Messages.notice().append(Messages.gray("View ended on world change").hoverEvent(HoverEvent.showText(
                Messages.gray("Stopped viewing ").append(Messages.name(name)).append(newline())
                        .append(Messages.gray("Back where the view started")))));
    }

    /** {@code [Buildex] ! Read-only while viewing [leave]} */
    public static Component readOnly() {
        return Messages.notice().append(Messages.gray("Read-only while viewing")).append(leaveButton());
    }

    /** {@code [Buildex] ! Your worktree view ended}: a view cut short by a quit, crash or stop was put back at join. */
    public static Component endedBeforeJoin() {
        return Messages.notice().append(Messages.gray("Your worktree view ended").hoverEvent(HoverEvent.showText(
                Messages.gray("Back where the view started, with").append(newline()).append(Messages.gray("flight as it was then")))));
    }

    /** {@code [Buildex] ✖ Viewing needs permission} */
    public static Component noPermission() {
        return Messages.failed().append(Messages.red("Viewing needs permission")
                .hoverEvent(HoverEvent.showText(Messages.gray("buildex.worktree.view, given to ops"))));
    }

    /** {@code [Buildex] ! Buildex stopped; back on main} */
    public static Component stopped(String name) {
        return Messages.notice().append(Messages.gray("Buildex stopped; back on main")
                .hoverEvent(HoverEvent.showText(Messages.gray("Stopped viewing ").append(Messages.name(name)))));
    }
}
