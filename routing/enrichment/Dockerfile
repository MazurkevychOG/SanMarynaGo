FROM node:20-alpine
ENV NODE_ENV=production PORT=8080 ROAD_DATA_FILE=/data/roads.geojsonseq
WORKDIR /app
COPY server.mjs ./server.mjs
USER node
EXPOSE 8080
CMD ["node", "server.mjs"]
