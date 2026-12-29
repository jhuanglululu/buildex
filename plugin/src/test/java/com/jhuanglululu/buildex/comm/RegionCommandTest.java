package com.jhuanglululu.buildex.comm;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.jhuanglululu.buildex.message.RegionMessages;
import com.mojang.brigadier.CommandDispatcher;
import com.mojang.brigadier.ParseResults;
import com.mojang.brigadier.arguments.StringArgumentType;
import com.mojang.brigadier.suggestion.Suggestion;
import io.papermc.paper.command.brigadier.CommandSourceStack;
import java.lang.reflect.Proxy;
import java.time.Instant;
import java.util.Collections;
import java.util.List;
import java.util.concurrent.TimeUnit;
import net.kyori.adventure.text.Component;
import net.kyori.adventure.text.event.ClickEvent;
import org.bukkit.Location;
import org.bukkit.World;
import org.bukkit.command.CommandSender;
import org.junit.jupiter.api.Test;

/** What {@code /region} parses, and that what it offers for a name parses as that name. */
class RegionCommandTest {
    private static final List<Integer> BOX = List.of(0, 64, 0, 1, 65, 1);
    private final Regions regions = new Regions(
        null,
        () -> Instant.EPOCH,
        world -> List.of(),
        (problem, cause) -> {
            throw new AssertionError(problem, cause);
        }
    );
    private final CommandDispatcher<CommandSourceStack> dispatcher = new CommandDispatcher<>();
    private final CommandSourceStack source = source();

    RegionCommandTest() {
        dispatcher
            .getRoot()
            .addChild(
                new RegionCommand(null, regions, null, null, false, (where, failure) -> {}).build()
            );
        for (String branch : List.of("main", "wall"))
            regions.saveScript(
                "world",
                "a.py",
                branch,
                List.of(draft("gate"), draft("house:hall"))
            );
    }

    private static Regions.Draft draft(String name) {
        return new Regions.Draft(name, BOX, null, null, null);
    }

    private static <T> T fake(Class<T> type, String method, Object answer) {
        return type.cast(Proxy.newProxyInstance(
            type.getClassLoader(),
            new Class<?>[] {type},
            (proxy, called, arguments) -> {
                if (called.getName().equals(method))
                    return answer;
                throw new UnsupportedOperationException(called.toString());
            }
        ));
    }

    private static CommandSourceStack source() {
        Location at = new Location(fake(World.class, "getName", "world"), 0, 64, 0);
        CommandSender sender = fake(CommandSender.class, "hasPermission", true);
        return (CommandSourceStack) Proxy.newProxyInstance(
            CommandSourceStack.class.getClassLoader(),
            new Class<?>[] {CommandSourceStack.class},
            (proxy, called, arguments) -> switch (called.getName()) {
                case "getSender" -> sender;
                case "getLocation" -> at;
                default -> throw new UnsupportedOperationException(called.toString());
            }
        );
    }

    /** The region named in {@code command}, which must parse to its end. */
    private String name(String command, String argument) {
        ParseResults<CommandSourceStack> parsed = dispatcher.parse(command, source);
        assertTrue(!parsed.getReader().canRead(), command + ": " + parsed.getExceptions());
        return StringArgumentType.getString(parsed.getContext().build(command), argument);
    }

    /** What each suggestion for {@code typed} names once it is put into the command. */
    private List<String> offered(String typed, String argument) throws Exception {
        return dispatcher
            .getCompletionSuggestions(dispatcher.parse(typed, source))
            .get(10, TimeUnit.SECONDS)
            .getList()
            .stream()
            .map((Suggestion each) -> name(each.apply(typed), argument))
            .sorted()
            .toList();
    }

    @Test
    void everyCommandTakesPlainNamesAndNamesWithBranchesAndColons() {
        for (String command : List.of("put", "tag", "remove")) {
            assertEquals("house.hall", name("region " + command + " house.hall", "name"));
            assertEquals("gate+wall", name("region " + command + " gate+wall", "name"));
            assertEquals(
                "house:hall+wall",
                name("region " + command + " \"house:hall+wall\"", "name")
            );
        }
        assertEquals("a:b", name("region put \"a:b\" #floor:2 red", "name"));
        assertEquals("house:hall", name("region hide house:hall", "target"));
    }

    @Test
    void suggestedNamesParseAsTheRegionWithAndWithoutATypedQuote() throws Exception {
        List<String> houses = List.of("house:hall", "house:hall+wall");
        for (String command : List.of("tag", "remove")) {
            assertEquals(
                List.of("gate", "gate+wall", "house:hall", "house:hall+wall"),
                offered("region " + command + " ", "name")
            );
            for (String typed : List.of("ho", "\"ho", "house:", "\"house:h"))
                assertEquals(houses, offered("region " + command + " " + typed, "name"), typed);
        }
        assertEquals(houses, offered("region hide house:", "target"));
    }

    @Test
    void clickingAListedNameSuggestsACommandThatParses() {
        List<Region> listed = regions.list("world");
        Component page = RegionMessages.page(
            Component.empty(),
            "list",
            listed,
            Collections.nCopies(listed.size(), null),
            1,
            1,
            listed.size()
        );
        List<String> clicked = page
            .children()
            .stream()
            .map(Component::clickEvent)
            .filter(
                click -> click != null && ClickEvent.Action.SUGGEST_COMMAND.equals(click.action())
            )
            .map(click -> ((ClickEvent.Payload.Text) click.payload()).value())
            .map(command -> name(command.replace("/buildex:", "").strip(), "name"))
            .toList();
        assertEquals(listed.stream().map(Region::name).toList(), clicked);
    }
}
