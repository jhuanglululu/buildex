package com.jhuanglululu.buildex.transport;

import java.io.ByteArrayOutputStream;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.KeyPair;
import java.security.SecureRandom;
import java.security.Signature;
import java.time.Instant;
import java.time.ZoneOffset;
import java.time.ZonedDateTime;
import java.time.format.DateTimeFormatter;

/**
 * Builds a self-signed X.509 v3 certificate in DER with the JDK's public APIs only. The JDK can
 * sign but has no public certificate builder, so the few structures RFC 5280 needs are encoded
 * here: subject and issuer {@code CN=<host>}, a {@code dNSName} subject alternative name and
 * {@code CA:FALSE}, signed with ECDSA and SHA-256.
 */
final class SelfSignedCertificate {
    private static final String ECDSA_WITH_SHA256 = "1.2.840.10045.4.3.2";
    private static final String COMMON_NAME = "2.5.4.3";
    private static final String BASIC_CONSTRAINTS = "2.5.29.19";
    private static final String SUBJECT_ALT_NAME = "2.5.29.17";

    private SelfSignedCertificate() {}

    /** {@code host} must be ASCII; {@code keys} must be an EC key pair. */
    static byte[] create(KeyPair keys, String host, Instant notBefore, Instant notAfter) throws GeneralSecurityException {
        SecureRandom random = new SecureRandom();
        byte[] serial = new byte[16];
        random.nextBytes(serial);
        // Positive, and no leading zero byte, so the INTEGER is exactly these 16 bytes.
        serial[0] = (byte) ((serial[0] & 0x3F) | 0x40);
        byte[] algorithm = sequence(oid(ECDSA_WITH_SHA256));
        byte[] name = sequence(set(sequence(oid(COMMON_NAME), tlv(0x0C, host.getBytes(StandardCharsets.UTF_8)))));
        byte[] tbs = sequence(
                tlv(0xA0, tlv(0x02, new byte[] {2})), // version v3
                tlv(0x02, serial),
                algorithm,
                name,
                sequence(time(notBefore), time(notAfter)),
                name,
                keys.getPublic().getEncoded(), // SubjectPublicKeyInfo
                tlv(0xA3, sequence(
                        extension(BASIC_CONSTRAINTS, sequence()),
                        extension(SUBJECT_ALT_NAME, sequence(tlv(0x82, host.getBytes(StandardCharsets.US_ASCII)))))));
        Signature signer = Signature.getInstance("SHA256withECDSA");
        signer.initSign(keys.getPrivate(), random);
        signer.update(tbs);
        byte[] signature = signer.sign();
        byte[] bits = new byte[signature.length + 1]; // leading 0: no unused bits
        System.arraycopy(signature, 0, bits, 1, signature.length);
        return sequence(tbs, algorithm, tlv(0x03, bits));
    }

    private static byte[] extension(String id, byte[] value) {
        return sequence(oid(id), tlv(0x04, value));
    }

    /** RFC 5280 4.1.2.5: UTCTime through 2049, GeneralizedTime from 2050. */
    private static byte[] time(Instant at) {
        ZonedDateTime utc = at.atZone(ZoneOffset.UTC);
        boolean utcTime = utc.getYear() < 2050;
        String text = DateTimeFormatter.ofPattern(utcTime ? "yyMMddHHmmss'Z'" : "yyyyMMddHHmmss'Z'").format(utc);
        return tlv(utcTime ? 0x17 : 0x18, text.getBytes(StandardCharsets.US_ASCII));
    }

    private static byte[] oid(String dotted) {
        String[] arcs = dotted.split("\\.", -1);
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        out.write(Integer.parseInt(arcs[0]) * 40 + Integer.parseInt(arcs[1]));
        for (int i = 2; i < arcs.length; i++) {
            long arc = Long.parseLong(arcs[i]);
            int groups = 1;
            for (long rest = arc >>> 7; rest != 0; rest >>>= 7) groups++;
            for (int group = groups - 1; group >= 0; group--) {
                out.write((int) ((arc >>> (7 * group)) & 0x7F) | (group == 0 ? 0 : 0x80));
            }
        }
        return tlv(0x06, out.toByteArray());
    }

    private static byte[] sequence(byte[]... parts) { return tlv(0x30, join(parts)); }

    private static byte[] set(byte[]... parts) { return tlv(0x31, join(parts)); }

    private static byte[] join(byte[]... parts) {
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        for (byte[] part : parts) out.writeBytes(part);
        return out.toByteArray();
    }

    /** One DER element: tag, definite length, value. */
    private static byte[] tlv(int tag, byte[] value) {
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        out.write(tag);
        int length = value.length;
        if (length < 0x80) {
            out.write(length);
        } else {
            int bytes = (32 - Integer.numberOfLeadingZeros(length) + 7) / 8;
            out.write(0x80 | bytes);
            for (int i = bytes - 1; i >= 0; i--) out.write(length >>> (8 * i));
        }
        out.writeBytes(value);
        return out.toByteArray();
    }
}
