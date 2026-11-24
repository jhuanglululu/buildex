package com.jhuanglululu.buildex.view;

import com.github.retrooper.packetevents.PacketEvents;
import com.github.retrooper.packetevents.event.PacketListener;
import com.github.retrooper.packetevents.event.PacketListenerCommon;
import com.github.retrooper.packetevents.event.PacketListenerPriority;
import com.github.retrooper.packetevents.event.PacketSendEvent;
import com.github.retrooper.packetevents.netty.buffer.ByteBufHelper;
import com.github.retrooper.packetevents.protocol.packettype.PacketType;
import com.github.retrooper.packetevents.protocol.packettype.PacketTypeCommon;
import com.github.retrooper.packetevents.util.Vector3i;
import com.github.retrooper.packetevents.wrapper.play.server.WrapperPlayServerBlockChange;
import com.github.retrooper.packetevents.wrapper.play.server.WrapperPlayServerMultiBlockChange;
import org.bukkit.entity.Player;

/**
 * Rewrites the block packets the server sends a viewer, on the connection's thread, so the
 * client keeps showing the worktree at its cells: block changes there carry the worktree's
 * state, and the world's block entity data and block actions there are dropped. Chunks are not
 * rewritten; {@link Views} sends a chunk's cells right after it, and again on the next tick when
 * a chunk is sent outside the usual loading. The only class that uses PacketEvents, so the plugin
 * loads without it.
 */
final class ViewPackets implements PacketListener {
    private final Views views;

    private ViewPackets(Views views) { this.views = views; }

    /** Starts rewriting; the result stops it. */
    static Runnable start(Views views) {
        PacketListenerCommon registered = PacketEvents.getAPI().getEventManager()
                .registerListener(new ViewPackets(views), PacketListenerPriority.NORMAL);
        return () -> PacketEvents.getAPI().getEventManager().unregisterListener(registered);
    }

    @Override
    public void onPacketSend(PacketSendEvent event) {
        PacketTypeCommon type = event.getPacketType();
        if (type != PacketType.Play.Server.BLOCK_CHANGE && type != PacketType.Play.Server.MULTI_BLOCK_CHANGE
                && type != PacketType.Play.Server.BLOCK_ENTITY_DATA && type != PacketType.Play.Server.BLOCK_ACTION
                && type != PacketType.Play.Server.CHUNK_DATA) return;
        if (!(event.getPlayer() instanceof Player player)) return;
        Views.View view = views.viewing(player.getUniqueId());
        // During a world change the packets of the new world are left alone.
        if (view == null || !player.getWorld().getUID().equals(view.world)) return;
        ShownCells cells = view.cells();
        // Positions are read from the buffer directly and a wrapper is made only where a packet may
        // change, because PacketEvents encodes again every packet a wrapper has read.
        if (type == PacketType.Play.Server.CHUNK_DATA) {
            Object buffer = event.getByteBuf();
            int start = ByteBufHelper.readerIndex(buffer);
            int cx = ByteBufHelper.readInt(buffer), cz = ByteBufHelper.readInt(buffer);
            ByteBufHelper.readerIndex(buffer, start);
            // A chunk sent again outside the usual loading, as FAWE does after an edit.
            if (!cells.chunk(cx, cz, view.minSy, view.maxSy).isEmpty()) views.chunkResent(player.getUniqueId(), cx, cz);
        } else if (type == PacketType.Play.Server.BLOCK_CHANGE) {
            Vector3i at = position(event);
            int id = cells.id(at.getX(), at.getY(), at.getZ());
            if (id < 0) return;
            WrapperPlayServerBlockChange packet = new WrapperPlayServerBlockChange(event);
            if (id != packet.getBlockId()) {
                packet.setBlockID(id);
                event.markForReEncode(true);
            }
        } else if (type == PacketType.Play.Server.MULTI_BLOCK_CHANGE) {
            Object buffer = event.getByteBuf();
            int start = ByteBufHelper.readerIndex(buffer);
            long section = ByteBufHelper.readLong(buffer);
            ByteBufHelper.readerIndex(buffer, start);
            ShownCells.Section shown = cells.section((int) (section >> 42), (int) (section << 44 >> 44), (int) (section << 22 >> 42));
            if (shown == null) return;
            WrapperPlayServerMultiBlockChange packet = new WrapperPlayServerMultiBlockChange(event);
            boolean changed = false;
            for (WrapperPlayServerMultiBlockChange.EncodedBlock block : packet.getBlocks()) {
                int id = shown.idAt(ShownCells.index(block.getX(), block.getY(), block.getZ()));
                if (id >= 0 && id != block.getBlockId()) {
                    block.setBlockId(id);
                    changed = true;
                }
            }
            if (changed) event.markForReEncode(true);
        } else if (type == PacketType.Play.Server.BLOCK_ENTITY_DATA) {
            Vector3i at = position(event);
            if (cells.id(at.getX(), at.getY(), at.getZ()) >= 0 && !view.ownEntity(at.getX(), at.getY(), at.getZ())) {
                event.setCancelled(true);
            }
        } else {
            Vector3i at = position(event);
            if (cells.id(at.getX(), at.getY(), at.getZ()) >= 0) event.setCancelled(true);
        }
    }

    /** The block position a packet starts with. */
    private static Vector3i position(PacketSendEvent event) {
        Object buffer = event.getByteBuf();
        int start = ByteBufHelper.readerIndex(buffer);
        long packed = ByteBufHelper.readLong(buffer);
        ByteBufHelper.readerIndex(buffer, start);
        return new Vector3i(packed, event.getServerVersion());
    }
}
