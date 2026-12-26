package com.jhuanglululu.buildex.comm;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;

/**
 * One player's show and hide rules, oldest first. The last rule that matches a region decides,
 * and with none it is shown. Immutable.
 */
public final class RegionRules {
    /** The oldest rules go first past this many. */
    public static final int MAX = 256;
    public static final RegionRules NONE = new RegionRules(List.of());

    private record Rule(boolean show, RegionTarget target) {}

    private final List<Rule> rules;
    /** Where the rule of each target is in {@link #rules}; a target has at most one. */
    private final Map<RegionTarget, Integer> places = new HashMap<>();

    private RegionRules(List<Rule> rules) {
        this.rules = rules;
        for (int i = 0; i < rules.size(); i++)
            places.put(rules.get(i).target(), i);
    }

    /** These rules and a new last one, which replaces the earlier rule for the same target; one for all replaces every rule. */
    public RegionRules with(boolean show, RegionTarget target) {
        return with(show, List.of(target));
    }

    /** As {@link #with(boolean, RegionTarget)} for each target in turn. */
    public RegionRules with(boolean show, List<RegionTarget> targets) {
        Map<RegionTarget, Rule> next = new LinkedHashMap<>();
        for (Rule rule : rules)
            next.put(rule.target(), rule);
        for (RegionTarget target : targets) {
            if (target.kind() == RegionTarget.Kind.ALL)
                next.clear();
            // Removed first, so that the new rule goes last.
            next.remove(target);
            next.put(target, new Rule(show, target));
        }
        return new RegionRules(
            next.values().stream().skip(Math.max(0, next.size() - MAX)).toList()
        );
    }

    /** Whether the player sees {@code region}. */
    public boolean shows(Region region) {
        if (rules.isEmpty())
            return true;
        int last = Math.max(place(RegionTarget.ALL), place(RegionTarget.name(region.name())));
        for (String tag : region.allTags())
            last = Math.max(last, place(RegionTarget.tag(tag)));
        return last < 0 || rules.get(last).show();
    }

    private int place(RegionTarget target) {
        return places.getOrDefault(target, -1);
    }

    /** One word per rule, oldest first: {@code -all +tag:tower -name:house.hall}. */
    public String encode() {
        List<String> words = new ArrayList<>();
        for (Rule rule : rules) {
            RegionTarget target = rule.target();
            words.add(
                (rule.show() ? "+" : "-")
                    + target.kind().name().toLowerCase(Locale.ROOT)
                    + (target.kind() == RegionTarget.Kind.ALL ? "" : ":" + target.value())
            );
        }
        return String.join(" ", words);
    }

    /** The rules {@link #encode} wrote; a word that is not a rule is left out. */
    public static RegionRules decode(String text) {
        RegionRules rules = NONE;
        for (String word : text.split(" ", -1)) {
            if (!word.startsWith("+") && !word.startsWith("-"))
                continue;
            int colon = word.indexOf(':');
            RegionTarget target = word.substring(1).equals("all")
                ? RegionTarget.ALL
                : colon < 0
                    ? null
                    : switch (word.substring(1, colon)) {
                        case "name" -> RegionTarget.name(word.substring(colon + 1));
                        case "tag" -> RegionTarget.tag(word.substring(colon + 1));
                        default -> null;
                    };
            if (target != null)
                rules = rules.with(word.startsWith("+"), target);
        }
        return rules;
    }
}
