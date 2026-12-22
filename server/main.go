// K24 Meet: API tài khoản, phòng họp, phòng chờ; đồng thời phục vụ web client.
package main

import (
	"context"
	"database/sql"
	_ "embed"
	"errors"
	"log"
	"net"
	"net/http"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"time"

	_ "github.com/go-sql-driver/mysql"
	lksdk "github.com/livekit/server-sdk-go/v2"
	"github.com/pires/go-proxyproto"
)

//go:embed schema.sql
var schema string

type server struct {
	db                *sql.DB
	rooms             *lksdk.RoomServiceClient
	livekitURL        string
	apiKey, apiSecret string
	authLimit         *limiter
	joinLimit         *limiter
}

func mustEnv(k string) string {
	v := os.Getenv(k)
	if v == "" {
		log.Fatalf("missing environment variable %s", k)
	}
	return v
}

func main() {
	db, err := sql.Open("mysql", mustEnv("MYSQL_DSN"))
	if err != nil {
		log.Fatal(err)
	}
	db.SetMaxOpenConns(30)
	db.SetMaxIdleConns(10)
	db.SetConnMaxLifetime(5 * time.Minute)
	if err := migrate(db); err != nil {
		log.Fatal(err)
	}

	s := &server{
		db:         db,
		livekitURL: mustEnv("LIVEKIT_URL"),
		apiKey:     mustEnv("LIVEKIT_API_KEY"),
		apiSecret:  mustEnv("LIVEKIT_API_SECRET"),
		authLimit:  newLimiter(20, 10), // 20 lượt/phút mỗi IP
		joinLimit:  newLimiter(60, 60), // rộng hơn: cả lớp học có thể chung một IP
	}
	s.rooms = lksdk.NewRoomServiceClient(s.livekitURL, s.apiKey, s.apiSecret)
	go s.cleanupLoop()

	mux := http.NewServeMux()
	s.routes(mux)
	mux.Handle("/", staticHandler(os.Getenv("WEB_DIR")))

	ln, err := net.Listen("tcp", ":8090")
	if err != nil {
		log.Fatal(err)
	}
	// Cổng chỉ mở cho Caddy trên localhost; PROXY protocol mang theo IP thật của client.
	pln := &proxyproto.Listener{Listener: ln, ReadHeaderTimeout: 5 * time.Second}
	srv := &http.Server{
		Handler:           securityHeaders(mux),
		ReadHeaderTimeout: 10 * time.Second,
		ReadTimeout:       30 * time.Second,
		WriteTimeout:      2 * time.Minute,
		IdleTimeout:       2 * time.Minute,
	}
	go func() {
		c := make(chan os.Signal, 1)
		signal.Notify(c, syscall.SIGTERM, syscall.SIGINT)
		<-c
		ctx, cancel := context.WithTimeout(context.Background(), 8*time.Second)
		defer cancel()
		_ = srv.Shutdown(ctx)
	}()
	log.Println("listening on :8090")
	if err := srv.Serve(pln); !errors.Is(err, http.ErrServerClosed) {
		log.Fatal(err)
	}
}

func migrate(db *sql.DB) error {
	var err error
	for i := 0; i < 60; i++ { // MySQL có thể khởi động chậm hơn API
		if err = db.Ping(); err == nil {
			break
		}
		time.Sleep(time.Second)
	}
	if err != nil {
		return err
	}
	for _, q := range strings.Split(schema, ";") {
		if q = strings.TrimSpace(q); q != "" {
			if _, err := db.Exec(q); err != nil {
				return err
			}
		}
	}
	return nil
}

func (s *server) cleanupLoop() {
	for range time.Tick(time.Hour) {
		for _, q := range []string{
			"DELETE FROM sessions WHERE expires_at < UTC_TIMESTAMP()",
			"DELETE FROM knocks WHERE last_seen < UTC_TIMESTAMP() - INTERVAL 1 DAY",
		} {
			if _, err := s.db.Exec(q); err != nil {
				log.Println("cleanup:", err)
			}
		}
	}
}
