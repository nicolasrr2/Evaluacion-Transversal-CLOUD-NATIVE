package cl.duoc.dsy1107.pedidos360.auditoria.config;

import org.springframework.boot.context.properties.ConfigurationProperties;

@ConfigurationProperties(prefix = "pedidos360.messaging")
public record RabbitMessagingProperties(
        Exchanges exchanges,
        Queues queues,
        RoutingKeys routingKeys
) {

    public record Exchanges(
            String solicitudes,
            String deadLetter,
            String auditoria
    ) {}

    public record Queues(
            String auditoria,
            String auditoriaDlq
    ) {}

    public record RoutingKeys(
            String auditoriaCreada,
            String auditoriaAprobada,
            String auditoriaRechazada,
            String auditoriaDead
    ) {}
}
