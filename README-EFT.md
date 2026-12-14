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
- `business-flow-e2e.ps1` se ejecutó contra PostgreSQL, RabbitMQ y Kafka EFT aislados; ver resultados del Bloque 04 más abajo.

### PostgreSQL aislado y flujo integral EFT

PostgreSQL EFT se define en [`backend/docker-compose.yml`](backend/docker-compose.yml), proyecto Compose `pedidos360-eft-db`, volumen independiente y publicación solo en `127.0.0.1:15432`. Usa PostgreSQL 16 y credenciales locales de `backend/.env`, ignorado por Git. El script E2E resuelve servicios por proyecto y nombre de servicio; usa los listeners externos EFT desde Windows y conserva los servicios Kafka/RabbitMQ ya activos sin crear consumidores duplicados.

Desde PowerShell, en la raíz del repositorio:

```powershell
if (-not (Test-Path backend\.env)) { Copy-Item backend\.env.example backend\.env }
# Establezca una clave local en backend\.env; no comparta ni registre sus valores.
docker compose --env-file backend\.env -p pedidos360-eft-db -f backend\docker-compose.yml config
docker compose --env-file backend\.env -p pedidos360-eft-db -f backend\docker-compose.yml up -d postgres
mvn -f backend\pom.xml -B clean verify
.\kafka\business-flow-e2e.ps1
```

El ejemplo de `.env` contiene un marcador y no debe usarse sin reemplazarlo. El validador inicia solo el servicio `postgres` EFT si hace falta y falla si el puerto está ocupado por un recurso que no pertenece a ese proyecto. El emisor JWT RS256 se ejecuta en memoria durante la prueba y no habilita autenticación local en producción ni reemplaza Cognito.

### Resultados del flujo integral EFT (2026-12-14)

| Prueba | Resultado |
|---|---|
| PostgreSQL — Compose `pedidos360-eft-db` | `postgres:16` saludable; `127.0.0.1:15432`; volumen propio |
| Backend — `mvn -f backend\pom.xml -B clean verify` | BUILD SUCCESS; 17 pruebas, 0 fallidas, 0 errores, 0 omitidas |
| `kafka/business-flow-e2e.ps1` | Exit code 0; CRUD, creación/aprobación/rechazo, JWT/roles/propietario, RabbitMQ, Kafka, Analytics, Metrics y rollback verificados |
| Rollback real | Sin fila PostgreSQL ni evento RabbitMQ/Kafka para la transacción forzada a rollback |
| Limpieza temporal | Backend detenido; filas E2E, trigger y función eliminados; archivos temporales retirados |

El flujo aprobado registró 4 eventos Kafka de solicitudes, 4 eventos Analytics y 4 métricas persistidas; RabbitMQ procesó 4 notificaciones, 1 documento de aprobación y 4 eventos de auditoría. Se rechazaron tokens ausente, inválido, expirado, con audiencia incorrecta y firma incorrecta; las comprobaciones de rol y propietario también fueron rechazadas correctamente.

Los mensajes publicados en los tópicos compartidos y las métricas procesadas son datos durables de prueba, no recursos temporales: el E2E no borra tópicos ni expone un endpoint de borrado de métricas. Los intentos de validación anteriores generaron además eventos en Kafka y dejaron 25 registros agregados en Metrics para las solicitudes E2E con IDs 1–15; las filas de esas solicitudes y los objetos SQL temporales sí fueron limpiados. No se eliminaron volúmenes ni datos del clúster.

### Estado final del clúster

La ejecución final de `validate-cluster.ps1` terminó `CLUSTER_VALIDATION_PASS`: tres ZooKeeper saludables (líder `zookeeper3`, seguidores `zookeeper1` y `zookeeper2`), tres brokers saludables/registrados, Kafka UI `online` conectada a brokers 1–3 y los cuatro tópicos con 3 particiones, RF=3, `min.insync.replicas=2` e ISR completo.

Un proceso Java ejecutado fuera de Compose debe conectarse con:

```powershell
$env:KAFKA_BOOTSTRAP_SERVERS = "localhost:19092,localhost:19093,localhost:19094"
```

El entorno cloud conserva Kafka deshabilitado por defecto; esta configuración es exclusivamente local.

## RabbitMQ EFT — Bloque 03

La topología EFT RabbitMQ vive en [`rabbitmq/docker-compose.yml`](rabbitmq/docker-compose.yml) con proyecto `pedidos360-eft-rabbitmq`, red y tres volúmenes propios. Los nombres de contenedor los genera Compose; los nodos conservan nombres Erlang estables para el descubrimiento clásico. AMQP y Management solo se publican en loopback: `25672`–`25674` y `25682`–`25684`. No se reutilizan ni se detienen los contenedores RabbitMQ anteriores.

Las credenciales y cookie Erlang deben estar únicamente en el archivo ignorado `rabbitmq/.env`. El ejemplo [`rabbitmq/.env.example`](rabbitmq/.env.example) contiene marcadores; reemplácelos por valores locales. El proyecto EFT usa colas quorum para Notificaciones, Documentos y Auditoría, cada una con una DLQ sin dead-letter exchange para evitar ciclos. La auditoría usa el exchange direct `pedidos360.solicitudes.audit` con rutas para creación, aprobación y rechazo; los exchanges topic existentes se conservan.

Desde PowerShell, en la raíz:

```powershell
if (-not (Test-Path rabbitmq\.env)) { Copy-Item rabbitmq\.env.example rabbitmq\.env }
# Edite rabbitmq\.env localmente; no comparta ni registre sus valores.
$ports = 25672,25673,25674,25682,25683,25684
foreach ($port in $ports) {
    if (Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue) {
        throw "Puerto RabbitMQ EFT ocupado: $port"
    }
}
docker compose --env-file rabbitmq\.env -p pedidos360-eft-rabbitmq -f rabbitmq\docker-compose.yml config
docker compose --env-file rabbitmq\.env -p pedidos360-eft-rabbitmq -f rabbitmq\docker-compose.yml up -d
.\rabbitmq\validate-cluster.ps1 -ClusterOnly
docker compose --env-file rabbitmq\.env -p pedidos360-eft-rabbitmq -f rabbitmq\docker-compose.yml --profile apps up -d --build
.\rabbitmq\validate-cluster.ps1
.\rabbitmq\e2e.ps1
```

El perfil `apps` ejecuta Notificaciones, Documentos, Rabbit Admin y Auditoría en la red EFT; solo Rabbit Admin publica su API REST en loopback `28084`. Notificaciones, Documentos y Auditoría no exponen API HTTP; se verifican por sus consumidores RabbitMQ y registros de eventos. `validate-cluster.ps1` consulta cada endpoint de Management y verifica los tres nodos miembros; en modo completo comprueba las seis colas quorum, consumidores activos y bindings topic/direct. `e2e.ps1` prueba las operaciones existentes de Rabbit Admin, verifica el bloqueo de recursos esenciales, comprueba rutas funcionales y que mensajes inválidos se registren y consuman desde las tres DLQ; sus recursos de administración temporales se eliminan al terminar.

No usar `docker compose down -v`, `docker volume rm` ni comandos que seleccionen el proyecto RabbitMQ anterior. La configuración no necesita iniciar el backend ni conectarse a la base de datos de EV3.

### Resultados RabbitMQ EFT (2026-12-14)

| Módulo / prueba | Resultado |
|---|---|
| Backend — `mvn -B clean verify` | BUILD SUCCESS; 17 pruebas aprobadas, 0 fallidas, 0 errores, 0 omitidas (verificación EFT del Bloque 04) |
| Notificaciones — `mvn -B clean verify` | BUILD SUCCESS; 6 aprobadas, 0 fallidas, 0 errores |
| Documentos — `mvn -B clean verify` | BUILD SUCCESS; 5 aprobadas, 0 fallidas, 0 errores |
| Rabbit Admin — `mvn -B clean verify` | BUILD SUCCESS; 15 aprobadas, 0 fallidas, 0 errores |
| Auditoría — `mvn -B clean verify` | BUILD SUCCESS; 1 aprobada, 0 fallidas, 0 errores |
| `rabbitmq/validate-cluster.ps1` | `RABBITMQ_CLUSTER_VALIDATION_PASS`; 3/3 nodos en el mismo clúster, 6/6 colas quorum con consumidor, exchanges y bindings verificados |
| `rabbitmq/e2e.ps1` | `ADMIN_CREATE_BIND_VERIFY_PASS`, protección esencial HTTP 409, producción/consumo, 3/3 mensajes inválidos registrados en sus DLQ, `DLQ_ALL_CONSUMED_PASS` y `CLEANUP_OK` |

El publicador backend tiene pruebas unitarias para creación, aprobación y rechazo, con el mismo `eventId` en el exchange topic y el exchange direct de auditoría. El E2E publica eventos sintéticos mediante la API Management para probar el enrutamiento y consumo real de los microservicios; no ejecuta el flujo HTTP completo del backend ni usa PostgreSQL. Las DLQ registran ID, causa RabbitMQ, cola de origen y fecha sin serializar datos de solicitud en sus propios logs.


## Frontend Angular y Autenticación — Bloque 05

El frontend Angular 20 fue refactorizado con arquitectura modular basada en rutas, guards funcionales, interceptor HTTP y separación explícita de entornos de desarrollo y producción.

### Cambios principales

- **Enrutamiento y guards ([`app.routes.ts`](frontend/src/app/app.routes.ts), [`auth.guard.ts`](frontend/src/app/core/auth.guard.ts))**: rutas protegidas `/dashboard`, `/solicitante`, `/aprobador`, `/solicitudes/:id` y `/acceso-denegado`, además de `/login` con `guestGuard`. `authGuard` valida sesión no expirada; `roleGuard` verifica grupos Cognito y scopes sin depender solo de controles visuales.
- **Interceptor JWT y manejo HTTP ([`auth.interceptor.ts`](frontend/src/app/core/auth.interceptor.ts), [`api.service.ts`](frontend/src/app/core/api.service.ts))**: migración de `fetch` a `HttpClient` con `authInterceptor`, que adjunta `Authorization: Bearer <token>` únicamente cuando la URL coincide en origen y prefijo de ruta con `API_URL` ([`RuntimeConfigService.isAuthorizedApiUrl`](frontend/src/app/core/runtime-config.service.ts)). Maneja tokens expirados y HTTP `401` limpiando la sesión y redirigiendo a `/login`; normaliza HTTP `403`, `404` y `>= 500` sin exponer trazas ni HTML del servidor.
- **OAuth2/OIDC + Cognito PKCE ([`auth.service.ts`](frontend/src/app/core/auth.service.ts), [`app.config.ts`](frontend/src/app/app.config.ts))**: inicialización previa al enrutamiento con `provideAppInitializer`; limpieza garantizada de `code_verifier`, `state` y parámetros OAuth en URL incluso ante errores; estado reactivo de sesión (`session$`) y verificación de expiración.
- **Vistas y formularios**: nueva vista de detalle ([`SolicitudDetailView`](frontend/src/app/components/solicitud-detail-view.ts)) conectada a `GET /solicitudes/{id}`; limpieza del formulario tras crear solicitudes ([`SolicitanteView`](frontend/src/app/components/solicitante-view.ts), [`SolicitudForm`](frontend/src/app/components/solicitud-form.ts)); validación `novalidate` de campos obligatorios, longitudes máximas y rango de fechas; verificación programática de permisos en acciones de solicitante y aprobador ([`AprobadorView`](frontend/src/app/components/aprobador-view.ts)).
- **Separación dev/prod y Docker cloud**: [`environment.ts`](frontend/src/environments/environment.ts) apunta en producción a `/config.json` (AWS API Gateway `https://rg1s7zzjuc.execute-api.us-east-1.amazonaws.com` y exige HTTPS en producción); [`environment.development.ts`](frontend/src/environments/environment.development.ts) apunta en desarrollo a [`config/config.development.json`](frontend/config/config.development.json) (`REDIRECT_URI=http://localhost:4200/`, `API_URL=/api` con [`proxy.conf.json`](frontend/proxy.conf.json)), excluido del bundle de producción. Se incorporaron [`frontend/Dockerfile`](frontend/Dockerfile), [`frontend/nginx.conf`](frontend/nginx.conf) (fallback SPA y `Cache-Control: no-store` en `/config.json`) y [`frontend/.dockerignore`](frontend/.dockerignore).

### Resultados Frontend EFT (2026-12-14)

| Verificación | Resultado |
|---|---|
| `npm ci` | Exitoso (`0` errores) |
| `npm test -- --watch=false --browsers=ChromeHeadless` | `32/32` pruebas aprobadas, `0` fallidas, `0` omitidas (Chrome Headless) |
| `npm run build` (producción) | Exitoso; bundle inicial `356.22 kB` (`dist/frontend/browser` con `config.json` apuntando a API Gateway y sin `config.development.json`) |
| `npx ng build --configuration development` | Exitoso; incluye `config.development.json` solo en configuración de desarrollo |
| `docker build --check -f frontend/Dockerfile frontend` | Exitoso (`Check complete, no warnings found`) |
| Revisión de secretos en fuentes y bundle `dist` | Sin secretos, client secrets ni credenciales AWS expuestas |

Las pruebas unitarias validan PKCE, estado OAuth, guards, interceptor, manejo de errores HTTP `401`/`403`/`404`/`500` y flujos de vistas de forma local; no sustituyen la prueba end-to-end contra AWS Cognito Hosted UI, API Gateway y Amplify desplegados en cloud (pendiente para los bloques cloud).
