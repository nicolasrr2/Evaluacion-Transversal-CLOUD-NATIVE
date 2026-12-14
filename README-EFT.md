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

Un proceso Java ejecutado fuera de Compose debe conectarse con:

```powershell
$env:KAFKA_BOOTSTRAP_SERVERS = "localhost:19092,localhost:19093,localhost:19094"
```

El entorno cloud conserva Kafka deshabilitado por defecto; esta configuración es exclusivamente local.
