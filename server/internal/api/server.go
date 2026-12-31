package api

import (
	"crypto/subtle"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"mime"
	"net"
	"net/http"
	"net/url"
	"os"
	"strconv"
	"strings"

	"github.com/gorilla/websocket"
	"github.com/skip2/go-qrcode"

	"github.com/relaybox/server/internal/config"
	"github.com/relaybox/server/internal/hub"
	"github.com/relaybox/server/internal/mdns"
	"github.com/relaybox/server/internal/media"
	"github.com/relaybox/server/internal/store"
	"github.com/relaybox/server/internal/web"
)

type Server struct {
	cfg      *config.Config
	store    *store.Store
	media    *media.Manager
	hub      *hub.Hub
	upgrader websocket.Upgrader
}

func NewServer(cfg *config.Config, st *store.Store, mm *media.Manager, h *hub.Hub) *Server {
	return &Server{
		cfg:   cfg,
		store: st,
		media: mm,
		hub:   h,
		upgrader: websocket.Upgrader{
			ReadBufferSize:  4096,
			WriteBufferSize: 4096,
			CheckOrigin:     func(r *http.Request) bool { return true },
		},
	}
}

func (s *Server) Handler() http.Handler {
	mux := http.NewServeMux()

	// Public / loopback endpoints
	mux.HandleFunc("GET /api/ping", s.handlePing)
	mux.HandleFunc("GET /api/local/bootstrap", s.handleLocalBootstrap)

	// Authenticated REST & WS endpoints
	mux.HandleFunc("GET /api/server/info", s.requireAuth(s.handleServerInfo))
	mux.HandleFunc("PATCH /api/server/settings", s.requireAuth(s.handleUpdateSettings))
	mux.HandleFunc("GET /api/pair/qr", s.requireAuth(s.handlePairQR))

	mux.HandleFunc("GET /api/messages", s.requireAuth(s.handleListMessages))
	mux.HandleFunc("POST /api/messages/text", s.requireAuth(s.handleCreateText))
	mux.HandleFunc("POST /api/messages/file", s.requireAuth(s.handleCreateFile))
	mux.HandleFunc("PATCH /api/messages/{id}/pin", s.requireAuth(s.handleSetPin))
	mux.HandleFunc("DELETE /api/messages/{id}", s.requireAuth(s.handleDeleteMessage))

	mux.HandleFunc("GET /api/files/{id}", s.requireAuth(s.handleGetFile))
	mux.HandleFunc("GET /api/files/{id}/thumb", s.requireAuth(s.handleGetThumb))
	mux.HandleFunc("GET /api/ws", s.requireAuth(s.handleWS))

	// Embedded Web UI
	mux.Handle("/", web.Handler())

	return withCORS(mux)
}

func withCORS(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Access-Control-Allow-Origin", "*")
		w.Header().Set("Access-Control-Allow-Headers", "Authorization, Content-Type")
		w.Header().Set("Access-Control-Allow-Methods", "GET, POST, PATCH, DELETE, OPTIONS")
		if r.Method == http.MethodOptions {
			w.WriteHeader(http.StatusNoContent)
			return
		}
		next.ServeHTTP(w, r)
	})
}

func (s *Server) requireAuth(next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		token := extractToken(r)
		expected := s.cfg.Snapshot().Token
		if token == "" || subtle.ConstantTimeCompare([]byte(token), []byte(expected)) != 1 {
			writeError(w, http.StatusUnauthorized, "unauthorized")
			return
		}
		next(w, r)
	}
}

func extractToken(r *http.Request) string {
	if auth := r.Header.Get("Authorization"); auth != "" {
		if after, ok := strings.CutPrefix(auth, "Bearer "); ok {
			return strings.TrimSpace(after)
		}
	}
	return strings.TrimSpace(r.URL.Query().Get("token"))
}

func isLoopbackRequest(r *http.Request) bool {
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		host = r.RemoteAddr
	}
	ip := net.ParseIP(host)
	return ip != nil && ip.IsLoopback()
}

func (s *Server) handlePing(w http.ResponseWriter, r *http.Request) {
	snap := s.cfg.Snapshot()
	writeJSON(w, http.StatusOK, map[string]any{
		"server_id": snap.ServerID,
		"name":      snap.Name,
		"version":   config.Version,
	})
}

// handleLocalBootstrap allows the embedded web UI opened on localhost to auto-authenticate.
func (s *Server) handleLocalBootstrap(w http.ResponseWriter, r *http.Request) {
	if !isLoopbackRequest(r) {
		writeError(w, http.StatusForbidden, "loopback only")
		return
	}
	snap := s.cfg.Snapshot()
	writeJSON(w, http.StatusOK, map[string]any{
		"server_id": snap.ServerID,
		"name":      snap.Name,
		"token":     snap.Token,
	})
}

func (s *Server) buildPairURI(snap config.Config, lanIP string) string {
	q := url.Values{}
	q.Set("id", snap.ServerID)
	q.Set("name", snap.Name)
	q.Set("host", lanIP)
	q.Set("port", strconv.Itoa(snap.Port))
	q.Set("token", snap.Token)
	return "relaybox://pair?" + q.Encode()
}

func (s *Server) primaryHost(lanIPs []string) string {
	if len(lanIPs) > 0 {
		return lanIPs[0]
	}
	return "127.0.0.1"
}

func (s *Server) handleServerInfo(w http.ResponseWriter, r *http.Request) {
	snap := s.cfg.Snapshot()
	stats, err := s.store.Stats()
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	lanIPs := mdns.LocalIPv4s()
	host := s.primaryHost(lanIPs)
	webURL := fmt.Sprintf("http://%s:%d/?token=%s", host, snap.Port, url.QueryEscape(snap.Token))

	writeJSON(w, http.StatusOK, map[string]any{
		"server_id":          snap.ServerID,
		"name":               snap.Name,
		"version":            config.Version,
		"port":               snap.Port,
		"lan_ips":            lanIPs,
		"pair_uri":           s.buildPairURI(snap, host),
		"web_url":            webURL,
		"retention_days":     snap.RetentionDays,
		"max_storage_mb":     snap.MaxStorageMB,
		"max_io_mbps":        snap.MaxIOMbps,
		"used_storage_bytes": stats.UsedStorageBytes,
		"message_count":      stats.MessageCount,
	})
}

func (s *Server) handleUpdateSettings(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Name          *string `json:"name"`
		RetentionDays *int    `json:"retention_days"`
		MaxStorageMB  *int64  `json:"max_storage_mb"`
		MaxIOMbps     *int    `json:"max_io_mbps"`
	}
	if err := json.NewDecoder(io.LimitReader(r.Body, 1<<20)).Decode(&body); err != nil {
		writeError(w, http.StatusBadRequest, "invalid json")
		return
	}
	if err := s.cfg.UpdateSettings(body.Name, body.RetentionDays, body.MaxStorageMB, body.MaxIOMbps); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	s.handleServerInfo(w, r)
}

func (s *Server) handlePairQR(w http.ResponseWriter, r *http.Request) {
	snap := s.cfg.Snapshot()
	lanIPs := mdns.LocalIPv4s()
	host := r.URL.Query().Get("host")
	if host == "" {
		host = s.primaryHost(lanIPs)
	}
	var payload string
	if r.URL.Query().Get("mode") == "web" {
		payload = fmt.Sprintf("http://%s:%d/?token=%s", host, snap.Port, url.QueryEscape(snap.Token))
	} else {
		payload = s.buildPairURI(snap, host)
	}

	png, err := qrcode.Encode(payload, qrcode.Medium, 320)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	w.Header().Set("Content-Type", "image/png")
	w.Header().Set("Cache-Control", "no-store")
	_, _ = w.Write(png)
}

func (s *Server) handleListMessages(w http.ResponseWriter, r *http.Request) {
	q := r.URL.Query()
	beforeID, _ := strconv.ParseInt(q.Get("before_id"), 10, 64)
	afterID, _ := strconv.ParseInt(q.Get("after_id"), 10, 64)
	limit, _ := strconv.Atoi(q.Get("limit"))

	msgs, hasMore, err := s.store.ListMessages(beforeID, afterID, limit)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"messages": msgs,
		"has_more": hasMore,
	})
}

func (s *Server) handleCreateText(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Text       string `json:"text"`
		DeviceName string `json:"device_name"`
	}
	if err := json.NewDecoder(io.LimitReader(r.Body, 4<<20)).Decode(&body); err != nil {
		writeError(w, http.StatusBadRequest, "invalid json")
		return
	}
	if strings.TrimSpace(body.Text) == "" {
		writeError(w, http.StatusBadRequest, "text is required")
		return
	}
	if body.DeviceName == "" {
		body.DeviceName = "Unknown"
	}

	msg := &store.Message{
		Type:       store.TypeText,
		Text:       body.Text,
		DeviceName: body.DeviceName,
	}
	if err := s.store.CreateMessage(msg); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	s.hub.Broadcast("message.created", msg)
	writeJSON(w, http.StatusCreated, msg)
}

func (s *Server) handleCreateFile(w http.ResponseWriter, r *http.Request) {
	mr, err := r.MultipartReader()
	if err != nil {
		writeError(w, http.StatusBadRequest, "expected multipart/form-data")
		return
	}

	var (
		caption    string
		deviceName string
		origName   string
		saved      *media.SavedFile
	)

	for {
		part, err := mr.NextPart()
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			if saved != nil {
				s.media.DeleteFiles(saved.FilePath, saved.ThumbPath)
			}
			writeError(w, http.StatusBadRequest, "multipart read error: "+err.Error())
			return
		}

		switch part.FormName() {
		case "text":
			b, _ := io.ReadAll(io.LimitReader(part, 1<<20))
			caption = string(b)
		case "device_name":
			b, _ := io.ReadAll(io.LimitReader(part, 256))
			deviceName = strings.TrimSpace(string(b))
		case "file":
			if saved != nil {
				_, _ = io.Copy(io.Discard, part)
				continue
			}
			origName = part.FileName()
			if origName == "" {
				origName = "upload.bin"
			}
			declaredMime := part.Header.Get("Content-Type")
			saved, err = s.media.Save(part, origName, declaredMime, s.cfg.Snapshot().MaxIOMbps)
			if err != nil {
				writeError(w, http.StatusInternalServerError, "save file failed: "+err.Error())
				return
			}
		}
		_ = part.Close()
	}

	if saved == nil {
		writeError(w, http.StatusBadRequest, "file part is required")
		return
	}
	if deviceName == "" {
		deviceName = "Unknown"
	}

	msgType := store.TypeFile
	if saved.IsImage {
		msgType = store.TypeImage
	}

	msg := &store.Message{
		Type:       msgType,
		Text:       caption,
		FileName:   origName,
		FileSize:   saved.FileSize,
		MimeType:   saved.MimeType,
		Width:      saved.Width,
		Height:     saved.Height,
		FilePath:   saved.FilePath,
		ThumbPath:  saved.ThumbPath,
		DeviceName: deviceName,
	}
	if err := s.store.CreateMessage(msg); err != nil {
		s.media.DeleteFiles(saved.FilePath, saved.ThumbPath)
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	s.hub.Broadcast("message.created", msg)
	writeJSON(w, http.StatusCreated, msg)
}

func (s *Server) handleSetPin(w http.ResponseWriter, r *http.Request) {
	id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
	if err != nil {
		writeError(w, http.StatusBadRequest, "invalid id")
		return
	}
	var body struct {
		Pinned bool `json:"pinned"`
	}
	if err := json.NewDecoder(io.LimitReader(r.Body, 4096)).Decode(&body); err != nil {
		writeError(w, http.StatusBadRequest, "invalid json")
		return
	}
	msg, err := s.store.SetPinned(id, body.Pinned)
	if errors.Is(err, store.ErrNotFound) {
		writeError(w, http.StatusNotFound, "not found")
		return
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	s.hub.Broadcast("message.updated", msg)
	writeJSON(w, http.StatusOK, msg)
}

func (s *Server) handleDeleteMessage(w http.ResponseWriter, r *http.Request) {
	id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
	if err != nil {
		writeError(w, http.StatusBadRequest, "invalid id")
		return
	}
	msg, err := s.store.DeleteMessage(id)
	if errors.Is(err, store.ErrNotFound) {
		writeError(w, http.StatusNotFound, "not found")
		return
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	s.media.DeleteFiles(msg.FilePath, msg.ThumbPath)
	s.hub.Broadcast("message.deleted", map[string]int64{"id": id})
	w.WriteHeader(http.StatusNoContent)
}

func (s *Server) handleGetFile(w http.ResponseWriter, r *http.Request) {
	id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
	if err != nil {
		writeError(w, http.StatusBadRequest, "invalid id")
		return
	}
	msg, err := s.store.GetMessage(id)
	if errors.Is(err, store.ErrNotFound) || msg.FilePath == "" {
		writeError(w, http.StatusNotFound, "not found")
		return
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}

	absPath := s.media.AbsPath(msg.FilePath)
	f, err := os.Open(absPath)
	if err != nil {
		writeError(w, http.StatusNotFound, "file missing on disk")
		return
	}
	defer f.Close()

	info, err := f.Stat()
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}

	if msg.MimeType != "" {
		w.Header().Set("Content-Type", msg.MimeType)
	}
	disp := "inline"
	if r.URL.Query().Get("download") == "1" {
		disp = "attachment"
	}
	if msg.FileName != "" {
		w.Header().Set("Content-Disposition", mime.FormatMediaType(disp, map[string]string{"filename": msg.FileName}))
	}
	rs := media.NewThrottledReadSeeker(f, s.cfg.Snapshot().MaxIOMbps)
	http.ServeContent(w, r, msg.FileName, info.ModTime(), rs)
}

func (s *Server) handleGetThumb(w http.ResponseWriter, r *http.Request) {
	id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
	if err != nil {
		writeError(w, http.StatusBadRequest, "invalid id")
		return
	}
	msg, err := s.store.GetMessage(id)
	if errors.Is(err, store.ErrNotFound) || msg.ThumbPath == "" {
		writeError(w, http.StatusNotFound, "thumbnail not found")
		return
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}

	absPath := s.media.AbsPath(msg.ThumbPath)
	f, err := os.Open(absPath)
	if err != nil {
		writeError(w, http.StatusNotFound, "thumbnail missing on disk")
		return
	}
	defer f.Close()

	info, err := f.Stat()
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	w.Header().Set("Content-Type", "image/jpeg")
	w.Header().Set("Cache-Control", "public, max-age=86400")
	http.ServeContent(w, r, "thumb.jpg", info.ModTime(), f)
}

func (s *Server) handleWS(w http.ResponseWriter, r *http.Request) {
	conn, err := s.upgrader.Upgrade(w, r, nil)
	if err != nil {
		return
	}
	device := r.URL.Query().Get("device")
	if device == "" {
		device = "Unknown"
	}
	s.hub.ServeClient(conn, device)
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}

func writeError(w http.ResponseWriter, status int, msg string) {
	writeJSON(w, status, map[string]string{"error": msg})
}
