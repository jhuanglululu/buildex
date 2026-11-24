package com.jhuanglululu.buildex.paper;

import com.jhuanglululu.buildex.world.Block;
import java.lang.reflect.Array;
import java.lang.reflect.Constructor;
import java.lang.reflect.Field;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import org.bukkit.Bukkit;
import org.bukkit.Location;
import org.bukkit.World;
import org.bukkit.block.BlockState;
import org.bukkit.block.TileState;
import org.bukkit.entity.Player;

/**
 * Blocks sent to one player's client and to no one else, without touching the world: whole
 * sections in one packet each, and block entities made outside the world. Packets go through the
 * player's own connection, so they keep their order with the server's packets, also behind a
 * chunk that is still being prepared. Everything but {@link #stateId} runs on the server thread.
 */
public final class ClientBlocks {
    private final Method handle;
    private final Field connection;
    private final Method send;
    private final Method sectionPos;
    private final Constructor<?> shortSet;
    private final Constructor<?> sectionPacket;
    private final Method stateById;
    private final Method idOf;
    private final Method nmsState;
    private final Method hasBlockEntity;
    private final Class<?> nmsStateClass;
    /** Null when this Paper build lacks what block entities are made with; blocks are then sent without their data. */
    private final BlockEntityVisuals visuals;
    private final boolean fawe;
    private final Map<String, Integer> ids = new ConcurrentHashMap<>();

    /** Throws {@link IllegalStateException} when this Paper build lacks what the packets are made of. */
    public ClientBlocks(boolean fawe) {
        this.fawe = fawe;
        try {
            Class<?> craftPlayer = Class.forName("org.bukkit.craftbukkit.entity.CraftPlayer");
            handle = craftPlayer.getMethod("getHandle");
            Class<?> serverPlayer = Class.forName("net.minecraft.server.level.ServerPlayer");
            connection = serverPlayer.getField("connection");
            Class<?> packet = Class.forName("net.minecraft.network.protocol.Packet");
            send = Class.forName("net.minecraft.server.network.ServerGamePacketListenerImpl").getMethod("send", packet);
            Class<?> section = Class.forName("net.minecraft.core.SectionPos");
            sectionPos = section.getMethod("of", int.class, int.class, int.class);
            Class<?> shorts = Class.forName("it.unimi.dsi.fastutil.shorts.ShortSet");
            shortSet = Class.forName("it.unimi.dsi.fastutil.shorts.ShortArraySet").getConstructor(short[].class, int.class);
            nmsStateClass = Class.forName("net.minecraft.world.level.block.state.BlockState");
            Class<?> states = nmsStateClass.arrayType();
            sectionPacket = Class.forName("net.minecraft.network.protocol.game.ClientboundSectionBlocksUpdatePacket")
                    .getConstructor(section, shorts, states);
            Class<?> block = Class.forName("net.minecraft.world.level.block.Block");
            stateById = block.getMethod("stateById", int.class);
            idOf = block.getMethod("getId", nmsStateClass);
            nmsState = Class.forName("org.bukkit.craftbukkit.block.data.CraftBlockData").getMethod("getState");
            hasBlockEntity = nmsStateClass.getMethod("hasBlockEntity");
        } catch (ReflectiveOperationException exception) {
            throw new IllegalStateException("This Paper build lacks the block packets viewing sends", exception);
        }
        BlockEntityVisuals made;
        try {
            made = new BlockEntityVisuals();
        } catch (IllegalStateException missing) {
            made = null;
        }
        visuals = made;
    }

    /** Whether block entities can be shown; without it signs, banners and heads show without their data. */
    public boolean showsBlockEntities() { return visuals != null; }

    /** The client's id of a full block state, or -1 for a state this server does not know. Any thread. */
    public int stateId(String state) {
        return ids.computeIfAbsent(state, key -> {
            try {
                return (int) idOf.invoke(null, nmsState.invoke(Bukkit.createBlockData(key)));
            } catch (IllegalArgumentException unknown) {
                return -1;
            } catch (ReflectiveOperationException exception) {
                throw new IllegalStateException("Reading a block state's id failed", exception);
            }
        });
    }

    /** The id of the block the world holds at a cell, in a loaded chunk. */
    public int realStateId(World world, int x, int y, int z) {
        try {
            return (int) idOf.invoke(null, nmsState.invoke(world.getBlockData(x, y, z)));
        } catch (ReflectiveOperationException exception) {
            throw new IllegalStateException("Reading a block's id failed", exception);
        }
    }

    /**
     * Sends {@code count} cells of section {@code (sx, sy, sz)} as one packet: cell indexes
     * {@code y << 8 | z << 4 | x} inside the section, each with its state id. No index twice.
     */
    public void sendSection(Player player, int sx, int sy, int sz, short[] cells, int[] stateIds, int count) {
        if (count == 0) return;
        try {
            short[] positions = new short[count];
            Object states = Array.newInstance(nmsStateClass, count);
            for (int i = 0; i < count; i++) {
                int cell = cells[i];
                // The packet orders a position x, z, y.
                positions[i] = (short) ((cell & 15) << 8 | ((cell >> 4) & 15) << 4 | (cell >> 8));
                Array.set(states, i, stateById.invoke(null, stateIds[i]));
            }
            Object packet = sectionPacket.newInstance(sectionPos.invoke(null, sx, sy, sz), shortSet.newInstance(positions, count), states);
            Object listener = connection.get(handle.invoke(player));
            if (listener != null) send.invoke(listener, packet);
        } catch (InvocationTargetException failure) {
            throw new IllegalStateException("Sending blocks failed", failure.getCause());
        } catch (ReflectiveOperationException exception) {
            throw new IllegalStateException("Sending blocks failed", exception);
        }
    }

    /** Whether a block of this state has a block entity whose data the client is sent. */
    public boolean hasBlockEntity(String state) { return visuals != null && visuals.hasBlockEntity(state); }

    /** Whether the world's block at a cell, in a loaded chunk, has a block entity. */
    public boolean realHasBlockEntity(World world, int x, int y, int z) {
        try {
            return (boolean) hasBlockEntity.invoke(nmsState.invoke(world.getBlockData(x, y, z)));
        } catch (ReflectiveOperationException exception) {
            throw new IllegalStateException("Reading a block failed", exception);
        }
    }

    /**
     * The block entity of {@code block} made outside the world from its state and written data,
     * as it is right after being placed; null when the block has none or it cannot be made.
     */
    public TileState overlayEntity(Block block) {
        if (!hasBlockEntity(block.state())) return null;
        String snbt = fawe ? FaweEdits.snbt(block.state(), block.data()) : null;
        BlockState made = visuals.detached(block.state(), snbt);
        return made instanceof TileState tile ? tile : null;
    }

    /** The block entity the world holds at a cell, or null. */
    public static TileState realEntity(World world, int x, int y, int z) {
        return world.getBlockAt(x, y, z).getState(false) instanceof TileState tile ? tile : null;
    }

    public static void sendEntity(Player player, World world, int x, int y, int z, TileState tile) {
        player.sendBlockUpdate(new Location(world, x, y, z), tile);
    }
}
