package com.jhuanglululu.buildex.paper;

import com.jhuanglululu.buildex.protocol.ProtocolError;

import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.util.ArrayList;
import java.util.Base64;
import java.util.List;
import java.util.Locale;
import java.util.Optional;
import org.bukkit.inventory.ItemStack;
import org.bukkit.inventory.meta.MapMeta;
import org.bukkit.map.MapView;

/** Copies only the vanilla pixels and visible decorations of an already-existing map. */
final class ClientMapData {
    record Contents(int mapId, String colors, List<Decoration> decorations) {}
    record Decoration(String type, int x, int y, int rotation, String name, boolean renderOnFrame) {}

    private static ClientMapData adapter;
    private final Field worldMap;
    private final Field colors;
    private final Method decorations;
    private final Method sprite;
    private final Method x;
    private final Method y;
    private final Method rotation;
    private final Method name;
    private final Method renderOnFrame;
    private final Method asAdventure;
    private final Method asJson;

    private ClientMapData() {
        try {
            Class<?> data = Class.forName("net.minecraft.world.level.saveddata.maps.MapItemSavedData");
            Class<?> decoration = Class.forName("net.minecraft.world.level.saveddata.maps.MapDecoration");
            Class<?> adventure = Class.forName("io.papermc.paper.adventure.PaperAdventure");
            worldMap = Class.forName("org.bukkit.craftbukkit.map.CraftMapView").getDeclaredField("worldMap");
            worldMap.setAccessible(true);
            colors = data.getField("colors");
            decorations = data.getMethod("getDecorations");
            sprite = decoration.getMethod("getSpriteLocation");
            x = decoration.getMethod("x");
            y = decoration.getMethod("y");
            rotation = decoration.getMethod("rot");
            name = decoration.getMethod("name");
            renderOnFrame = decoration.getMethod("renderOnFrame");
            asAdventure = adventure.getMethod("asAdventure", Class.forName("net.minecraft.network.chat.Component"));
            asJson = adventure.getMethod("asJsonString", net.kyori.adventure.text.Component.class, Locale.class);
        } catch (ReflectiveOperationException exception) {
            throw new IllegalStateException("This Paper build lacks the fields map pixels are read from", exception);
        }
    }

    /** Called only during main-thread capture of equipment, item displays or item frames. */
    static Contents capture(ItemStack item) {
        if (!(item.getItemMeta() instanceof MapMeta meta) || !meta.hasMapView()) return null;
        MapView view = meta.getMapView();
        if (view == null) return null;
        // Custom canvases can depend on the viewing player. Never invoke plugin renderers or
        // misrepresent their private/player-specific result as a universal vanilla map.
        if (view.getRenderers().size() != 1 || !view.getRenderers().getFirst().getClass().getName()
                .equals("org.bukkit.craftbukkit.map.CraftMapRenderer")) return null;
        if (adapter == null) adapter = new ClientMapData();
        return adapter.capture(view);
    }

    private Contents capture(MapView view) {
        try {
            Object saved = worldMap.get(view);
            byte[] pixels = (byte[]) colors.get(saved);
            if (pixels.length != 128 * 128) throw new ProtocolError("limit_exceeded", "A map in the box has more data than a capture carries.");
            List<Decoration> result = new ArrayList<>();
            int textChars = 0;
            for (Object decoration : (Iterable<?>) decorations.invoke(saved)) {
                if (result.size() >= 256) throw new ProtocolError("limit_exceeded", "A map in the box has more data than a capture carries.");
                String type = sprite.invoke(decoration).toString();
                Optional<?> label = (Optional<?>) name.invoke(decoration);
                String text = label.isEmpty() ? null
                        : (String) asJson.invoke(null, asAdventure.invoke(null, label.get()), Locale.ROOT);
                textChars += text == null ? 0 : text.length();
                if (type.length() > 1024 || (text != null && text.length() > 2048) || textChars > 16_384) {
                    throw new ProtocolError("limit_exceeded", "A map in the box has more data than a capture carries.");
                }
                result.add(new Decoration(type, (byte) x.invoke(decoration), (byte) y.invoke(decoration),
                        (byte) rotation.invoke(decoration), text, (boolean) renderOnFrame.invoke(decoration)));
            }
            return new Contents(view.getId(), Base64.getEncoder().encodeToString(pixels), List.copyOf(result));
        } catch (ReflectiveOperationException exception) {
            throw new IllegalStateException("Reading map pixels failed", exception);
        }
    }
}
