package cl.duoc.dsy1107.pedidos360.dto;

import jakarta.validation.ConstraintViolation;
import jakarta.validation.Validation;
import jakarta.validation.Validator;
import org.junit.jupiter.api.Test;

import java.time.LocalDate;
import java.util.Set;

import static org.assertj.core.api.Assertions.assertThat;

class SolicitudValidationTest {

    private final Validator validator =
            Validation.buildDefaultValidatorFactory().getValidator();

    @Test
    void rejectsFieldsAboveTheirMaximumLengths() {
        SolicitudRequest request = new SolicitudRequest();
        request.setTipo("x".repeat(81));
        request.setMotivo("y".repeat(501));
        request.setFechaInicio(LocalDate.of(2026, 12, 20));
        request.setFechaFin(LocalDate.of(2026, 12, 21));

        Set<ConstraintViolation<SolicitudRequest>> violations =
                validator.validate(request);

        assertThat(violations)
                .extracting(violation -> violation.getPropertyPath().toString())
                .contains("tipo", "motivo");
    }

    @Test
    void rejectsDecisionCommentAboveMaximumLength() {
        DecisionRequest request = new DecisionRequest();
        request.setDecision(
                cl.duoc.dsy1107.pedidos360.entity.EstadoSolicitud.APROBADA
        );
        request.setComentario("z".repeat(1001));

        Set<ConstraintViolation<DecisionRequest>> violations =
                validator.validate(request);

        assertThat(violations)
                .extracting(violation -> violation.getPropertyPath().toString())
                .contains("comentario");
    }
}
