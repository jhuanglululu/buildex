package com.jhuanglululu.buildex.comm;

import com.jhuanglululu.buildex.message.RegionMessages;
import com.jhuanglululu.buildex.protocol.ProtocolError;
import com.mojang.brigadier.Command;
import com.mojang.brigadier.arguments.IntegerArgumentType;
import com.mojang.brigadier.arguments.StringArgumentType;
import com.mojang.brigadier.builder.LiteralArgumentBuilder;
import com.mojang.brigadier.context.CommandContext;
import com.mojang.brigadier.suggestion.Suggestions;
import com.mojang.brigadier.suggestion.SuggestionsBuilder;
import com.mojang.brigadier.tree.LiteralCommandNode;
import io.papermc.paper.command.brigadier.CommandSourceStack;
import io.papermc.paper.command.brigadier.Commands;
import io.papermc.paper.plugin.lifecycle.event.types.LifecycleEvents;
import java.util.ArrayList;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Set;
import java.util.concurrent.CompletableFuture;
import java.util.function.BiConsumer;
import java.util.function.Function;
import java.util.function.Predicate;
import java.util.stream.Stream;
import net.kyori.adventure.text.Component;
import org.bukkit.Location;
import org.bukkit.World;
import org.bukkit.command.CommandSender;
import org.bukkit.entity.Player;
import org.bukkit.plugin.java.JavaPlugin;

/**
 * {@code /region}, on the regions of the sender's world: {@code put NAME [#tag ...] [color]},
 * {@code list [#tag] [page]}, {@code show} and {@code hide} with a name, {@code #tag} or
 * {@code all}, {@code tag NAME [+tag ...] [-tag ...]}, {@code here [page]} and {@code remove NAME}.
 * After {@code put}, {@code tag} and {@code remove} a name with a colon goes in double quotes.
 * Paper also registers it as {@code /buildex:region}, which stays reachable when another plugin
 * owns {@code /region}. Regions are read and saved off the server thread, since that may read or
 * write files; the player's own rules are read and set on it.
 */
public final class RegionCommand {
    public static final String PERMISSION = "buildex.region";

    /** Moves a player into the box of a region of the world named, on the server thread. */
    public interface Teleporter {
        void teleportInto(Player player, String world, List<Integer> box);
    }

    private final JavaPlugin plugin;
    private final Regions regions;
    private final PlayerRules rules;
    private final Teleporter teleporter;
    private final boolean fawe;
    private final BiConsumer<String, Throwable> unexpected;

    RegionCommand(
        JavaPlugin plugin,
        Regions regions,
        PlayerRules rules,
        Teleporter teleporter,
        boolean fawe,
        BiConsumer<String, Throwable> unexpected
    ) {
        this.plugin = plugin;
        this.regions = regions;
        this.rules = rules;
        this.teleporter = teleporter;
        this.fawe = fawe;
        this.unexpected = unexpected;
    }

    /** Registers the command; {@code fawe} is whether FastAsyncWorldEdit is enabled, which {@code put} needs. */
    public static void register(
        JavaPlugin plugin,
        Regions regions,
        PlayerRules rules,
        Teleporter teleporter,
        boolean fawe,
        BiConsumer<String, Throwable> unexpected
    ) {
        RegionCommand command =
            new RegionCommand(plugin, regions, rules, teleporter, fawe, unexpected);
        plugin.getLifecycleManager().registerEventHandler(
            LifecycleEvents.COMMANDS,
            event -> event
                .registrar()
                .register(command.build(), "Name, tag, show and hide boxes of this world")
        );
    }

    // Everything after a name is one greedy text, since an unquoted Brigadier word cannot hold a #.
    // It cannot hold a colon either, so a name with one is quoted unless it is the last argument.
    LiteralCommandNode<CommandSourceStack> build() {
        return Commands.literal("region")
            .requires(source -> source.getSender().hasPermission(PERMISSION))
            .then(Commands.literal("put").then(
                Commands.argument("name", StringArgumentType.string())
                    .executes(context -> run(context, () -> put(context, "")))
                    .then(
                        Commands.argument("options", StringArgumentType.greedyString())
                            .suggests((context, builder) -> lastWord(
                                context,
                                builder,
                                all -> Stream.concat(
                                    manualTags(all).map(tag -> "#" + tag),
                                    Annotation.COLORS.stream()
                                )
                            ))
                            .executes(context -> run(context, () -> put(
                                context,
                                text(context, "options")
                            )))
                    )
            ))
            .then(
                Commands.literal("list")
                    .executes(context -> run(context, () -> list(context, "")))
                    .then(
                        Commands.argument("filter", StringArgumentType.greedyString())
                            .suggests((context, builder) -> lastWord(
                                context,
                                builder,
                                RegionCommand::hashedTags
                            ))
                            .executes(context -> run(context, () -> list(
                                context,
                                text(context, "filter")
                            )))
                    )
            )
            .then(rule("show", true))
            .then(rule("hide", false))
            .then(Commands.literal("tag").then(
                Commands.argument("name", StringArgumentType.string())
                    .suggests((context, builder) -> lastWord(
                        context,
                        builder,
                        RegionCommand::storedNames
                    ))
                    .executes(context -> run(context, () -> tag(context, "")))
                    .then(
                        Commands.argument("tags", StringArgumentType.greedyString())
                            .suggests((context, builder) -> {
                                String name = text(context, "name");
                                return lastWord(context, builder, all -> Stream.concat(
                                    manualTags(all).map(tag -> "+" + tag),
                                    all.stream()
                                        .filter(region -> region.name().equals(name))
                                        .flatMap(region -> region.tags().stream())
                                        .map(tag -> "-" + tag)
                                ));
                            })
                            .executes(context -> run(context, () -> tag(
                                context,
                                text(context, "tags")
                            )))
                    )
            ))
            .then(
                Commands.literal("here")
                    .executes(context -> run(context, () -> here(context, 1)))
                    .then(
                        Commands.argument("page", IntegerArgumentType.integer(1))
                            .executes(context -> run(context, () -> here(
                                context,
                                IntegerArgumentType.getInteger(context, "page")
                            )))
                    )
            )
            .then(Commands.literal("remove").then(
                Commands.argument("name", StringArgumentType.string())
                    .suggests((context, builder) -> lastWord(
                        context,
                        builder,
                        RegionCommand::storedNames
                    ))
                    .executes(context -> run(context, () -> remove(context, text(context, "name"))))
            ))
            .build();
    }

    private LiteralArgumentBuilder<CommandSourceStack> rule(String literal, boolean show) {
        return Commands.literal(literal).then(
            Commands.argument("target", StringArgumentType.greedyString())
                .suggests((context, builder) -> lastWord(context, builder, all -> Stream.concat(
                    Stream.of("all"),
                    Stream.concat(all.stream().map(Region::name), hashedTags(all))
                )))
                .executes(context -> run(context, () -> rule(
                    context,
                    show,
                    text(context, "target").strip()
                )))
        );
    }

    private static String text(CommandContext<CommandSourceStack> context, String argument) {
        return StringArgumentType.getString(context, argument);
    }

    /** Checks the permission again, in case the command was reached without the tree's check. */
    private static int run(CommandContext<CommandSourceStack> context, Runnable work) {
        if (!context.getSource().getSender().hasPermission(PERMISSION)) {
            context.getSource().getSender().sendMessage(RegionMessages.noPermission());
        } else {
            work.run();
        }
        return Command.SINGLE_SUCCESS;
    }

    /** The sender's world: the executor's, or the console's default world. */
    private World world(CommandContext<CommandSourceStack> context) {
        World world = context.getSource().getLocation().getWorld();
        return world != null ? world : plugin.getServer().getWorlds().getFirst();
    }

    /** The player who runs the command, or null after telling the sender that only players can. */
    private static Player player(CommandContext<CommandSourceStack> context) {
        if (context.getSource().getExecutor() instanceof Player player)
            return player;
        context.getSource().getSender().sendMessage(RegionMessages.playersOnly());
        return null;
    }

    private static List<String> words(String text) {
        return Stream.of(text.split("\\s+", -1)).filter(word -> !word.isEmpty()).toList();
    }

    /** Whether {@code tag} can be a manual tag; tells the sender when not. */
    private static boolean manual(CommandSender sender, String tag) {
        if (!Regions.validTag(tag))
            sender.sendMessage(RegionMessages.invalidTag(tag));
        else if (Regions.automaticTag(tag))
            sender.sendMessage(RegionMessages.automaticTag(tag));
        else
            return true;
        return false;
    }

    private void put(CommandContext<CommandSourceStack> context, String options) {
        CommandSender sender = context.getSource().getSender();
        String name = text(context, "name");
        Player player = player(context);
        if (player == null)
            return;
        if (!Regions.validName(name)) {
            sender.sendMessage(
                Regions.reservedName(name)
                    ? RegionMessages.reservedName(name)
                    : RegionMessages.invalidName(name)
            );
            return;
        }
        Set<String> tags = new LinkedHashSet<>();
        String color = null;
        for (String word : words(options)) {
            if (word.startsWith("#")) {
                if (!manual(sender, word.substring(1)))
                    return;
                tags.add(word.substring(1));
            } else if (color == null && Annotation.COLORS.contains(word)) {
                color = word;
            } else {
                sender.sendMessage(RegionMessages.invalidOption(word));
                return;
            }
        }
        // WorldEdit classes are loaded only once FastAsyncWorldEdit is known to be enabled.
        if (!fawe) {
            sender.sendMessage(RegionMessages.needsFawe());
            return;
        }
        FaweSelection.Cuboid selection = FaweSelection.of(player);
        World world = selection == null ? null : plugin.getServer().getWorld(selection.world());
        if (world == null) {
            sender.sendMessage(RegionMessages.selectCuboid());
            return;
        }
        List<Integer> box = selection.box();
        if (box.get(1) < world.getMinHeight() || box.get(4) >= world.getMaxHeight()) {
            sender.sendMessage(RegionMessages.outsideWorld());
            return;
        }
        String worldName = world.getName();
        Regions.Draft draft =
            new Regions.Draft(name, box, tags.isEmpty() ? null : List.copyOf(tags), color, null);
        async(sender, () -> {
            boolean replaced = regions.get(worldName, name) != null;
            sender.sendMessage(RegionMessages.saved(
                regions.put(worldName, draft, null, Region.Source.PLAYER),
                replaced
            ));
        });
    }

    /** {@code filter} is {@code [#tag] [page]}. */
    private void list(CommandContext<CommandSourceStack> context, String filter) {
        CommandSender sender = context.getSource().getSender();
        List<String> words = new ArrayList<>(words(filter));
        String tag = !words.isEmpty() && words.getFirst().startsWith("#")
            ? words.removeFirst().substring(1)
            : null;
        int page = 1;
        if (!words.isEmpty() && words.getFirst().matches("[1-9][0-9]{0,5}"))
            page = Integer.parseInt(words.removeFirst());
        if (!words.isEmpty() || (tag != null && !Regions.validTag(tag))) {
            sender.sendMessage(RegionMessages.invalidFilter(filter));
            return;
        }
        String worldName = world(context).getName();
        if (tag == null) {
            page(
                context,
                RegionMessages.listHead(worldName),
                "list",
                worldName,
                region -> true,
                page,
                RegionMessages.none(worldName)
            );
        } else {
            page(
                context,
                RegionMessages.tagHead(tag),
                "list #" + tag,
                worldName,
                RegionTarget.tag(tag)::matches,
                page,
                RegionMessages.noneTagged(tag)
            );
        }
    }

    private void here(CommandContext<CommandSourceStack> context, int page) {
        Player player = player(context);
        if (player == null)
            return;
        Location at = player.getLocation();
        int x = at.getBlockX(), y = at.getBlockY(), z = at.getBlockZ();
        page(
            context,
            RegionMessages.hereHead(),
            "here",
            player.getWorld().getName(),
            region -> region.contains(x, y, z),
            page,
            RegionMessages.noneHere()
        );
    }

    /** Sends one page of the world's regions that {@code wanted} keeps, or {@code none} when it keeps none. */
    private void page(
        CommandContext<CommandSourceStack> context,
        Component head,
        String list,
        String worldName,
        Predicate<Region> wanted,
        int page,
        Component none
    ) {
        CommandSender sender = context.getSource().getSender();
        // The console has no rules and nowhere to teleport from.
        RegionRules own =
            context.getSource().getExecutor() instanceof Player player ? rules.of(player) : null;
        async(sender, () -> {
            List<Region> all = regions.list(worldName).stream().filter(wanted).toList();
            if (all.isEmpty()) {
                sender.sendMessage(none);
                return;
            }
            int pages = (all.size() + RegionMessages.PAGE_SIZE - 1) / RegionMessages.PAGE_SIZE;
            if (page > pages) {
                sender.sendMessage(RegionMessages.noPage(page, pages));
                return;
            }
            List<Region> shown = all.subList(
                (page - 1) * RegionMessages.PAGE_SIZE,
                Math.min(all.size(), page * RegionMessages.PAGE_SIZE)
            );
            List<RegionMessages.Buttons> buttons = new ArrayList<>();
            for (Region region : shown) {
                buttons.add(
                    own == null
                        ? null
                        : new RegionMessages.Buttons(own.shows(region), audience -> {
                            // The line outlives the permission it was sent with.
                            if (
                                audience instanceof Player clicker
                                && clicker.hasPermission(PERMISSION)
                            )
                                teleporter.teleportInto(clicker, worldName, region.box());
                        })
                );
            }
            sender.sendMessage(RegionMessages.page(
                head,
                list,
                shown,
                buttons,
                page,
                pages,
                all.size()
            ));
        });
    }

    /** {@code text} is a region name, {@code #tag} or {@code all}. */
    private void rule(CommandContext<CommandSourceStack> context, boolean show, String text) {
        Player player = player(context);
        if (player == null)
            return;
        if (text.startsWith("#") && !Regions.validTag(text.substring(1))) {
            player.sendMessage(RegionMessages.invalidTag(text.substring(1)));
            return;
        }
        RegionTarget target = text.equals("all")
            ? RegionTarget.ALL
            : text.startsWith("#") ? RegionTarget.tag(text.substring(1)) : RegionTarget.name(text);
        String worldName = player.getWorld().getName();
        async(
            player,
            () -> {
                int matches = regions.find(worldName, List.of(target)).size();
                plugin.getServer().getScheduler().runTask(plugin, () -> {
                    rules.set(player, rules.of(player).with(show, target));
                    player.sendMessage(RegionMessages.ruled(show, target, matches));
                });
            },
            text,
            worldName
        );
    }

    /** {@code changes} is {@code [+tag ...] [-tag ...]}; without any, the region's tags are told. */
    private void tag(CommandContext<CommandSourceStack> context, String changes) {
        CommandSender sender = context.getSource().getSender();
        String worldName = world(context).getName(), name = text(context, "name");
        List<String> add = new ArrayList<>(), remove = new ArrayList<>();
        for (String word : words(changes)) {
            if (!word.startsWith("+") && !word.startsWith("-")) {
                sender.sendMessage(RegionMessages.unsignedTag(word));
                return;
            }
            if (!manual(sender, word.substring(1)))
                return;
            (word.startsWith("+") ? add : remove).add(word.substring(1));
        }
        async(
            sender,
            () -> {
                if (add.isEmpty() && remove.isEmpty()) {
                    sender.sendMessage(RegionMessages.tagsOf(
                        regions.find(worldName, List.of(RegionTarget.name(name))).getFirst()
                    ));
                } else {
                    sender.sendMessage(RegionMessages.tagged(regions.tag(
                        worldName,
                        name,
                        add,
                        remove
                    )));
                }
            },
            name,
            worldName
        );
    }

    private void remove(CommandContext<CommandSourceStack> context, String name) {
        CommandSender sender = context.getSource().getSender();
        String worldName = world(context).getName();
        async(
            sender,
            () -> {
                regions.remove(worldName, List.of(RegionTarget.name(name)));
                sender.sendMessage(RegionMessages.removed(name));
            },
            name,
            worldName
        );
    }

    private void async(CommandSender sender, Runnable work) {
        async(sender, work, "", "");
    }

    /** Runs {@code work}, on region {@code name} of {@code world}, off the server thread; what it refuses is told to the sender. */
    private void async(CommandSender sender, Runnable work, String name, String world) {
        plugin.getServer().getScheduler().runTaskAsynchronously(plugin, () -> {
            try {
                work.run();
            } catch (ProtocolError failure) {
                sender.sendMessage(
                    switch (failure.code()) {
                        case "region_not_found" -> RegionMessages.notFound(name, world);
                        case "region_reserved" -> RegionMessages.lastChange(name);
                        case "region_limit" -> RegionMessages.tooManyRegions(
                            Regions.MAX_PER_BRANCH
                        );
                        // Everything else a region can have wrong was checked before.
                        case "invalid_region" -> RegionMessages.tooManyTags(Regions.MAX_TAGS);
                        default -> RegionMessages.saveFailed();
                    }
                );
            } catch (RuntimeException failure) {
                unexpected.accept("/region", failure);
                sender.sendMessage(RegionMessages.saveFailed());
            }
        });
    }

    private static Stream<String> manualTags(List<Region> all) {
        return all.stream().flatMap(region -> region.tags().stream()).distinct();
    }

    private static Stream<String> hashedTags(List<Region> all) {
        return all.stream()
            .flatMap(region -> region.allTags().stream())
            .distinct()
            .map(tag -> "#" + tag);
    }

    /** The names of the stored regions, quoted where the argument needs it. */
    private static Stream<String> storedNames(List<Region> all) {
        return all.stream()
            .filter(region -> !region.isLastChange())
            .map(region -> StringArgumentType.escapeIfRequired(region.name()));
    }

    /** {@code word} without the quote it may start with. */
    private static String unquoted(String word) {
        return word.startsWith("\"") ? word.substring(1) : word;
    }

    /** Suggests for the word being typed, from the regions of the sender's world, read off the server thread. */
    private CompletableFuture<Suggestions> lastWord(
        CommandContext<CommandSourceStack> context,
        SuggestionsBuilder builder,
        Function<List<Region>, Stream<String>> suggested
    ) {
        String world = world(context).getName();
        int start = builder.getRemaining().lastIndexOf(' ') + 1;
        String typed = unquoted(builder.getRemaining().substring(start));
        SuggestionsBuilder word = builder.createOffset(builder.getStart() + start);
        return CompletableFuture.supplyAsync(() -> {
            suggested
                .apply(regions.list(world))
                .filter(each -> unquoted(each).startsWith(typed))
                .forEach(word::suggest);
            return word.build();
        });
    }
}
