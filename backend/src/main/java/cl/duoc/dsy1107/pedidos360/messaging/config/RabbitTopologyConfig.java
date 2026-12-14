package cl.duoc.dsy1107.pedidos360.messaging.config;

import org.springframework.amqp.core.Binding;
import org.springframework.amqp.core.BindingBuilder;
import org.springframework.amqp.core.DirectExchange;
import org.springframework.amqp.core.Queue;
import org.springframework.amqp.core.QueueBuilder;
import org.springframework.amqp.core.TopicExchange;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.boot.context.properties.EnableConfigurationProperties;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;

@Configuration
@EnableConfigurationProperties(RabbitMessagingProperties.class)
public class RabbitTopologyConfig {

    private final RabbitMessagingProperties properties;

    public RabbitTopologyConfig(RabbitMessagingProperties properties) {
        this.properties = properties;
    }

    @Bean
    public TopicExchange solicitudesExchange() {
        return new TopicExchange(
                properties.exchanges().solicitudes(),
                true,
                false
        );
    }

    @Bean
    public TopicExchange deadLetterExchange() {
        return new TopicExchange(
                properties.exchanges().deadLetter(),
                true,
                false
        );
    }

    @Bean
    public DirectExchange auditoriaExchange() {
        return new DirectExchange(
                properties.exchanges().auditoria(),
                true,
                false
        );
    }

    @Bean
    public Queue notificacionesQueue() {
        return QueueBuilder
                .durable(properties.queues().notificaciones())
                .quorum()
                .deadLetterExchange(properties.exchanges().deadLetter())
                .deadLetterRoutingKey(properties.routingKeys().notificacionesDead())
                .build();
    }

    @Bean
    public Queue documentosQueue() {
        return QueueBuilder
                .durable(properties.queues().documentos())
                .quorum()
                .deadLetterExchange(properties.exchanges().deadLetter())
                .deadLetterRoutingKey(properties.routingKeys().documentosDead())
                .build();
    }

    @Bean
    public Queue notificacionesDlq() {
        return QueueBuilder
                .durable(properties.queues().notificacionesDlq())
                .quorum()
                .build();
    }

    @Bean
    public Queue documentosDlq() {
        return QueueBuilder
                .durable(properties.queues().documentosDlq())
                .quorum()
                .build();
    }

    @Bean
    public Queue auditoriaQueue() {
        return QueueBuilder
                .durable(properties.queues().auditoria())
                .quorum()
                .deadLetterExchange(properties.exchanges().deadLetter())
                .deadLetterRoutingKey(properties.routingKeys().auditoriaDead())
                .build();
    }

    @Bean
    public Queue auditoriaDlq() {
        return QueueBuilder
                .durable(properties.queues().auditoriaDlq())
                .quorum()
                .build();
    }

    @Bean
    public Binding notificacionesCreadaBinding(
            @Qualifier("notificacionesQueue") Queue notificacionesQueue,
            @Qualifier("solicitudesExchange") TopicExchange solicitudesExchange) {

        return BindingBuilder
                .bind(notificacionesQueue)
                .to(solicitudesExchange)
                .with(properties.routingKeys().solicitudCreada());
    }

    @Bean
    public Binding notificacionesAprobadaBinding(
            @Qualifier("notificacionesQueue") Queue notificacionesQueue,
            @Qualifier("solicitudesExchange") TopicExchange solicitudesExchange) {

        return BindingBuilder
                .bind(notificacionesQueue)
                .to(solicitudesExchange)
                .with(properties.routingKeys().solicitudAprobada());
    }

    @Bean
    public Binding notificacionesRechazadaBinding(
            @Qualifier("notificacionesQueue") Queue notificacionesQueue,
            @Qualifier("solicitudesExchange") TopicExchange solicitudesExchange) {

        return BindingBuilder
                .bind(notificacionesQueue)
                .to(solicitudesExchange)
                .with(properties.routingKeys().solicitudRechazada());
    }

    @Bean
    public Binding documentosAprobadaBinding(
            @Qualifier("documentosQueue") Queue documentosQueue,
            @Qualifier("solicitudesExchange") TopicExchange solicitudesExchange) {

        return BindingBuilder
                .bind(documentosQueue)
                .to(solicitudesExchange)
                .with(properties.routingKeys().solicitudAprobada());
    }

    @Bean
    public Binding notificacionesDlqBinding(
            @Qualifier("notificacionesDlq") Queue notificacionesDlq,
            @Qualifier("deadLetterExchange") TopicExchange deadLetterExchange) {

        return BindingBuilder
                .bind(notificacionesDlq)
                .to(deadLetterExchange)
                .with(properties.routingKeys().notificacionesDead());
    }

    @Bean
    public Binding documentosDlqBinding(
            @Qualifier("documentosDlq") Queue documentosDlq,
            @Qualifier("deadLetterExchange") TopicExchange deadLetterExchange) {

        return BindingBuilder
                .bind(documentosDlq)
                .to(deadLetterExchange)
                .with(properties.routingKeys().documentosDead());
    }

    @Bean
    public Binding auditoriaCreadaBinding(
            @Qualifier("auditoriaQueue") Queue auditoriaQueue,
            @Qualifier("auditoriaExchange") DirectExchange auditoriaExchange) {
        return BindingBuilder
                .bind(auditoriaQueue)
                .to(auditoriaExchange)
                .with(properties.routingKeys().auditoriaCreada());
    }

    @Bean
    public Binding auditoriaAprobadaBinding(
            @Qualifier("auditoriaQueue") Queue auditoriaQueue,
            @Qualifier("auditoriaExchange") DirectExchange auditoriaExchange) {
        return BindingBuilder
                .bind(auditoriaQueue)
                .to(auditoriaExchange)
                .with(properties.routingKeys().auditoriaAprobada());
    }

    @Bean
    public Binding auditoriaRechazadaBinding(
            @Qualifier("auditoriaQueue") Queue auditoriaQueue,
            @Qualifier("auditoriaExchange") DirectExchange auditoriaExchange) {
        return BindingBuilder
                .bind(auditoriaQueue)
                .to(auditoriaExchange)
                .with(properties.routingKeys().auditoriaRechazada());
    }

    @Bean
    public Binding auditoriaDlqBinding(
            @Qualifier("auditoriaDlq") Queue auditoriaDlq,
            @Qualifier("deadLetterExchange") TopicExchange deadLetterExchange) {
        return BindingBuilder
                .bind(auditoriaDlq)
                .to(deadLetterExchange)
                .with(properties.routingKeys().auditoriaDead());
    }
}
