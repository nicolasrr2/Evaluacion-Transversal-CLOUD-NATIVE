# Pedidos360 — Evaluación Final Transversal DSY1107

Documentación definitiva de la Evaluación Final Transversal de Desarrollo Cloud Native I

## Estado EFT

Rama `eft-final`; commit de aplicación `b892ddd618c9461c266bbaa7d6dd69757ea70f8c`.

| Área | Estado y evidencia |
|---|---|
| Backend Java | 20/20 pruebas aprobadas en la última ejecución informada. Backend ECS revisión 3 RUNNING; target del ALB healthy en la última verificación. |
| Angular | 34/34 pruebas y build aprobados en la última ejecución informada. Amplify job 3 `SUCCEED`; paquete publicado previamente cotejado con SHA-256. |
| PowerShell | 14/14 pruebas focalizadas aprobadas para `Deploy-Frontend.ps1` en la ejecución informada. |
| API Gateway/Cognito | API `rg1s7zzjuc`, siete rutas JWT, VPC Link `AVAILABLE`, OIDC discovery HTTP 200. Rutas protegidas rechazaron solicitudes sin JWT y con JWT malformado (HTTP 401). No se obtuvo un JWT válido en esta sesión. |
| Usuarios Cognito | Existe al menos un usuario confirmado en cada grupo: `solicitantes` y `aprobadores`. No se muestran identidades. |
| ECS | Las ocho tareas de los servicios esperados estaban RUNNING en consultas de solo lectura. RUNNING no demuestra por sí solo procesamiento funcional. |
| RabbitMQ | EC2 `i-076d0a8942e0598d2` RUNNING y Online en SSM. Compose cloud validado sintácticamente. La UI responde HTTP 200; `/api/overview` requiere autenticación (HTTP 401), por lo que la topología no se releyó en esta sesión. |
| Kafka | EC2 `i-0b856ebabe64b6f72` RUNNING y Online en SSM. Kafka UI responde HTTP 200; API lista un clúster, tres brokers y cuatro tópicos, cada uno con tres particiones y tres réplicas. ISR y `min.insync.replicas` constan en verificación previa del 14-12-2026; no se releyeron ahora. |
| Pruebas integrales cloud | CRUD autenticado, persistencia RDS, flujos reales Rabbit/Kafka, DLQ y operaciones administrativas siguen pendientes de autorización y/o sesión interactiva. |
| AWS Academy | `AccessDeniedException` por denegación explícita `voc-cancel-cred`; no se modificaron recursos AWS ni se ejecutó Terraform apply. |
| Conectividad privada de administración | Reglas Terraform locales preparadas: Rabbit Admin TCP/8084 desde el SG RabbitMQ y Kafka Admin TCP/8086 desde el SG Kafka. No aplicadas a AWS. |
| Kafka local | Pruebas de administración temporal y resiliencia/DLT aprobadas; tópicos y consumer groups de prueba eliminados. Los contenedores Compose existentes permanecen intactos. |
| RabbitMQ local de dos nodos | Demo aislada en RabbitMQ 4.3.6: dos nodos activos, sin particiones; exchange, cola durable temporal y binding creados; el mismo mensaje se publicó y consumió. Topología, contenedores, volúmenes y red de demo eliminados. No se alteró el clúster cloud de tres nodos. |

No se declara aprobada la rúbrica completa. Los resultados históricos se identifican como tales; no equivalen a una nueva prueba de extremo a extremo en esta sesión.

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

Comprobaciones cloud de solo lectura: pool `us-east-1_JmQfZuP0u`; grupos con usuario confirmado; cliente OAuth público con Authorization Code y scopes `openid`, `email`, `profile`; discovery OIDC del issuer HTTP 200. Se comprobó rechazo HTTP 401 sin token y con token malformado. Falta completar un login real con PKCE, probar un JWT emitido por Cognito y acreditar autorización con ambos perfiles.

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

La persistencia cloud se considera pendiente hasta ejecutar un flujo autenticado de creación/consulta/edición y comprobar la persistencia mediante una lectura posterior.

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

La topología y los seis recursos quorum constan en la verificación previa del 14-12-2026. En esta sesión solo se comprobó EC2/SSM y la respuesta HTTP de la UI; la lectura de `/api/overview` devolvió 401 sin credenciales. No se publicaron mensajes ni se purgaron colas. La prueba cloud de consumidores y redirección real a cada DLQ queda pendiente.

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

En la comprobación de solo lectura actual, Kafka UI enumeró el clúster `Pedidos360-Cloud`, tres brokers y cuatro tópicos (`pedidos360.solicitudes.events`, `pedidos360.solicitudes.analytics` y sus dos `.DLT`), con tres particiones y factor de réplica tres por tópico. La verificación previa del 14-12-2026 informó ISR=3 y `min.insync.replicas=2`; estos dos valores no se volvieron a consultar. No se produjeron/consumieron eventos EFT ni se modificaron tópicos productivos en esta sesión.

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
Set-Location (git rev-parse --show-toplevel)
Set-Location .\backend
docker compose up -d
```

### 2. RabbitMQ

```powershell
Set-Location (git rev-parse --show-toplevel)
if (-not (Test-Path .\rabbitmq\.env)) { Copy-Item .\rabbitmq\.env.example .\rabbitmq\.env }
docker compose --env-file .\rabbitmq\.env -f .\rabbitmq\docker-compose.yml up -d
.\rabbitmq\validate-cluster.ps1
```

No publicar `.env`, usuario ni contraseña.

### 3. Kafka

```powershell
Set-Location (git rev-parse --show-toplevel)
docker compose -f .\kafka\docker-compose.yml up -d
.\kafka\validate-cluster.ps1
```

Kafka UI: `http://127.0.0.1:8088`.

### 4. Backend

```powershell
Set-Location (git rev-parse --show-toplevel)
Set-Location .\backend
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
Set-Location (git rev-parse --show-toplevel)
Set-Location .\frontend
npm ci
npm start
```

Abrir `http://localhost:4200`. Ajustar solo URLs públicas y IDs Cognito de `frontend/public/config.json`/`config/config.development.json`. No añadir un client secret.

## Pruebas acreditadas

- Backend Java: 20/20 y Angular: 34/34 en las últimas ejecuciones informadas; no se repitieron.
- Pester: 17/17 pruebas focalizadas aprobadas, incluida la sintaxis de scripts PowerShell, los contratos de reglas SG privadas y la regresión del contrato REST RabbitMQ.
- `kafka/admin-e2e.ps1`: PASS; tópico temporal con RF=3, configuración y particiones modificadas; duplicado HTTP 409, offsets activos protegidos e inactivos actualizados; recursos temporales limpiados.
- `kafka/error-resilience-e2e.ps1`: PASS; DLT de eventos inválidos, recuperación al aparecer tópico de salida, deduplicación, métricas y agotamiento de reintentos verificados con datos sintéticos.
- Las pruebas integrales locales RabbitMQ/PostgreSQL aprobadas anteriormente no se repitieron. La demo aislada RabbitMQ 4.3.6 acreditó exactamente dos nodos activos/en disco, cero particiones, creación del exchange/cola/binding, publicación y consumo del mismo payload; se verificó la eliminación de la topología temporal.
- Validación de solo lectura en esta sesión: 8 tareas ECS RUNNING; API Gateway con siete rutas JWT y VPC Link disponible; Kafka UI lista 3 brokers y 4 tópicos con 3 particiones/RF=3; raíz de las UIs RabbitMQ y Kafka HTTP 200.
- Terraform: `fmt -check -recursive` y `validate` aprobados; `git diff --check` aprobado.
- La demo RabbitMQ usó únicamente el proyecto, la red y los volúmenes aislados `pedidos360-rabbitmq-demo-two-nodes`; al concluir no quedaron contenedores, volúmenes ni red de demo. Los Compose existentes de RabbitMQ y Kafka permanecieron intactos.
- No se ejecutaron pruebas autenticadas cloud ni se modificó AWS. Las pruebas Kafka fueron exclusivamente locales y eliminaron sus recursos temporales.

Ejecutar las comprobaciones locales mínimas sin repetir suites exhaustivas ya acreditadas:

```powershell
Set-Location backend
mvn -B test

Set-Location ..\frontend
npm test -- --watch=false --browsers=ChromeHeadless
npm run build
```

Los scripts `terraform/scripts/Test-CloudBusinessFlow.ps1` y `Test-CloudMessaging.ps1` realizan escrituras cloud cuando se pasan sus autorizaciones explícitas. El primero crea tres solicitudes: elimina la solicitud usada para CRUD y deja una aprobada y otra rechazada. El segundo crea y aprueba una solicitud y genera eventos. Ambos usan el prefijo `EFT-VALIDACION-`. `Test-CloudAdmin.ps1` crea recursos Rabbit/Kafka temporales y los limpia; requiere autorización separada y credenciales protegidas para verificar Rabbit Management. No ejecutar hasta contar con autorización expresa y tokens obtenidos mediante inicio de sesión interactivo.

Las pruebas negativas de DLQ/DLT y `rabbitmq/e2e.ps1` pueden publicar mensajes. No ejecutarlas en colas productivas ni sin un procedimiento aislado y autorización.

## Infraestructura AWS y CI/CD

Terraform administra Cognito, API Gateway, VPC Link, ALB, ECS, ECR, RDS, EC2 RabbitMQ y EC2 Kafka. GitHub Actions contiene workflows de compilación y despliegue manual. AWS Academy puede usar credenciales temporales; no copiar ni registrar secretos.

La cuenta AWS Academy está bloqueada por una denegación explícita de `voc-cancel-cred`. Para habilitar acceso privado a los servicios administrativos, los cambios locales añaden ingress TCP/8084 al SG de microservicios solo desde el SG RabbitMQ y TCP/8086 solo desde el SG Kafka. No hay reglas CIDR ni puertos públicos. `terraform fmt` y `terraform validate` pasaron; los cambios no se aplicaron.

Después de resolver IAM y revisar/aplicar esos cambios con autorización, obtener las IP privadas actuales de las tareas ECS y abrir dos sesiones SSM desde terminales separadas:

```powershell
aws ssm start-session `
  --target i-076d0a8942e0598d2 `
  --document-name AWS-StartPortForwardingSessionToRemoteHost `
  --parameters '{"host":["<IP_PRIVADA_RABBIT_ADMIN>"],"portNumber":["8084"],"localPortNumber":["18084"]}' `
  --region us-east-1

aws ssm start-session `
  --target i-0b856ebabe64b6f72 `
  --document-name AWS-StartPortForwardingSessionToRemoteHost `
  --parameters '{"host":["<IP_PRIVADA_KAFKA_ADMIN>"],"portNumber":["8086"],"localPortNumber":["18086"]}' `
  --region us-east-1
```

Con ambos túneles activos, `terraform/scripts/Test-CloudAdmin.ps1` recibe `http://127.0.0.1:18084` y `http://127.0.0.1:18086`; sus escrituras requieren su autorización interactiva separada. Esta sesión no consultó ni cambió AWS.

La cuenta utilizada es `370935937254`, región `us-east-1`. API Gateway: `https://rg1s7zzjuc.execute-api.us-east-1.amazonaws.com`. Frontend Amplify: `https://main.dtxusjagr41he.amplifyapp.com/`. En el último historial consultado, Amplify job 3 `SUCCEED`, job 2 `CANCELLED` y job 1 `SUCCEED`; no se inició un job nuevo.

ECS cluster: `dsy1107-romo3219801-cluster`. RabbitMQ EC2: `i-076d0a8942e0598d2`. Kafka EC2: `i-0b856ebabe64b6f72`. El state Terraform autoritativo se conserva en almacenamiento privado fuera del repositorio; no copiarlo ni publicarlo.

Los ocho repositorios ECR y las imágenes fijadas por digest se verificaron anteriormente. No reconstruir ni publicar imágenes como parte de estas comprobaciones. Los cambios locales pendientes deben revisarse con `git status`; no se ejecutaron commit ni push.

## Matriz oficial de 26 indicadores

La ponderación y los títulos reflejan las dos rúbricas oficiales proporcionadas (12 indicadores de encargo y 14 de presentación). Los requisitos se resumen para facilitar la trazabilidad; no sustituyen el texto de las pautas. `PENDIENTE` significa que falta una evidencia necesaria, no que el código no exista. Las pruebas locales no se presentan como evidencia cloud.

### Encargo (12 indicadores; ponderación total 100%)

| # | Indicador / requisito resumido | Peso | Componente / evidencia | Estado | Pendiente |
|---|---|---:|---|---|---|
| 1 | Backend Java: API de solicitudes, reglas y pruebas | 11% | `backend/`; 20/20 pruebas históricas; ECS backend RUNNING y ALB healthy en última consulta | PENDIENTE | CRUD con JWT válido y ambos roles en cloud |
| 2 | Frontend Angular: interfaz y flujos de solicitudes | 9% | `frontend/src/app/`; 34/34 pruebas, build y Amplify job 3 `SUCCEED` | PENDIENTE | Flujo funcional autenticado contra API Gateway |
| 3 | Frontend integrado con IDaaS | 6% | `frontend/src/app/core/auth.service.ts`, `terraform/cognito.tf`; cliente OAuth público y PKCE configurados | PENDIENTE | Login Authorization Code/PKCE real |
| 4 | Seguridad JWT del backend/API | 6% | `terraform/apigateway.tf`, `backend/src/main/java/cl/duoc/dsy1107/pedidos360/config/SecurityConfig.java`; solicitudes sin token y malformadas rechazadas con 401 | PENDIENTE | Token Cognito válido, scopes y roles correctos |
| 5 | Base de datos cloud | 6% | `terraform/rds.tf`, `backend/src/main/resources/application.yml` | PENDIENTE | Persistencia CRUD cloud verificable |
| 6 | RabbitMQ desplegado con Compose en cloud | 8% | `rabbitmq/docker-compose.cloud.yml`; verificación previa de 3 nodos/6 colas; EC2 RUNNING y SSM Online | PASS | Reconfirmar topología actual con Management |
| 7 | Integración y consumo de eventos RabbitMQ | 12% | `backend/src/main/java/cl/duoc/dsy1107/pedidos360/messaging/`, servicios Notificaciones/Documentos/Auditoría | PENDIENTE | Correlacionar evento EFT con ACK de consumidores cloud |
| 8 | Dead Letter Queue RabbitMQ | 6% | `backend/src/main/java/cl/duoc/dsy1107/pedidos360/messaging/config/RabbitTopologyConfig.java`, consumidores DLQ | PENDIENTE | Mensaje EFT controlado y evidencia de redirección a cada DLQ |
| 9 | Administración RabbitMQ | 6% | `microservices/rabbit-admin-service/`, `terraform/scripts/Test-CloudAdmin.ps1` | PENDIENTE | Operaciones temporales de exchange/queue/binding y lectura verificada |
| 10 | Kafka cloud desplegado con Compose | 15% | `kafka/docker-compose.cloud.yml`, `kafka/init-topics.sh`; UI actual confirma 3 brokers y 4 topics | PASS | Reconfirmar ZooKeeper, ISR y min ISR |
| 11 | Integración Kafka: producción, consumo y analítica | 10% | `kafka/error-resilience-e2e.ps1`: producción/consumo, analytics, métricas y DLT locales aprobados; no equivalen a evidencia AWS | PENDIENTE | Evento EFT correlacionado con Analytics y Metrics cloud |
| 12 | Administración Kafka | 5% | `kafka/admin-e2e.ps1` probó CRUD local de tópico/grupo; `Test-CloudAdmin.ps1` pendiente en AWS | PENDIENTE | Repetir con tópico temporal en el clúster cloud |

### Presentación (14 indicadores; ponderación total 100%)

| # | Indicador / requisito resumido | Peso | Componente / evidencia | Estado | Pendiente |
|---|---|---:|---|---|---|
| 1 | Instancia API Manager/API Gateway desplegada | 7% | `terraform/apigateway.tf`; API presente, siete rutas JWT y VPC Link `AVAILABLE` | PASS | Ninguno para existencia/configuración |
| 2 | Rutas API conectadas al backend | 9% | `terraform/apigateway.tf` integración HTTP proxy/VPC Link; rutas protegidas responden 401 sin token | PENDIENTE | Solicitud autorizada hasta backend con JWT válido |
| 3 | Frontend conectado a API Manager, sin acceso directo al backend | 9% | `frontend/public/config.json`, `frontend/src/app/core/runtime-config.service.ts`; API URL pública de API Gateway | PENDIENTE | Acreditar flujo de UI autenticado y las solicitudes enviadas a API Gateway |
| 4 | Validación de JWT y autorización | 10% | `terraform/apigateway.tf`, `backend/src/main/java/cl/duoc/dsy1107/pedidos360/config/SecurityConfig.java`; 401 sin token/malformado | PENDIENTE | JWT válido, scopes, acceso por rol y denegación de rol incorrecto |
| 5 | Tenant/pool y usuarios por perfil | 6% | Cognito pool; un usuario confirmado observado en cada grupo | PASS | Probar login de ambos perfiles sin cambiar credenciales |
| 6 | OAuth2, OIDC y JWT | 11% | Cliente Cognito Authorization Code/PKCE, discovery OIDC HTTP 200 | PENDIENTE | Completar intercambio de código y validar JWT real |
| 7 | Despliegue integrado en AWS | 9% | Ocho tareas ECS RUNNING, backend healthy, Amplify job 3 `SUCCEED`; EC2 Rabbit/Kafka RUNNING | PASS | Pruebas E2E funcionales siguen pendientes |
| 8 | Demostración de dos nodos RabbitMQ | 2% | `rabbitmq/docker-compose.demo-two-nodes.yml`; RabbitMQ 4.3.6; exchange, cola durable temporal, binding, publicación y consumo del mismo mensaje por Management; recursos aislados limpiados | PASS | Ninguna para la demo local; no reducir cloud |
| 9 | Cluster RabbitMQ funcional de dos nodos | 5% | `cluster_status`: exactamente `rabbit@demo-rabbitmq-1` y `rabbit@demo-rabbitmq-2` en `running_nodes`/`disk_nodes`; `partitions=0` | PASS | Ninguna para la topología local; el clúster cloud mantiene tres nodos |
| 10 | Tres colas RabbitMQ principales | 6% | `backend/src/main/java/cl/duoc/dsy1107/pedidos360/messaging/config/RabbitTopologyConfig.java`; tres colas quorum informadas en verificación previa | PASS | Relectura actual de Management pendiente |
| 11 | DLQ correspondiente a cada cola | 6% | Topología declara tres DLQ y DLX; seis colas informadas previamente | PENDIENTE | Acreditar enrutamiento real a cada DLQ |
| 12 | Exchanges direct y topic con bindings | 5% | `RabbitTopologyConfig.java`; exchanges/bindings verificados previamente | PASS | Relectura actual de Management pendiente |
| 13 | Dos topics Kafka, 3 particiones, RF=3 | 9% | Kafka UI actual: 4 topics, 3 particiones y 3 réplicas por topic | PASS | ISR=3/min ISR=2 no reconsultados en esta sesión |
| 14 | Kafka UI desplegada y administración de Kafka | 6% | `kafka/docker-compose.cloud.yml`; UI HTTP 200, 3 brokers y 4 topics listados | PENDIENTE | CRUD cloud de topic temporal requiere autorización |

La demo RabbitMQ aislada se ejecutó en la versión local 4.3.6. El primer HTTP 400 identificó la prohibición predeterminada de colas transient no exclusivas; la cola de prueba se cambió a durable y se elimina explícitamente al terminar. El intento siguiente confirmó HTTP 405 para publicar con `PUT`; se corrigió a `POST` manteniendo `properties` en el JSON. La ejecución final acreditó ambos nodos en `running_nodes` y `disk_nodes`, cero particiones y publicación/consumo del payload idéntico. Se comprobó que la cola y el exchange temporales fueron eliminados y que no quedaron contenedores, volúmenes ni red del proyecto aislado. No se desplegó infraestructura ni se alteró el clúster cloud de tres nodos.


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
