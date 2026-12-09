# syntax=docker/dockerfile:1
# check=skip=InvalidDefaultArgInFrom
# NATS sin root: /data pertenece a 1000:1000 para que el volumen nuevo herede el dueño.
ARG SV_IMG_NATS
FROM ${SV_IMG_NATS}
RUN mkdir -p /data/jetstream && chown -R 1000:1000 /data
USER 1000:1000
