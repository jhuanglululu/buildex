package com.jhuanglululu.buildex.paper;

import com.jhuanglululu.buildex.protocol.Json;
import com.jhuanglululu.buildex.protocol.ProtocolError;
import com.jhuanglululu.buildex.world.SignData;

import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import com.google.gson.TypeAdapter;
import com.google.gson.annotations.JsonAdapter;
import com.google.gson.stream.JsonReader;
import com.google.gson.stream.JsonWriter;
import com.sk89q.worldedit.util.concurrency.LazyReference;
import com.sk89q.worldedit.world.block.BaseBlock;
import com.sk89q.worldedit.world.block.BlockState;
import io.papermc.paper.registry.RegistryAccess;
import io.papermc.paper.registry.RegistryKey;
import java.io.IOException;
import java.util.ArrayList;
import java.util.Collections;
import java.util.HashSet;
import java.util.List;
import java.util.Locale;
import java.util.Set;
import java.util.stream.Collectors;
import org.bukkit.DyeColor;
import org.bukkit.Material;
import org.bukkit.NamespacedKey;
import org.bukkit.Registry;
import org.bukkit.block.banner.PatternType;
import org.enginehub.linbus.tree.LinCompoundTag;
import org.enginehub.linbus.tree.LinListTag;
import org.enginehub.linbus.tree.LinStringTag;
import org.enginehub.linbus.tree.LinTagType;

/**
 * The only block-entity data scripts may read or place: banner patterns, head profiles, shelf and
 * chiseled bookshelf items, and sign text.
 *
 * <p>Layout confirmed against paper-26.3: {@code BannerBlockEntity} stores {@code patterns} as a list of
 * {@code {pattern: "minecraft:stripe_top", color: "white"}} and {@code SkullBlockEntity} stores {@code profile}
 * as a compound with optional {@code name} and {@code properties: [{name: "textures", value: "..."}]}. Signs are
 * described in {@link SignNbt}.
 */
final class BlockEntityData {
    static final int MAX_PATTERNS = 16;
    static final int MAX_TEXTURE = 4096;
    private static final String NAMESPACE = "minecraft:";

    private BlockEntityData() {}

    enum Kind { NONE, BANNER, HEAD, SHELF, BOOKSHELF, SIGN }

    record Item(String id, int count, JsonObject components) {
        Item(String id, int count) { this(id, count, new JsonObject()); }
    }
    /** Explicit wire format for banners, heads, shelves, chiseled bookshelves and signs. */
    @JsonAdapter(DataAdapter.class)
    record Data(List<List<String>> patterns, String texture, String player, List<Item> items,
                Boolean align_items_to_bottom, Integer last_interacted_slot, SignData.Sign sign) {
        Data(List<List<String>> patterns, String texture, String player, List<Item> items,
                Boolean align_items_to_bottom, Integer last_interacted_slot) {
            this(patterns, texture, player, items, align_items_to_bottom, last_interacted_slot, null);
        }

        Data(List<List<String>> patterns, String texture, String player) {
            this(patterns, texture, player, null, null, null);
        }

        static Data of(SignData.Sign sign) { return new Data(null, null, null, null, null, null, sign); }
    }

    /** Registry snapshots are immutable after server start, so one lazy read serves every worker thread. */
    private static final class Names {
        static final Set<String> PATTERNS = patterns();
        static final Set<String> COLORS = colors();

        private Names() {}

        private static Set<String> patterns() {
            Registry<PatternType> registry = RegistryAccess.registryAccess().getRegistry(RegistryKey.BANNER_PATTERN);
            return registry.keyStream().map(NamespacedKey::asString).collect(Collectors.toUnmodifiableSet());
        }

        private static Set<String> colors() {
            Set<String> names = new HashSet<>();
            for (DyeColor color : DyeColor.values()) names.add(color.name().toLowerCase(Locale.ROOT));
            return Set.copyOf(names);
        }
    }

    static List<String> bannerPatterns() { return Names.PATTERNS.stream().sorted().toList(); }

    static List<String> dyeColors() { return Names.COLORS.stream().sorted().toList(); }

    static Kind kind(BlockState state) { return kind(state.getBlockType().id()); }

    /** Accepts a full block-state string or a bare block id; wall variants share the standing suffixes. */
    static Kind kind(String state) {
        int bracket = state.indexOf('[');
        String id = bracket < 0 ? state : state.substring(0, bracket);
        if (id.equals("minecraft:chiseled_bookshelf")) return Kind.BOOKSHELF;
        if (SignData.isSign(id)) return Kind.SIGN;
        if (id.endsWith("_shelf")) return Kind.SHELF;
        if (id.endsWith("_banner")) return Kind.BANNER;
        if (id.equals("minecraft:piston_head")) return Kind.NONE;
        if (id.endsWith("_head") || id.endsWith("_skull")) return Kind.HEAD;
        return Kind.NONE;
    }

    /** The value a cell of this kind reads back as when the world holds no block-entity data. */
    static Data empty(Kind kind) {
        if (kind == Kind.SIGN) return Data.of(SignData.EMPTY);
        if (kind == Kind.SHELF || kind == Kind.BOOKSHELF) {
            return new Data(null, null, null, Collections.nCopies(kind == Kind.SHELF ? 3 : 6, null),
                    kind == Kind.SHELF ? false : null, kind == Kind.BOOKSHELF ? -1 : null);
        }
        return kind == Kind.BANNER ? new Data(List.of(), null, null) : new Data(null, null, null);
    }

    static Data read(Kind kind, BaseBlock block) {
        LinCompoundTag nbt = block.getNbt();
        if (nbt == null) return empty(kind);
        if (kind == Kind.SHELF || kind == Kind.BOOKSHELF) return readStorage(kind, nbt);
        if (kind == Kind.SIGN) return Data.of(SignNbt.read(nbt));
        if (kind == Kind.BANNER) return new Data(patterns(nbt), null, null);
        LinStringTag shorthand = nbt.findTag("profile", LinTagType.stringTag());
        if (shorthand != null) return new Data(null, null, shorthand.value());
        LinCompoundTag profile = nbt.findTag("profile", LinTagType.compoundTag());
        if (profile == null) return empty(kind);
        LinStringTag name = profile.findTag("name", LinTagType.stringTag());
        return new Data(null, texture(profile), name == null ? null : name.value());
    }

    private static List<List<String>> patterns(LinCompoundTag nbt) {
        LinListTag<LinCompoundTag> layers = nbt.findListTag("patterns", LinTagType.compoundTag());
        if (layers == null) return List.of();
        List<List<String>> patterns = new ArrayList<>(layers.value().size());
        for (LinCompoundTag layer : layers.value()) {
            LinStringTag pattern = layer.findTag("pattern", LinTagType.stringTag());
            LinStringTag color = layer.findTag("color", LinTagType.stringTag());
            // Datapacks may inline a pattern definition instead of referencing one; such a layer has no key to report.
            if (pattern == null || color == null) continue;
            patterns.add(List.of(namespaced(pattern.value()), color.value()));
        }
        return List.copyOf(patterns);
    }

    private static String texture(LinCompoundTag profile) {
        LinListTag<LinCompoundTag> properties = profile.findListTag("properties", LinTagType.compoundTag());
        if (properties == null) return null;
        for (LinCompoundTag property : properties.value()) {
            LinStringTag name = property.findTag("name", LinTagType.stringTag());
            LinStringTag value = property.findTag("value", LinTagType.stringTag());
            if (name != null && value != null && name.value().equals("textures")) return value.value();
        }
        return null;
    }

    /** Pattern keys and colours are compared against what {@link #read} produces, so normalise both to one form. */
    static Data canonical(Kind kind, Data data) {
        if ((kind == Kind.SHELF || kind == Kind.BOOKSHELF) && data != null) {
            List<Item> items = new ArrayList<>(data.items());
            for (int i = 0; i < items.size(); i++) {
                Item item = items.get(i);
                if (item != null) items.set(i, new Item(namespaced(item.id()), item.count(), item.components()));
            }
            while (items.size() < (kind == Kind.SHELF ? 3 : 6)) items.add(null);
            return new Data(null, null, null, Collections.unmodifiableList(items),
                    kind == Kind.SHELF ? Boolean.TRUE.equals(data.align_items_to_bottom()) : null,
                    kind == Kind.BOOKSHELF ? (data.last_interacted_slot() == null ? -1 : data.last_interacted_slot()) : null);
        }
        if (kind != Kind.BANNER || data == null || data.patterns() == null) return data;
        List<List<String>> patterns = new ArrayList<>(data.patterns().size());
        for (List<String> pattern : data.patterns()) {
            patterns.add(List.of(namespaced(pattern.get(0)), pattern.get(1).toLowerCase(Locale.ROOT)));
        }
        return new Data(List.copyOf(patterns), null, null);
    }

    /**
     * Builds the block to commit. FAWE drops the old block entity at every position it writes, so a cell with no
     * data places a bare state and thereby clears whatever patterns or profile were there before.
     */
    static BaseBlock place(BlockState state, Kind kind, Data data) {
        if (kind == Kind.NONE || data == null) return state.toBaseBlock();
        if (kind == Kind.SHELF || kind == Kind.BOOKSHELF) return placeStorage(state, kind, data);
        if (kind == Kind.SIGN) return data.sign() == null ? state.toBaseBlock() : tile(state, SignNbt.nbt(data.sign()));
        if (kind == Kind.BANNER) {
            List<List<String>> patterns = data.patterns() == null ? List.of() : data.patterns();
            if (patterns.isEmpty()) return state.toBaseBlock();
            LinListTag.Builder<LinCompoundTag> layers = LinListTag.builder(LinTagType.compoundTag());
            for (List<String> pattern : patterns) {
                layers.add(LinCompoundTag.builder().putString("pattern", pattern.get(0)).putString("color", pattern.get(1)).build());
            }
            return tile(state, LinCompoundTag.builder().put("patterns", layers.build()).build());
        }
        if (data.texture() == null && data.player() == null) return state.toBaseBlock();
        LinCompoundTag.Builder profile = LinCompoundTag.builder();
        if (data.player() != null) profile.putString("name", data.player());
        if (data.texture() != null) {
            profile.put("properties", LinListTag.builder(LinTagType.compoundTag())
                    .add(LinCompoundTag.builder().putString("name", "textures").putString("value", data.texture()).build())
                    .build());
        }
        return tile(state, LinCompoundTag.builder().put("profile", profile.build()).build());
    }

    private static BaseBlock tile(BlockState state, LinCompoundTag nbt) {
        return state.toBaseBlock(LazyReference.computed(nbt));
    }

    static void validate(Kind kind, Data data) {
        if (data == null) return;
        if (kind == Kind.SIGN) {
            // The sign itself was checked when it was read from JSON.
            if (data.sign() == null) throw new ProtocolError("invalid_data", "Sign data takes front, back and waxed.");
            return;
        }
        if (data.sign() != null) throw new ProtocolError("invalid_data", "Fields front, back and waxed are only taken by signs.");
        if (kind == Kind.SHELF || kind == Kind.BOOKSHELF) {
            validateStorage(kind, data);
            return;
        }
        if (data.items() != null || data.align_items_to_bottom() != null || data.last_interacted_slot() != null) {
            throw new ProtocolError("invalid_data", "Storage data requires a shelf or chiseled bookshelf.");
        }
        if (kind == Kind.NONE) throw new ProtocolError("invalid_data", "Field data is only valid on banners, heads, shelves, chiseled bookshelves and signs.");
        if (kind == Kind.BANNER) {
            if (data.texture() != null || data.player() != null) throw new ProtocolError("invalid_data", "Banner data takes patterns only.");
            if (data.patterns() == null) throw new ProtocolError("invalid_data", "Missing field patterns.");
            if (data.patterns().size() > MAX_PATTERNS) throw new ProtocolError("invalid_data", "Field patterns holds at most 16 entries.");
            for (List<String> pattern : data.patterns()) {
                if (pattern == null || pattern.size() != 2 || pattern.get(0) == null || pattern.get(1) == null) {
                    throw new ProtocolError("invalid_data", "Field patterns takes [pattern, color] pairs.");
                }
                if (!Names.PATTERNS.contains(namespaced(pattern.get(0)))) {
                    throw new ProtocolError("invalid_data", "Unknown banner pattern: " + pattern.get(0));
                }
                if (!Names.COLORS.contains(pattern.get(1).toLowerCase(Locale.ROOT))) {
                    throw new ProtocolError("invalid_data", "Unknown banner color: " + pattern.get(1));
                }
            }
            return;
        }
        if (data.patterns() != null) throw new ProtocolError("invalid_data", "Head data takes texture and player only.");
        if (data.texture() != null && (data.texture().isBlank() || data.texture().length() > MAX_TEXTURE)) {
            throw new ProtocolError("invalid_data", "Field texture must be 1–4096 characters.");
        }
        if (data.player() != null && (data.player().isBlank() || data.player().length() > 16)) {
            throw new ProtocolError("invalid_data", "Field player must be 1–16 characters.");
        }
    }

    private static Data readStorage(Kind kind, LinCompoundTag nbt) {
        List<Item> items = new ArrayList<>(Collections.nCopies(kind == Kind.SHELF ? 3 : 6, null));
        var list = nbt.findListTag("Items", LinTagType.compoundTag());
        if (list != null) for (LinCompoundTag item : list.value()) {
            var slot = item.findTag("Slot", LinTagType.byteTag());
            var id = item.findTag("id", LinTagType.stringTag());
            var count = item.findTag("count", LinTagType.intTag());
            if (slot != null && id != null && slot.value() >= 0 && slot.value() < items.size()) {
                items.set(slot.value().intValue(), new Item(id.value(), count == null ? 1 : count.value(), VisualItemComponents.read(item)));
            }
        }
        var align = nbt.findTag("align_items_to_bottom", LinTagType.byteTag());
        var last = nbt.findTag("last_interacted_slot", LinTagType.intTag());
        return new Data(null, null, null, Collections.unmodifiableList(items),
                kind == Kind.SHELF ? align != null && align.value() != 0 : null,
                kind == Kind.BOOKSHELF ? (last == null ? -1 : last.value()) : null);
    }

    private static BaseBlock placeStorage(BlockState state, Kind kind, Data data) {
        var items = LinListTag.builder(LinTagType.compoundTag());
        for (int slot = 0; slot < data.items().size(); slot++) {
            Item item = data.items().get(slot);
            if (item != null) items.add(LinCompoundTag.builder().putByte("Slot", (byte) slot)
                    .putString("id", namespaced(item.id())).putInt("count", item.count())
                    .put("components", VisualItemComponents.nbt(item.components())).build());
        }
        var nbt = LinCompoundTag.builder().put("Items", items.build());
        if (kind == Kind.SHELF) nbt.putByte("align_items_to_bottom", (byte) (Boolean.TRUE.equals(data.align_items_to_bottom()) ? 1 : 0));
        else nbt.putInt("last_interacted_slot", data.last_interacted_slot() == null ? -1 : data.last_interacted_slot());
        return tile(state, nbt.build());
    }

    static BlockState storageState(BlockState state, Kind kind, Data data) {
        if (kind != Kind.BOOKSHELF) return state;
        for (int slot = 0; slot < 6; slot++) {
            state = state.with(state.getBlockType().getProperty("slot_" + slot + "_occupied"), data.items().get(slot) != null);
        }
        return state;
    }

    private static void validateStorage(Kind kind, Data data) {
        int size = kind == Kind.SHELF ? 3 : 6;
        if (data.patterns() != null || data.texture() != null || data.player() != null || data.items() == null
                || data.items().size() > size || (kind == Kind.SHELF && data.last_interacted_slot() != null)
                || (kind == Kind.BOOKSHELF && data.align_items_to_bottom() != null)) {
            throw new ProtocolError("invalid_data", "Invalid shelf data fields or slot count.");
        }
        if (data.last_interacted_slot() != null && (data.last_interacted_slot() < -1 || data.last_interacted_slot() > 5)) {
            throw new ProtocolError("invalid_data", "last_interacted_slot must be -1..5.");
        }
        for (Item item : data.items()) {
            if (item == null) continue;
            VisualItemComponents.validate(item.components());
            Material material = item.id() == null ? null : Material.matchMaterial(item.id());
            if (material == null || !material.isItem() || material.isAir() || item.count() < 1 || item.count() > (size == 6 ? 1 : 99)) {
                throw new ProtocolError("invalid_data", "Unknown shelf item or invalid count.");
            }
            if (size == 6 && !Set.of(Material.BOOK, Material.WRITABLE_BOOK, Material.WRITTEN_BOOK,
                    Material.ENCHANTED_BOOK, Material.KNOWLEDGE_BOOK).contains(material)) {
                throw new ProtocolError("invalid_data", "Chiseled bookshelf slots require books.");
            }
        }
    }

    private static Data parseStorage(JsonObject object) {
        if (!Set.of("items", "align_items_to_bottom", "last_interacted_slot").containsAll(object.keySet())
                || !object.get("items").isJsonArray()) throw new ProtocolError("invalid_data", "Invalid shelf data.");
        List<Item> items = new ArrayList<>();
        for (JsonElement value : object.getAsJsonArray("items")) {
            if (value.isJsonNull()) { items.add(null); continue; }
            if (!value.isJsonObject()) throw new ProtocolError("invalid_data", "Shelf items take id and count only.");
            JsonObject item = value.getAsJsonObject();
            if (!Set.of("id", "count", "components").containsAll(item.keySet())) throw new ProtocolError("invalid_data", "Unsupported shelf item field.");
            if (item.has("components") && !item.get("components").isJsonObject()) throw new ProtocolError("invalid_data", "Item components must be an object.");
            items.add(new Item(DataAdapter.string(item, "id"), item.has("count") ? integer(item.get("count")) : 1,
                    item.has("components") ? item.getAsJsonObject("components") : new JsonObject()));
        }
        Boolean align = null;
        if (object.has("align_items_to_bottom")) {
            JsonElement value = object.get("align_items_to_bottom");
            if (!value.isJsonPrimitive() || !value.getAsJsonPrimitive().isBoolean()) throw new ProtocolError("invalid_data", "align_items_to_bottom must be boolean.");
            align = value.getAsBoolean();
        }
        return new Data(null, null, null, Collections.unmodifiableList(items), align,
                object.has("last_interacted_slot") ? integer(object.get("last_interacted_slot")) : null);
    }

    private static int integer(JsonElement value) {
        try {
            if (!value.isJsonPrimitive() || !value.getAsJsonPrimitive().isNumber()) throw new NumberFormatException();
            return value.getAsBigDecimal().intValueExact();
        } catch (ArithmeticException | NumberFormatException exception) {
            throw new ProtocolError("invalid_data", "Shelf counts and slots must be integers.");
        }
    }

    private static String namespaced(String key) { return key.indexOf(':') < 0 ? NAMESPACE + key : key; }

    /**
     * Gson skips null values by default, but the app expects {@code texture} and {@code player} to be present
     * on every head cell, so this adapter writes them explicitly.
     */
    static final class DataAdapter extends TypeAdapter<Data> {
        @Override
        public void write(JsonWriter out, Data value) throws IOException {
            if (value == null) {
                out.nullValue();
                return;
            }
            boolean nulls = out.getSerializeNulls();
            out.setSerializeNulls(true);
            if (value.sign() != null) {
                Json.GSON.toJson(SignData.json(value.sign()), out);
                out.setSerializeNulls(nulls);
                return;
            }
            out.beginObject();
            if (value.items() != null) {
                out.name("items").beginArray();
                for (Item item : value.items()) {
                    if (item == null) out.nullValue();
                    else {
                        out.beginObject().name("id").value(item.id()).name("count").value(item.count());
                        if (item.components() != null && !item.components().isEmpty()) {
                            out.name("components");
                            new com.google.gson.Gson().toJson(item.components(), out);
                        }
                        out.endObject();
                    }
                }
                out.endArray();
                if (value.align_items_to_bottom() != null) out.name("align_items_to_bottom").value(value.align_items_to_bottom());
                if (value.last_interacted_slot() != null) out.name("last_interacted_slot").value(value.last_interacted_slot());
            } else if (value.patterns() != null) {
                out.name("patterns").beginArray();
                for (List<String> pattern : value.patterns()) {
                    out.beginArray().value(pattern.get(0)).value(pattern.get(1)).endArray();
                }
                out.endArray();
            } else {
                out.name("texture").value(value.texture());
                out.name("player").value(value.player());
            }
            out.endObject();
            out.setSerializeNulls(nulls);
        }

        @Override
        public Data read(JsonReader in) throws IOException {
            JsonElement element = JsonParser.parseReader(in);
            if (element.isJsonNull()) return null;
            if (!element.isJsonObject()) throw new ProtocolError("invalid_data", "Field data must be an object.");
            JsonObject object = element.getAsJsonObject();
            if (SignData.looksLikeSign(object)) return Data.of(SignData.parse(object));
            if (object.has("items")) return parseStorage(object);
            if (!object.has("patterns") || object.get("patterns").isJsonNull()) {
                return new Data(null, string(object, "texture"), string(object, "player"));
            }
            if (!object.get("patterns").isJsonArray()) throw new ProtocolError("invalid_data", "Field patterns must be a list.");
            List<List<String>> patterns = new ArrayList<>();
            for (JsonElement entry : object.getAsJsonArray("patterns")) {
                if (!entry.isJsonArray()) throw new ProtocolError("invalid_data", "Field patterns takes [pattern, color] pairs.");
                JsonArray pair = entry.getAsJsonArray();
                if (pair.size() != 2 || !pair.get(0).isJsonPrimitive() || !pair.get(1).isJsonPrimitive()) {
                    throw new ProtocolError("invalid_data", "Field patterns takes [pattern, color] pairs.");
                }
                patterns.add(List.of(pair.get(0).getAsString(), pair.get(1).getAsString()));
            }
            return new Data(List.copyOf(patterns), null, null);
        }

        private static String string(JsonObject object, String key) {
            JsonElement value = object.get(key);
            if (value == null || value.isJsonNull()) return null;
            if (!value.isJsonPrimitive()) throw new ProtocolError("invalid_data", "Field " + key + " must be a string.");
            return value.getAsString();
        }
    }
}
