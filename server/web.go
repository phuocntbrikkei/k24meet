package main

import (
	"encoding/json"
	"errors"
	"io"
	"log"
	"mime"
	"net"
	"net/http"
	"os"
	"path"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"golang.org/x/time/rate"
)

// apiError là lỗi hiển thị được cho người dùng; mọi lỗi khác trả 500 chung.
type apiError struct {
	status int
	msg    string
}

func (e apiError) Error() string { return e.msg }

func fail(status int, msg string) error { return apiError{status, msg} }

type handler func(w http.ResponseWriter, r *http.Request) (any, error)

func (h handler) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	r.Body = http.MaxBytesReader(w, r.Body, 64<<10)
	out, err := h(w, r)
	status := http.StatusOK
	if err != nil {
		var ae apiError
		if errors.As(err, &ae) {
			status, out = ae.status, map[string]string{"error": ae.msg}
		} else {
			log.Printf("%s %s: %v", r.Method, r.URL.Path, err)
			status, out = 500, map[string]string{"error": "Có lỗi ở máy chủ, vui lòng thử lại"}
		}
	}
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(out)
}

func readJSON(r *http.Request, v any) error {
	if err := json.NewDecoder(r.Body).Decode(v); err != nil && !errors.Is(err, io.EOF) {
		return fail(400, "Dữ liệu gửi lên không hợp lệ")
	}
	return nil
}

type limiter struct {
	mu    sync.Mutex
	m     map[string]*rate.Limiter
	r     rate.Limit
	burst int
}

func newLimiter(perMinute, burst int) *limiter {
	l := &limiter{m: map[string]*rate.Limiter{}, r: rate.Limit(float64(perMinute) / 60), burst: burst}
	go func() { // xóa định kỳ các IP đã hồi đủ lượt để map không phình
		for range time.Tick(10 * time.Minute) {
			l.mu.Lock()
			for k, v := range l.m {
				if v.Tokens() >= float64(burst) {
					delete(l.m, k)
				}
			}
			l.mu.Unlock()
		}
	}()
	return l
}

func (l *limiter) check(r *http.Request) error {
	ip, _, _ := net.SplitHostPort(r.RemoteAddr)
	l.mu.Lock()
	v := l.m[ip]
	if v == nil {
		v = rate.NewLimiter(l.r, l.burst)
		l.m[ip] = v
	}
	l.mu.Unlock()
	if !v.Allow() {
		return fail(429, "Bạn thao tác quá nhanh, vui lòng thử lại sau ít phút")
	}
	return nil
}

func securityHeaders(h http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Strict-Transport-Security", "max-age=31536000")
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.Header().Set("X-Frame-Options", "DENY")
		w.Header().Set("Referrer-Policy", "strict-origin-when-cross-origin")
		h.ServeHTTP(w, r)
	})
}

// staticHandler phục vụ bản build Flutter web, ưu tiên file .gz tạo sẵn khi deploy.
// Đường dẫn không phải file (vd /abc-defg-hij) trả index.html để client tự định tuyến.
func staticHandler(dir string) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodGet && r.Method != http.MethodHead {
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		p := path.Clean("/" + r.URL.Path)
		full := filepath.Join(dir, filepath.FromSlash(p))
		if st, err := os.Stat(full); err != nil || st.IsDir() {
			if path.Ext(p) != "" {
				http.NotFound(w, r)
				return
			}
			p, full = "/index.html", filepath.Join(dir, "index.html")
		}
		// Tên file Flutter không có hash nên trình duyệt luôn phải hỏi lại (304 nếu chưa đổi).
		w.Header().Set("Cache-Control", "no-cache")
		w.Header().Set("Vary", "Accept-Encoding")
		if ct := mime.TypeByExtension(path.Ext(p)); ct != "" {
			w.Header().Set("Content-Type", ct)
		}
		if strings.Contains(r.Header.Get("Accept-Encoding"), "gzip") && r.Header.Get("Range") == "" {
			if _, err := os.Stat(full + ".gz"); err == nil {
				w.Header().Set("Content-Encoding", "gzip")
				full += ".gz"
			}
		}
		f, err := os.Open(full)
		if err != nil {
			http.NotFound(w, r)
			return
		}
		defer f.Close()
		st, err := f.Stat()
		if err != nil {
			http.NotFound(w, r)
			return
		}
		http.ServeContent(w, r, p, st.ModTime(), f)
	})
}
