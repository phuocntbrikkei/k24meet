package main

import (
	"crypto/rand"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"errors"
	"net/http"
	"net/mail"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/go-sql-driver/mysql"
	"golang.org/x/crypto/bcrypt"
)

const sessionTTL = 30 * 24 * time.Hour

type user struct {
	ID    uint64 `json:"id"`
	Email string `json:"email"`
	Name  string `json:"name"`
}

// Hash giả để đăng nhập sai email tốn thời gian như sai mật khẩu.
var dummyHash, _ = bcrypt.GenerateFromPassword([]byte("k24-dummy"), bcrypt.DefaultCost)

func randomHex(n int) string {
	b := make([]byte, n)
	_, _ = rand.Read(b)
	return hex.EncodeToString(b)
}

func cleanName(s string) (string, error) {
	s = strings.Join(strings.Fields(s), " ")
	if n := utf8.RuneCountInString(s); n < 1 || n > 60 {
		return "", fail(400, "Tên phải có từ 1 đến 60 ký tự")
	}
	return s, nil
}

func bearer(r *http.Request) string {
	t, ok := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
	if !ok {
		return ""
	}
	return t
}

// currentUser trả nil nếu là khách (không gửi token).
func (s *server) currentUser(r *http.Request) (*user, error) {
	t := bearer(r)
	if t == "" {
		return nil, nil
	}
	h := sha256.Sum256([]byte(t))
	var u user
	err := s.db.QueryRowContext(r.Context(), `SELECT u.id, u.email, u.name FROM sessions s
		JOIN users u ON u.id = s.user_id WHERE s.token_hash = ? AND s.expires_at > UTC_TIMESTAMP()`, h[:]).
		Scan(&u.ID, &u.Email, &u.Name)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, fail(401, "Phiên đăng nhập đã hết hạn, vui lòng đăng nhập lại")
	}
	return &u, err
}

func (s *server) requireUser(r *http.Request) (*user, error) {
	u, err := s.currentUser(r)
	if err == nil && u == nil {
		err = fail(401, "Bạn cần đăng nhập")
	}
	return u, err
}

func (s *server) newSession(r *http.Request, u user) (any, error) {
	t := randomHex(32)
	h := sha256.Sum256([]byte(t))
	if _, err := s.db.ExecContext(r.Context(), "INSERT INTO sessions (token_hash, user_id, expires_at) VALUES (?, ?, ?)",
		h[:], u.ID, time.Now().UTC().Add(sessionTTL)); err != nil {
		return nil, err
	}
	return map[string]any{"token": t, "user": u}, nil
}

type credentials struct{ Email, Name, Password string }

func (s *server) register(_ http.ResponseWriter, r *http.Request) (any, error) {
	if err := s.authLimit.check(r); err != nil {
		return nil, err
	}
	var in credentials
	if err := readJSON(r, &in); err != nil {
		return nil, err
	}
	email := strings.ToLower(strings.TrimSpace(in.Email))
	if a, err := mail.ParseAddress(email); err != nil || a.Address != email || len(email) > 190 {
		return nil, fail(400, "Email không hợp lệ")
	}
	name, err := cleanName(in.Name)
	if err != nil {
		return nil, err
	}
	if len(in.Password) < 8 || len(in.Password) > 72 {
		return nil, fail(400, "Mật khẩu phải có từ 8 đến 72 ký tự")
	}
	hash, err := bcrypt.GenerateFromPassword([]byte(in.Password), bcrypt.DefaultCost)
	if err != nil {
		return nil, err
	}
	res, err := s.db.ExecContext(r.Context(), "INSERT INTO users (email, name, password_hash) VALUES (?, ?, ?)", email, name, hash)
	var me *mysql.MySQLError
	if errors.As(err, &me) && me.Number == 1062 {
		return nil, fail(409, "Email này đã được đăng ký")
	}
	if err != nil {
		return nil, err
	}
	id, _ := res.LastInsertId()
	return s.newSession(r, user{uint64(id), email, name})
}

func (s *server) login(_ http.ResponseWriter, r *http.Request) (any, error) {
	if err := s.authLimit.check(r); err != nil {
		return nil, err
	}
	var in credentials
	if err := readJSON(r, &in); err != nil {
		return nil, err
	}
	var u user
	var hash []byte
	err := s.db.QueryRowContext(r.Context(), "SELECT id, email, name, password_hash FROM users WHERE email = ?",
		strings.ToLower(strings.TrimSpace(in.Email))).Scan(&u.ID, &u.Email, &u.Name, &hash)
	if errors.Is(err, sql.ErrNoRows) {
		hash = dummyHash
	} else if err != nil {
		return nil, err
	}
	if bcrypt.CompareHashAndPassword(hash, []byte(in.Password)) != nil || u.ID == 0 {
		return nil, fail(401, "Email hoặc mật khẩu không đúng")
	}
	return s.newSession(r, u)
}

func (s *server) logout(_ http.ResponseWriter, r *http.Request) (any, error) {
	h := sha256.Sum256([]byte(bearer(r)))
	_, err := s.db.ExecContext(r.Context(), "DELETE FROM sessions WHERE token_hash = ?", h[:])
	return map[string]bool{"ok": true}, err
}

func (s *server) me(_ http.ResponseWriter, r *http.Request) (any, error) { return s.requireUser(r) }
