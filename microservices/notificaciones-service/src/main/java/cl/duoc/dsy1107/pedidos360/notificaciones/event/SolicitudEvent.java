package cl.duoc.dsy1107.pedidos360.notificaciones.event;

import java.time.Instant;

public record SolicitudEvent(
        String eventId,
        Long solicitudId,
        String tipo,
        String estado,
        String creadoPor,
        String creadoPorEmail,
        String comentarioAprobador,
        Instant ocurridoEn
) {}