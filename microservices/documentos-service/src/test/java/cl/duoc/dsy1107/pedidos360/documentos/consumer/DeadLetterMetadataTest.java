package cl.duoc.dsy1107.pedidos360.documentos.consumer;

import org.junit.jupiter.api.Test;
import org.springframework.amqp.core.Message;
import org.springframework.amqp.core.MessageProperties;

import java.util.UUID;

import static org.junit.jupiter.api.Assertions.assertEquals;

class DeadLetterMetadataTest {

    @Test
    void filtraReasonYOrigenDeHeadersNoConfiables() {
        MessageProperties properties = new MessageProperties();
        properties.setMessageId(UUID.randomUUID().toString());
        properties.getHeaders().put("x-first-death-queue", "other.queue");
        properties.getHeaders().put("x-first-death-reason", "custom exception with details");

        DeadLetterMetadata result = DeadLetterMetadata.from(
                properties.getMessageId(),
                properties.getHeaders(),
                "pedidos360.documentos.queue",
                null
        );

        assertEquals(properties.getMessageId(), result.eventId());
        assertEquals("unknown", result.reason());
        assertEquals("unknown", result.origin());
    }
}
