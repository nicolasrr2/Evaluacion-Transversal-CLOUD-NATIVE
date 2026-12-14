package cl.duoc.dsy1107.pedidos360.notificaciones.consumer;

import com.fasterxml.jackson.databind.ObjectMapper;
import com.rabbitmq.client.Channel;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.amqp.rabbit.annotation.RabbitListener;
import org.springframework.amqp.support.AmqpHeaders;
import org.springframework.messaging.handler.annotation.Headers;
import org.springframework.messaging.handler.annotation.Payload;
import org.springframework.messaging.handler.annotation.Header;
import org.springframework.stereotype.Component;

import java.io.IOException;
import java.util.Map;

@Component
public class NotificationDeadLetterConsumer {

    private static final Logger log =
            LoggerFactory.getLogger(NotificationDeadLetterConsumer.class);

    private static final String SOURCE_QUEUE =
            "pedidos360.notificaciones.queue";

    private final ObjectMapper objectMapper;

    public NotificationDeadLetterConsumer(ObjectMapper objectMapper) {
        this.objectMapper = objectMapper;
    }

    @RabbitListener(
            queues = "${pedidos360.messaging.queues.notificaciones-dlq}",
            containerFactory = "deadLetterListenerContainerFactory"
    )
    public void consume(
            @Payload byte[] body,
            Channel channel,
            @Header(AmqpHeaders.DELIVERY_TAG) long deliveryTag,
            @Header(name = AmqpHeaders.MESSAGE_ID, required = false) String messageId,
            @Headers Map<String, Object> headers)
            throws IOException {

        String payloadEventId = null;
        try {
            payloadEventId = DeadLetterMetadata.eventIdFromBody(
                    body,
                    objectMapper
            );
        }
        catch (IOException ex) {
            log.warn("DLQ payload parse failed; using broker metadata");
        }

        DeadLetterMetadata metadata = DeadLetterMetadata.from(
                messageId,
                headers,
                SOURCE_QUEUE,
                payloadEventId
        );
        log.warn(
                "DLQ_RECORD eventId={} reason={} origin={} occurredAt={}",
                metadata.eventId(),
                metadata.reason(),
                metadata.origin(),
                metadata.occurredAt()
        );
        channel.basicAck(deliveryTag, false);
    }
}
