package com.jhuanglululu.buildex.worktree;

import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import com.jhuanglululu.buildex.world.Block;
import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;

/**
 * One overlay cell: the block the worktree shows there, and its base, the block {@code main} is
 * expected to hold: the one it held when the worktree first wrote the cell, or the one the last
 * merge left there. {@code original} is the block {@code main} held before the first merge wrote
 * the cell, or null when no merge did.
 */
public record Entry(Block block, Block base, Block original) {
    /** An entry no merge has written to {@code main}. */
    public Entry(Block block, Block base) {
        this(block, base, null);
    }

    /** The entry after a merge, or its redo, wrote {@code onMain} over the base. */
    Entry merged(Block onMain) {
        return new Entry(block, onMain, original == null ? base : original);
    }

    /** The entry after undoing a merge put {@code onMain} back. */
    Entry unmerged(Block onMain) {
        return new Entry(block, onMain, onMain.equals(original) ? null : original);
    }

    /** Writes {@code entry}, or null for none: a byte 0, 1 or 2 for none, without and with an original, then its blocks. */
    static void write(DataOutputStream out, Entry entry) throws IOException {
        if (entry == null) {
            out.writeByte(0);
            return;
        }
        out.writeByte(entry.original == null ? 1 : 2);
        write(out, entry.block);
        write(out, entry.base);
        if (entry.original != null)
            write(out, entry.original);
    }

    /** What {@link #write(DataOutputStream, Entry)} wrote. */
    static Entry read(DataInputStream in) throws IOException {
        byte kind = in.readByte();
        if (kind == 0)
            return null;
        if (kind != 1 && kind != 2)
            throw new IOException("unknown entry kind " + kind);
        Block block = block(in), base = block(in);
        return new Entry(block, base, kind == 2 ? block(in) : null);
    }

    /** An entry as snapshots held it before merges moved bases: the block and the base, with no byte before. */
    static Entry readOld(DataInputStream in) throws IOException {
        Block block = block(in);
        return new Entry(block, block(in));
    }

    /** {@code state UTF, data}, where data is {@code i32} byte length ({@code -1} for none) and UTF-8 JSON. */
    private static void write(DataOutputStream out, Block block) throws IOException {
        out.writeUTF(block.state());
        data(out, block.data());
    }

    private static Block block(DataInputStream in) throws IOException {
        return new Block(in.readUTF(), data(in));
    }

    private static void data(DataOutputStream out, JsonObject data) throws IOException {
        if (data == null) {
            out.writeInt(-1);
            return;
        }
        byte[] bytes = data.toString().getBytes(StandardCharsets.UTF_8);
        out.writeInt(bytes.length);
        out.write(bytes);
    }

    private static JsonObject data(DataInputStream in) throws IOException {
        int length = in.readInt();
        if (length < 0)
            return null;
        byte[] bytes = in.readNBytes(length);
        if (bytes.length != length)
            throw new IOException("truncated data");
        return JsonParser.parseString(new String(bytes, StandardCharsets.UTF_8)).getAsJsonObject();
    }
}
