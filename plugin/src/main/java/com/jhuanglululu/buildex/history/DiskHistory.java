package com.jhuanglululu.buildex.history;

import java.io.IOException;
import java.io.UncheckedIOException;
import java.nio.charset.StandardCharsets;
import java.nio.channels.FileChannel;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.nio.file.StandardOpenOption;
import java.util.Comparator;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.function.BiConsumer;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import java.util.stream.Stream;

/**
 * Checkpoints on disk, one folder per world under {@code root}:
 *
 * <pre>
 * &lt;world&gt;/counter                         the last cp number given out, as decimal text
 * &lt;world&gt;/branches/&lt;branch&gt;/cp-N.bxh    one file per checkpoint in the branch's log
 * &lt;world&gt;/branches/&lt;branch&gt;/undone/cp-N.bxh   one per undone checkpoint that can be redone
 * </pre>
 *
 * Folder names keep {@code a-z 0-9 _ -} and write every other byte of the UTF-8 name as
 * {@code %XX}, so they are safe and distinct on case-insensitive file systems. Every file is
 * written to a temporary file, flushed to disk and then renamed over its name, so a crash leaves
 * either the old file or the new one.
 */
public final class DiskHistory implements History {
    static final Pattern FILE = Pattern.compile("cp-(\\d+)\\.bxh(\\.damaged)?");
    private final Path root;
    private final int keep;
    private final BiConsumer<String, Throwable> warn;
    private final Map<String, Counter> counters = new ConcurrentHashMap<>();
    private final Map<List<String>, DiskCheckpointStore> stores = new ConcurrentHashMap<>();

    /**
     * {@code keep} is how many checkpoints each branch keeps; {@code warn} receives a sentence
     * for each damaged file set aside or failed write, with its cause when there is one.
     */
    public DiskHistory(Path root, int keep, BiConsumer<String, Throwable> warn) {
        this.root = root;
        this.keep = keep;
        this.warn = warn;
    }

    @Override public void delete(String world, String branch) {
        stores.remove(List.of(world, branch));
        Path folder = root.resolve(folderName(world)).resolve("branches").resolve(folderName(branch));
        try {
            deleteTree(folder);
        } catch (IOException failure) {
            warn.accept("Could not delete the history folder " + folder, failure);
        }
    }

    /** Deletes {@code folder} and everything in it; nothing when it does not exist. */
    public static void deleteTree(Path folder) throws IOException {
        if (!Files.exists(folder)) return;
        try (Stream<Path> paths = Files.walk(folder)) {
            for (Path path : paths.sorted(Comparator.reverseOrder()).toList()) Files.deleteIfExists(path);
        }
        syncFolder(folder.getParent());
    }

    @Override public CheckpointStore store(String world, String branch) {
        Path folder = root.resolve(folderName(world));
        Counter counter = counters.computeIfAbsent(world, key -> new Counter(folder));
        return stores.computeIfAbsent(List.of(world, branch), key -> new DiskCheckpointStore(
                folder.resolve("branches").resolve(folderName(branch)), counter, keep, warn));
    }

    /** A file-system-safe folder name for a world or branch name. */
    public static String folderName(String name) {
        StringBuilder folder = new StringBuilder();
        for (byte b : name.getBytes(StandardCharsets.UTF_8)) {
            char c = (char) (b & 0xFF);
            if ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_' || c == '-') folder.append(c);
            else folder.append('%').append(String.format("%02X", b & 0xFF));
        }
        return folder.toString();
    }

    /**
     * The world's cp counter. It is saved before the number is used, so a crash can skip a
     * number but never give one out twice; at start it is also raised past every checkpoint
     * file of the world, in case the counter file was lost.
     */
    static final class Counter {
        private final Path file;
        private long last;

        Counter(Path folder) {
            file = folder.resolve("counter");
            try {
                Files.createDirectories(folder);
                if (Files.exists(file)) last = Long.parseLong(Files.readString(file, StandardCharsets.US_ASCII).strip());
            } catch (IOException | NumberFormatException unreadable) {
                last = 0;
            }
            Path branches = folder.resolve("branches");
            if (Files.isDirectory(branches)) {
                try (Stream<Path> files = Files.walk(branches, 3)) {
                    files.forEach(path -> {
                        Matcher name = FILE.matcher(path.getFileName().toString());
                        if (name.matches()) last = Math.max(last, Long.parseLong(name.group(1)));
                    });
                } catch (IOException | UncheckedIOException unreadable) {
                    // The counter file alone decides.
                }
            }
        }

        synchronized long next() throws IOException {
            long number = last + 1;
            writeAtomically(file, (number + "\n").getBytes(StandardCharsets.US_ASCII));
            last = number;
            return number;
        }
    }

    /** Writes {@code bytes} to a temporary file beside {@code target}, flushes it and renames it over {@code target}. */
    public static void writeAtomically(Path target, byte[] bytes) throws IOException {
        Files.createDirectories(target.getParent());
        Path temporary = target.resolveSibling(target.getFileName() + ".tmp");
        try (FileChannel channel = FileChannel.open(temporary, StandardOpenOption.CREATE, StandardOpenOption.TRUNCATE_EXISTING,
                StandardOpenOption.WRITE)) {
            java.nio.ByteBuffer buffer = java.nio.ByteBuffer.wrap(bytes);
            while (buffer.hasRemaining()) channel.write(buffer);
            channel.force(true);
        }
        Files.move(temporary, target, StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
        syncFolder(target.getParent());
    }

    /** Makes a rename or delete in {@code folder} durable where the platform allows it. */
    public static void syncFolder(Path folder) {
        try (FileChannel channel = FileChannel.open(folder, StandardOpenOption.READ)) {
            channel.force(true);
        } catch (IOException | RuntimeException unsupported) {
            // Not every platform can open a folder; the rename is still atomic.
        }
    }
}
