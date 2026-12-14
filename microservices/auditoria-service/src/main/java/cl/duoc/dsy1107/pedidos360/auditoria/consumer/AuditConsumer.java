package cl.duoc.dsy1107.pedidos360.auditoria.consumer;

import cl.duoc.dsy1107.pedidos360.auditoria.event.SolicitudAuditEvent;
import com.rabbitmq.client.Channel;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.amqp.rabbit.annotation.RabbitListener;
import org.springframework.amqp.support.AmqpHeaders;
import org.springframework.messaging.handler.annotation.Header;
import org.springframework.stereotype.Component;

import java.io.IOException;
import java.util.UUID;

@Component
public class AuditConsumer {

    private static final Logger log = LoggerFactory.getLogger(AuditConsumer.class);

    @RabbitListener(queues = "${pedidos360.messaging.queues.auditoria}")
    public void consume(
            SolicitudAuditEvent event,
            Channel channel,
            @Header(AmqpHeaders.DELIVERY_TAG) long deliveryTag)
            throws IOException {

        if (event == null
                || !isUuid(event.eventId())
                || event.solicitudId() == null
                || event.accion() == null
                || event.estado() == null
                || event.ocurridoEn() == null
                || event.origen() == null) {
            channel.basicNack(deliveryTag, false, false);
            return;
        }

        log.info(
                "AUDIT_EVENT eventId={} solicitudId={} action={} state={} origin={} occurredAt={}",
                event.eventId(),
                event.solicitudId(),
                event.accion(),
                event.estado(),
                event.origen(),
                event.ocurridoEn()
        );
        channel.basicAck(deliveryTag, false);
    }

    private boolean isUuid(String value) {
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
}
