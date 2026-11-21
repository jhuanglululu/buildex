package com.jhuanglululu.buildex.history;

import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import com.jhuanglululu.buildex.protocol.Json;
import com.jhuanglululu.buildex.protocol.ProtocolError;
import com.jhuanglululu.buildex.world.Change;
import java.io.BufferedInputStream;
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
import java.util.zip.Inflater;
import java.util.zip.InflaterInputStream;

/**
 * One branch's checkpoints on disk: the log as {@code cp-N.bxh} files in the branch folder, and
 * the undone checkpoints that can be redone in its {@code undone} folder. Each file is:
 *
 * <pre>
 * "BXH1"
 * i32 header length, header: UTF-8 JSON {"checkpoint": {...}, "changes": count, "undone": bool}
 * i64 body length, body: zlib-deflated change list
 * 32 bytes: SHA-256 of everything before
 * </pre>
 *
 * The change list is {@code i32 state count}, each state as {@code writeUTF}, {@code i32 change
 * count}, then per change {@code i32 x, y, z, before index, after index} and the before and after
 * block-entity data, each {@code i32 length} ({@code -1} for none) and its bytes. An undone
 * checkpoint's file then has, per change, what the undo found there: {@code i32 state index}
 * ({@code -1} where the undo wrote nothing) and, unless -1, the block-entity data in the same
 * form. Numbers are big-endian. At open only headers are read and file lengths checked; the
 * hash is checked when the changes are loaded. A file that cannot be read is renamed to
 * {@code .damaged} and left out.
 *
 * <p>Undone checkpoints are always newer than every checkpoint in the log, and the most recently
 * undone has the lowest number. One found at open that is not newer than the log is left over
 * from a crash and is deleted.
 */
final class DiskCheckpointStore implements CheckpointStore {
    private static final byte[] MAGIC = "BXH1".getBytes(StandardCharsets.US_ASCII);
    private static final int MAX_HEADER = 1 << 20;
    private final Path folder, undoneFolder;
    private final DiskHistory.Counter counter;
    private final int keep;
    private final BiConsumer<String, Throwable> warn;
    /** By cp number. */
    private final TreeMap<Long, Entry> log = new TreeMap<>(), undone = new TreeMap<>();
    private final Map<String, Long> byRequest = new HashMap<>();
    /** The entry loaded last, since paging a diff loads the same one again. */
    private Entry cachedEntry;
    private Stored cached;

    /** A null file is a checkpoint that could not be saved, held in {@code unsaved} until the server stops. */
    private record Entry(Checkpoint checkpoint, Path file, Stored unsaved) {}

    DiskCheckpointStore(Path folder, DiskHistory.Counter counter, int keep, BiConsumer<String, Throwable> warn) {
        this.folder = folder;
        this.undoneFolder = folder.resolve("undone");
        this.counter = counter;
        this.keep = keep;
        this.warn = warn;
        read(folder, log);
        read(undoneFolder, undone);
        long newest = log.isEmpty() ? 0 : log.lastKey();
        while (!undone.isEmpty() && undone.firstKey() <= newest) delete(undone.pollFirstEntry().getValue());
        while (log.size() > keep) delete(log.pollFirstEntry().getValue());
        while (undone.size() > keep) delete(undone.pollLastEntry().getValue());
        for (Map.Entry<Long, Entry> each : log.entrySet()) byRequest.put(each.getValue().checkpoint().request_id(), each.getKey());
    }

    private void read(Path from, Map<Long, Entry> into) {
        if (!Files.isDirectory(from)) return;
        try (DirectoryStream<Path> files = Files.newDirectoryStream(from)) {
            for (Path file : files) {
                String name = file.getFileName().toString();
                if (name.endsWith(".tmp")) {
                    // A write that never finished; what it held was never in effect.
                    Files.deleteIfExists(file);
                    continue;
                }
                Matcher match = DiskHistory.FILE.matcher(name);
                if (!match.matches() || match.group(2) != null) continue;
                long number = Long.parseLong(match.group(1));
                try {
                    Checkpoint checkpoint = readHeader(file);
                    if (!checkpoint.id().equals("cp-" + number)) throw new IOException("its id is " + checkpoint.id());
                    into.put(number, new Entry(checkpoint, file, null));
                } catch (IOException | RuntimeException damaged) {
                    setAside(file, damaged);
                }
            }
        } catch (IOException unreadable) {
            warn.accept("Could not read the history folder " + from, unreadable);
        }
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
        try (DataInputStream in = new DataInputStream(new BufferedInputStream(Files.newInputStream(file)))) {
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
        log.put(number, save(folder, checkpoint, new Stored(List.copyOf(changes), null)));
        byRequest.put(checkpoint.request_id(), number);
        // A new checkpoint ends redo; the undone ones are deleted only once it is saved.
        while (!undone.isEmpty()) delete(undone.pollFirstEntry().getValue());
        while (log.size() > keep) {
            Entry oldest = log.pollFirstEntry().getValue();
            byRequest.remove(oldest.checkpoint().request_id());
            delete(oldest);
        }
        return checkpoint;
    }

    /** Writes the checkpoint's file into {@code into}; on a failure keeps it in memory and says so. */
    private Entry save(Path into, Checkpoint checkpoint, Stored stored) {
        Path file = into.resolve(checkpoint.id() + ".bxh");
        try {
            DiskHistory.writeAtomically(file, encode(checkpoint, stored));
            return new Entry(checkpoint, file, null);
        } catch (IOException failure) {
            warn.accept("Could not save " + checkpoint.id() + "; it is kept until the server stops", failure);
            return new Entry(checkpoint, null, stored);
        }
    }

    private void delete(Entry entry) {
        if (entry.equals(cachedEntry)) {
            cachedEntry = null;
            cached = null;
        }
        if (entry.file() == null) return;
        try {
            Files.deleteIfExists(entry.file());
            DiskHistory.syncFolder(entry.file().getParent());
        } catch (IOException failure) {
            warn.accept("Could not delete " + entry.file() + "; it is deleted again at the next start", failure);
        }
    }

    @Override public synchronized List<Checkpoint> checkpoints() {
        List<Checkpoint> newestFirst = new ArrayList<>(log.size());
        for (Entry entry : log.descendingMap().values()) newestFirst.add(entry.checkpoint());
        return newestFirst;
    }

    @Override public synchronized List<Checkpoint> undone() {
        List<Checkpoint> mostRecentFirst = new ArrayList<>(undone.size());
        for (Entry entry : undone.values()) mostRecentFirst.add(entry.checkpoint());
        return mostRecentFirst;
    }

    @Override public synchronized List<Change> changes(String id) {
        Entry entry = log.get(number(id));
        return entry == null ? null : load(entry).changes();
    }

    @Override public synchronized Stored undoRecord(String id) {
        Entry entry = undone.get(number(id));
        return entry == null ? null : load(entry);
    }

    private Stored load(Entry entry) {
        if (entry.unsaved() != null) return entry.unsaved();
        if (entry.equals(cachedEntry)) return cached;
        String id = entry.checkpoint().id();
        try {
            Stored stored = decode(Files.readAllBytes(entry.file()));
            cachedEntry = entry;
            cached = stored;
            return stored;
        } catch (IOException | RuntimeException damaged) {
            warn.accept("Could not read the changes of " + id + " from " + entry.file(), damaged);
            throw new ProtocolError("history_damaged", "The stored changes of " + id
                    + " cannot be read; it cannot be diffed, undone or redone. See the server log.");
        }
    }

    /** The undone file is saved before the log file goes, so a crash between leaves the checkpoint in the log. */
    @Override public synchronized void markUndone(String id, List<Found> found) {
        long number = number(id);
        Entry entry = log.get(number);
        if (entry == null) return;
        Entry saved = save(undoneFolder, entry.checkpoint(), new Stored(load(entry).changes(), new ArrayList<>(found)));
        log.remove(number);
        byRequest.remove(entry.checkpoint().request_id());
        delete(entry);
        undone.put(number, saved);
    }

    /** The log file is saved before the undone file goes; at open a log file wins over an undone one. */
    @Override public synchronized void markRedone(String id, List<Change> changes) {
        long number = number(id);
        Entry entry = undone.get(number);
        if (entry == null) return;
        Entry saved = save(folder, entry.checkpoint(), new Stored(List.copyOf(changes), null));
        undone.remove(number);
        delete(entry);
        log.put(number, saved);
        byRequest.put(entry.checkpoint().request_id(), number);
    }

    private static long number(String id) {
        if (id == null || !id.matches("cp-\\d{1,18}")) return -1;
        return Long.parseLong(id.substring(3));
    }

    static byte[] encode(Checkpoint checkpoint, Stored stored) throws IOException {
        List<Change> changes = stored.changes();
        List<Found> found = stored.found();
        JsonObject header = new JsonObject();
        header.add("checkpoint", Json.GSON.toJsonTree(checkpoint));
        header.addProperty("changes", changes.size());
        header.addProperty("undone", found != null);
        byte[] headerBytes = Json.GSON.toJson(header).getBytes(StandardCharsets.UTF_8);
        ByteArrayOutputStream body = new ByteArrayOutputStream();
        try (DataOutputStream out = new DataOutputStream(new DeflaterOutputStream(body, new Deflater(Deflater.BEST_SPEED), 1 << 16))) {
            Map<String, Integer> states = new HashMap<>();
            List<String> order = new ArrayList<>();
            List<String> all = new ArrayList<>();
            for (Change change : changes) {
                all.add(change.before());
                all.add(change.after());
            }
            if (found != null) for (Found each : found) if (each != null) all.add(each.state());
            for (String state : all) if (states.putIfAbsent(state, order.size()) == null) order.add(state);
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
            if (found != null) {
                for (Found each : found) {
                    if (each == null) {
                        out.writeInt(-1);
                        continue;
                    }
                    out.writeInt(states.get(each.state()));
                    bytes(out, each.entity());
                }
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

    static Stored decode(byte[] file) throws IOException {
        if (file.length < 48 || !Arrays.equals(sha256(file, file.length - 32), Arrays.copyOfRange(file, file.length - 32, file.length))) {
            throw new IOException("the hash does not match");
        }
        DataInputStream head = new DataInputStream(new ByteArrayInputStream(file));
        head.skipNBytes(4);
        byte[] headerBytes = head.readNBytes(head.readInt());
        JsonObject header = JsonParser.parseString(new String(headerBytes, StandardCharsets.UTF_8)).getAsJsonObject();
        // Files written before redo existed have no "undone"; they are log files.
        boolean isUndone = header.has("undone") && header.get("undone").getAsBoolean();
        long bodyLength = head.readLong();
        int bodyStart = file.length - 32 - (int) bodyLength;
        InputStream body = new InflaterInputStream(new ByteArrayInputStream(file, bodyStart, (int) bodyLength), new Inflater(), 1 << 16);
        try (DataInputStream in = new DataInputStream(new BufferedInputStream(body, 1 << 16))) {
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
            List<Found> found = null;
            if (isUndone) {
                found = new ArrayList<>(count);
                for (int i = 0; i < count; i++) {
                    int state = in.readInt();
                    found.add(state < 0 ? null : new Found(states[state], readBytes(in)));
                }
            }
            return new Stored(changes, found);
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
