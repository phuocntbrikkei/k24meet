package main

import (
	"context"
	"crypto/rand"
	"database/sql"
	"errors"
	"fmt"
	"math/big"
	"net/http"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/livekit/protocol/auth"
	"github.com/livekit/protocol/livekit"
	"github.com/twitchtv/twirp"
)

type meeting struct {
	ID          uint64    `json:"-"`
	Code        string    `json:"code"`
	Title       string    `json:"title"`
	HostID      uint64    `json:"hostId"`
	HostName    string    `json:"hostName"`
	WaitingRoom bool      `json:"waitingRoom"`
	CreatedAt   time.Time `json:"createdAt"`
}

func (s *server) routes(mux *http.ServeMux) {
	mux.Handle("GET /api/healthz", handler(func(_ http.ResponseWriter, r *http.Request) (any, error) {
		return map[string]bool{"ok": true}, s.db.PingContext(r.Context())
	}))
	mux.Handle("/api/", handler(func(http.ResponseWriter, *http.Request) (any, error) {
		return nil, fail(404, "Không tìm thấy")
	}))
	mux.Handle("POST /api/auth/register", handler(s.register))
	mux.Handle("POST /api/auth/login", handler(s.login))
	mux.Handle("POST /api/auth/logout", handler(s.logout))
	mux.Handle("GET /api/me", handler(s.me))
	mux.Handle("GET /api/meetings", handler(s.listMeetings))
	mux.Handle("POST /api/meetings", handler(s.createMeeting))
	mux.Handle("GET /api/meetings/{code}", handler(s.getMeeting))
	mux.Handle("PATCH /api/meetings/{code}", handler(s.updateMeeting))
	mux.Handle("POST /api/meetings/{code}/join", handler(s.join))
	mux.Handle("GET /api/meetings/{code}/knocks", handler(s.listKnocks))
	mux.Handle("POST /api/meetings/{code}/knocks/{id}", handler(s.decideKnock))
	mux.Handle("POST /api/meetings/{code}/participants/{identity}/mute", handler(s.muteParticipant))
	mux.Handle("POST /api/meetings/{code}/participants/{identity}/remove", handler(s.removeParticipant))
	mux.Handle("POST /api/meetings/{code}/end", handler(s.endMeeting))
	mux.Handle("GET /api/knocks/{id}", handler(s.pollKnock))
}

const meetingCols = `SELECT m.id, m.code, m.title, m.host_id, u.name, m.waiting_room, m.created_at
	FROM meetings m JOIN users u ON u.id = m.host_id `

func scanMeeting(row interface{ Scan(...any) error }) (*meeting, error) {
	var m meeting
	err := row.Scan(&m.ID, &m.Code, &m.Title, &m.HostID, &m.HostName, &m.WaitingRoom, &m.CreatedAt)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, fail(404, "Không tìm thấy cuộc họp này. Hãy kiểm tra lại mã")
	}
	return &m, err
}

func (s *server) findMeeting(r *http.Request) (*meeting, error) {
	return scanMeeting(s.db.QueryRowContext(r.Context(), meetingCols+"WHERE m.code = ?", strings.ToLower(r.PathValue("code"))))
}

func (s *server) hostMeeting(r *http.Request) (*meeting, error) {
	u, err := s.requireUser(r)
	if err != nil {
		return nil, err
	}
	m, err := s.findMeeting(r)
	if err != nil {
		return nil, err
	}
	if m.HostID != u.ID {
		return nil, fail(403, "Chỉ chủ phòng mới thực hiện được")
	}
	return m, nil
}

// newCode sinh mã kiểu Google Meet: abc-defg-hij.
func newCode() string {
	var b strings.Builder
	for i := 0; i < 10; i++ {
		if i == 3 || i == 7 {
			b.WriteByte('-')
		}
		n, _ := rand.Int(rand.Reader, big.NewInt(26))
		b.WriteByte('a' + byte(n.Int64()))
	}
	return b.String()
}

func (s *server) createMeeting(_ http.ResponseWriter, r *http.Request) (any, error) {
	u, err := s.requireUser(r)
	if err != nil {
		return nil, err
	}
	if err := s.joinLimit.check(r); err != nil {
		return nil, err
	}
	in := struct {
		Title       string
		WaitingRoom *bool
	}{}
	if err := readJSON(r, &in); err != nil {
		return nil, err
	}
	title := strings.TrimSpace(in.Title)
	if title == "" {
		title = "Cuộc họp của " + u.Name
	}
	if utf8.RuneCountInString(title) > 120 {
		return nil, fail(400, "Tên cuộc họp tối đa 120 ký tự")
	}
	m := &meeting{Code: newCode(), Title: title, HostID: u.ID, HostName: u.Name,
		WaitingRoom: in.WaitingRoom == nil || *in.WaitingRoom, CreatedAt: time.Now().UTC()}
	_, err = s.db.ExecContext(r.Context(), "INSERT INTO meetings (code, title, host_id, waiting_room, created_at) VALUES (?, ?, ?, ?, ?)",
		m.Code, m.Title, m.HostID, m.WaitingRoom, m.CreatedAt)
	return m, err
}

func (s *server) listMeetings(_ http.ResponseWriter, r *http.Request) (any, error) {
	u, err := s.requireUser(r)
	if err != nil {
		return nil, err
	}
	rows, err := s.db.QueryContext(r.Context(), meetingCols+"WHERE m.host_id = ? ORDER BY m.created_at DESC, m.id DESC LIMIT 30", u.ID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []*meeting{}
	for rows.Next() {
		m, err := scanMeeting(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, m)
	}
	return out, rows.Err()
}

func (s *server) getMeeting(_ http.ResponseWriter, r *http.Request) (any, error) {
	if err := s.joinLimit.check(r); err != nil {
		return nil, err
	}
	return s.findMeeting(r)
}

func (s *server) updateMeeting(_ http.ResponseWriter, r *http.Request) (any, error) {
	m, err := s.hostMeeting(r)
	if err != nil {
		return nil, err
	}
	in := struct{ WaitingRoom *bool }{}
	if err := readJSON(r, &in); err != nil {
		return nil, err
	}
	if in.WaitingRoom != nil {
		m.WaitingRoom = *in.WaitingRoom
		_, err = s.db.ExecContext(r.Context(), "UPDATE meetings SET waiting_room = ? WHERE id = ?", m.WaitingRoom, m.ID)
	}
	return m, err
}

// admit tạo phòng LiveKit (nếu chưa có) và cấp token ngắn hạn.
// LiveKit tắt auto_create nên token cũ không tự mở lại được phòng đã kết thúc.
func (s *server) admit(ctx context.Context, m *meeting, userID uint64, name string) (any, error) {
	if _, err := s.rooms.CreateRoom(ctx, &livekit.CreateRoomRequest{
		Name: m.Code, EmptyTimeout: 300, DepartureTimeout: 60, MaxParticipants: 100,
	}); err != nil {
		return nil, fmt.Errorf("create room: %w", err)
	}
	// Tiền tố u<id>- do server cấp, client dựa vào đó để nhận ra chủ phòng.
	identity := "g-" + randomHex(6)
	if userID != 0 {
		identity = fmt.Sprintf("u%d-%s", userID, randomHex(4))
	}
	yes := true
	token, err := auth.NewAccessToken(s.apiKey, s.apiSecret).
		SetIdentity(identity).SetName(name).SetValidFor(10 * time.Minute).
		SetVideoGrant(&auth.VideoGrant{RoomJoin: true, Room: m.Code, CanPublish: &yes, CanSubscribe: &yes,
			CanPublishData: &yes, CanUpdateOwnMetadata: &yes}).ToJWT()
	if err != nil {
		return nil, err
	}
	return map[string]any{"status": "admitted", "url": s.livekitURL, "token": token, "meeting": m, "isHost": userID == m.HostID}, nil
}

func (s *server) join(_ http.ResponseWriter, r *http.Request) (any, error) {
	if err := s.joinLimit.check(r); err != nil {
		return nil, err
	}
	u, err := s.currentUser(r)
	if err != nil {
		return nil, err
	}
	m, err := s.findMeeting(r)
	if err != nil {
		return nil, err
	}
	in := struct{ Name string }{}
	if err := readJSON(r, &in); err != nil {
		return nil, err
	}
	var uid uint64
	if u != nil {
		uid, in.Name = u.ID, u.Name
	}
	name, err := cleanName(in.Name)
	if err != nil {
		return nil, err
	}
	if !m.WaitingRoom || uid == m.HostID {
		return s.admit(r.Context(), m, uid, name)
	}
	id := randomHex(16)
	if _, err := s.db.ExecContext(r.Context(), `INSERT INTO knocks (id, meeting_id, user_id, name, created_at, last_seen)
		VALUES (?, ?, ?, ?, UTC_TIMESTAMP(), UTC_TIMESTAMP())`, id, m.ID, uid, name); err != nil {
		return nil, err
	}
	return map[string]any{"status": "pending", "knockId": id}, nil
}

// pollKnock được người chờ gọi vài giây một lần; ID ngẫu nhiên 128 bit đóng vai trò bí mật.
func (s *server) pollKnock(_ http.ResponseWriter, r *http.Request) (any, error) {
	id := r.PathValue("id")
	var meetingID, uid uint64
	var name, status string
	err := s.db.QueryRowContext(r.Context(), "SELECT meeting_id, user_id, name, status FROM knocks WHERE id = ?", id).
		Scan(&meetingID, &uid, &name, &status)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, fail(404, "Yêu cầu tham gia không còn hiệu lực")
	}
	if err != nil {
		return nil, err
	}
	switch status {
	case "pending":
		_, err = s.db.ExecContext(r.Context(), "UPDATE knocks SET last_seen = UTC_TIMESTAMP() WHERE id = ?", id)
		return map[string]any{"status": status}, err
	case "approved":
		// Mỗi lần duyệt chỉ đổi được một token, để người bị mời ra phải xin vào lại.
		res, err := s.db.ExecContext(r.Context(), "UPDATE knocks SET status = 'consumed' WHERE id = ? AND status = 'approved'", id)
		if err != nil {
			return nil, err
		}
		if n, _ := res.RowsAffected(); n == 1 {
			m, err := scanMeeting(s.db.QueryRowContext(r.Context(), meetingCols+"WHERE m.id = ?", meetingID))
			if err != nil {
				return nil, err
			}
			return s.admit(r.Context(), m, uid, name)
		}
		return nil, fail(410, "Yêu cầu tham gia đã được dùng")
	case "denied":
		return map[string]any{"status": status}, nil
	}
	return nil, fail(410, "Yêu cầu tham gia đã được dùng")
}

func (s *server) listKnocks(_ http.ResponseWriter, r *http.Request) (any, error) {
	m, err := s.hostMeeting(r)
	if err != nil {
		return nil, err
	}
	rows, err := s.db.QueryContext(r.Context(), `SELECT id, name, user_id <> 0 FROM knocks WHERE meeting_id = ? AND status = 'pending'
		AND last_seen > UTC_TIMESTAMP() - INTERVAL 15 SECOND ORDER BY created_at LIMIT 100`, m.ID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	type knock struct {
		ID       string `json:"id"`
		Name     string `json:"name"`
		SignedIn bool   `json:"signedIn"`
	}
	out := []knock{}
	for rows.Next() {
		var k knock
		if err := rows.Scan(&k.ID, &k.Name, &k.SignedIn); err != nil {
			return nil, err
		}
		out = append(out, k)
	}
	return out, rows.Err()
}

func (s *server) decideKnock(_ http.ResponseWriter, r *http.Request) (any, error) {
	m, err := s.hostMeeting(r)
	if err != nil {
		return nil, err
	}
	in := struct{ Approve bool }{}
	if err := readJSON(r, &in); err != nil {
		return nil, err
	}
	status := "denied"
	if in.Approve {
		status = "approved"
	}
	_, err = s.db.ExecContext(r.Context(), "UPDATE knocks SET status = ? WHERE id = ? AND meeting_id = ? AND status = 'pending'",
		status, r.PathValue("id"), m.ID)
	return map[string]bool{"ok": true}, err
}

func roomError(err error) error {
	var te twirp.Error
	if errors.As(err, &te) && te.Code() == twirp.NotFound {
		return fail(404, "Người này đã rời cuộc họp")
	}
	return err
}

func (s *server) muteParticipant(_ http.ResponseWriter, r *http.Request) (any, error) {
	m, err := s.hostMeeting(r)
	if err != nil {
		return nil, err
	}
	id := r.PathValue("identity")
	p, err := s.rooms.GetParticipant(r.Context(), &livekit.RoomParticipantIdentity{Room: m.Code, Identity: id})
	if err != nil {
		return nil, roomError(err)
	}
	for _, t := range p.Tracks {
		if t.Source == livekit.TrackSource_MICROPHONE && !t.Muted {
			if _, err := s.rooms.MutePublishedTrack(r.Context(), &livekit.MuteRoomTrackRequest{
				Room: m.Code, Identity: id, TrackSid: t.Sid, Muted: true}); err != nil {
				return nil, roomError(err)
			}
		}
	}
	return map[string]bool{"ok": true}, nil
}

func (s *server) removeParticipant(_ http.ResponseWriter, r *http.Request) (any, error) {
	m, err := s.hostMeeting(r)
	if err != nil {
		return nil, err
	}
	_, err = s.rooms.RemoveParticipant(r.Context(), &livekit.RoomParticipantIdentity{Room: m.Code, Identity: r.PathValue("identity")})
	return map[string]bool{"ok": true}, roomError(err)
}

func (s *server) endMeeting(_ http.ResponseWriter, r *http.Request) (any, error) {
	m, err := s.hostMeeting(r)
	if err != nil {
		return nil, err
	}
	_, err = s.rooms.DeleteRoom(r.Context(), &livekit.DeleteRoomRequest{Room: m.Code})
	var te twirp.Error
	if errors.As(err, &te) && te.Code() == twirp.NotFound {
		err = nil
	}
	return map[string]bool{"ok": true}, err
}
