# syntax=docker/dockerfile:1

FROM golang:1.27.5-alpine3.25@sha256:8a75a689dd0c842764e6df05ff6d8a06fd2c2824f3668352f747bef28e6b39fa AS build

WORKDIR /src
# The app has no license, so its source is fetched at build time and not copied into this repository.
ADD https://github.com/jeffthorne/tasky.git#4c432729814c8056df37c31e5d18fa325fd862d1 .
# The app pins packages from 2021. Newer versions close their known vulnerabilities.
# jwt-go is abandoned, golang-jwt is its maintained successor.
RUN sed -i 's#github.com/dgrijalva/jwt-go#github.com/golang-jwt/jwt/v4#' auth/auth.go \
    && go get \
      github.com/golang-jwt/jwt/v4@v4.5.2 \
      github.com/klauspost/compress@v1.21.0 \
      golang.org/x/crypto@v0.62.0 \
      golang.org/x/net@v0.65.0 \
      golang.org/x/text@v0.45.0 \
    && go mod tidy
RUN CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath -ldflags="-s -w" -o /out/tasky .

FROM alpine:3.25.1@sha256:deacde40308b959536d03736c06b3d40e090189155a25fe244ec5c606cf9dc2e

ARG MARKER_NAME
ARG MARKER_TEXT

RUN apk upgrade --no-cache

WORKDIR /app
COPY --from=build /out/tasky ./tasky
COPY --from=build /src/assets ./assets

RUN case "$MARKER_NAME" in ''|*/*) echo "MARKER_NAME must be a file name"; exit 1 ;; esac; \
    [ -n "$MARKER_TEXT" ] || { echo "MARKER_TEXT is empty"; exit 1; }; \
    printf '%s\n' "$MARKER_TEXT" > "/app/$MARKER_NAME" \
    && chmod 644 "/app/$MARKER_NAME" \
    && adduser -D -H -u 10001 tasky

USER 10001
EXPOSE 8080
ENTRYPOINT ["/app/tasky"]
