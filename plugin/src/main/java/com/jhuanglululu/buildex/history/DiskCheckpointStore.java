package com.jhuanglululu.buildex.history;

import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import com.jhuanglululu.buildex.protocol.Json;
import com.jhuanglululu.buildex.protocol.ProtocolError;
import com.jhuanglululu.buildex.world.Change;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.DirectoryStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;
import java.util.function.BiConsumer;
import java.util.function.Function;
import java.util.regex.Matcher;
import java.util.zip.Deflater;
import java.util.zip.DeflaterOutputStream;
import java.util.zip.InflaterInputStream;

/**
 * One branch's log on disk, one file per checkpoint, {@code cp-N.bxh}:
 *
 * <pre>
 * "BXH1"
 * i32 header length, header: UTF-8 JSON {"checkpoint": {...}, "changes": count}
 * i64 body length, body: zlib-deflated change list
 * 32 bytes: SHA-256 of everything before
 * </pre>
 *
 * The change list is {@code i32 state count}, each state as {@code writeUTF}, {@code i32 change
 * count}, then per change {@code i32 x, y, z, before index, after index} and the before and after
 * block-entity data, each {@code i32 length} ({@code -1} for none) and its bytes. Numbers are
 * big-endian. At open only headers are read and file lengths checked; the hash is checked when
 * the changes are loaded. A file that cannot be read is renamed to {@code .damaged} and left out.
 */
final class DiskCheckpointStore implements CheckpointStore {
    private static final byte[] MAGIC = "BXH1".getBytes(StandardCharsets.US_ASCII);
    private static final int MAX_HEADER = 1 << 20;
    private final Path folder;
    private final DiskHistory.Counter counter;
    private final int keep;
    private final BiConsumer<String, Throwable> warn;
    /** By cp number, oldest first. A null file is a checkpoint that could not be saved, held in memory. */
    private final TreeMap<Long, Entry> log = new TreeMap<>();
    private final Map<String, Long> byRequest = new HashMap<>();
    /** The change list loaded last, since paging a diff loads the same one again. */
    private String cachedId;
    private List<Change> cached;

    private record Entry(Checkpoint checkpoint, Path file, List<Change> unsaved) {}

    DiskCheckpointStore(Path folder, DiskHistory.Counter counter, int keep, BiConsumer<String, Throwable> warn) {
        this.folder = folder;
        this.counter = counter;
        this.keep = keep;
        this.warn = warn;
        open();
    }

    private void open() {
        if (!Files.isDirectory(folder)) return;
        try (DirectoryStream<Path> files = Files.newDirectoryStream(folder)) {
            for (Path file : files) {
                String name = file.getFileName().toString();
                if (name.endsWith(".tmp")) {
                    // A write that never finished; its checkpoint was never in the log.
                    Files.deleteIfExists(file);
                    continue;
                }
                Matcher match = DiskHistory.FILE.matcher(name);
                if (!match.matches() || match.group(2) != null) continue;
                long number = Long.parseLong(match.group(1));
                try {
                    Checkpoint checkpoint = readHeader(file);
                    if (!checkpoint.id().equals("cp-" + number)) throw new IOException("its id is " + checkpoint.id());
                    log.put(number, new Entry(checkpoint, file, null));
                    byRequest.put(checkpoint.request_id(), number);
                } catch (IOException | RuntimeException damaged) {
                    setAside(file, damaged);
                }
            }
        } catch (IOException unreadable) {
            warn.accept("Could not read the history folder " + folder, unreadable);
        }
        trim();
    }

    private void setAside(Path file, Throwable cause) {
        warn.accept("Set aside the damaged checkpoint file " + file, cause);
        try {
            Files.move(file, file.resolveSibling(file.getFileName() + ".damaged"));
        } catch (IOException ignored) {
            // Left in place; it is set aside again at the next start.
        }
    }

    private static Checkpoint readHeader(Path file) throws IOException {
        long size = Files.size(file);
        try (DataInputStream in = new DataInputStream(new java.io.BufferedInputStream(Files.newInputStream(file)))) {
            if (!Arrays.equals(in.readNBytes(4), MAGIC)) throw new IOException("not a checkpoint file");
            int headerLength = in.readInt();
            if (headerLength < 2 || headerLength > MAX_HEADER) throw new IOException("bad header length");
            byte[] header = in.readNBytes(headerLength);
            if (header.length != headerLength) throw new IOException("truncated header");
            long bodyLength = in.readLong();
            if (bodyLength < 0 || size != 4L + 4 + headerLength + 8 + bodyLength + 32) throw new IOException("truncated");
            JsonObject parsed = JsonParser.parseString(new String(header, StandardCharsets.UTF_8)).getAsJsonObject();
            return Json.GSON.fromJson(parsed.get("checkpoint"), Checkpoint.class);
        }
    }

    @Override public synchronized Checkpoint find(String requestId) {
        Long number = byRequest.get(requestId);
        return number == null ? null : log.get(number).checkpoint();
    }

    @Override public synchronized Checkpoint add(Function<String, Checkpoint> create, List<Change> changes) {
        long number;
        try {
            number = counter.next();
        } catch (IOException failure) {
            throw new IllegalStateException("The checkpoint counter could not be saved", failure);
        }
        Checkpoint checkpoint = create.apply("cp-" + number);
        Path file = folder.resolve("cp-" + number + ".bxh");
        Entry entry;
        try {
            DiskHistory.writeAtomically(file, encode(checkpoint, changes));
            entry = new Entry(checkpoint, file, null);
        } catch (IOException failure) {
            // The world already holds the edit, so its checkpoint stays in the log until the server stops.
            warn.accept("Could not save " + checkpoint.id() + "; it can be undone until the server stops", failure);
            entry = new Entry(checkpoint, null, List.copyOf(changes));
        }
        log.put(number, entry);
        byRequest.put(checkpoint.request_id(), number);
        trim();
        return checkpoint;
    }

    private void trim() {
        while (log.size() > keep) remove(log.firstEntry().getValue().checkpoint().id());
    }

    @Override public synchronized List<Checkpoint> checkpoints() {
        List<Checkpoint> newestFirst = new ArrayList<>(log.size());
        for (Entry entry : log.descendingMap().values()) newestFirst.add(entry.checkpoint());
        return newestFirst;
    }

    @Override public synchronized List<Change> changes(String id) {
        Entry entry = entry(id);
        if (entry == null) return null;
        if (entry.unsaved() != null) return entry.unsaved();
        if (id.equals(cachedId)) return cached;
        try {
            List<Change> changes = decode(Files.readAllBytes(entry.file()));
            cachedId = id;
            cached = changes;
            return changes;
        } catch (IOException | RuntimeException damaged) {
            warn.accept("Could not read the changes of " + id + " from " + entry.file(), damaged);
            throw new ProtocolError("history_damaged", "The stored changes of " + id
                    + " cannot be read; it cannot be diffed or undone. See the server log.");
        }
    }

    @Override public synchronized void remove(String id) {
        Entry entry = entry(id);
        if (entry == null) return;
        log.remove(number(id));
        byRequest.remove(entry.checkpoint().request_id());
        if (id.equals(cachedId)) {
            cachedId = null;
            cached = null;
        }
        if (entry.file() == null) return;
        try {
            Files.deleteIfExists(entry.file());
            DiskHistory.syncFolder(folder);
        } catch (IOException failure) {
            warn.accept("Could not delete " + entry.file() + "; it returns to the log at the next start", failure);
        }
    }

    private Entry entry(String id) {
        long number = number(id);
        return number < 0 ? null : log.get(number);
    }

    private static long number(String id) {
        if (id == null || !id.matches("cp-\\d{1,18}")) return -1;
        return Long.parseLong(id.substring(3));
    }

    static byte[] encode(Checkpoint checkpoint, List<Change> changes) throws IOException {
        JsonObject header = new JsonObject();
        header.add("checkpoint", Json.GSON.toJsonTree(checkpoint));
        header.addProperty("changes", changes.size());
        byte[] headerBytes = Json.GSON.toJson(header).getBytes(StandardCharsets.UTF_8);
        ByteArrayOutputStream body = new ByteArrayOutputStream();
        try (DataOutputStream out = new DataOutputStream(new DeflaterOutputStream(body, new Deflater(Deflater.BEST_SPEED), 1 << 16))) {
            Map<String, Integer> states = new HashMap<>();
            List<String> order = new ArrayList<>();
            for (Change change : changes) {
                for (String state : List.of(change.before(), change.after())) {
                    if (states.putIfAbsent(state, order.size()) == null) order.add(state);
                }
            }
            out.writeInt(order.size());
            for (String state : order) out.writeUTF(state);
            out.writeInt(changes.size());
            for (Change change : changes) {
                out.writeInt(change.x());
                out.writeInt(change.y());
                out.writeInt(change.z());
                out.writeInt(states.get(change.before()));
                out.writeInt(states.get(change.after()));
                bytes(out, change.beforeEntity());
                bytes(out, change.afterEntity());
            }
        }
        ByteArrayOutputStream file = new ByteArrayOutputStream(headerBytes.length + body.size() + 64);
        DataOutputStream out = new DataOutputStream(file);
        out.write(MAGIC);
        out.writeInt(headerBytes.length);
        out.write(headerBytes);
        out.writeLong(body.size());
        body.writeTo(out);
        out.write(sha256(file.toByteArray(), file.size()));
        return file.toByteArray();
    }

    private static void bytes(DataOutputStream out, byte[] value) throws IOException {
        if (value == null) {
            out.writeInt(-1);
            return;
        }
        out.writeInt(value.length);
        out.write(value);
    }

    static List<Change> decode(byte[] file) throws IOException {
        if (file.length < 48 || !Arrays.equals(sha256(file, file.length - 32), Arrays.copyOfRange(file, file.length - 32, file.length))) {
            throw new IOException("the hash does not match");
        }
        DataInputStream head = new DataInputStream(new ByteArrayInputStream(file));
        head.skipNBytes(4);
        head.skipNBytes(head.readInt());
        long bodyLength = head.readLong();
        int bodyStart = file.length - 32 - (int) bodyLength;
        InputStream body = new InflaterInputStream(new ByteArrayInputStream(file, bodyStart, (int) bodyLength), new java.util.zip.Inflater(), 1 << 16);
        try (DataInputStream in = new DataInputStream(new java.io.BufferedInputStream(body, 1 << 16))) {
            int stateCount = in.readInt();
            String[] states = new String[stateCount];
            for (int i = 0; i < stateCount; i++) states[i] = in.readUTF();
            int count = in.readInt();
            List<Change> changes = new ArrayList<>(count);
            for (int i = 0; i < count; i++) {
                int x = in.readInt(), y = in.readInt(), z = in.readInt();
                String before = states[in.readInt()], after = states[in.readInt()];
                changes.add(new Change(x, y, z, before, after, readBytes(in), readBytes(in)));
            }
            return changes;
        }
    }

    private static byte[] readBytes(DataInputStream in) throws IOException {
        int length = in.readInt();
        if (length < 0) return null;
        byte[] value = in.readNBytes(length);
        if (value.length != length) throw new IOException("truncated data");
        return value;
    }

    private static byte[] sha256(byte[] bytes, int length) {
        try {
            MessageDigest digest = MessageDigest.getInstance("SHA-256");
            digest.update(bytes, 0, length);
            return digest.digest();
        } catch (NoSuchAlgorithmException impossible) {
            throw new IllegalStateException(impossible);
        }
    }
}
