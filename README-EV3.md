# Pedidos360 EV3 — Kafka local

Este documento describe exclusivamente los componentes Kafka incorporados para EV3. La arquitectura base EV2 (Angular, backend, PostgreSQL, Cognito/JWT y RabbitMQ), ejecución general y estado cloud están en el [README principal](README.md).

> En la rama `eft-final`, este documento conserva el diseño y las evidencias históricas de EV3. La configuración actual de `kafka/docker-compose.yml` es el proyecto aislado EFT: los comandos, puertos y nombres de contenedor descritos aquí corresponden al entorno EV3 anterior. Para iniciar y validar EFT, use [README-EFT.md](README-EFT.md); no reutilice volúmenes Kafka/ZooKeeper de EV3.

## Alcance y arquitectura

Kafka es un flujo local opcional. El backend EV3 mantiene su productor desactivado por defecto (`KAFKA_ENABLED=false`), de modo que EV2 conserva su comportamiento RabbitMQ. Cuando se habilita expresamente:

```text
SolicitudService (después del commit PostgreSQL)
        |
        | key = solicitudId, JSON SolicitudKafkaEvent
        v
pedidos360.solicitudes.events
        |
        v
Analytics (grupo pedidos360-analytics)
  valida -> calcula evento analítico -> publica AnalyticsEvent
        |
        v
pedidos360.solicitudes.analytics
        |
        v
Metrics (grupo pedidos360-metrics)
  valida -> guarda por sourceEventId en H2
```

Los dos servicios tienen grupos distintos; cada servicio recibe su flujo sin competir con el otro. Analytics puede ejecutarse con dos miembros del mismo grupo. Metrics usa una instancia porque su H2 local no es una base compartida para varios escritores.

## Componentes y configuración

| Componente | Implementación |
|---|---|
| Coordinación | ZooKeeper `confluentinc/cp-zookeeper:7.9.11` |
| Brokers | Tres brokers `confluentinc/cp-kafka:7.9.11`, con volúmenes separados |
| Kafka UI | `provectuslabs/kafka-ui:v0.7.2`, solo loopback en `127.0.0.1:8088` |
| Backend productor | `KafkaSolicitudEventPublisher`, condicionado por `KAFKA_ENABLED` |
| Analytics | Consumer `SolicitudEventConsumer`, `AnalyticsProcessor` y `AnalyticsPublisher` |
| Metrics | Consumer `AnalyticsEventConsumer`, persistencia H2 y API REST de consulta |
| Kafka Admin | `kafka-admin-service`, API de laboratorio en `127.0.0.1:8086` |

Compose publica los brokers localmente en `localhost:9092`, `localhost:9093` y `localhost:9094`; los contenedores se conectan por `kafka1:29092`, `kafka2:29092` y `kafka3:29092`. Se desactiva la creación automática de tópicos y la elección no limpia de líder. La configuración conserva factor de replicación 3, min ISR 2 y tres particiones por defecto.

La inicialización idempotente está en [`kafka/init-topics.sh`](kafka/init-topics.sh) y se ejecuta mediante `kafka-topics-init` en [`kafka/docker-compose.yml`](kafka/docker-compose.yml).

| Tópico | Particiones | RF | min ISR | Retención | Política |
|---|---:|---:|---:|---:|---|
| `pedidos360.solicitudes.events` | 3 | 3 | 2 | 30 días | `delete` |
| `pedidos360.solicitudes.analytics` | 3 | 3 | 2 | 7 días | `delete` |
| `pedidos360.solicitudes.events.DLT` | 3 | 3 | 2 | 30 días | `delete` |
| `pedidos360.solicitudes.analytics.DLT` | 3 | 3 | 2 | 30 días | `delete` |

Los cuatro tópicos tuvieron ISR completo en la verificación de cierre. No se declaran otros tópicos de negocio.

### Justificación de retención y paralelismo (R7)

- Los eventos de dominio se conservan **30 días** para diagnóstico y eventual reprocesamiento. Los eventos analíticos derivados se conservan **7 días** porque pueden reconstruirse desde los eventos de dominio aún dentro de su ventana de 30 días. Las DLT retienen **30 días** para investigar y recuperar errores.
- `cleanup.policy=delete` mantiene un historial temporal con vencimiento por retención; no se compactan estos flujos de eventos.
- **Tres particiones** permiten paralelismo y mantienen el orden de cada solicitud dentro de su partición, ya que el productor usa `solicitudId` como clave.
- **RF=3**, `min.insync.replicas=2` y `acks=all` permiten tolerar la pérdida de un broker cuando quedan al menos dos réplicas sincronizadas para la partición afectada; no garantizan disponibilidad si se pierde el quórum sincronizado.
- Analytics ejecuta dos consumidores del mismo grupo para repartir las particiones. Metrics mantiene una instancia porque su persistencia es H2 local y no se comparte entre instancias.

## Contratos, productores y consumidores

El DTO de solicitud (`SolicitudKafkaEvent` / `SolicitudEvent`, según módulo) incluye `eventId`, `solicitudId`, tipo y estado, fechas y `schemaVersion`. Los tipos de dominio son `SOLICITUD_CREATED`, `SOLICITUD_APPROVED` y `SOLICITUD_REJECTED`. La clave Kafka es el ID de solicitud, manteniendo relacionados los eventos de una solicitud en la misma partición. No se envían email, sujeto Cognito, motivo ni comentario del aprobador.

Analytics valida el evento de origen y genera un `AnalyticsEvent` con `sourceEventId`; Metrics persiste por `sourceEventId` con restricción única. Los producers usan clave String y JSON, `acks=all`, idempotencia y límites de reintento; los consumers no dependen de type headers. Analytics registra serializers JSON para `SolicitudEvent`, `AnalyticsEvent` y bytes originales, incluido el DTO fuente requerido para publicar la DLT.

Archivos principales:

- Backend: [`KafkaMessagingConfiguration`](backend/src/main/java/cl/duoc/dsy1107/pedidos360/messaging/config/KafkaMessagingConfiguration.java), [`KafkaSolicitudEventPublisher`](backend/src/main/java/cl/duoc/dsy1107/pedidos360/messaging/producer/KafkaSolicitudEventPublisher.java), [`SolicitudKafkaEvent`](backend/src/main/java/cl/duoc/dsy1107/pedidos360/messaging/event/SolicitudKafkaEvent.java) y `backend/src/main/resources/application.yml`.
- Analytics: [`KafkaConfiguration`](microservices/analytics-service/src/main/java/cl/duoc/dsy1107/pedidos360/analytics/config/KafkaConfiguration.java), [`SolicitudEventConsumer`](microservices/analytics-service/src/main/java/cl/duoc/dsy1107/pedidos360/analytics/consumer/SolicitudEventConsumer.java), [`AnalyticsProcessor`](microservices/analytics-service/src/main/java/cl/duoc/dsy1107/pedidos360/analytics/service/AnalyticsProcessor.java), [`AnalyticsPublisher`](microservices/analytics-service/src/main/java/cl/duoc/dsy1107/pedidos360/analytics/service/AnalyticsPublisher.java) y DTOs de `analytics/dto/`.
- Metrics: [`KafkaConfiguration`](microservices/metrics-service/src/main/java/cl/duoc/dsy1107/pedidos360/metrics/config/KafkaConfiguration.java), [`AnalyticsEventConsumer`](microservices/metrics-service/src/main/java/cl/duoc/dsy1107/pedidos360/metrics/consumer/AnalyticsEventConsumer.java) y [`MetricsService`](microservices/metrics-service/src/main/java/cl/duoc/dsy1107/pedidos360/metrics/service/MetricsService.java).
- Administración: [`KafkaAdminController`](microservices/kafka-admin-service/src/main/java/cl/duoc/dsy1107/pedidos360/kafkaadmin/controller/KafkaAdminController.java) y [`KafkaAdminService`](microservices/kafka-admin-service/src/main/java/cl/duoc/dsy1107/pedidos360/kafkaadmin/service/KafkaAdminService.java).

## Errores, entrega y garantías

- Los consumers usan `ErrorHandlingDeserializer`, `enable-auto-commit=false` y `ack-mode=record`. El offset se confirma después de procesar o de comprobar la publicación del mensaje recuperado a la DLT.
- Analytics valida el payload antes de consultar deduplicación; `SOLICITUD_CREATED` exige `PENDIENTE`, `SOLICITUD_APPROVED` exige `APROBADA` y `SOLICITUD_REJECTED` exige `RECHAZADA`. Un `eventId` nulo o una combinación tipo/estado incoherente es inválido y no alcanza la operación de deduplicación.
- JSON ilegible, DTO inválido, tipo desconocido y estado incompatible son errores no reintentables y terminan en la DLT del tópico fuente. Los errores recuperables reintentan exactamente tres veces por defecto, con backoff exponencial inicial de 250 ms, multiplicador 2 y tope configurable de 2 s; el test de `BackOff` verifica tres demoras y luego `STOP`. Agotados los intentos, se deriva a DLT.
- Los logs registran tópico, partición, offset, `eventId` si se pudo deserializar y causa del error.
- Metrics usa H2 local con unicidad por `sourceEventId` y el volumen `metrics-data`; su deduplicación sobrevive al reinicio mientras se conserve el volumen. Analytics deduplica en memoria por instancia, no de forma persistente/global.
- El `eventId` analítico es determinista a partir de `sourceEventId`. Ante una repetición podría existir otro registro en el topic con la misma identidad; la deduplicación en memoria de Analytics no es garantía global Exactly Once.
- El publicador del backend usa `@TransactionalEventListener(AFTER_COMMIT)`: no envía Kafka si la transacción PostgreSQL aborta. No hay outbox ni transacción distribuida. Una caída tras el commit y antes de publicar puede perder el evento Kafka. RabbitMQ EV2 conserva el orden anterior al commit, por lo que un rollback posterior puede dejar un mensaje RabbitMQ ya confirmado por consumidores. No se afirma entrega exactly-once.

## Inicio, configuración y comprobaciones

Requisitos: Docker Desktop con Compose, Java 17 y Maven 3.9+. Desde la raíz, en PowerShell:

```powershell
docker compose -f kafka\docker-compose.yml up -d
docker compose -f kafka\docker-compose.yml run --rm kafka-topics-init
docker compose -f kafka\docker-compose.yml --profile apps up -d --build --scale analytics-service=2 analytics-service metrics-service
docker compose -f kafka\docker-compose.yml --profile apps up -d --build kafka-admin-service
```

La SPA de Kafka UI queda en `http://localhost:8088`; Metrics expone `http://localhost:8085/api/metrics` y `http://localhost:8085/api/metrics/requests/{solicitudId}`. Kafka Admin escucha solo en `127.0.0.1:8086`.

Para habilitar Kafka en el backend durante una sesión local, iniciarlo con:

```powershell
$env:KAFKA_ENABLED = "true"
$env:KAFKA_BOOTSTRAP_SERVERS = "localhost:9092,localhost:9093,localhost:9094"
Set-Location backend
mvn spring-boot:run
```

No establecer `KAFKA_ENABLED=true` en cloud. El `application.yml` conserva el valor predeterminado `false`.

La demostración Kafka es local y separada de Amplify/Cognito y de los servicios cloud. `business-flow-e2e.ps1` firma JWT efímeros para laboratorio, inicia sus propios procesos Java y requiere los JAR compilados, los contenedores PostgreSQL/RabbitMQ/Kafka existentes y los puertos 8080, 8082 y 8083 libres. No usa Cognito ni despliega Kafka en AWS.

Inspeccionar tópicos y consumer groups reales:

```powershell
docker exec pedidos360-kafka-1 kafka-topics --bootstrap-server kafka1:29092 --describe
docker exec pedidos360-kafka-1 kafka-configs --bootstrap-server kafka1:29092 --describe --entity-type topics --entity-name pedidos360.solicitudes.events
docker exec pedidos360-kafka-1 kafka-configs --bootstrap-server kafka1:29092 --describe --entity-type topics --entity-name pedidos360.solicitudes.analytics
docker exec pedidos360-kafka-1 kafka-consumer-groups --bootstrap-server kafka1:29092 --describe --group pedidos360-analytics
docker exec pedidos360-kafka-1 kafka-consumer-groups --bootstrap-server kafka1:29092 --describe --group pedidos360-metrics
```

Los scripts [`business-flow-e2e.ps1`](kafka/business-flow-e2e.ps1), [`error-resilience-e2e.ps1`](kafka/error-resilience-e2e.ps1) y [`admin-e2e.ps1`](kafka/admin-e2e.ps1) ejercitan respectivamente el flujo real, fallos sintéticos y administración. No apuntar los scripts locales a PostgreSQL cloud/compartido.

## Endpoints Kafka

### Metrics

| Método | Ruta | Uso |
|---|---|---|
| `GET` | `/api/metrics` | Consulta resumen/métricas persistidas |
| `GET` | `/api/metrics/requests/{solicitudId}` | Consulta por solicitud |

### Kafka Admin

Disponible solo en laboratorio local, `127.0.0.1:8086`; no se publica en Internet.

| Método | Ruta | Acción |
|---|---|---|
| `GET` | `/admin/cluster` | Brokers y estado de clúster |
| `GET` | `/admin/topics` | Lista de tópicos |
| `GET` | `/admin/topics/{name}` | Detalle de tópico |
| `POST` | `/admin/topics` | Crear tópico temporal |
| `PUT` | `/admin/topics/{name}/config` | Cambiar config permitida |
| `PUT` | `/admin/topics/{name}/partitions` | Aumentar particiones |
| `DELETE` | `/admin/topics/{name}` | Eliminar solo tópico temporal autorizado |
| `GET` | `/admin/groups` | Lista de consumer groups |
| `GET` | `/admin/groups/{groupId}` | Estado y miembros |
| `GET` | `/admin/groups/{groupId}/offsets` | Consultar offsets |
| `PUT` | `/admin/groups/{groupId}/offsets` | Modificar offsets solo para grupo temporal inactivo |
| `DELETE` | `/admin/groups/{groupId}` | Eliminar solo grupo temporal autorizado |

Solo se eliminan tópicos `ev3-admin-test-*` y grupos `ev3-admin-test-group-*`. Topics esenciales/DLT están protegidos; no se permiten reducciones de particiones ni modificaciones/eliminaciones de grupos activos. Las operaciones protegidas responden HTTP 409.

`TopicCreateRequest` requiere nombre, particiones y factor de replicación; si no se entrega min ISR, el servicio aplica el valor seguro del clúster local `min(2, RF)`. El valor efectivo se comprueba frente al RF. `OffsetRequest` rechaza mapas ausentes/vacíos, nombres en blanco, particiones/offsets nulos o negativos y particiones que no existen en el tópico; los payloads inválidos responden HTTP 400. La protección de borrado de tópicos esenciales se prueba mediante MockMvc/servicio simulado y se verifica que no se invoque el AdminClient; el E2E no envía DELETE a tópicos esenciales.

### Flujo real de solicitudes

[`business-flow-e2e.ps1`](kafka/business-flow-e2e.ps1) inició sus propios procesos de Backend, Notificaciones y Documentos, usando PostgreSQL, RabbitMQ y Kafka locales con JWT RS256 y JWKS efímeros de laboratorio; no se deshabilitó autorización y no es una prueba Cognito cloud.

- Solicitudes 9 y 10 recorrieron estados `PENDIENTE` y, respectivamente, `APROBADA` y `RECHAZADA`. PostgreSQL persistió las filas, los consumidores RabbitMQ confirmaron eventos y Kafka generó los cuatro eventos de dominio; Metrics conservó cuatro eventos analíticos.
- Correlaciones observadas entre `sourceEventId` y `eventId` analítico:

| Solicitud | Estado | `sourceEventId` | `eventId` analítico |
|---:|---|---|---|
| 9 | PENDIENTE | `02ed788a-d4d2-48fd-8bbb-8fe4771e3b9a` | `257ceca3-140f-371a-9fb3-c0ae3d5f62f0` |
| 9 | APROBADA | `7c8a501d-badf-444f-87f7-777aab4395d3` | `5915b1b2-fd52-31ef-9bab-4c960e7ffad6` |
| 10 | PENDIENTE | `29baa6da-5076-4ae5-80ae-02a05032efd2` | `e08d3654-3296-3353-8969-d62a4780f2a2` |
| 10 | RECHAZADA | `202bf274-80a2-44cf-b410-66c1c2b4e96c` | `ef41592e-e1ad-3c44-88e6-adfccd412654` |

- En el cierre definitivo, solicitudes 12 y 13 terminaron APROBADA y RECHAZADA; Metrics reinició y retuvo cuatro eventos: **2 solicitudes únicas, 4 eventos**.
- La solicitud 14 de rollback no persistió ni publicó Kafka; RabbitMQ sí había recibido/confirmado el evento de creación antes del rollback. Una ejecución anterior reservó el ID 11 para la misma comprobación.
- Las comprobaciones JWT locales recibieron HTTP 401 sin token o con audiencia incorrecta, y HTTP 403 cuando un solicitante intentó una acción de aprobador.
- En el cierre se observaron dos miembros Analytics, un miembro Metrics, lag 0 y ISR completo. La prueba dejó cero tópicos temporales.

### Errores sintéticos y DLT

[`error-resilience-e2e.ps1`](kafka/error-resilience-e2e.ps1) usa tópicos `ev3-lab-*` y H2 en memoria; son registros sintéticos, no solicitudes de negocio. Tras las correcciones, Analytics envió cinco casos inválidos a su DLT (JSON ilegible, DTO inválido, `eventId` nulo, tipo desconocido y tipo/estado incoherente); Metrics envió tres (JSON ilegible, DTO inválido y tipo desconocido). Los mensajes válidos posteriores se procesaron. También se verificó recuperación de una publicación transitoriamente fallida, agotamiento de reintentos con envío a DLT y duplicación por `eventId`/`sourceEventId`. Tras el fallo recuperable se produjo exactamente un evento derivado; Metrics conservó una métrica para el source ID repetido. El E2E terminó correctamente y limpió los tópicos temporales.

La ejecución reveló y permitió corregir el serializer `SolicitudEvent` faltante para la DLT de Analytics. La deduplicación Analytics continúa en memoria por instancia; no es deduplicación persistente global.

### Kafka Admin y suites

[`admin-e2e.ps1`](kafka/admin-e2e.ps1) pasó contra el JAR recién compilado y el clúster local usando un tópico y un consumer group temporales: creó/listó/inspeccionó el tópico, actualizó `retention.ms` de 60000 a 120000, `cleanup.policy`, min ISR y particiones de 1 a 2, y verificó los valores efectivos con Kafka CLI. Inspeccionó el grupo y offsets; el cambio activo respondió HTTP 409, una partición inexistente HTTP 400 y el cambio inactivo quedó visible con offset 0. Un duplicado respondió HTTP 409. El script comprueba códigos HTTP y exit codes, espera por el estado real del grupo y limpia los recursos en `finally` (`CLEANUP_OK`). No llama DELETE sobre tópicos esenciales. El test AdminClient real creó, inspeccionó y eliminó un tópico temporal, y confirmó el min ISR por defecto 2.

Después de los cambios, `mvn -B clean verify` de los tres módulos afectados registró **34 aprobados, 0 fallidos, 0 errores y 1 omitido** (integración Admin condicionada por `KAFKA_REAL_INTEGRATION`). Ejecutada por separado contra el clúster local, esa integración pasó **1/1**. El resultado combinado es **35/35 casos distintos aprobados, 0 fallidos y 0 pendientes de ejecución**; el informe Surefire actualizado muestra Kafka Admin 25/25, Analytics 7/7 y Metrics 3/3. No se repitió la suite completa de los siete módulos: los otros 29 casos corresponden a la ejecución de referencia previa. El catálogo actual suma **64 pruebas Java distintas con evidencia de aprobación**.

| Módulo Java | Pruebas |
|---|---:|
| Backend | 11 |
| Notificaciones | 4 |
| Documentos | 4 |
| Rabbit Admin | 10 |
| Analytics | 7 |
| Metrics | 3 |
| Kafka Admin | 25 |
| **Total** | **64** |

Angular tuvo `npm run build` aprobado y **8/8** pruebas ChromeHeadless aprobadas el 2026-12-03; no se repitieron porque los cambios de este bloque no lo afectan. `npm audit --omit=dev` reportó **0 vulnerabilidades** en la verificación previa. Para repetir la integración AdminClient temporal:

```powershell
$env:KAFKA_REAL_INTEGRATION = "true"
$env:KAFKA_BOOTSTRAP_SERVERS = "localhost:9092,localhost:9093,localhost:9094"
Set-Location microservices\kafka-admin-service
mvn -B -Dtest=KafkaAdminRealIntegrationTest test
```

### Matriz de los nueve indicadores oficiales

| Indicador | Peso | Archivos principales | Prueba/evidencia | Resultado |
|---|---:|---|---|---|
| R1. Configuración de cliente Kafka | 12% | `backend/src/main/resources/application.yml`; `backend/src/main/java/cl/duoc/dsy1107/pedidos360/messaging/config/KafkaMessagingConfiguration.java`; `backend/src/main/java/cl/duoc/dsy1107/pedidos360/messaging/config/KafkaMessagingProperties.java`; `microservices/analytics-service/src/main/resources/application.yml`; `microservices/analytics-service/src/main/java/cl/duoc/dsy1107/pedidos360/analytics/config/KafkaConfiguration.java`; `microservices/analytics-service/src/main/java/cl/duoc/dsy1107/pedidos360/analytics/config/KafkaMessagingProperties.java`; `microservices/metrics-service/src/main/resources/application.yml`; `microservices/metrics-service/src/main/java/cl/duoc/dsy1107/pedidos360/metrics/config/KafkaConfiguration.java`; `microservices/metrics-service/src/main/java/cl/duoc/dsy1107/pedidos360/metrics/config/KafkaMessagingProperties.java`; `microservices/kafka-admin-service/src/main/java/cl/duoc/dsy1107/pedidos360/kafkaadmin/config/KafkaAdminClientConfig.java` | Verificación de siete módulos; configuración de productores y consumers con JSON, bootstrap servers, grupos, ACK/idempotencia y límites de reintento | **PASS local** |
| R2. Productores y consumidores en ambos tópicos con DTO | 12% | `backend/src/main/java/cl/duoc/dsy1107/pedidos360/messaging/producer/KafkaSolicitudEventPublisher.java`; `backend/src/main/java/cl/duoc/dsy1107/pedidos360/messaging/event/SolicitudKafkaEvent.java`; `microservices/analytics-service/src/main/java/cl/duoc/dsy1107/pedidos360/analytics/consumer/SolicitudEventConsumer.java`; `microservices/analytics-service/src/main/java/cl/duoc/dsy1107/pedidos360/analytics/dto/SolicitudEvent.java`; `microservices/analytics-service/src/main/java/cl/duoc/dsy1107/pedidos360/analytics/service/AnalyticsPublisher.java`; `microservices/analytics-service/src/main/java/cl/duoc/dsy1107/pedidos360/analytics/dto/AnalyticsEvent.java`; `microservices/metrics-service/src/main/java/cl/duoc/dsy1107/pedidos360/metrics/consumer/AnalyticsEventConsumer.java`; `microservices/metrics-service/src/main/java/cl/duoc/dsy1107/pedidos360/metrics/dto/AnalyticsEvent.java` | Flujo real correlacionó eventos de ambos tópicos entre solicitudes 9 y 10; lectura de Metrics | **PASS local** |
| R3. Microservicio administrador Kafka | 6% | DTOs `TopicCreateRequest`/`OffsetRequest`; `KafkaAdminService`; `KafkaAdminController`; `AdminDtoValidationTest`; `KafkaAdminControllerTest`; `KafkaAdminServiceTest`; `KafkaAdminRealIntegrationTest`; `kafka/admin-e2e.ps1` | HTTP 400 para campos y mapas inválidos; min ISR coherente con RF; partición real fuera de rango rechazada; AdminClient real 1/1 y E2E temporal aprobados | **PASS local** |
| R4. Productores y serializers adecuados | 14% | `backend/src/main/java/cl/duoc/dsy1107/pedidos360/messaging/config/KafkaMessagingConfiguration.java`; `backend/src/main/java/cl/duoc/dsy1107/pedidos360/messaging/producer/KafkaSolicitudEventPublisher.java`; `microservices/analytics-service/src/main/java/cl/duoc/dsy1107/pedidos360/analytics/config/KafkaConfiguration.java`; DTOs Kafka | Clave String por solicitud, JSON, `acks=all`, idempotencia y serializer específico para DLT comprobados | **PASS local** |
| R5. Consumers con lógica de dominio separada | 14% | `microservices/analytics-service/src/main/java/cl/duoc/dsy1107/pedidos360/analytics/consumer/SolicitudEventConsumer.java`; `microservices/analytics-service/src/main/java/cl/duoc/dsy1107/pedidos360/analytics/service/AnalyticsProcessor.java`; `microservices/analytics-service/src/main/java/cl/duoc/dsy1107/pedidos360/analytics/service/AnalyticsPublisher.java`; `microservices/metrics-service/src/main/java/cl/duoc/dsy1107/pedidos360/metrics/service/MetricsService.java` | Transformación a evento analítico y persistencia consultable en Metrics | **PASS local** |
| R6. Validaciones, logging y reintentos | 12% | `AnalyticsProcessor`; `SolicitudEventConsumer`; `KafkaConfiguration` de Analytics y Metrics; `SolicitudEventConsumerTest`; ambos `KafkaRetryBackOffTest`; `kafka/error-resilience-e2e.ps1` | eventId nulo y tipo/estado incoherente rechazados; tres demoras de reintento verificadas y STOP; E2E: 5 eventos Analytics y 3 Metrics a DLT, recuperación/agotamiento y continuidad válida | **PASS local** |
| R7. Retención, cleanup, particiones y replicación | 12% | `kafka/init-topics.sh`; `kafka/docker-compose.yml` | Inspección real el 2026-12-03: cuatro topics de negocio/DLT con 3 particiones, RF=3, min ISR=2, `cleanup.policy=delete`, retenciones configuradas e ISR 3/3 | **PASS local** |
| R8. Consumer groups, balanceo y resiliencia | 12% | `kafka/docker-compose.yml`; `microservices/analytics-service/src/main/resources/application.yml`; `microservices/metrics-service/src/main/resources/application.yml` | Inspección real el 2026-12-03: 2 miembros `pedidos360-analytics`, 1 miembro `pedidos360-metrics`, lag 0 en todas las particiones; rebalanceo y recuperación de broker verificados previamente | **PASS local** |
| R9. Administración de tópicos y grupos | 6% | `KafkaAdminController`; `KafkaAdminService`; `KafkaAdminRealIntegrationTest`; `KafkaAdminControllerTest`; `KafkaAdminServiceTest`; `kafka/admin-e2e.ps1` | E2E real temporal: crear/listar/inspeccionar/actualizar tópico y verificar valores efectivos; inspeccionar grupo/offsets, rechazar cambio activo, actualizar e inspeccionar offset inactivo; limpieza verificada. Protecciones esenciales probadas con mocks, sin DELETE real | **PASS local** |

**Ponderación total: 100%.** Los resultados son locales y no acreditan despliegue de Kafka en AWS.

## Auditoría de dependencias y límites de alcance

El escaneo de cierre anterior reportó hallazgos en dependencias de desarrollo. En esta validación, `npm audit --omit=dev` reportó cero vulnerabilidades de producción; no se ejecutó ni se declara un resultado actualizado para el árbol completo de desarrollo.

La validación de solo lectura del 2026-12-03 confirmó ECS, ALB, RDS privado y RabbitMQ EC2 en la cuenta `370935937254`; RDS está `available` y no es público. El estudiante reportó que el 2026-12-02 completó login Cognito con cuentas de solicitante/aprobador, comprobó scopes diferenciados y creó dos solicitudes sintéticas; al volver a consultar desde la aplicación vio ID 1 `APROBADA` e ID 2 `RECHAZADA`. Esto acredita persistencia mediante el flujo funcional, no mediante SQL directo. El 2026-12-03, desde una sesión Cognito solicitante, `GET /solicitudes/pendientes` devolvió **HTTP 403 Forbidden**; la captura obtenida no expuso el JWT. CloudWatch confirmó `DocumentConsumer` para ID 1 y su ACK al primer intento, y no mostró procesamiento documental para ID 2; los logs no acreditan generación de un archivo PDF. La consulta SQL directa no se realizó: Session Manager Plugin 1.2.896.0 está instalado, el host SSM está `Online` y AWS STS confirma la cuenta, pero la regla de entrada RDS para 5432 solo permite un security group distinto del host SSM y no hay una regla CIDR aplicable. No se abrió túnel ni se alteró la seguridad. El backend cloud ejecuta imágenes EV2 fijadas por digest del commit `8370645abd3afd36ea0444c36275dc354b758e12`, con `KAFKA_ENABLED=false`. Kafka, Kafka UI, Kafka Admin, Analytics y Metrics no están desplegados en AWS. La matriz R1–R9 y sus resultados son **locales**; ver [estado AWS y endpoints](README.md#estado-aws-y-endpoints).

Limitaciones funcionales que deben permanecer explícitas:

- No hay outbox ni transacción distribuida entre PostgreSQL, RabbitMQ y Kafka.
- La deduplicación de Analytics es por instancia y en memoria; Metrics depende de su volumen H2 local.
- Retener el volumen de Metrics es necesario para la persistencia local; no usar H2 como almacenamiento compartido de varias réplicas.
- `business-flow-e2e.ps1` usa JWT local firmado y no sustituye Cognito real; por separado, el estudiante reportó login y flujo de negocio cloud el 2026-12-02.
- Los eventos sintéticos de resiliencia no son solicitudes reales ni prueban mensajería cloud.
