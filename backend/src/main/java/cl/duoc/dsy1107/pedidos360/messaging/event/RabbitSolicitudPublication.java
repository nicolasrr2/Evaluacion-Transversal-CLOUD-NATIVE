package cl.duoc.dsy1107.pedidos360.messaging.event;

public record RabbitSolicitudPublication(
        SolicitudEvent solicitudEvent,
        SolicitudAuditEvent auditEvent,
        String solicitudRoutingKey,
        String auditRoutingKey
) {}
