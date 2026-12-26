package com.jhuanglululu.buildex.comm;

import com.jhuanglululu.buildex.message.RegionMessages;
import com.jhuanglululu.buildex.protocol.ProtocolError;
import com.mojang.brigadier.Command;
import com.mojang.brigadier.arguments.IntegerArgumentType;
import com.mojang.brigadier.arguments.StringArgumentType;
import com.mojang.brigadier.context.CommandContext;
import com.mojang.brigadier.suggestion.Suggestions;
import com.mojang.brigadier.suggestion.SuggestionsBuilder;
import com.mojang.brigadier.tree.LiteralCommandNode;
import io.papermc.paper.command.brigadier.CommandSourceStack;
import io.papermc.paper.command.brigadier.Commands;
import io.papermc.paper.plugin.lifecycle.event.types.LifecycleEvents;
import java.util.List;
import java.util.concurrent.CompletableFuture;
import java.util.function.BiConsumer;
import org.bukkit.World;
import org.bukkit.command.CommandSender;
import org.bukkit.entity.Player;
import org.bukkit.plugin.java.JavaPlugin;

/**
 * {@code /region put <name>}, {@code /region list [page]} and {@code /region remove <name>}, on
 * the regions of the sender's world. Paper also registers it as {@code /buildex:region}, which
 * stays reachable when another plugin owns {@code /region}. Saving and listing run off the
 * server thread, since the regions file may be read or written.
 */
public final class RegionCommand {
    public static final String PERMISSION = "buildex.region";
    private final JavaPlugin plugin;
    private final Regions regions;
    private final boolean fawe;
    private final BiConsumer<String, Throwable> unexpected;

    private RegionCommand(
        JavaPlugin plugin,
        Regions regions,
        boolean fawe,
        BiConsumer<String, Throwable> unexpected
    ) {
        this.plugin = plugin;
        this.regions = regions;
        this.fawe = fawe;
        this.unexpected = unexpected;
    }

    /** Registers the command; {@code fawe} is whether FastAsyncWorldEdit is enabled, which {@code put} needs. */
    public static void register(
        JavaPlugin plugin,
        Regions regions,
        boolean fawe,
        BiConsumer<String, Throwable> unexpected
    ) {
        RegionCommand command = new RegionCommand(plugin, regions, fawe, unexpected);
        plugin.getLifecycleManager().registerEventHandler(
            LifecycleEvents.COMMANDS,
            event -> event
                .registrar()
                .register(command.build(), "Name boxes of this world for Buildex")
        );
    }

    private LiteralCommandNode<CommandSourceStack> build() {
        return Commands.literal("region")
            .requires(source -> source.getSender().hasPermission(PERMISSION))
            .then(
                Commands.literal("put").then(
                    Commands.argument("name", StringArgumentType.word()).executes(context -> run(
                        context,
                        () -> put(context, StringArgumentType.getString(context, "name"))
                    ))
                )
            )
            .then(
                Commands.literal("list")
                    .executes(context -> run(context, () -> list(
                        context.getSource().getSender(),
                        world(context),
                        1
                    )))
                    .then(
                        Commands.argument("page", IntegerArgumentType.integer(1))
                            .executes(context -> run(context, () -> list(
                                context.getSource().getSender(),
                                world(context),
                                IntegerArgumentType.getInteger(context, "page")
                            )))
                    )
            )
            .then(Commands.literal("remove").then(
                Commands.argument("name", StringArgumentType.word())
                    .suggests(this::names)
                    .executes(context -> run(context, () -> remove(
                        context.getSource().getSender(),
                        world(context),
                        StringArgumentType.getString(context, "name")
                    )))
            ))
            .build();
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

    private void put(CommandContext<CommandSourceStack> context, String name) {
        CommandSender sender = context.getSource().getSender();
        if (!(context.getSource().getExecutor() instanceof Player player)) {
            sender.sendMessage(RegionMessages.playersOnly());
            return;
        }
        if (!Regions.validName(name)) {
            sender.sendMessage(RegionMessages.invalidName(name));
            return;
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
        int[] box = selection.box();
        if (box[1] < world.getMinHeight() || box[4] >= world.getMaxHeight()) {
            sender.sendMessage(RegionMessages.outsideWorld());
            return;
        }
        String worldName = world.getName();
        async(sender, () -> {
            boolean replaced = regions.get(worldName, name) != null;
            Regions.Region region = regions.put(worldName, name, box, null);
            sender.sendMessage(RegionMessages.saved(shown(region), replaced));
        });
    }

    private void list(CommandSender sender, World world, int page) {
        String worldName = world.getName();
        async(sender, () -> {
            List<Regions.Region> all = regions.list(worldName);
            if (all.isEmpty()) {
                sender.sendMessage(RegionMessages.none(worldName));
                return;
            }
            int pages = (all.size() + RegionMessages.PAGE_SIZE - 1) / RegionMessages.PAGE_SIZE;
            if (page > pages) {
                sender.sendMessage(RegionMessages.noPage(page, pages));
                return;
            }
            List<RegionMessages.Shown> shown = all
                .subList(
                    (page - 1) * RegionMessages.PAGE_SIZE,
                    Math.min(all.size(), page * RegionMessages.PAGE_SIZE)
                )
                .stream()
                .map(RegionCommand::shown)
                .toList();
            sender.sendMessage(RegionMessages.page(worldName, shown, page, pages, all.size()));
        });
    }

    private void remove(CommandSender sender, World world, String name) {
        String worldName = world.getName();
        async(sender, () -> {
            if (regions.get(worldName, name) == null) {
                sender.sendMessage(RegionMessages.notFound(name, worldName));
                return;
            }
            regions.remove(worldName, name);
            sender.sendMessage(RegionMessages.removed(name));
        });
    }

    /** Runs {@code work} off the server thread; a failed save is told to the sender. */
    private void async(CommandSender sender, Runnable work) {
        plugin.getServer().getScheduler().runTaskAsynchronously(plugin, () -> {
            try {
                work.run();
            } catch (ProtocolError failure) {
                sender.sendMessage(RegionMessages.saveFailed());
            } catch (RuntimeException failure) {
                unexpected.accept("/region", failure);
                sender.sendMessage(RegionMessages.saveFailed());
            }
        });
    }

    /** The names of the sender's world's regions, read off the server thread. */
    private CompletableFuture<Suggestions> names(
        CommandContext<CommandSourceStack> context,
        SuggestionsBuilder builder
    ) {
        String world = world(context).getName();
        String typed = builder.getRemaining();
        return CompletableFuture.supplyAsync(() -> {
            for (Regions.Region region : regions.list(world))
                if (region.name().startsWith(typed))
                    builder.suggest(region.name());
            return builder.build();
        });
    }

    private static RegionMessages.Shown shown(Regions.Region region) {
        return new RegionMessages.Shown(region.name(), region.box(), region.description());
    }
}
