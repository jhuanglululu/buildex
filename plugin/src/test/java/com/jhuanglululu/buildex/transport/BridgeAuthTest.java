package com.jhuanglululu.buildex.transport;

import static com.jhuanglululu.buildex.transport.BridgeAuth.Verdict.ADMITTED;
import static com.jhuanglululu.buildex.transport.BridgeAuth.Verdict.ALL_LOCKED_OUT;
import static com.jhuanglululu.buildex.transport.BridgeAuth.Verdict.LOCKED;
import static com.jhuanglululu.buildex.transport.BridgeAuth.Verdict.LOCKED_OUT;
import static com.jhuanglululu.buildex.transport.BridgeAuth.Verdict.NO_TOKEN;
import static com.jhuanglululu.buildex.transport.BridgeAuth.Verdict.WRONG_TOKEN;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.net.Inet6Address;
import java.net.InetAddress;
import java.util.concurrent.TimeUnit;
import org.junit.jupiter.api.Test;

/** Who a remote bridge admits, and how repeated failures lock an address out. */
class BridgeAuthTest {
    private static final String TOKEN = "s3cret-token_value";
    private static final InetAddress PEER = InetAddress.ofLiteral("203.0.113.5");
    private static final InetAddress OTHER = InetAddress.ofLiteral("198.51.100.7");

    /** A clock the test moves by hand, in seconds. */
    private static final class Clock {
        long nanos = 1_000_000_000_000L;
        void advance(long seconds) { nanos += TimeUnit.SECONDS.toNanos(seconds); }
    }

    @Test
    void onlyTheBearerTokenIsAdmitted() {
        BridgeAuth auth = new BridgeAuth(TOKEN, () -> 0L);
        assertEquals(ADMITTED, auth.check(PEER, "Bearer " + TOKEN));
        assertEquals(ADMITTED, auth.check(PEER, "bearer " + TOKEN), "the scheme is case-insensitive");
        assertEquals(NO_TOKEN, auth.check(PEER, null));
        assertEquals(NO_TOKEN, auth.check(PEER, ""));
        assertEquals(NO_TOKEN, auth.check(PEER, "Basic " + TOKEN));
        assertEquals(NO_TOKEN, auth.check(PEER, TOKEN), "a bare token has no scheme");
        assertEquals(WRONG_TOKEN, auth.check(OTHER, "Bearer " + TOKEN.substring(1)));
        assertEquals(WRONG_TOKEN, auth.check(OTHER, "Bearer " + TOKEN + "x"));
        assertEquals(WRONG_TOKEN, auth.check(OTHER, "Bearer " + "S3CRET-TOKEN_VALUE"));
    }

    @Test
    void theSixthFailureWithinAMinuteLocksOutFailuresForAMinute() {
        Clock clock = new Clock();
        BridgeAuth auth = new BridgeAuth(TOKEN, () -> clock.nanos);
        for (int failure = 1; failure <= 5; failure++) {
            assertEquals(WRONG_TOKEN, auth.check(PEER, "Bearer wrong"), "failure " + failure);
            clock.advance(10);
        }
        assertEquals(LOCKED_OUT, auth.check(PEER, "Bearer wrong"), "six failures within 50 s");
        assertEquals(LOCKED, auth.check(PEER, "Bearer wrong"));
        assertEquals(LOCKED, auth.check(PEER, null));
        assertEquals(WRONG_TOKEN, auth.check(OTHER, "Bearer wrong"), "other addresses are not affected");
        clock.advance(59);
        assertEquals(LOCKED, auth.check(PEER, "Bearer wrong"));
        clock.advance(1);
        assertEquals(WRONG_TOKEN, auth.check(PEER, "Bearer wrong"), "a minute after the lockout");
    }

    @Test
    void theRightTokenIsAdmittedFromALockedOutAddressAndLiftsTheLockout() {
        BridgeAuth auth = new BridgeAuth(TOKEN, () -> 0L);
        for (int failure = 1; failure <= 6; failure++) auth.check(PEER, "Bearer wrong");
        assertEquals(LOCKED, auth.check(PEER, "Bearer wrong"));
        assertEquals(ADMITTED, auth.check(PEER, "Bearer " + TOKEN), "someone sharing the address cannot lock the app out");
        assertEquals(WRONG_TOKEN, auth.check(PEER, "Bearer wrong"), "failures start over");
    }

    @Test
    void failuresSpreadOverMoreThanAMinuteNeverLock() {
        Clock clock = new Clock();
        BridgeAuth auth = new BridgeAuth(TOKEN, () -> clock.nanos);
        for (int failure = 1; failure <= 20; failure++) {
            assertEquals(NO_TOKEN, auth.check(PEER, null), "failure " + failure);
            clock.advance(12); // five per minute
        }
        assertEquals(ADMITTED, auth.check(PEER, "Bearer " + TOKEN));
    }

    @Test
    void anAdmissionClearsEarlierFailures() {
        Clock clock = new Clock();
        BridgeAuth auth = new BridgeAuth(TOKEN, () -> clock.nanos);
        for (int failure = 1; failure <= 5; failure++) auth.check(PEER, "Bearer wrong");
        assertEquals(ADMITTED, auth.check(PEER, "Bearer " + TOKEN));
        for (int failure = 1; failure <= 5; failure++) {
            assertEquals(WRONG_TOKEN, auth.check(PEER, "Bearer wrong"), "failure " + failure + " after the admission");
        }
    }

    @Test
    void moreThan100FailuresFromAllAddressesLockOutFailuresEverywhereForAMinute() {
        Clock clock = new Clock();
        BridgeAuth auth = new BridgeAuth(TOKEN, () -> clock.nanos);
        for (int failure = 1; failure <= 100; failure++) {
            InetAddress peer = InetAddress.ofLiteral("198.18." + failure / 200 + "." + failure % 200);
            assertEquals(WRONG_TOKEN, auth.check(peer, "Bearer wrong"), "failure " + failure);
            if (failure % 10 == 0) clock.advance(5);
        }
        assertEquals(ALL_LOCKED_OUT, auth.check(InetAddress.ofLiteral("198.19.0.1"), "Bearer wrong"), "the 101st in 50 s");
        assertEquals(LOCKED, auth.check(InetAddress.ofLiteral("198.19.0.2"), "Bearer wrong"), "a fresh address");
        assertEquals(LOCKED, auth.check(InetAddress.ofLiteral("2001:db8::1"), null));
        assertEquals(ADMITTED, auth.check(InetAddress.ofLiteral("198.19.0.3"), "Bearer " + TOKEN), "the token still opens");
        clock.advance(60);
        assertEquals(WRONG_TOKEN, auth.check(InetAddress.ofLiteral("198.19.0.4"), "Bearer wrong"), "a minute later");
    }

    @Test
    void aNewTokenIs256RandomBitsInUrlSafeBase64() {
        String first = BridgeAuth.newToken();
        String second = BridgeAuth.newToken();
        assertTrue(first.matches("[A-Za-z0-9_-]{43}"), first); // 32 bytes, no padding
        assertNotEquals(first, second);
        assertNull(BridgeAuth.problem(first));
        assertEquals(ADMITTED, new BridgeAuth(first, () -> 0L).check(PEER, "Bearer " + first));
    }

    @Test
    void aConfiguredTokenMustFitInAHeaderAndBeLongEnough() {
        String printable = "abc~!#$%&'*+.^`|0129XYZ-_abcdefg"; // 32 characters
        assertNull(BridgeAuth.problem(printable));
        String tooShort = "must be at least 32 characters; empty it to generate one";
        assertEquals(tooShort, BridgeAuth.problem(printable.substring(1)));
        assertEquals(tooShort, BridgeAuth.problem("short"));
        String tooPlain = "must have at least 16 different characters; empty it to generate one";
        assertEquals(tooPlain, BridgeAuth.problem("a".repeat(64)));
        assertEquals(tooPlain, BridgeAuth.problem("0123456789abcde".repeat(3)), "15 different characters");
        assertNull(BridgeAuth.problem("0123456789abcdef".repeat(2)), "16 different characters");
        String unprintable = "must be printable ASCII without spaces";
        assertEquals(unprintable, BridgeAuth.problem("two words ".repeat(4)));
        assertEquals(unprintable, BridgeAuth.problem("tab\there".repeat(4)));
        assertEquals(unprintable, BridgeAuth.problem("caf\u00e9".repeat(8)));
    }

    @Test
    void ipv6FailuresCountByTheir64Prefix() {
        Clock clock = new Clock();
        BridgeAuth auth = new BridgeAuth(TOKEN, () -> clock.nanos);
        for (int host = 1; host <= 5; host++) {
            assertEquals(WRONG_TOKEN, auth.check(InetAddress.ofLiteral("2001:db8:0:7::" + host), "Bearer wrong"));
        }
        assertEquals(LOCKED_OUT, auth.check(InetAddress.ofLiteral("2001:db8:0:7:ffff:1:2:3"), "Bearer wrong"),
                "six addresses, one /64");
        assertEquals(LOCKED, auth.check(InetAddress.ofLiteral("2001:db8:0:7::99"), "Bearer wrong"));
        assertEquals(WRONG_TOKEN, auth.check(InetAddress.ofLiteral("2001:db8:0:8::1"), "Bearer wrong"),
                "the next /64 is someone else");
    }

    @Test
    void ipv4InIpv6AndLinkLocalAddressesCountOneByOne() throws Exception {
        BridgeAuth auth = new BridgeAuth(TOKEN, () -> 0L);
        // An IPv4 address counts by itself, whichever IPv6 form carries it.
        byte[] mapped = {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, (byte) 0xFF, (byte) 0xFF, (byte) 203, 0, 113, 9};
        InetAddress mappedV6 = Inet6Address.getByAddress(null, mapped, -1);
        for (int failure = 1; failure <= 2; failure++) assertEquals(WRONG_TOKEN, auth.check(mappedV6, "Bearer wrong"));
        for (int failure = 1; failure <= 2; failure++) {
            assertEquals(WRONG_TOKEN, auth.check(InetAddress.ofLiteral("::203.0.113.9"), "Bearer wrong"));
        }
        assertEquals(WRONG_TOKEN, auth.check(InetAddress.ofLiteral("203.0.113.9"), "Bearer wrong"));
        assertEquals(LOCKED_OUT, auth.check(InetAddress.ofLiteral("203.0.113.9"), "Bearer wrong"), "six, in three forms");
        assertEquals(WRONG_TOKEN, auth.check(InetAddress.ofLiteral("203.0.113.10"), "Bearer wrong"));
        assertEquals(WRONG_TOKEN, auth.check(InetAddress.ofLiteral("::ffff:203.0.113.11"), "Bearer wrong"));
        // Link-local hosts share fe80::/64 on every link, so each counts by itself.
        for (int host = 1; host <= 6; host++) {
            assertEquals(WRONG_TOKEN, auth.check(InetAddress.ofLiteral("fe80::" + host), "Bearer wrong"), "fe80::" + host);
        }
    }
}
