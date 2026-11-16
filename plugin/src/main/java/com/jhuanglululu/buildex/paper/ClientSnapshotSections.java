package com.jhuanglululu.buildex.paper;

import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.util.IdentityHashMap;
import org.bukkit.ChunkSnapshot;
import org.bukkit.block.data.BlockData;

/** Reads only Paper's deep-copied palettes, never a live chunk or level. */
final class ClientSnapshotSections {
    private final Field blockIds;
    private final Field minHeight;
    private final Field data;
    private final Method storage;
    private final Method palette;
    private final Method unpack;
    private final Method valueFor;
    private final Method asBlockData;
    private final Method storageSize;
    private final IdentityHashMap<Object, String> names = new IdentityHashMap<>();

    ClientSnapshotSections() {
        try {
            Class<?> snapshot = Class.forName("org.bukkit.craftbukkit.CraftChunkSnapshot");
            blockIds = snapshot.getDeclaredField("blockIds");
            minHeight = snapshot.getDeclaredField("minHeight");
            if (!blockIds.trySetAccessible() || !minHeight.trySetAccessible()) throw new IllegalAccessException();
            data = Class.forName("net.minecraft.world.level.chunk.PalettedContainer").getField("data");
            Class<?> sectionData = Class.forName("net.minecraft.world.level.chunk.PalettedContainer$Data");
            storage = sectionData.getMethod("storage");
            palette = sectionData.getMethod("palette");
            unpack = Class.forName("net.minecraft.util.BitStorage").getMethod("unpack", int[].class);
            storageSize = Class.forName("net.minecraft.util.BitStorage").getMethod("getSize");
            valueFor = Class.forName("net.minecraft.world.level.chunk.Palette").getMethod("valueFor", int.class);
            asBlockData = Class.forName("net.minecraft.world.level.block.state.BlockState").getMethod("asBlockData");
        } catch (ReflectiveOperationException exception) {
            throw new IllegalStateException("Chunk snapshot palettes are not readable on this server", exception);
        }
    }

    /** One chunk section's palette and its 4096 palette ids, read without changing anything; safe on any thread. */
    @SuppressWarnings("ArrayRecordComponent") // Transport only; no equality is taken.
    record RawSection(Object palette, int[] ids) {}

    RawSection raw(ChunkSnapshot snapshot, int sectionY) {
        try {
            Object[] sections = (Object[]) blockIds.get(snapshot);
            int index = sectionY - (minHeight.getInt(snapshot) >> 4);
            if (index < 0 || index >= sections.length) throw new IllegalStateException("Section " + sectionY + " is not in the snapshot");
            Object sectionData = data.get(sections[index]);
            Object bits = storage.invoke(sectionData);
            if ((int) storageSize.invoke(bits) != 4096) throw new IllegalStateException("Section storage is not 4096 cells");
            int[] ids = new int[4096];
            unpack.invoke(bits, (Object) ids);
            return new RawSection(palette.invoke(sectionData), ids);
        } catch (ReflectiveOperationException exception) {
            throw new IllegalStateException("Chunk snapshot section is not readable", exception);
        }
    }

    /** The block state behind a palette id; safe on any thread. */
    Object state(RawSection section, int id) {
        try {
            if (id < 0) throw new IllegalStateException("Negative palette id");
            return valueFor.invoke(section.palette(), id);
        } catch (ReflectiveOperationException exception) {
            throw new IllegalStateException("Chunk snapshot palette is not readable", exception);
        }
    }

    /** A state's full string as Paper writes it, read once per state; one thread at a time. */
    String name(Object state) {
        try {
            String name = names.get(state);
            if (name == null) {
                name = ((BlockData) asBlockData.invoke(state)).getAsString();
                names.put(state, name);
            }
            return name;
        } catch (ReflectiveOperationException exception) {
            throw new IllegalStateException("Block state is not readable", exception);
        }
    }
}
