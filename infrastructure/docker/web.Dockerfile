# syntax=docker/dockerfile:1.7
FROM ghcr.io/cirruslabs/flutter:3.35.5 AS build
WORKDIR /src/apps/client
COPY apps/client/pubspec.yaml apps/client/analysis_options.yaml ./
RUN flutter pub get
COPY apps/client ./

ARG API_BASE_URL
ARG REALTIME_URL
ARG STUN_URL
ARG TURN_URL
ARG TURN_USERNAME
ARG TURN_PASSWORD
ARG FIREBASE_API_KEY
ARG FIREBASE_APP_ID
ARG FIREBASE_MESSAGING_SENDER_ID
ARG FIREBASE_PROJECT_ID
ARG FIREBASE_AUTH_DOMAIN
ARG FIREBASE_STORAGE_BUCKET
ARG WEB_PUSH_VAPID_KEY

RUN flutter build web --release \
  --dart-define=API_BASE_URL=${API_BASE_URL} \
  --dart-define=REALTIME_URL=${REALTIME_URL} \
  --dart-define=STUN_URL=${STUN_URL} \
  --dart-define=TURN_URL=${TURN_URL} \
  --dart-define=TURN_USERNAME=${TURN_USERNAME} \
  --dart-define=TURN_PASSWORD=${TURN_PASSWORD} \
  --dart-define=FIREBASE_API_KEY=${FIREBASE_API_KEY} \
  --dart-define=FIREBASE_APP_ID=${FIREBASE_APP_ID} \
  --dart-define=FIREBASE_MESSAGING_SENDER_ID=${FIREBASE_MESSAGING_SENDER_ID} \
  --dart-define=FIREBASE_PROJECT_ID=${FIREBASE_PROJECT_ID} \
  --dart-define=FIREBASE_AUTH_DOMAIN=${FIREBASE_AUTH_DOMAIN} \
  --dart-define=FIREBASE_STORAGE_BUCKET=${FIREBASE_STORAGE_BUCKET} \
  --dart-define=WEB_PUSH_VAPID_KEY=${WEB_PUSH_VAPID_KEY}

FROM caddy:2.10.2-alpine AS runtime
COPY infrastructure/caddy/Caddyfile /etc/caddy/Caddyfile
COPY --from=build /src/apps/client/build/web /srv
EXPOSE 80 443 443/udp
