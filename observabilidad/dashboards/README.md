# Tableros de Grafana versionados

Archivos JSON de tableros (ADR-020), cargados en LGTM por provisioning (`../grafana/dashboards.yaml`,
carpeta `sisventas-v2`). No se editan desde la UI: se cambia el JSON y se recrea `lgtm`.

| Archivo | Contenido |
|---|---|
| `eventos.json` | Outbox (publicados, errores, latencia p50/p95), consumidores por resultado y eventos a la DLQ |

Alertas: `../alertas/*.yaml` (provisioning de Grafana Alerting). `eventos-dlq.yaml`: `sv_eventos_dlq_total` > 0 en 5 min (R87); `inventario-descuadres.yaml`: `inventario_descuadres_total` > 0 en 5 min (R605); `compras-reversiones.yaml`: `compras_recepcion_pendiente` > 0 durante 4 min, es decir, reversiones sin respuesta hace más de 5 min (`08-compras` design §7).
