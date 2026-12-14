package cl.duoc.dsy1107.pedidos360.auditoria.config;

import com.fasterxml.jackson.databind.ObjectMapper;
import org.springframework.amqp.core.Binding;
import org.springframework.amqp.core.BindingBuilder;
import org.springframework.amqp.core.DirectExchange;
import org.springframework.amqp.core.Queue;
import org.springframework.amqp.core.QueueBuilder;
import org.springframework.amqp.core.TopicExchange;
import org.springframework.amqp.support.converter.Jackson2JsonMessageConverter;
import org.springframework.amqp.support.converter.MessageConverter;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.boot.context.properties.EnableConfigurationProperties;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.lang.NonNull;

@Configuration
@EnableConfigurationProperties(RabbitMessagingProperties.class)
public class RabbitAuditConfig {

    private final RabbitMessagingProperties properties;

    public RabbitAuditConfig(RabbitMessagingProperties properties) {
        this.properties = properties;
    }

    @Bean
    public TopicExchange solicitudesExchange() {
        return new TopicExchange(properties.exchanges().solicitudes(), true, false);
    }

    @Bean
    public TopicExchange deadLetterExchange() {
        return new TopicExchange(properties.exchanges().deadLetter(), true, false);
    }

    @Bean
    public DirectExchange auditoriaExchange() {
        return new DirectExchange(properties.exchanges().auditoria(), true, false);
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
        return QueueBuilder.durable(properties.queues().auditoriaDlq()).quorum().build();
    }

    @Bean
    public Binding auditoriaCreadaBinding(
            @Qualifier("auditoriaQueue") Queue queue,
            @Qualifier("auditoriaExchange") DirectExchange exchange) {
        return BindingBuilder
                .bind(queue)
                .to(exchange)
                .with(properties.routingKeys().auditoriaCreada());
    }

    @Bean
    public Binding auditoriaAprobadaBinding(
            @Qualifier("auditoriaQueue") Queue queue,
            @Qualifier("auditoriaExchange") DirectExchange exchange) {
        return BindingBuilder
                .bind(queue)
                .to(exchange)
                .with(properties.routingKeys().auditoriaAprobada());
    }

    @Bean
    public Binding auditoriaRechazadaBinding(
            @Qualifier("auditoriaQueue") Queue queue,
            @Qualifier("auditoriaExchange") DirectExchange exchange) {
        return BindingBuilder
                .bind(queue)
                .to(exchange)
                .with(properties.routingKeys().auditoriaRechazada());
    }

    @Bean
    public Binding auditoriaDlqBinding(
            @Qualifier("auditoriaDlq") Queue queue,
            @Qualifier("deadLetterExchange") TopicExchange exchange) {
        return BindingBuilder
                .bind(queue)
                .to(exchange)
                .with(properties.routingKeys().auditoriaDead());
    }

    @Bean
    public MessageConverter rabbitMessageConverter(
            @NonNull ObjectMapper objectMapper) {
        return new Jackson2JsonMessageConverter(objectMapper);
    }
}
