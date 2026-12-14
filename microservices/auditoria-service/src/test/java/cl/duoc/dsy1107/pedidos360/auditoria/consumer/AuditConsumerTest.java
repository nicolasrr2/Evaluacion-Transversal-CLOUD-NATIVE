package cl.duoc.dsy1107.pedidos360.auditoria.consumer;

import cl.duoc.dsy1107.pedidos360.auditoria.event.SolicitudAuditEvent;
import com.rabbitmq.client.Channel;
import org.junit.jupiter.api.Test;

import java.time.Instant;
import java.util.UUID;

import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.verify;

class AuditConsumerTest {

    @Test
    void confirmaEventoDeAuditoriaValidoSinDatosPersonales()
            throws Exception {
        Channel channel = mock(Channel.class);
        SolicitudAuditEvent event = new SolicitudAuditEvent(
                UUID.randomUUID().toString(),
                17L,
                "SOLICITUD_APROBADA",
                "APROBADA",
                Instant.parse("2026-01-02T03:04:05Z"),
                "pedidos360-backend"
        );

        new AuditConsumer().consume(event, channel, 91L);

        verify(channel).basicAck(91L, false);
    }
}
