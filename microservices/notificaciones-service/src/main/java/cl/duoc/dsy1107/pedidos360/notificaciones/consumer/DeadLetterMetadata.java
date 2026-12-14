package cl.duoc.dsy1107.pedidos360.notificaciones.consumer;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;

import java.io.IOException;
import java.time.Instant;
import java.util.Date;
import java.util.Map;
import java.util.UUID;

record DeadLetterMetadata(
        String eventId,
        String reason,
        String origin,
        Instant occurredAt
) {

    static String eventIdFromBody(byte[] body, ObjectMapper mapper)
            throws IOException {
        JsonNode node = mapper.readTree(body);
        if (node == null || !node.hasNonNull("eventId")) {
            return null;
        }
        return node.get("eventId").asText();
    }

    static DeadLetterMetadata from(
            String messageId,
            Map<String, Object> headers,
            String expectedOrigin,
            String payloadEventId) {

        String brokerOrigin = headerText(headers, "x-first-death-queue");
        String origin = expectedOrigin.equals(brokerOrigin)
                ? expectedOrigin
                : "unknown";

        return new DeadLetterMetadata(
                validId(payloadEventId)
                        ? payloadEventId
                        : validId(messageId)
                        ? messageId
                        : "unavailable",
                validReason(headerText(headers, "x-first-death-reason")),
                origin,
                deathTime(headers.get("x-first-death-time"))
        );
    }

    private static String validReason(String value) {
        return switch (value == null ? "" : value) {
            case "rejected", "expired", "maxlen", "delivery_limit" -> value;
            default -> "unknown";
        };
    }

    private static boolean validId(String value) {
        if (value == null) {
            return false;
        }
        try {
            return UUID.fromString(value).toString().equalsIgnoreCase(value);
        }
        catch (IllegalArgumentException ex) {
            return false;
        }
    }

    private static String headerText(
            Map<String, Object> headers,
            String name) {
        Object value = headers.get(name);
        return value == null ? null : value.toString();
    }

    private static Instant deathTime(Object value) {
        if (value instanceof Date date) {
            return date.toInstant();
        }
        if (value instanceof Instant instant) {
            return instant;
        }
        return Instant.now();
    }
}
