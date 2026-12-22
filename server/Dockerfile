FROM golang:1.26-alpine AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY *.go schema.sql ./
RUN CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /k24meet .

FROM alpine:3.22
RUN apk add --no-cache ca-certificates mailcap && adduser -D -u 10001 app
COPY --from=build /k24meet /k24meet
USER app
EXPOSE 8090
CMD ["/k24meet"]
