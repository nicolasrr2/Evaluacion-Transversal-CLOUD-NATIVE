# Pedidos360 — Arquitectura Kafka EFT

Este documento describe la variante local del clúster Kafka para el Bloque 01 de la Evaluación Final Transversal. La configuración EFT es independiente de los recursos Kafka de EV3 y no modifica RabbitMQ, frontend, Terraform ni AWS. La documentación y evidencias históricas de EV3 permanecen en [README-EV3.md](README-EV3.md).

## Arquitectura

[`kafka/docker-compose.yml`](kafka/docker-compose.yml) mantiene ZooKeeper y no usa KRaft:

- Tres nodos ZooKeeper (`zookeeper1`–`zookeeper3`) con IDs 1–3, puertos de quorum/election 2888/3888, healthchecks y volúmenes de datos y logs independientes.
- Tres brokers Confluent `7.9.11`, cada uno conectado a los tres nodos ZooKeeper. Los listeners internos siguen en `kafka1:29092`, `kafka2:29092` y `kafka3:29092`; los listeners externos se publican en loopback en `19092`–`19094`.
- Los cuatro tópicos de solicitudes, analítica y DLT se inicializan de forma idempotente con tres particiones, RF=3 y `min.insync.replicas=2`.
- Kafka UI usa el nombre visual `Pedidos360-EFT` y está disponible en `http://127.0.0.1:18088`.
- Analytics, Metrics y Kafka Admin se conservan en el perfil `apps`; sus puertos EFT son `28085` y `28086` para Metrics y Kafka Admin.

## Aislamiento respecto de EV3

El proyecto Compose EFT es `pedidos360-eft`. No se fijan `container_name`: Compose genera nombres separados por proyecto y separa red y volúmenes nombrados. Los puertos host EFT (19092–19094, 18088, 28085 y 28086) no reutilizan los puertos publicados por la configuración EV3. Los clientes dentro de Compose siguen usando los listeners internos.

El ensemble y los brokers EFT usan volúmenes nuevos del proyecto EFT, no montan ni convierten los datos de EV3. No cambie `-p pedidos360-eft` por el proyecto de EV3 ni configure volúmenes externos. No se debe iniciar un nuevo ensemble montando los directorios Kafka/ZooKeeper existentes de EV3. No es necesario detener ni eliminar recursos EV3 para levantar EFT. Nunca use `docker compose down -v` para esta configuración.

## Levantar y validar

Desde PowerShell, en la raíz del repositorio:

```powershell
docker compose -p pedidos360-eft -f kafka\docker-compose.yml config
docker compose -p pedidos360-eft -f kafka\docker-compose.yml up -d
.\kafka\validate-cluster.ps1
```

El validador no crea, inicia, detiene ni elimina contenedores. Comprueba el estado `healthy` de los seis nodos, los roles ZooKeeper (1 líder y 2 seguidores), los tres IDs de broker registrados, el resultado exitoso del inicializador de tópicos, las particiones/réplicas/min ISR/ISR por tópico y el estado `online` de Kafka UI con metadata de los tres brokers. Si el clúster no está levantado, informa el servicio faltante y termina.

Para levantar los servicios de aplicación opcionales:

```powershell
docker compose -p pedidos360-eft -f kafka\docker-compose.yml --profile apps up -d --build --scale analytics-service=2 analytics-service metrics-service kafka-admin-service
```

Los E2E `kafka\admin-e2e.ps1` y `kafka\error-resilience-e2e.ps1` resuelven brokers en el proyecto EFT. El test Admin requiere el perfil `apps`. El E2E de negocio también requiere los servicios PostgreSQL y RabbitMQ locales del repositorio; no los inicia ni los modifica como parte de levantar Kafka EFT. Los scripts de E2E crean recursos temporales; el validador de clúster es de solo lectura.

## Evidencia EFT (2026-12-14)

### Compilación e integración

| Módulo / prueba | Resultado |
|---|---|
| Analytics — `mvn -B clean verify` | BUILD SUCCESS; 7 pruebas, 0 fallidas, 0 errores, 0 omitidas |
| Metrics — `mvn -B clean verify` | BUILD SUCCESS; 3 pruebas, 0 fallidas, 0 errores, 0 omitidas |
| Kafka Admin — `mvn -B clean verify` | BUILD SUCCESS; 25 pruebas, 0 fallidas, 0 errores, 1 omitida por condición de integración |
| `KafkaAdminRealIntegrationTest` | 1 aprobada contra `localhost:19092,localhost:19093,localhost:19094`; tópico temporal eliminado |

### Servicios y E2E

- Antes de iniciar las aplicaciones había 4.11 GiB libres en el host y Docker tenía 7.7 GiB asignados. Analytics (una instancia), Metrics y Kafka Admin quedaron `Up` en el proyecto EFT.
- Analytics respondió HTTP 200 / `UP` en `/actuator/health` desde la red Compose. Metrics y Kafka Admin respondieron `UP` en sus endpoints de salud; `/api/metrics` y `/admin/cluster` respondieron correctamente.
- Los grupos `pedidos360-analytics` y `pedidos360-metrics` quedaron `Stable`, asignados a sus tres particiones respectivas.
- `admin-e2e.ps1`: ejecución final aprobada. Verificó clúster y brokers; creó y describió un tópico temporal RF=3; elevó particiones de 1 a 2; cambió retención de 60000 a 120000 ms y validó min ISR=2; comprobó tópico duplicado HTTP 409, offsets activos HTTP 409, partición inválida HTTP 400, actualización e inspección de offsets inactivos; terminó `CLEANUP_OK`. Tópico y consumer group temporales no quedaron en el clúster.
- `error-resilience-e2e.ps1`: aprobado. Procesó eventos sintéticos, envió 5 eventos inválidos a la DLT de solicitudes y 3 a la DLT analítica, validó rechazo de `eventId` nulo y tipos/estados incompatibles, recuperación transitoria con un evento derivado, agotamiento de reintentos a DLT y deduplicación de eventos/métricas. Los tópicos y grupos `eft-lab-*` no quedaron; los procesos temporales liberaron 18084–18086.
- Durante la validación Admin se corrigió el prefijo temporal para respetar la allowlist del servicio (`ev3-admin-test-*`) y se hizo acotado a 15 segundos el reintento de listado ante respuestas transitorias. Dos intentos iniciales fallaron (borrado HTTP 409 por prefijo no permitido y un GET HTTP 503 transitorio); la ejecución final aprobó y limpió los recursos.
- `business-flow-e2e.ps1` **no ejecutado** por depender de PostgreSQL y RabbitMQ anteriores.

### Aislamiento del flujo integral pendiente

`business-flow-e2e.ps1` usa nombres fijos `pedidos360-postgres` y `pedidos360-rabbitmq-1..3`, base `pedidos360`, puertos PostgreSQL 5432, RabbitMQ 5672–5674 y Management 15672. Si PostgreSQL está detenido, el script ejecuta `docker start pedidos360-postgres`; también lee las credenciales locales desde la configuración de los contenedores. El flujo inserta solicitudes y crea temporalmente un trigger y una función PostgreSQL antes de eliminarlos en `finally`.

Para el siguiente bloque integral, no ejecutar este script tal cual contra EV3. Preparar primero PostgreSQL y RabbitMQ exclusivamente locales para EFT, con proyectos, nombres de contenedor, volúmenes y puertos distintos; adaptar el script para recibir esos nombres, puertos y endpoints explícitamente y conectar sus procesos Java al Kafka EFT (`localhost:19092–19094`). Usar una base desechable local, verificar que trigger/función y datos de prueba quedan aislados, y no iniciar ni modificar los contenedores anteriores. No apuntarlo a AWS/RDS ni a otra base compartida.

### Estado final del clúster

La ejecución final de `validate-cluster.ps1` terminó `CLUSTER_VALIDATION_PASS`: tres ZooKeeper saludables (líder `zookeeper3`, seguidores `zookeeper1` y `zookeeper2`), tres brokers saludables/registrados, Kafka UI `online` conectada a brokers 1–3 y los cuatro tópicos con 3 particiones, RF=3, `min.insync.replicas=2` e ISR completo.

Un proceso Java ejecutado fuera de Compose debe conectarse con:

```powershell
$env:KAFKA_BOOTSTRAP_SERVERS = "localhost:19092,localhost:19093,localhost:19094"
```

El entorno cloud conserva Kafka deshabilitado por defecto; esta configuración es exclusivamente local.
