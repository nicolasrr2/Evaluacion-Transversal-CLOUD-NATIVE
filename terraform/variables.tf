variable "enable_kafka_cloud" {
  description = "Habilita el productor Kafka en el backend y levanta los servicios Kafka en ECS"
  type        = bool
  default     = true
}

variable "rabbitmq_instance_type" {
  description = "Tipo de instancia EC2 para el cluster RabbitMQ Docker Compose"
  type        = string
  default     = "t3.medium"
}

variable "kafka_instance_type" {
  description = "Tipo de instancia EC2 para ZooKeeper, Kafka brokers y Kafka UI en Docker Compose"
  type        = string
  default     = "t3.large"
}
