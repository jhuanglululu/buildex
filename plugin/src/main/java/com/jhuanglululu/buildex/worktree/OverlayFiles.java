package com.jhuanglululu.buildex.worktree;

import com.jhuanglululu.buildex.history.DiskHistory;
import java.io.BufferedInputStream;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.channels.FileChannel;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardOpenOption;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.zip.Deflater;
import java.util.zip.DeflaterOutputStream;
import java.util.zip.Inflater;
import java.util.zip.InflaterInputStream;

/**
 * An overlay on disk: a snapshot of every entry, and a journal of the changes made since.
 *
 * <pre>
 * overlay.bxo   "BXO2", i64 body length, zlib-deflated body, 32-byte SHA-256 of everything before
 *               body: i32 entry count, then per entry i32 x, y, z and the entry
 * overlay.log   "BXJ1", then records: i32 payload length, payload, 32-byte SHA-256 of the payload
 *               payload: i32 edit count, then per edit i32 x, y, z and the entry, or none to remove
 * </pre>
 *
 * An entry is written as {@link Entry#write} says. Numbers are big-endian. A record is appended
 * and flushed to disk before its change is applied. At open, the journal is replayed over the
 * snapshot up to the first record that is cut short or does not match its hash, and the file is
 * cut back to there: that record's change was never applied. When the journal grows past the
 * snapshot, a new snapshot is written to a temporary file, flushed, renamed over the old one, and
 * the journal is emptied. Replaying a journal over a snapshot that already holds its changes
 * gives the same overlay, so a crash between those two steps loses nothing.
 */
final class OverlayFiles {
    private static final byte[] SNAPSHOT_MAGIC = "BXO2".getBytes(StandardCharsets.US_ASCII);
    /** Snapshots written before merges moved bases; their entries have no byte before them. */
    private static final byte[] OLD_SNAPSHOT_MAGIC = "BXO1".getBytes(StandardCharsets.US_ASCII);
    private static final byte[] JOURNAL_MAGIC = "BXJ1".getBytes(StandardCharsets.US_ASCII);
    /** The journal is compacted once it is larger than this and than the snapshot. */
    static final long MIN_COMPACTION = 4L << 20;
    private final Path folder, snapshot, journal;
    private long snapshotSize, journalSize;

    OverlayFiles(Path folder) {
        this.folder = folder;
        this.snapshot = folder.resolve("overlay.bxo");
        this.journal = folder.resolve("overlay.log");
    }

    Path folder() {
        return folder;
    }

    /**
     * The saved overlay as edits to apply in order to an empty one. Throws when the snapshot is
     * damaged, which a crash cannot cause.
     */
    List<Overlay.Edit> load() throws IOException {
        List<Overlay.Edit> edits = new ArrayList<>();
        if (Files.exists(snapshot)) {
            byte[] bytes = Files.readAllBytes(snapshot);
            snapshotSize = bytes.length;
            boolean old =
                bytes.length >= 4 && Arrays.equals(Arrays.copyOf(bytes, 4), OLD_SNAPSHOT_MAGIC);
            if (
                bytes.length < 44
                || !(old || Arrays.equals(Arrays.copyOf(bytes, 4), SNAPSHOT_MAGIC))
                || !Arrays.equals(
                    sha256(bytes, 0, bytes.length - 32),
                    Arrays.copyOfRange(bytes, bytes.length - 32, bytes.length)
                )
            ) {
                throw new IOException("the overlay snapshot " + snapshot + " is damaged");
            }
            InflaterInputStream body = new InflaterInputStream(
                new ByteArrayInputStream(bytes, 12, bytes.length - 44),
                new Inflater(),
                1 << 16
            );
            try (DataInputStream in = new DataInputStream(new BufferedInputStream(body, 1 << 16))) {
                int count = in.readInt();
                for (int i = 0; i < count; i++)
                    edits.add(new Overlay.Edit(
                        in.readInt(),
                        in.readInt(),
                        in.readInt(),
                        old ? Entry.readOld(in) : Entry.read(in)
                    ));
            }
        }
        Files.deleteIfExists(folder.resolve("overlay.bxo.tmp"));
        if (!Files.exists(journal))
            return edits;
        byte[] bytes = Files.readAllBytes(journal);
        long good = JOURNAL_MAGIC.length;
        if (
            bytes.length >= JOURNAL_MAGIC.length
            && Arrays.equals(Arrays.copyOf(bytes, 4), JOURNAL_MAGIC)
        ) {
            int at = JOURNAL_MAGIC.length;
            while (bytes.length - at >= 4) {
                int length = ByteBuffer.wrap(bytes, at, 4).getInt();
                if (length < 4 || (long) at + 4 + length + 32 > bytes.length)
                    break;
                if (
                    !Arrays.equals(
                        sha256(bytes, at + 4, length),
                        Arrays.copyOfRange(bytes, at + 4 + length, at + 4 + length + 32)
                    )
                )
                    break;
                edits.addAll(decode(bytes, at + 4, length));
                at += 4 + length + 32;
                good = at;
            }
        }
        if (good != bytes.length) {
            // A record cut short by a crash, or a journal created but never written.
            try (FileChannel channel = FileChannel.open(journal, StandardOpenOption.WRITE)) {
                if (
                    bytes.length < JOURNAL_MAGIC.length
                    || !Arrays.equals(Arrays.copyOf(bytes, 4), JOURNAL_MAGIC)
                ) {
                    channel.truncate(0);
                    channel.write(ByteBuffer.wrap(JOURNAL_MAGIC), 0);
                } else {
                    channel.truncate(good);
                }
                channel.force(true);
            }
        }
        journalSize = good;
        return edits;
    }

    private static List<Overlay.Edit> decode(
        byte[] bytes,
        int from,
        int length
    ) throws IOException {
        DataInputStream in = new DataInputStream(new ByteArrayInputStream(bytes, from, length));
        int count = in.readInt();
        List<Overlay.Edit> edits = new ArrayList<>(count);
        for (int i = 0; i < count; i++) {
            int x = in.readInt(), y = in.readInt(), z = in.readInt();
            edits.add(new Overlay.Edit(x, y, z, Entry.read(in)));
        }
        return edits;
    }

    /** Appends one record holding {@code edits} and flushes it to disk. */
    void append(List<Overlay.Edit> edits) throws IOException {
        ByteArrayOutputStream payload = new ByteArrayOutputStream(64 + edits.size() * 48);
        DataOutputStream out = new DataOutputStream(payload);
        out.writeInt(edits.size());
        for (Overlay.Edit edit : edits) {
            out.writeInt(edit.x());
            out.writeInt(edit.y());
            out.writeInt(edit.z());
            Entry.write(out, edit.entry());
        }
        byte[] bytes = payload.toByteArray();
        Files.createDirectories(folder);
        try (
            FileChannel channel =
                FileChannel.open(journal, StandardOpenOption.CREATE, StandardOpenOption.WRITE)
        ) {
            long size = channel.size();
            if (size < JOURNAL_MAGIC.length) {
                channel.truncate(0);
                channel.write(ByteBuffer.wrap(JOURNAL_MAGIC), 0);
                size = JOURNAL_MAGIC.length;
            } else if (size != journalSize && journalSize >= JOURNAL_MAGIC.length) {
                // A record whose write failed earlier; it was never applied.
                channel.truncate(journalSize);
                size = journalSize;
            }
            ByteBuffer record = ByteBuffer.allocate(4 + bytes.length + 32);
            record.putInt(bytes.length).put(bytes).put(sha256(bytes, 0, bytes.length)).flip();
            long at = size;
            while (record.hasRemaining())
                at += channel.write(record, at);
            channel.force(true);
            journalSize = at;
        }
        DiskHistory.syncFolder(folder);
    }

    boolean wantsCompaction() {
        return journalSize > Math.max(MIN_COMPACTION, snapshotSize);
    }

    /** Writes {@code entries} as the new snapshot, then empties the journal. */
    void compact(List<Overlay.Located> entries) throws IOException {
        ByteArrayOutputStream body = new ByteArrayOutputStream();
        try (
            DataOutputStream out = new DataOutputStream(new DeflaterOutputStream(
                body,
                new Deflater(Deflater.BEST_SPEED),
                1 << 16
            ))
        ) {
            out.writeInt(entries.size());
            for (Overlay.Located entry : entries) {
                out.writeInt(entry.x());
                out.writeInt(entry.y());
                out.writeInt(entry.z());
                Entry.write(out, entry.entry());
            }
        }
        ByteArrayOutputStream file = new ByteArrayOutputStream(body.size() + 44);
        DataOutputStream out = new DataOutputStream(file);
        out.write(SNAPSHOT_MAGIC);
        out.writeLong(body.size());
        body.writeTo(out);
        byte[] bytes = file.toByteArray();
        out.write(sha256(bytes, 0, bytes.length));
        bytes = file.toByteArray();
        DiskHistory.writeAtomically(snapshot, bytes);
        snapshotSize = bytes.length;
        try (
            FileChannel channel =
                FileChannel.open(journal, StandardOpenOption.CREATE, StandardOpenOption.WRITE)
        ) {
            channel.truncate(0);
            channel.write(ByteBuffer.wrap(JOURNAL_MAGIC), 0);
            channel.force(true);
        }
        journalSize = JOURNAL_MAGIC.length;
    }

    private static byte[] sha256(byte[] bytes, int from, int length) {
        try {
            MessageDigest digest = MessageDigest.getInstance("SHA-256");
            digest.update(bytes, from, length);
            return digest.digest();
        } catch (NoSuchAlgorithmException impossible) {
            throw new IllegalStateException(impossible);
        }
    }
}
