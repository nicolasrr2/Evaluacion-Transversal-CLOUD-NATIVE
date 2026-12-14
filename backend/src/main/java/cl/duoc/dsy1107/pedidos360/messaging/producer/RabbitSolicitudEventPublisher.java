package cl.duoc.dsy1107.pedidos360.messaging.producer;

import cl.duoc.dsy1107.pedidos360.entity.Solicitud;
import cl.duoc.dsy1107.pedidos360.messaging.config.RabbitMessagingProperties;
import cl.duoc.dsy1107.pedidos360.messaging.event.SolicitudEvent;
import cl.duoc.dsy1107.pedidos360.messaging.event.SolicitudAuditEvent;
import cl.duoc.dsy1107.pedidos360.messaging.event.RabbitSolicitudPublication;
import org.springframework.amqp.core.Message;
import org.springframework.amqp.core.MessagePostProcessor;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.amqp.rabbit.core.RabbitTemplate;
import org.springframework.context.ApplicationEventPublisher;
import org.springframework.stereotype.Component;
import org.springframework.transaction.event.TransactionPhase;
import org.springframework.transaction.event.TransactionalEventListener;

@Component
public class RabbitSolicitudEventPublisher implements SolicitudEventPublisher {

    private static final Logger log =
            LoggerFactory.getLogger(RabbitSolicitudEventPublisher.class);

    private final RabbitTemplate rabbitTemplate;
    private final RabbitMessagingProperties properties;
    private final ApplicationEventPublisher applicationEventPublisher;

    public RabbitSolicitudEventPublisher(
            RabbitTemplate rabbitTemplate,
            RabbitMessagingProperties properties,
            ApplicationEventPublisher applicationEventPublisher) {

        this.rabbitTemplate = rabbitTemplate;
        this.properties = properties;
        this.applicationEventPublisher = applicationEventPublisher;
    }

    @Override
    public void publicarCreada(Solicitud solicitud) {
        publicar(
                solicitud,
                properties.routingKeys().solicitudCreada(),
                properties.routingKeys().auditoriaCreada(),
                "SOLICITUD_CREADA"
        );
    }

    @Override
    public void publicarAprobada(Solicitud solicitud) {
        publicar(
                solicitud,
                properties.routingKeys().solicitudAprobada(),
                properties.routingKeys().auditoriaAprobada(),
                "SOLICITUD_APROBADA"
        );
    }

    @Override
    public void publicarRechazada(Solicitud solicitud) {
        publicar(
                solicitud,
                properties.routingKeys().solicitudRechazada(),
                properties.routingKeys().auditoriaRechazada(),
                "SOLICITUD_RECHAZADA"
        );
    }

    private void publicar(
            Solicitud solicitud,
            String routingKey,
            String auditRoutingKey,
            String action) {

        SolicitudEvent evento = SolicitudEvent.desde(solicitud);
        SolicitudAuditEvent auditEvent = new SolicitudAuditEvent(
                evento.eventId(),
                evento.solicitudId(),
                action,
                evento.estado(),
                evento.ocurridoEn(),
                "pedidos360-backend"
        );
        applicationEventPublisher.publishEvent(
                new RabbitSolicitudPublication(
                        evento,
                        auditEvent,
                        routingKey,
                        auditRoutingKey
                )
        );

        log.debug(
                "Evento RabbitMQ registrado para publicacion post-commit: eventId={}, solicitudId={}, routingKey={}",
                evento.eventId(),
                evento.solicitudId(),
                routingKey
        );
    }

    @TransactionalEventListener(phase = TransactionPhase.AFTER_COMMIT)
    public void publicarDespuesDelCommit(RabbitSolicitudPublication publication) {
        SolicitudEvent evento = publication.solicitudEvent();
        MessagePostProcessor messageId =
                message -> setMessageId(message, evento.eventId());

        try {
            rabbitTemplate.convertAndSend(
                    properties.exchanges().solicitudes(),
                    publication.solicitudRoutingKey(),
                    evento,
                    messageId
            );
            rabbitTemplate.convertAndSend(
                    properties.exchanges().auditoria(),
                    publication.auditRoutingKey(),
                    publication.auditEvent(),
                    messageId
            );
            log.info(
                    "Evento RabbitMQ enviado post-commit: eventId={}, solicitudId={}, routingKey={}",
                    evento.eventId(),
                    evento.solicitudId(),
                    publication.solicitudRoutingKey()
            );
        }
        catch (RuntimeException ex) {
            log.error(
                    "Error enviando eventos RabbitMQ post-commit: eventId={}, solicitudId={}, routingKey={}, causa={}",
                    evento.eventId(),
                    evento.solicitudId(),
                    publication.solicitudRoutingKey(),
                    ex.getMessage(),
                    ex
            );
            throw ex;
        }
    }

    private Message setMessageId(Message message, String eventId) {
        message.getMessageProperties().setMessageId(eventId);
        return message;
    }
}