package com.jhuanglululu.buildex.comm;

/** What a show, hide or remove names: one region, every region with a tag, or all ({@code value} empty). */
public record RegionTarget(Kind kind, String value) {
    public enum Kind {
        NAME,
        TAG,
        ALL,
    }

    public static final RegionTarget ALL = new RegionTarget(Kind.ALL, "");

    public static RegionTarget name(String name) {
        return new RegionTarget(Kind.NAME, name);
    }

    public static RegionTarget tag(String tag) {
        return new RegionTarget(Kind.TAG, tag);
    }

    public boolean matches(Region region) {
        return switch (kind) {
            case NAME -> region.name().equals(value);
            case TAG -> region.allTags().contains(value);
            case ALL -> true;
        };
    }
}
