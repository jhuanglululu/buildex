package com.jhuanglululu.buildex.worktree;

import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import com.jhuanglululu.buildex.world.Block;
import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;

/**
 * One overlay cell: the block the worktree shows there, and its base, the block {@code main}
 * held when the worktree first wrote the cell.
 */
public record Entry(Block block, Block base) {
    /**
     * {@code state UTF, data, base state UTF, base data}, where data is {@code i32} byte length
     * ({@code -1} for none) and UTF-8 JSON.
     */
    void write(DataOutputStream out) throws IOException {
        out.writeUTF(block.state());
        data(out, block.data());
        out.writeUTF(base.state());
        data(out, base.data());
    }

    static Entry read(DataInputStream in) throws IOException {
        Block block = new Block(in.readUTF(), data(in));
        return new Entry(block, new Block(in.readUTF(), data(in)));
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
