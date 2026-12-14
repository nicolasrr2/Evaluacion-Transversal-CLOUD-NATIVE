package cl.duoc.dsy1107.pedidos360.messaging.producer;

import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.verifyNoInteractions;
import static org.mockito.Mockito.when;
import static org.mockito.Mockito.clearInvocations;

import cl.duoc.dsy1107.pedidos360.messaging.config.KafkaMessagingProperties;
import cl.duoc.dsy1107.pedidos360.messaging.event.SolicitudKafkaEvent;
import java.time.Duration;
import java.time.Instant;
import java.time.LocalDate;
import java.util.concurrent.CompletableFuture;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.TestConfiguration;
import org.springframework.context.ApplicationEventPublisher;
import org.springframework.context.annotation.Bean;
import org.springframework.kafka.core.KafkaTemplate;
import org.springframework.kafka.support.SendResult;
import org.springframework.test.context.junit.jupiter.SpringJUnitConfig;
import org.springframework.transaction.PlatformTransactionManager;
import org.springframework.transaction.annotation.EnableTransactionManagement;
import org.springframework.transaction.support.AbstractPlatformTransactionManager;
import org.springframework.transaction.support.DefaultTransactionStatus;
import org.springframework.transaction.support.TransactionTemplate;

@SpringJUnitConfig(KafkaSolicitudEventAfterCommitTest.Config.class)
class KafkaSolicitudEventAfterCommitTest {

    @Autowired
    private ApplicationEventPublisher applicationEventPublisher;

    @Autowired
    private KafkaTemplate<String, SolicitudKafkaEvent> kafkaTemplate;

    @Autowired
    private PlatformTransactionManager transactionManager;

    @Test
    void publishesOnlyAfterTheBusinessTransactionCommits() {
        clearInvocations(kafkaTemplate);
        SolicitudKafkaEvent event = new SolicitudKafkaEvent(
                "event-101",
                101L,
                SolicitudKafkaEvent.SOLICITUD_CREATED,
                Instant.parse("2026-11-29T12:00:00Z"),
                1,
                "PENDIENTE",
                "Vacaciones",
                LocalDate.parse("2026-12-01"),
                LocalDate.parse("2026-12-05")
        );
        when(kafkaTemplate.send(anyString(), anyString(), any()))
                .thenReturn(CompletableFuture.completedFuture(null));

        new TransactionTemplate(transactionManager).execute(status -> {
            applicationEventPublisher.publishEvent(event);
            verifyNoInteractions(kafkaTemplate);
            return null;
        });

        verify(kafkaTemplate).send("pedidos360.solicitudes.events", "101", event);
    }

    @Test
    void doesNotPublishWhenTheBusinessTransactionRollsBack() {
        clearInvocations(kafkaTemplate);
        SolicitudKafkaEvent event = new SolicitudKafkaEvent(
                "event-102",
                102L,
                SolicitudKafkaEvent.SOLICITUD_CREATED,
                Instant.parse("2026-11-29T12:00:00Z"),
                1,
                "PENDIENTE",
                "Vacaciones",
                LocalDate.parse("2026-12-01"),
                LocalDate.parse("2026-12-05")
        );

        new TransactionTemplate(transactionManager).execute(status -> {
            applicationEventPublisher.publishEvent(event);
            status.setRollbackOnly();
            return null;
        });

        verifyNoInteractions(kafkaTemplate);
    }

    @TestConfiguration
    @EnableTransactionManagement
    static class Config {

        @Bean
        KafkaTemplate<String, SolicitudKafkaEvent> kafkaTemplate() {
            return org.mockito.Mockito.mock(KafkaTemplate.class);
        }

        @Bean
        KafkaMessagingProperties kafkaMessagingProperties() {
            return new KafkaMessagingProperties(
                    new KafkaMessagingProperties.Topics("pedidos360.solicitudes.events"),
                    Duration.ofSeconds(2)
            );
        }

        @Bean
        KafkaSolicitudEventPublisher kafkaSolicitudEventPublisher(
                KafkaTemplate<String, SolicitudKafkaEvent> kafkaTemplate,
                KafkaMessagingProperties properties
        ) {
            return new KafkaSolicitudEventPublisher(kafkaTemplate, properties);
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
        protected void doBegin(Object transaction, org.springframework.transaction.TransactionDefinition definition) {
        }

        @Override
        protected void doCommit(DefaultTransactionStatus status) {
        }

        @Override
        protected void doRollback(DefaultTransactionStatus status) {
        }
    }
}
