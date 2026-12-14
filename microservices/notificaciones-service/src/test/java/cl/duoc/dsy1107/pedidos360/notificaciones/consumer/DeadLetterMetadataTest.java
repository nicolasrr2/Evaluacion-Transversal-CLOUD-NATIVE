package cl.duoc.dsy1107.pedidos360.notificaciones.consumer;

import com.fasterxml.jackson.databind.ObjectMapper;
import org.junit.jupiter.api.Test;
import org.springframework.amqp.core.Message;
import org.springframework.amqp.core.MessageProperties;

import java.time.Instant;
import java.util.Date;
import java.util.UUID;

import static org.junit.jupiter.api.Assertions.assertEquals;

class DeadLetterMetadataTest {

    @Test
    void registraSoloMetadatosPermitidos() throws Exception {
        String id = UUID.randomUUID().toString();
        Instant occurredAt = Instant.parse("2026-01-02T03:04:05Z");
        MessageProperties properties = new MessageProperties();
        properties.setMessageId(id);
        properties.getHeaders().put("x-first-death-queue", "pedidos360.notificaciones.queue");
        properties.getHeaders().put("x-first-death-reason", "rejected");
        properties.getHeaders().put("x-first-death-time", Date.from(occurredAt));

        Message message = new Message(
                ("{\"eventId\":\"" + id + "\",\"email\":\"not-logged@example.invalid\"}")
                        .getBytes(java.nio.charset.StandardCharsets.UTF_8),
                properties
        );

        DeadLetterMetadata result = DeadLetterMetadata.from(
                properties.getMessageId(),
                properties.getHeaders(),
                "pedidos360.notificaciones.queue",
                DeadLetterMetadata.eventIdFromBody(
                        message.getBody(),
                        new ObjectMapper()
                )
        );

        assertEquals(id, result.eventId());
        assertEquals("rejected", result.reason());
        assertEquals("pedidos360.notificaciones.queue", result.origin());
        assertEquals(occurredAt, result.occurredAt());
    }

    @Test
    void invalidaOrigenYReasonNoPermitidos() {
        MessageProperties properties = new MessageProperties();
        properties.setMessageId("not-a-uuid-or-sensitive-value");
        properties.getHeaders().put("x-first-death-queue", "unknown.queue");
        properties.getHeaders().put("x-first-death-reason", "private data");

        DeadLetterMetadata result = DeadLetterMetadata.from(
                properties.getMessageId(),
                properties.getHeaders(),
                "pedidos360.notificaciones.queue",
                null
        );

        assertEquals("unavailable", result.eventId());
        assertEquals("unknown", result.reason());
        assertEquals("unknown", result.origin());
    }
}
