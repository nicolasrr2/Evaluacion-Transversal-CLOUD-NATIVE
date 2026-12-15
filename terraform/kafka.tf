resource "aws_cloudwatch_log_group" "analytics" {
  name              = "/ecs/dsy1107-romo3219801-analytics"
  retention_in_days = 1

  tags = {
    Project = "Pedidos360"
    Course  = "DSY1107"
  }
}

resource "aws_cloudwatch_log_group" "metrics" {
  name              = "/ecs/dsy1107-romo3219801-metrics"
  retention_in_days = 1

  tags = {
    Project = "Pedidos360"
    Course  = "DSY1107"
  }
}

resource "aws_cloudwatch_log_group" "kafka_admin" {
  name              = "/ecs/dsy1107-romo3219801-kafka-admin"
  retention_in_days = 1

  tags = {
    Project = "Pedidos360"
    Course  = "DSY1107"
  }
}

resource "aws_security_group" "kafka" {
  name        = "dsy1107-romo3219801-kafka-sg"
  description = "Kafka EC2 host interno restringido a la VPC (sin puertos publicos)"
  vpc_id      = data.aws_vpc.default.id

  ingress {
    description     = "Kafka broker 1 desde ECS"
    from_port       = 19092
    to_port         = 19092
    protocol        = "tcp"
    security_groups = [aws_security_group.backend.id, aws_security_group.microservices.id]
  }

  ingress {
    description     = "Kafka broker 2 desde ECS"
    from_port       = 19093
    to_port         = 19093
    protocol        = "tcp"
    security_groups = [aws_security_group.backend.id, aws_security_group.microservices.id]
  }

  ingress {
    description     = "Kafka broker 3 desde ECS"
    from_port       = 19094
    to_port         = 19094
    protocol        = "tcp"
    security_groups = [aws_security_group.backend.id, aws_security_group.microservices.id]
  }

  egress {
    description = "Salida IPv4 general"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Project = "Pedidos360"
    Course  = "DSY1107"
  }
}

# Permite el tunel SSM desde la EC2 Kafka al servicio privado Kafka Admin.
resource "aws_vpc_security_group_ingress_rule" "kafka_admin_from_kafka_ec2" {
  description                  = "Kafka Admin por SSM desde EC2 Kafka"
  security_group_id            = aws_security_group.microservices.id
  referenced_security_group_id = aws_security_group.kafka.id
  from_port                    = 8086
  to_port                      = 8086
  ip_protocol                  = "tcp"
}

resource "aws_instance" "kafka" {
  ami                         = data.aws_ami.amazon_linux_2023.id
  instance_type               = var.kafka_instance_type
  subnet_id                   = data.aws_subnets.rabbitmq_us_east_1a.ids[0]
  associate_public_ip_address = true
  vpc_security_group_ids      = [aws_security_group.kafka.id]
  iam_instance_profile        = "LabInstanceProfile"

  root_block_device {
    volume_size = 30
    volume_type = "gp3"
    encrypted   = true
  }

  user_data = trimspace(<<-EOT
    #!/bin/bash
    set -euo pipefail

    if ! command -v docker >/dev/null 2>&1; then
      docker_installed=false
      for attempt in 1 2 3; do
        dnf clean all || echo "Warning: dnf clean all failed; retrying package installation" >&2
        if dnf makecache --refresh && dnf install -y docker; then
          docker_installed=true
          break
        fi
        if [ "$attempt" -lt 3 ]; then
          sleep $((attempt * 10))
        fi
      done
      if [ "$docker_installed" != true ]; then
        echo "Failed to install Docker after 3 attempts" >&2
        exit 1
      fi
    fi

    systemctl enable docker
    systemctl start docker
    usermod -a -G docker ec2-user

    if ! docker compose version >/dev/null 2>&1; then
      if ! dnf install -y docker-compose-plugin; then
        mkdir -p /usr/local/lib/docker/cli-plugins
        curl -fsSL "https://github.com/docker/compose/releases/download/v2.32.4/docker-compose-linux-x86_64" \
          -o /usr/local/lib/docker/cli-plugins/docker-compose
        chmod +x /usr/local/lib/docker/cli-plugins/docker-compose
      fi
    fi
    docker compose version

    IMDS_TOKEN=$(curl -fsS -X PUT "http://169.254.169.254/latest/api/token" -H "X-aws-ec2-metadata-token-ttl-seconds: 60")
    PRIVATE_IP=$(curl -fsS -H "X-aws-ec2-metadata-token: $IMDS_TOKEN" "http://169.254.169.254/latest/meta-data/local-ipv4")

    mkdir -p /etc/pedidos360/kafka
    cat > /etc/pedidos360/kafka/.env <<EOF
KAFKA_ADVERTISED_HOST=$PRIVATE_IP
EOF

    cat > /etc/pedidos360/kafka/init-topics.sh <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

bootstrap="kafka1:29092,kafka2:29092,kafka3:29092"

create_topic() {
  local name="$1"
  local retention="$2"

  kafka-topics --bootstrap-server "$bootstrap" --create --if-not-exists \
    --topic "$name" --partitions 3 --replication-factor 3
  kafka-configs --bootstrap-server "$bootstrap" --alter \
    --entity-type topics --entity-name "$name" \
    --add-config "min.insync.replicas=2,cleanup.policy=delete,retention.ms=$retention"
}

create_topic pedidos360.solicitudes.events 2592000000
create_topic pedidos360.solicitudes.analytics 604800000
create_topic pedidos360.solicitudes.events.DLT 2592000000
create_topic pedidos360.solicitudes.analytics.DLT 2592000000
EOF
    chmod +x /etc/pedidos360/kafka/init-topics.sh

    cat > /etc/pedidos360/kafka/docker-compose.yml <<'EOF'
name: pedidos360-cloud-kafka

x-broker-env: &broker-env
  KAFKA_ZOOKEEPER_CONNECT: zookeeper1:2181,zookeeper2:2181,zookeeper3:2181
  KAFKA_LISTENER_SECURITY_PROTOCOL_MAP: INTERNAL:PLAINTEXT,EXTERNAL:PLAINTEXT
  KAFKA_INTER_BROKER_LISTENER_NAME: INTERNAL
  KAFKA_LISTENERS: INTERNAL://0.0.0.0:29092,EXTERNAL://0.0.0.0:9092
  KAFKA_OFFSETS_TOPIC_REPLICATION_FACTOR: 3
  KAFKA_TRANSACTION_STATE_LOG_REPLICATION_FACTOR: 3
  KAFKA_TRANSACTION_STATE_LOG_MIN_ISR: 2
  KAFKA_DEFAULT_REPLICATION_FACTOR: 3
  KAFKA_MIN_INSYNC_REPLICAS: 2
  KAFKA_NUM_PARTITIONS: 3
  KAFKA_AUTO_CREATE_TOPICS_ENABLE: "false"
  KAFKA_DELETE_TOPIC_ENABLE: "true"
  KAFKA_UNCLEAN_LEADER_ELECTION_ENABLE: "false"
  KAFKA_GROUP_INITIAL_REBALANCE_DELAY_MS: 0
  KAFKA_HEAP_OPTS: "-Xms256m -Xmx512m"

services:
  zookeeper1:
    image: confluentinc/cp-zookeeper:7.9.11
    restart: unless-stopped
    environment:
      ZOOKEEPER_SERVER_ID: 1
      ZOOKEEPER_CLIENT_PORT: 2181
      ZOOKEEPER_TICK_TIME: 2000
      ZOOKEEPER_SERVERS: "zookeeper1:2888:3888;zookeeper2:2888:3888;zookeeper3:2888:3888"
      ZOOKEEPER_4LW_COMMANDS_WHITELIST: "ruok,srvr,mntr"
      KAFKA_HEAP_OPTS: "-Xms128m -Xmx256m"
    volumes:
      - zookeeper1-data:/var/lib/zookeeper/data
      - zookeeper1-log:/var/lib/zookeeper/log
    healthcheck:
      test: ["CMD", "cub", "zk-ready", "localhost:2181", "10"]
      interval: 15s
      timeout: 15s
      retries: 10

  zookeeper2:
    image: confluentinc/cp-zookeeper:7.9.11
    restart: unless-stopped
    environment:
      ZOOKEEPER_SERVER_ID: 2
      ZOOKEEPER_CLIENT_PORT: 2181
      ZOOKEEPER_TICK_TIME: 2000
      ZOOKEEPER_SERVERS: "zookeeper1:2888:3888;zookeeper2:2888:3888;zookeeper3:2888:3888"
      ZOOKEEPER_4LW_COMMANDS_WHITELIST: "ruok,srvr,mntr"
      KAFKA_HEAP_OPTS: "-Xms128m -Xmx256m"
    volumes:
      - zookeeper2-data:/var/lib/zookeeper/data
      - zookeeper2-log:/var/lib/zookeeper/log
    healthcheck:
      test: ["CMD", "cub", "zk-ready", "localhost:2181", "10"]
      interval: 15s
      timeout: 15s
      retries: 10

  zookeeper3:
    image: confluentinc/cp-zookeeper:7.9.11
    restart: unless-stopped
    environment:
      ZOOKEEPER_SERVER_ID: 3
      ZOOKEEPER_CLIENT_PORT: 2181
      ZOOKEEPER_TICK_TIME: 2000
      ZOOKEEPER_SERVERS: "zookeeper1:2888:3888;zookeeper2:2888:3888;zookeeper3:2888:3888"
      ZOOKEEPER_4LW_COMMANDS_WHITELIST: "ruok,srvr,mntr"
      KAFKA_HEAP_OPTS: "-Xms128m -Xmx256m"
    volumes:
      - zookeeper3-data:/var/lib/zookeeper/data
      - zookeeper3-log:/var/lib/zookeeper/log
    healthcheck:
      test: ["CMD", "cub", "zk-ready", "localhost:2181", "10"]
      interval: 15s
      timeout: 15s
      retries: 10

  kafka1:
    image: confluentinc/cp-kafka:7.9.11
    restart: unless-stopped
    depends_on:
      zookeeper1:
        condition: service_healthy
      zookeeper2:
        condition: service_healthy
      zookeeper3:
        condition: service_healthy
    ports:
      - "19092:9092"
    environment:
      <<: *broker-env
      KAFKA_BROKER_ID: 1
      KAFKA_ADVERTISED_LISTENERS: INTERNAL://kafka1:29092,EXTERNAL://$${KAFKA_ADVERTISED_HOST}:19092
    volumes:
      - kafka1-data:/var/lib/kafka/data
    healthcheck:
      test: ["CMD", "cub", "kafka-ready", "-b", "kafka1:29092", "1", "10"]
      interval: 15s
      timeout: 15s
      retries: 10
      start_period: 30s

  kafka2:
    image: confluentinc/cp-kafka:7.9.11
    restart: unless-stopped
    depends_on:
      zookeeper1:
        condition: service_healthy
      zookeeper2:
        condition: service_healthy
      zookeeper3:
        condition: service_healthy
    ports:
      - "19093:9092"
    environment:
      <<: *broker-env
      KAFKA_BROKER_ID: 2
      KAFKA_ADVERTISED_LISTENERS: INTERNAL://kafka2:29092,EXTERNAL://$${KAFKA_ADVERTISED_HOST}:19093
    volumes:
      - kafka2-data:/var/lib/kafka/data
    healthcheck:
      test: ["CMD", "cub", "kafka-ready", "-b", "kafka2:29092", "1", "10"]
      interval: 15s
      timeout: 15s
      retries: 10
      start_period: 30s

  kafka3:
    image: confluentinc/cp-kafka:7.9.11
    restart: unless-stopped
    depends_on:
      zookeeper1:
        condition: service_healthy
      zookeeper2:
        condition: service_healthy
      zookeeper3:
        condition: service_healthy
    ports:
      - "19094:9092"
    environment:
      <<: *broker-env
      KAFKA_BROKER_ID: 3
      KAFKA_ADVERTISED_LISTENERS: INTERNAL://kafka3:29092,EXTERNAL://$${KAFKA_ADVERTISED_HOST}:19094
    volumes:
      - kafka3-data:/var/lib/kafka/data
    healthcheck:
      test: ["CMD", "cub", "kafka-ready", "-b", "kafka3:29092", "1", "10"]
      interval: 15s
      timeout: 15s
      retries: 10
      start_period: 30s

  kafka-topics-init:
    image: confluentinc/cp-kafka:7.9.11
    depends_on:
      kafka1:
        condition: service_healthy
      kafka2:
        condition: service_healthy
      kafka3:
        condition: service_healthy
    entrypoint: ["/bin/bash", "/scripts/init-topics.sh"]
    volumes:
      - ./init-topics.sh:/scripts/init-topics.sh:ro
    restart: "no"

  kafka-ui:
    image: provectuslabs/kafka-ui:v0.7.2
    restart: unless-stopped
    depends_on:
      kafka1:
        condition: service_healthy
      kafka2:
        condition: service_healthy
      kafka3:
        condition: service_healthy
    ports:
      - "127.0.0.1:18088:8080"
    environment:
      KAFKA_CLUSTERS_0_NAME: Pedidos360-Cloud
      KAFKA_CLUSTERS_0_BOOTSTRAPSERVERS: kafka1:29092,kafka2:29092,kafka3:29092
      KAFKA_CLUSTERS_0_ZOOKEEPER: zookeeper1:2181,zookeeper2:2181,zookeeper3:2181
      DYNAMIC_CONFIG_ENABLED: "false"

volumes:
  zookeeper1-data:
  zookeeper1-log:
  zookeeper2-data:
  zookeeper2-log:
  zookeeper3-data:
  zookeeper3-log:
  kafka1-data:
  kafka2-data:
  kafka3-data:
EOF

    docker compose --env-file /etc/pedidos360/kafka/.env -p pedidos360-kafka -f /etc/pedidos360/kafka/docker-compose.yml up -d
  EOT
  )

  user_data_replace_on_change = false

  tags = {
    Name    = "dsy1107-romo3219801-kafka"
    Project = "Pedidos360"
    Course  = "DSY1107"
  }
}

resource "aws_ecs_task_definition" "analytics" {
  family                   = "dsy1107-romo3219801-analytics"
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  cpu                      = "256"
  memory                   = "512"
  execution_role_arn       = data.aws_iam_role.lab_role.arn
  task_role_arn            = data.aws_iam_role.lab_role.arn

  container_definitions = jsonencode([
    {
      name      = "pedidos360-analytics"
      image     = "${aws_ecr_repository.analytics.repository_url}@sha256:041f1174b87713a2472fd2139dc847b1de858e09f56336305c3f9abfe00ead49"
      essential = true

      portMappings = [
        {
          containerPort = 8084
          hostPort      = 8084
          protocol      = "tcp"
        }
      ]

      environment = [
        {
          name  = "KAFKA_ENABLED"
          value = var.enable_kafka_cloud ? "true" : "false"
        },
        {
          name  = "APP_KAFKA_ENABLED"
          value = var.enable_kafka_cloud ? "true" : "false"
        },
        {
          name  = "KAFKA_BOOTSTRAP_SERVERS"
          value = "${aws_instance.kafka.private_ip}:19092,${aws_instance.kafka.private_ip}:19093,${aws_instance.kafka.private_ip}:19094"
        },
        {
          name  = "KAFKA_CONSUMER_GROUP_ID"
          value = "pedidos360-analytics"
        }
      ]

      logConfiguration = {
        logDriver = "awslogs"
        options = {
          "awslogs-group"         = aws_cloudwatch_log_group.analytics.name
          "awslogs-region"        = "us-east-1"
          "awslogs-stream-prefix" = "ecs"
        }
      }
    }
  ])
}

resource "aws_ecs_task_definition" "metrics" {
  family                   = "dsy1107-romo3219801-metrics"
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  cpu                      = "256"
  memory                   = "512"
  execution_role_arn       = data.aws_iam_role.lab_role.arn
  task_role_arn            = data.aws_iam_role.lab_role.arn

  container_definitions = jsonencode([
    {
      name      = "pedidos360-metrics"
      image     = "${aws_ecr_repository.metrics.repository_url}@sha256:fecce94358aa20c9d71bcf41827058421450ce53ad2ac0d9d48ea4c945d1e031"
      essential = true

      portMappings = [
        {
          containerPort = 8085
          hostPort      = 8085
          protocol      = "tcp"
        }
      ]

      environment = [
        {
          name  = "KAFKA_ENABLED"
          value = var.enable_kafka_cloud ? "true" : "false"
        },
        {
          name  = "APP_KAFKA_ENABLED"
          value = var.enable_kafka_cloud ? "true" : "false"
        },
        {
          name  = "KAFKA_BOOTSTRAP_SERVERS"
          value = "${aws_instance.kafka.private_ip}:19092,${aws_instance.kafka.private_ip}:19093,${aws_instance.kafka.private_ip}:19094"
        },
        {
          name  = "KAFKA_CONSUMER_GROUP_ID"
          value = "pedidos360-metrics"
        },
        {
          name  = "METRICS_DATASOURCE_URL"
          value = "jdbc:h2:file:/tmp/metrics;DB_CLOSE_ON_EXIT=FALSE"
        }
      ]

      logConfiguration = {
        logDriver = "awslogs"
        options = {
          "awslogs-group"         = aws_cloudwatch_log_group.metrics.name
          "awslogs-region"        = "us-east-1"
          "awslogs-stream-prefix" = "ecs"
        }
      }
    }
  ])
}

resource "aws_ecs_task_definition" "kafka_admin" {
  family                   = "dsy1107-romo3219801-kafka-admin"
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  cpu                      = "256"
  memory                   = "512"
  execution_role_arn       = data.aws_iam_role.lab_role.arn
  task_role_arn            = data.aws_iam_role.lab_role.arn

  container_definitions = jsonencode([
    {
      name      = "pedidos360-kafka-admin"
      image     = "${aws_ecr_repository.kafka_admin.repository_url}@sha256:f244f6b39abc00200f351419ee0e3aca93d00e0fcdf184875880db6390561d0f"
      essential = true

      portMappings = [
        {
          containerPort = 8086
          hostPort      = 8086
          protocol      = "tcp"
        }
      ]

      environment = [
        {
          name  = "KAFKA_BOOTSTRAP_SERVERS"
          value = "${aws_instance.kafka.private_ip}:19092,${aws_instance.kafka.private_ip}:19093,${aws_instance.kafka.private_ip}:19094"
        },
        {
          name  = "KAFKA_ADMIN_TIMEOUT_MS"
          value = "5000"
        }
      ]

      logConfiguration = {
        logDriver = "awslogs"
        options = {
          "awslogs-group"         = aws_cloudwatch_log_group.kafka_admin.name
          "awslogs-region"        = "us-east-1"
          "awslogs-stream-prefix" = "ecs"
        }
      }
    }
  ])
}

resource "aws_ecs_service" "analytics" {
  name             = "dsy1107-romo3219801-analytics-service"
  cluster          = aws_ecs_cluster.backend.id
  task_definition  = aws_ecs_task_definition.analytics.arn
  desired_count    = var.enable_kafka_cloud ? 1 : 0
  launch_type      = "FARGATE"
  platform_version = "LATEST"

  network_configuration {
    subnets          = data.aws_subnets.default.ids
    security_groups  = [aws_security_group.microservices.id]
    assign_public_ip = true
  }

  deployment_minimum_healthy_percent = 50
  deployment_maximum_percent         = 200

  tags = {
    Project = "Pedidos360"
    Course  = "DSY1107"
  }
}

resource "aws_ecs_service" "metrics" {
  name             = "dsy1107-romo3219801-metrics-service"
  cluster          = aws_ecs_cluster.backend.id
  task_definition  = aws_ecs_task_definition.metrics.arn
  desired_count    = var.enable_kafka_cloud ? 1 : 0
  launch_type      = "FARGATE"
  platform_version = "LATEST"

  network_configuration {
    subnets          = data.aws_subnets.default.ids
    security_groups  = [aws_security_group.microservices.id]
    assign_public_ip = true
  }

  deployment_minimum_healthy_percent = 50
  deployment_maximum_percent         = 200

  tags = {
    Project = "Pedidos360"
    Course  = "DSY1107"
  }
}

resource "aws_ecs_service" "kafka_admin" {
  name             = "dsy1107-romo3219801-kafka-admin-service"
  cluster          = aws_ecs_cluster.backend.id
  task_definition  = aws_ecs_task_definition.kafka_admin.arn
  desired_count    = var.enable_kafka_cloud ? 1 : 0
  launch_type      = "FARGATE"
  platform_version = "LATEST"

  network_configuration {
    subnets          = data.aws_subnets.default.ids
    security_groups  = [aws_security_group.microservices.id]
    assign_public_ip = true
  }

  deployment_minimum_healthy_percent = 50
  deployment_maximum_percent         = 200

  tags = {
    Project = "Pedidos360"
    Course  = "DSY1107"
  }
}
