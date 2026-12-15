# Pedidos360 — Evaluación Final Transversal DSY1107

Documentación definitiva de la Evaluación Final Transversal de Desarrollo Cloud Native I

## Estado EFT

| Área | Resultado acreditado |
|---|---|
| Backend Java | 20/20 pruebas aprobadas. |
| Angular | 34/34 pruebas aprobadas. |
| Integración local | RabbitMQ, Kafka y PostgreSQL aprobados mediante las pruebas integrales locales. |
| Contenedores Java | Se crean y verifican ocho repositorios ECR y ocho imágenes Java. |
| ECS | Ocho servicios ejecutándose con las imágenes EFT correspondientes. |
| Balanceador | ALB backend saludable. |
| RabbitMQ | Migrado a Docker Compose en EC2; tres nodos operativos, sin alarmas ni particiones; tres volúmenes respaldados y verificados con SHA-256; seis colas quorum con consumidores activos. |
| Kafka | Tres ZooKeeper y tres brokers saludables; cuatro tópicos, tres particiones, RF=3, ISR=3 y `min.insync.replicas=2`; Kafka UI responde por HTTP. |
| Terraform | `terraform apply` completado correctamente. |
| Imágenes EFT | Las ocho imágenes corresponden al commit de aplicación `cf84b7c613955bfb35e0142319b81f6f980dff6d` y están fijadas por digest. |

Pendientes explícitos: publicar Angular EFT en AWS Amplify y ejecutar pruebas funcionales cloud de Cognito, API Gateway, CRUD, producción y consumo de eventos, DLQ, administración RabbitMQ y administración Kafka.

No se ha acreditado la aprobación integral de la rúbrica. Ningún indicador se considera aprobado solo por existir en Terraform o por haber sido probado en una evaluación anterior.

## Descripción del proyecto

Pedidos360 administra solicitudes de compra o servicio. Un solicitante crea, consulta, modifica o elimina sus solicitudes; un aprobador consulta pendientes y aprueba o rechaza. El backend persiste en PostgreSQL y publica eventos a RabbitMQ y Kafka después del commit. Los servicios Java consumen estos eventos para notificaciones, documentos, auditoría, analítica y métricas.

## Arquitectura general

```mermaid
flowchart LR
    SPA[Angular 20] -->|OAuth2 Authorization Code + PKCE| COG[Cognito]
    SPA -->|Bearer JWT| APIGW[API Gateway HTTP]
    COG -->|JWT y grupos| APIGW
    APIGW -->|JWT authorizer y scopes| VPL[VPC Link]
    VPL --> ALB[ALB interno]
    ALB --> ECSB[ECS Backend Java]
    ECSB --> RDS[(PostgreSQL RDS)]

    ECSB -->|topic/direct events| RMQ[RabbitMQ 3 nodos]
    RMQ --> NOTI[Notificaciones]
    RMQ --> DOC[Documentos]
    RMQ --> AUD[Auditoría]

    ECSB -->|eventos Kafka| KFK[Kafka: 3 ZooKeeper + 3 brokers]
    KFK --> ANA[Analytics]
    ANA --> MET[Metrics]
    KFK --> KADM[Kafka Admin]
    RMQ --> RADM[Rabbit Admin]
    KFK --> UI[Kafka UI]
```

La infraestructura cloud desplegada usa ECS, ECR, API Gateway, Cognito, RDS, ALB, RabbitMQ EC2 y Kafka EC2. Los contenedores locales usan Docker Compose.

## Tecnologías

| Capa | Tecnología |
|---|---|
| Frontend | Angular 20, TypeScript, RxJS |
| Backend | Java 17, Spring Boot 3.3.5, Spring MVC, JPA, Spring Security |
| Identidad | Amazon Cognito, OAuth2, OIDC, JWT, PKCE S256 |
| Persistencia | PostgreSQL 16 local y Amazon RDS PostgreSQL |
| RabbitMQ | RabbitMQ 4, Docker Compose, exchanges topic/direct, quorum queues, DLX/DLQ |
| Kafka | Apache Kafka, tres ZooKeeper, tres brokers, Kafka UI |
| Infraestructura | Terraform, AWS ECS/ECR/EC2/RDS/API Gateway/Cognito/ALB/Amplify |
| CI/CD | GitHub Actions |

## Estructura del repositorio

```text
.github/
backend/
frontend/
kafka/
microservices/
rabbitmq/
terraform/
.gitattributes
.gitignore
README.md
```

`terraform/recovery-block008` ya fue retirado del repositorio activo y archivado fuera de Git. No debe restaurarse ni copiarse al directorio activo.

## Responsabilidad de los ocho servicios Java

| Servicio | Responsabilidad |
|---|---|
| Backend | API REST de solicitudes, persistencia JPA, autorización JWT, publicación RabbitMQ/Kafka. |
| notificaciones-service | Consume eventos RabbitMQ y registra el procesamiento de notificaciones; no envía correos reales. |
| documentos-service | Consume aprobaciones RabbitMQ y registra el procesamiento documental; no genera PDF reales. |
| auditoria-service | Consume eventos directos RabbitMQ y conserva la trazabilidad de operaciones mediante auditoría y DLQ. |
| rabbit-admin-service | Administra exchanges, colas y bindings RabbitMQ por REST. |
| analytics-service | Consume eventos de solicitudes desde Kafka y publica eventos analíticos. |
| metrics-service | Consume eventos analíticos Kafka y expone métricas consultables. |
| kafka-admin-service | Administra tópicos y consumer groups Kafka por REST. |

## Seguridad: Cognito, JWT, OAuth2, OIDC y PKCE

La SPA usa el flujo OAuth2 Authorization Code con PKCE S256 y sin client secret. Cognito entrega `id_token` y `access_token`; API Gateway valida issuer, audiencia y scopes, mientras Spring Security valida firma, issuer, audiencia, grupos y scopes.

| Grupo Cognito | Scopes | Operaciones |
|---|---|---|
| `solicitantes` | `solicitudes/read`, `solicitudes/write` | Consultar propias, crear, actualizar y eliminar. |
| `aprobadores` | `solicitudes/read`, `solicitudes/approve` | Consultar pendientes y decidir solicitudes. |

No desactivar JWT, guards, scopes o validación de roles para pruebas. No versionar credenciales, tokens, `.env`, state o planes Terraform.

## Endpoints REST

Base local del backend: `http://localhost:8080`.

| Método | Ruta | Uso |
|---|---|---|
| `GET` | `/solicitudes/mias` | Solicitudes propias del solicitante. |
| `GET` | `/solicitudes/pendientes` | Solicitudes pendientes para aprobador. |
| `GET` | `/solicitudes/{id}` | Detalle autorizado de una solicitud. |
| `POST` | `/solicitudes` | Crear solicitud. |
| `PUT` | `/solicitudes/{id}` | Actualizar solicitud propia. |
| `DELETE` | `/solicitudes/{id}` | Eliminar solicitud propia. |
| `PATCH` | `/solicitudes/{id}/decision` | Aprobar o rechazar. |

Servicios auxiliares locales:

| Servicio | Puerto/ruta |
|---|---|
| Rabbit Admin | `8084`, `/admin/queues`, `/admin/exchanges`, `/admin/bindings` |
| Metrics | `8085`, `/api/metrics`, `/api/metrics/requests/{solicitudId}` |
| Kafka Admin | `8086`, rutas administrativas controladas |
| Kafka UI | `8088` |
| RabbitMQ Management | `15672`, `15673`, `15674` |

## PostgreSQL

El backend usa PostgreSQL/JPA localmente con `jdbc:postgresql://localhost:5432/pedidos360` y Amazon RDS PostgreSQL en ECS. El esquema se administra mediante las entidades JPA y el proceso de arranque. RDS no es público y no se realizaron consultas SQL ni pruebas CRUD cloud EFT dentro de esta organización.

## RabbitMQ

El clúster EFT usa tres nodos Docker Compose en EC2, tres volúmenes independientes y seis colas quorum: tres principales y tres DLQ.

| Tipo | Recurso | Binding/routing |
|---|---|---|
| Topic | `pedidos360.solicitudes.events` | Routing keys de creación, aprobación y rechazo. |
| Direct | `pedidos360.solicitudes.audit` | Eventos directos de auditoría. |
| Topic/DLX | `pedidos360.dlx` | Notificaciones, documentos y auditoría a sus DLQ. |
| Principal | `pedidos360.notificaciones.queue` | Notificaciones. |
| Principal | `pedidos360.documentos.queue` | Documentos. |
| Principal | `pedidos360.auditoria.queue` | Auditoría. |
| DLQ | `pedidos360.notificaciones.dlq` | Mensajes agotados de notificaciones. |
| DLQ | `pedidos360.documentos.dlq` | Mensajes agotados de documentos. |
| DLQ | `pedidos360.auditoria.dlq` | Mensajes agotados de auditoría. |

Los consumidores usan ACK manual, prefetch limitado y reintentos configurados. Los mensajes agotados se envían al DLX sin reencolado.

## Kafka

La plataforma EFT tiene:

- Tres ZooKeeper.
- Tres brokers Kafka.
- Cuatro tópicos:
  - `pedidos360.solicitudes.events`
  - `pedidos360.solicitudes.analytics`
  - `pedidos360.solicitudes.events.DLT`
  - `pedidos360.solicitudes.analytics.DLT`
- Tres particiones por tópico.
- Replication Factor 3.
- ISR 3/3.
- `min.insync.replicas=2`.
- Kafka UI accesible mediante HTTP.

## Ejecución local reproducible

### Requisitos

- Git
- Java 17
- Maven
- Node.js compatible con Angular 20
- Docker Desktop
- PowerShell
- Terraform para validaciones estáticas

### 1. PostgreSQL

```powershell
Set-Location backend
docker compose up -d
```

### 2. RabbitMQ

```powershell
Copy-Item rabbitmq\.env.example rabbitmq\.env -ErrorAction SilentlyContinue
docker compose --env-file rabbitmq\.env -f rabbitmq\docker-compose.yml up -d
.\rabbitmq\validate-cluster.ps1
```

No publicar `.env`, usuario ni contraseña.

### 3. Kafka

```powershell
docker compose -f kafka\docker-compose.yml up -d
.\kafka\validate-cluster.ps1
```

Kafka UI: `http://127.0.0.1:8088`.

### 4. Backend

```powershell
Set-Location backend
$env:RABBITMQ_ADDRESSES = "localhost:5672,localhost:5673,localhost:5674"
$env:RABBITMQ_USERNAME = "<usuario-local>"
$env:RABBITMQ_PASSWORD = "<contraseña-local>"
$env:KAFKA_ENABLED = "true"
mvn spring-boot:run
```

### 5. Microservicios

Ejecutar cada servicio necesario desde su directorio con `mvn spring-boot:run`. Los puertos son 8082 (documentos), 8083 (auditoría), 8084 (Rabbit Admin), 8085 (Metrics) y 8086 (Kafka Admin); el backend usa 8080.

### 6. Frontend

```powershell
Set-Location frontend
npm ci
npm start
```

Abrir `http://localhost:4200`. Ajustar solo URLs públicas y IDs Cognito de `frontend/public/config.json`/`config/config.development.json`. No añadir un client secret.

## Pruebas acreditadas

- Backend Java: 20/20 pruebas aprobadas.
- Angular: 34/34 pruebas aprobadas.
- Pruebas integrales locales RabbitMQ, Kafka y PostgreSQL aprobadas.
- Tres nodos RabbitMQ, seis colas quorum y consumidores operativos verificados.
- Tres brokers Kafka, cuatro tópicos y Kafka UI verificados.
- Terraform `apply` completado.

Ejecutar las comprobaciones locales mínimas sin repetir suites exhaustivas ya acreditadas:

```powershell
Set-Location backend
mvn -B test

Set-Location ..\frontend
npm test -- --watch=false --browsers=ChromeHeadless
npm run build
```

Los scripts `kafka/*-e2e.ps1` y `rabbitmq/e2e.ps1` son pruebas funcionales y pueden crear recursos temporales. Ejecutarlos solo en entornos locales explícitos.

## Infraestructura AWS y CI/CD

Terraform administra Cognito, API Gateway, VPC Link, ALB, ECS, ECR, RDS, EC2 RabbitMQ y EC2 Kafka. GitHub Actions contiene workflows de compilación y despliegue manual. AWS Academy puede usar credenciales temporales; no copiar ni registrar secretos.

Los ocho repositorios ECR y las ocho imágenes se verificaron. Las imágenes están fijadas por digest y se alinean con el commit `cf84b7c613955bfb35e0142319b81f6f980dff6d`. `terraform/ecs.tf` y `terraform/kafka.tf` contienen cambios pendientes válidos y no deben perderse ni revertirse.

Amplify no contiene el artefacto EFT publicado al cierre del 14-12-2026. La publicación corresponde a una tarea posterior.

## Matriz oficial de 26 indicadores

Solo se usan resultados EFT acreditados. “Local” no equivale a prueba cloud.


## Scripts operativos

Los scripts en `terraform/scripts/` permiten preparar y ejecutar validaciones controladas:

- `Deploy-Frontend.ps1`
- `Publish-Images.ps1`
- `Prepare-EcsDeployment.ps1`
- `Test-CloudInfrastructure.ps1`
- `Test-CloudBusinessFlow.ps1`
- `Test-CloudMessaging.ps1`
- `Test-CloudAdmin.ps1`
- `Open-CloudConsole.ps1`
- `Test-RabbitTwoNodesDemo.ps1`
- `Test-PostgresCompatibility.ps1`

Los scripts de publicación, despliegue y administración requieren confirmación explícita. Los scripts cloud registran PASS, FAIL, BLOCKED o NOT RUN sin interpretar una restricción IAM como éxito.
