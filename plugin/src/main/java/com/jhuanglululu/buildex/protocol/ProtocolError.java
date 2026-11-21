package com.jhuanglululu.buildex.protocol;

import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.Map;

/**
 * A failed request as the client sees it: {@code {"code", "message"}}, and for a few errors more fields. Clients branch on the
 * snake_case code and show the message, one sentence naming the value and the fix.
 */
public final class ProtocolError extends RuntimeException {
    private final String code;
    /** Fields the error object carries beside code and message, in order; empty for most errors. */
    private final Map<String, Object> details;

    public ProtocolError(String code, String message) {
        this(code, message, Map.of());
    }

    /** An error whose object also carries {@code details}, such as the {@code conflicts} of a merge. */
    public ProtocolError(String code, String message, Map<String, Object> details) {
        super(message, null, false, false);
        this.code = code;
        this.details = Collections.unmodifiableMap(new LinkedHashMap<>(details));
    }

    /** Keeps {@code cause} for the server log; the reply carries only the code and message. */
    public ProtocolError(String code, String message, Throwable cause) {
        super(message, cause, false, false);
        this.code = code;
        this.details = Map.of();
    }

    public String code() { return code; }

    public Map<String, Object> details() { return details; }

    static ProtocolError invalidParams(String message) { return new ProtocolError("invalid_params", message); }
}
