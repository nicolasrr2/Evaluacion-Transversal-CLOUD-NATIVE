package cl.duoc.dsy1107.pedidos360.messaging.producer;

import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.Mockito.clearInvocations;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.verifyNoInteractions;

import cl.duoc.dsy1107.pedidos360.entity.EstadoSolicitud;
import cl.duoc.dsy1107.pedidos360.entity.Solicitud;
import cl.duoc.dsy1107.pedidos360.messaging.config.RabbitMessagingProperties;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.amqp.core.MessagePostProcessor;
import org.springframework.amqp.rabbit.core.RabbitTemplate;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.TestConfiguration;
import org.springframework.context.ApplicationEventPublisher;
import org.springframework.context.annotation.Bean;
import org.springframework.test.context.junit.jupiter.SpringJUnitConfig;
import org.springframework.transaction.PlatformTransactionManager;
import org.springframework.transaction.annotation.EnableTransactionManagement;
import org.springframework.transaction.support.AbstractPlatformTransactionManager;
import org.springframework.transaction.support.DefaultTransactionStatus;
import org.springframework.transaction.support.TransactionTemplate;

@SpringJUnitConfig(RabbitSolicitudEventAfterCommitTest.Config.class)
class RabbitSolicitudEventAfterCommitTest {

    @Autowired
    private ApplicationEventPublisher applicationEventPublisher;

    @Autowired
    private RabbitTemplate rabbitTemplate;

    @Autowired
    private PlatformTransactionManager transactionManager;

    @BeforeEach
    void clearPreviousInteractions() {
        clearInvocations(rabbitTemplate);
    }

    @Test
    void publishesBusinessAndAuditEventsOnlyAfterCommit() {
        Solicitud solicitud = solicitud(501L, EstadoSolicitud.PENDIENTE);

        new TransactionTemplate(transactionManager).execute(status -> {
            serviceForCurrentTransaction().publicarCreada(solicitud);
            verifyNoInteractions(rabbitTemplate);
            return null;
        });

        verify(rabbitTemplate).convertAndSend(
                eq("pedidos360.solicitudes.events"),
                eq("solicitud.creada"),
                any(Object.class),
                any(MessagePostProcessor.class)
        );
        verify(rabbitTemplate).convertAndSend(
                eq("pedidos360.solicitudes.audit"),
                eq("auditoria.creada"),
                any(Object.class),
                any(MessagePostProcessor.class)
        );
    }

    @Test
    void rollbackDoesNotPublishToRabbitMq() {
        Solicitud solicitud = solicitud(502L, EstadoSolicitud.PENDIENTE);

        new TransactionTemplate(transactionManager).execute(status -> {
            serviceForCurrentTransaction().publicarCreada(solicitud);
            status.setRollbackOnly();
            return null;
        });

        verifyNoInteractions(rabbitTemplate);
    }

    private RabbitSolicitudEventPublisher serviceForCurrentTransaction() {
        return new RabbitSolicitudEventPublisher(
                rabbitTemplate,
                new RabbitMessagingProperties(
                        new RabbitMessagingProperties.Exchanges(
                                "pedidos360.solicitudes.events",
                                "pedidos360.dlx",
                                "pedidos360.solicitudes.audit"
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

    private Solicitud solicitud(long id, EstadoSolicitud estado) {
        Solicitud solicitud = new Solicitud();
        solicitud.setId(id);
        solicitud.setTipo("EFT_TEST");
        solicitud.setEstado(estado);
        solicitud.setCreadoPor("test-user");
        return solicitud;
    }

    @TestConfiguration
    @EnableTransactionManagement
    static class Config {

        @Bean
        RabbitTemplate rabbitTemplate() {
            return mock(RabbitTemplate.class);
        }

        @Bean
        RabbitMessagingProperties rabbitMessagingProperties() {
            return new RabbitMessagingProperties(
                    new RabbitMessagingProperties.Exchanges(
                            "pedidos360.solicitudes.events",
                            "pedidos360.dlx",
                            "pedidos360.solicitudes.audit"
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
            );
        }

        @Bean
        RabbitSolicitudEventPublisher rabbitSolicitudEventPublisher(
                RabbitTemplate rabbitTemplate,
                RabbitMessagingProperties properties,
                ApplicationEventPublisher applicationEventPublisher) {
            return new RabbitSolicitudEventPublisher(
                    rabbitTemplate,
                    properties,
                    applicationEventPublisher
            );
        }

        @Bean
        PlatformTransactionManager transactionManager() {
            return new StubTransactionManager();
        }
    }

    static class StubTransactionManager extends AbstractPlatformTransactionManager {

        @Override
        protected Object doGetTransaction() {
            return new Object();
        }

        @Override
        protected void doBegin(
                Object transaction,
                org.springframework.transaction.TransactionDefinition definition) {
        }

        @Override
        protected void doCommit(DefaultTransactionStatus status) {
        }

        @Override
        protected void doRollback(DefaultTransactionStatus status) {
        }
    }
}
