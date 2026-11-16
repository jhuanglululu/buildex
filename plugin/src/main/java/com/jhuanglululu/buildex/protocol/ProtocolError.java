package com.jhuanglululu.buildex.protocol;

/**
 * A failed request as the client sees it: {@code {"code", "message"}}. Clients branch on the
 * snake_case code and show the message, one sentence naming the value and the fix.
 */
public final class ProtocolError extends RuntimeException {
    private final String code;

    public ProtocolError(String code, String message) {
        super(message, null, false, false);
        this.code = code;
    }

    /** Keeps {@code cause} for the server log; the reply carries only the code and message. */
    public ProtocolError(String code, String message, Throwable cause) {
        super(message, cause, false, false);
        this.code = code;
    }

    public String code() { return code; }

    static ProtocolError invalidParams(String message) { return new ProtocolError("invalid_params", message); }
}
