package com.jhuanglululu.buildex.view;

import com.jhuanglululu.buildex.message.ViewMessages;
import com.mojang.brigadier.Command;
import com.mojang.brigadier.arguments.StringArgumentType;
import com.mojang.brigadier.context.CommandContext;
import com.mojang.brigadier.suggestion.Suggestions;
import com.mojang.brigadier.suggestion.SuggestionsBuilder;
import com.mojang.brigadier.tree.LiteralCommandNode;
import io.papermc.paper.command.brigadier.CommandSourceStack;
import io.papermc.paper.command.brigadier.Commands;
import java.util.Locale;
import java.util.concurrent.CompletableFuture;
import org.bukkit.entity.Entity;
import org.bukkit.entity.Player;

/** {@code /worktree view <name>} and {@code /worktree leave}. */
final class WorktreeCommand {
    private WorktreeCommand() {}

    static LiteralCommandNode<CommandSourceStack> build(Views views) {
        // A viewer who lost the permission can still leave.
        return Commands.literal("worktree")
                .requires(source -> source.getSender().hasPermission(Views.PERMISSION)
                        || (source.getExecutor() instanceof Player player && views.isViewing(player)))
                .then(Commands.literal("view")
                        .then(Commands.argument("name", StringArgumentType.word())
                                .suggests((context, builder) -> names(views, context, builder))
                                .executes(context -> {
                                    Player player = player(context);
                                    if (player != null) views.view(player, StringArgumentType.getString(context, "name"));
                                    return Command.SINGLE_SUCCESS;
                                })))
                .then(Commands.literal("leave")
                        .executes(context -> {
                            Player player = player(context);
                            if (player != null) views.leave(player);
                            return Command.SINGLE_SUCCESS;
                        }))
                .build();
    }

    /** The player who runs the command, or null after telling the sender that only players can. */
    private static Player player(CommandContext<CommandSourceStack> context) {
        Entity executor = context.getSource().getExecutor();
        if (executor instanceof Player player) return player;
        context.getSource().getSender().sendMessage(ViewMessages.playersOnly());
        return null;
    }

    /** The worktrees of the player's world, listed off the server thread. */
    private static CompletableFuture<Suggestions> names(Views views, CommandContext<CommandSourceStack> context, SuggestionsBuilder builder) {
        if (!(context.getSource().getExecutor() instanceof Player player)) return builder.buildFuture();
        String world = player.getWorld().getName();
        String typed = builder.getRemaining().toLowerCase(Locale.ROOT);
        return CompletableFuture.supplyAsync(() -> {
            for (String name : views.names(world)) if (name.startsWith(typed)) builder.suggest(name);
            return builder.build();
        });
    }
}
