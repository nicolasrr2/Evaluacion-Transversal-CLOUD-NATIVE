package cl.duoc.dsy1107.pedidos360.messaging.producer;

import cl.duoc.dsy1107.pedidos360.entity.EstadoSolicitud;
import cl.duoc.dsy1107.pedidos360.entity.Solicitud;
import cl.duoc.dsy1107.pedidos360.messaging.config.RabbitMessagingProperties;
import cl.duoc.dsy1107.pedidos360.messaging.event.SolicitudAuditEvent;
import cl.duoc.dsy1107.pedidos360.messaging.event.SolicitudEvent;
import cl.duoc.dsy1107.pedidos360.messaging.event.RabbitSolicitudPublication;
import org.springframework.context.ApplicationEventPublisher;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.amqp.core.MessagePostProcessor;
import org.springframework.amqp.rabbit.core.RabbitTemplate;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.verifyNoInteractions;
import org.mockito.ArgumentCaptor;

class RabbitSolicitudEventPublisherTest {

    private RabbitTemplate rabbitTemplate;
    private RabbitSolicitudEventPublisher publisher;
    private ApplicationEventPublisher applicationEventPublisher;

    @BeforeEach
    void setUp() {
        rabbitTemplate = mock(RabbitTemplate.class);
        applicationEventPublisher = mock(ApplicationEventPublisher.class);
        publisher = new RabbitSolicitudEventPublisher(
                rabbitTemplate,
                new RabbitMessagingProperties(
                        new RabbitMessagingProperties.Exchanges(
                                "solicitudes.topic",
                                "solicitudes.dlx",
                                "solicitudes.audit"
                        ),
                        new RabbitMessagingProperties.Queues(
                                "notificaciones",
                                "documentos",
                                "notificaciones.dlq",
                                "documentos.dlq",
                                "auditoria",
                                "auditoria.dlq"
                        ),
                        new RabbitMessagingProperties.RoutingKeys(
                                "solicitud.creada",
                                "solicitud.aprobada",
                                "solicitud.rechazada",
                                "notificaciones.dead",
                                "documentos.dead",
                                "auditoria.creada",
                                "auditoria.aprobada",
                                "auditoria.rechazada",
                                "auditoria.dead"
                        )
                ),
                applicationEventPublisher
        );
    }

    @Test
    void publicarCreadaRegistraEventoDeNegocioYAuditoriaParaDespuesDelCommit() {
        assertPublished(
                EstadoSolicitud.PENDIENTE,
                publisher::publicarCreada,
                "solicitud.creada",
                "auditoria.creada",
                "SOLICITUD_CREADA"
        );
    }

    @Test
    void publicarAprobadaRegistraEventoDeNegocioYAuditoriaParaDespuesDelCommit() {
        assertPublished(
                EstadoSolicitud.APROBADA,
                publisher::publicarAprobada,
                "solicitud.aprobada",
                "auditoria.aprobada",
                "SOLICITUD_APROBADA"
        );
    }

    @Test
    void publicarRechazadaRegistraEventoDeNegocioYAuditoriaParaDespuesDelCommit() {
        assertPublished(
                EstadoSolicitud.RECHAZADA,
                publisher::publicarRechazada,
                "solicitud.rechazada",
                "auditoria.rechazada",
                "SOLICITUD_RECHAZADA"
        );
    }

    private void assertPublished(
            EstadoSolicitud state,
            java.util.function.Consumer<Solicitud> publish,
            String businessKey,
            String auditKey,
            String action) {

        Solicitud solicitud = new Solicitud();
        solicitud.setId(42L);
        solicitud.setTipo("VACACIONES");
        solicitud.setEstado(state);
        solicitud.setCreadoPor("test-user");
        solicitud.setCreadoPorEmail("test@example.invalid");
        solicitud.setComentarioAprobador("aprobado");

        publish.accept(solicitud);

        ArgumentCaptor<RabbitSolicitudPublication> publication =
                ArgumentCaptor.forClass(RabbitSolicitudPublication.class);
        verify(applicationEventPublisher).publishEvent(publication.capture());
        verifyNoInteractions(rabbitTemplate);
        SolicitudEvent businessEvent = publication.getValue().solicitudEvent();
        SolicitudAuditEvent auditEvent = publication.getValue().auditEvent();

        assertNotNull(businessEvent.eventId());
        assertEquals(
                businessEvent.eventId(),
                auditEvent.eventId()
        );
        assertEquals(action, auditEvent.accion());
        assertEquals(42L, auditEvent.solicitudId());
        assertEquals(businessKey, publication.getValue().solicitudRoutingKey());
        assertEquals(auditKey, publication.getValue().auditRoutingKey());
    }
}
