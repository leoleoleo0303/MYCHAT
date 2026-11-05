# syntax=docker/dockerfile:1.7
FROM node:24.14.0-alpine AS build
WORKDIR /app
COPY package.json package-lock.json ./
COPY apps/server/package.json ./apps/server/package.json
RUN npm ci
COPY apps/server/tsconfig.json apps/server/tsconfig.build.json ./apps/server/
COPY apps/server/src ./apps/server/src
RUN npm run server:build && npm prune --omit=dev

FROM node:24.14.0-alpine AS runtime
ENV NODE_ENV=production
WORKDIR /app
COPY --from=build /app/package.json /app/package-lock.json ./
COPY --from=build /app/apps/server/package.json ./apps/server/package.json
COPY --from=build /app/node_modules ./node_modules
COPY --from=build /app/apps/server/dist ./apps/server/dist
RUN mkdir -p /data/encrypted /data/avatars && chown -R node:node /data
USER node
WORKDIR /app/apps/server
EXPOSE 3000
CMD ["node", "dist/main.js"]
