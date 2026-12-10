# syntax=docker/dockerfile:1
# check=skip=InvalidDefaultArgInFrom
# La imagen del collector es distroless (sin shell ni cliente HTTP). Se agrega busybox estático
# solo para el healthcheck (wget contra la extensión health_check en :13133).
ARG SV_IMG_BUSYBOX
ARG SV_IMG_OTEL_COLLECTOR
FROM ${SV_IMG_BUSYBOX} AS busybox
FROM ${SV_IMG_OTEL_COLLECTOR}
COPY --from=busybox /bin/busybox /busybox
