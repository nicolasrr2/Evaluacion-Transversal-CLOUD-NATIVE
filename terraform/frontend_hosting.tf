# Aplicacion Amplify preparada para despliegues manuales desde CI/CD.
resource "aws_amplify_app" "frontend" {
  name     = "dsy1107-romo3219801-frontend"
  platform = "WEB"

  # Fallback SPA para rutas Angular Router (/dashboard, /solicitante, /aprobador, /solicitudes/:id).
  custom_rule {
    source = "</^[^.]+$|\\.(?!(css|gif|ico|jpg|js|png|txt|svg|woff|woff2|ttf|map|json)$)([^.]+$)/>"
    status = "200"
    target = "/index.html"
  }

  tags = {
    Project = "Pedidos360"
    Course  = "DSY1107"
  }
}

# Rama productiva sin builds automaticos ni conexion directa a GitHub.
resource "aws_amplify_branch" "main" {
  app_id            = aws_amplify_app.frontend.id
  branch_name       = "main"
  stage             = "PRODUCTION"
  enable_auto_build = false

  depends_on = [aws_amplify_app.frontend]
}
