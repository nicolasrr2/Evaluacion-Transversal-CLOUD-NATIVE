package cl.duoc.dsy1107.pedidos360.messaging.event;

import java.time.Instant;

public record SolicitudAuditEvent(
        String eventId,
        Long solicitudId,
        String accion,
        String estado,
        Instant ocurridoEn,
        String origen
) {}
