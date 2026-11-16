package com.jhuanglululu.buildex.transport;

import java.net.Inet6Address;
import java.net.InetAddress;
import java.net.UnknownHostException;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.security.SecureRandom;
import java.util.ArrayDeque;
import java.util.Arrays;
import java.util.Base64;
import java.util.HashMap;
import java.util.Map;
import java.util.concurrent.TimeUnit;
import java.util.function.LongSupplier;

/**
 * Admits a remote app by the bearer token on its WebSocket upgrade. Tokens are compared in
 * constant time, and the right token is always admitted. An address with more than five failures
 * within a minute has its failing attempts refused as locked out for the next minute, which
 * throttles guessing without letting anyone who shares the address lock the real app out; with a
 * token of at least 32 characters, guessing is hopeless either way. More than 100 failures within a
 * minute from all addresses together lock out failing attempts from every address for a minute,
 * which caps guessing from many addresses at about 100 tries a minute. IPv6 addresses count by their /64 prefix, the block one host
 * or site usually holds, so a peer cannot reset its count by moving within it.
 */
public final class BridgeAuth {
    static final int ALLOWED_FAILURES = 5;
    /** Failures allowed within a minute from all addresses together, which caps guessing from many. */
    static final int ALLOWED_FAILURES_EVERYWHERE = 100;
    /** Shortest configured token; a generated one has 43 characters (256 bits). */
    public static final int MIN_TOKEN_LENGTH = 32;
    /** Fewest different characters in a configured token, which rules out {@code aaaa...} and the like. */
    public static final int MIN_DISTINCT_CHARACTERS = 16;
    static final long MINUTE = TimeUnit.MINUTES.toNanos(1);
    /** Addresses tracked at once; past this, an address with no failure in the last minute is forgotten first. */
    private static final int TRACKED_ADDRESSES = 4096;
    private static final SecureRandom RANDOM = new SecureRandom();

    public enum Verdict {
        ADMITTED,
        /** No {@code Authorization: Bearer} header. */
        NO_TOKEN,
        WRONG_TOKEN,
        /** A failure that locked its address out for a minute. */
        LOCKED_OUT,
        /** A failure that locked out failures from every address for a minute. */
        ALL_LOCKED_OUT,
        /** A failure while its address, or every address, is locked out; not counted again. */
        LOCKED
    }

    private static final class Failures {
        final ArrayDeque<Long> times = new ArrayDeque<>();
        boolean locked;
        long lockedUntil;
    }

    private final byte[] expected;
    private final LongSupplier clock;
    private final Map<InetAddress, Failures> failures = new HashMap<>();
    /** Failures from all addresses together. */
    private final Failures everyone = new Failures();

    public BridgeAuth(String token) { this(token, System::nanoTime); }

    /** {@code clock} reads nanoseconds, like {@link System#nanoTime()}. */
    BridgeAuth(String token, LongSupplier clock) {
        expected = digest(token);
        this.clock = clock;
    }

    /**
     * A new random 256-bit token, URL-safe base64 without padding (43 characters). One with fewer
     * than 16 different characters, which almost never happens, is drawn again, so a generated
     * token always passes {@link #problem}.
     */
    public static String newToken() {
        byte[] bytes = new byte[32];
        String token;
        do {
            RANDOM.nextBytes(bytes);
            token = Base64.getUrlEncoder().withoutPadding().encodeToString(bytes);
        } while (problem(token) != null);
        return token;
    }

    /**
     * What is wrong with a configured token, completing "bridge.token ...", or null when it is
     * usable: printable ASCII without spaces, so it travels in a header, and long and varied enough
     * that it cannot be guessed.
     */
    public static String problem(String token) {
        if (!token.chars().allMatch(c -> c > 0x20 && c < 0x7F)) return "must be printable ASCII without spaces";
        if (token.length() < MIN_TOKEN_LENGTH) {
            return "must be at least " + MIN_TOKEN_LENGTH + " characters; empty it to generate one";
        }
        if (token.chars().distinct().count() < MIN_DISTINCT_CHARACTERS) {
            return "must have at least " + MIN_DISTINCT_CHARACTERS + " different characters; empty it to generate one";
        }
        return null;
    }

    /** Checks the upgrade's {@code Authorization} header value (empty or null when absent). */
    public synchronized Verdict check(InetAddress peer, String authorization) {
        long now = clock.getAsLong();
        InetAddress counted = counted(peer);
        String presented = bearer(authorization);
        if (presented != null && MessageDigest.isEqual(digest(presented), expected)) {
            failures.remove(counted);
            return Verdict.ADMITTED;
        }
        Failures record = failures.get(counted);
        if (locked(everyone, now) || (record != null && locked(record, now))) return Verdict.LOCKED;
        Verdict verdict = presented == null ? Verdict.NO_TOKEN : Verdict.WRONG_TOKEN;
        if (record == null) {
            if (failures.size() >= TRACKED_ADDRESSES) forgetQuiet(now);
            // Still full: every tracked address failed within the minute. This one is refused but
            // goes untracked, so it is never locked out by itself. That is safe because the token
            // has at least 32 characters (43 random ones when generated), too many to guess, and
            // the failure still counts toward the budget for everyone; refusing untracked addresses
            // outright would instead let anyone with enough addresses lock the real app out.
            if (failures.size() < TRACKED_ADDRESSES) {
                record = new Failures();
                failures.put(counted, record);
            }
        }
        if (record != null && fail(record, now, ALLOWED_FAILURES)) verdict = Verdict.LOCKED_OUT;
        if (fail(everyone, now, ALLOWED_FAILURES_EVERYWHERE)) verdict = Verdict.ALL_LOCKED_OUT;
        return verdict;
    }

    private static boolean locked(Failures record, long now) {
        return record.locked && now - record.lockedUntil < 0;
    }

    /** Counts a failure; true when it is one too many within the minute and locks the record out. */
    private static boolean fail(Failures record, long now, int allowed) {
        record.times.addLast(now);
        while (now - record.times.getFirst() >= MINUTE) record.times.removeFirst();
        if (record.times.size() <= allowed) return false;
        record.times.clear();
        record.locked = true;
        record.lockedUntil = now + MINUTE;
        return true;
    }

    private void forgetQuiet(long now) {
        failures.values().removeIf(record -> !(record.locked && now - record.lockedUntil < 0)
                && (record.times.isEmpty() || now - record.times.getLast() >= MINUTE));
    }

    /**
     * The address failures count against. An IPv4 address counts by itself, also when it arrives
     * IPv4-mapped ({@code ::ffff:a.b.c.d}) or IPv4-compatible ({@code ::a.b.c.d}); IPv6 loopback
     * and link-local addresses count by themselves; any other IPv6 address counts by its /64.
     */
    private static InetAddress counted(InetAddress peer) {
        if (!(peer instanceof Inet6Address v6)) return peer;
        byte[] bytes = v6.getAddress();
        boolean leadingZeros = Arrays.equals(bytes, 0, 10, new byte[10], 0, 10);
        boolean mapped = leadingZeros && bytes[10] == (byte) 0xFF && bytes[11] == (byte) 0xFF;
        if (mapped) return address(Arrays.copyOfRange(bytes, 12, 16));
        if (v6.isLoopbackAddress() || v6.isLinkLocalAddress()) return peer;
        if (v6.isIPv4CompatibleAddress()) return address(Arrays.copyOfRange(bytes, 12, 16));
        Arrays.fill(bytes, 8, 16, (byte) 0);
        return address(bytes);
    }

    private static InetAddress address(byte[] bytes) {
        try {
            return InetAddress.getByAddress(bytes);
        } catch (UnknownHostException impossible) {
            throw new IllegalStateException(impossible); // 4 or 16 bytes are always an address
        }
    }

    /** The token of a {@code Bearer} credential (scheme in any case), or null. */
    private static String bearer(String header) {
        if (header == null) return null;
        String value = header.strip();
        int space = value.indexOf(' ');
        if (space < 0 || !value.substring(0, space).equalsIgnoreCase("Bearer")) return null;
        String token = value.substring(space + 1).strip();
        return token.isEmpty() ? null : token;
    }

    /** Digests of equal length, so the comparison time says nothing about the token's length either. */
    private static byte[] digest(String token) {
        try {
            return MessageDigest.getInstance("SHA-256").digest(token.getBytes(StandardCharsets.UTF_8));
        } catch (NoSuchAlgorithmException missing) {
            throw new IllegalStateException(missing);
        }
    }
}
