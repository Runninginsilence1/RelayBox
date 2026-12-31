package api_test

import (
	"bytes"
	"encoding/json"
	"image"
	"image/color"
	"image/png"
	"io"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"

	"github.com/relaybox/server/internal/api"
	"github.com/relaybox/server/internal/config"
	"github.com/relaybox/server/internal/hub"
	"github.com/relaybox/server/internal/media"
	"github.com/relaybox/server/internal/store"
)

func setupTestServer(t *testing.T) (*httptest.Server, string) {
	t.Helper()
	dir := t.TempDir()

	cfg, err := config.LoadOrInit(dir, "TestOffice", 8765, 100)
	if err != nil {
		t.Fatalf("LoadOrInit: %v", err)
	}
	st, err := store.Open(dir)
	if err != nil {
		t.Fatalf("store.Open: %v", err)
	}
	t.Cleanup(func() { _ = st.Close() })

	mm, err := media.NewManager(dir)
	if err != nil {
		t.Fatalf("media.NewManager: %v", err)
	}

	srv := api.NewServer(cfg, st, mm, hub.New())
	ts := httptest.NewServer(srv.Handler())
	t.Cleanup(ts.Close)

	return ts, cfg.Snapshot().Token
}

func TestEndToEndFlow(t *testing.T) {
	ts, token := setupTestServer(t)

	// 1. Unauthenticated ping works
	resp, err := http.Get(ts.URL + "/api/ping")
	if err != nil {
		t.Fatalf("GET /api/ping: %v", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("expected 200 on ping, got %d", resp.StatusCode)
	}
	var pingBody map[string]string
	_ = json.NewDecoder(resp.Body).Decode(&pingBody)
	if pingBody["name"] != "TestOffice" || pingBody["server_id"] == "" {
		t.Fatalf("unexpected ping body: %+v", pingBody)
	}

	// 2. Unauthorized request is rejected
	unauthResp, err := http.Get(ts.URL + "/api/messages")
	if err != nil {
		t.Fatalf("GET /api/messages unauth: %v", err)
	}
	unauthResp.Body.Close()
	if unauthResp.StatusCode != http.StatusUnauthorized {
		t.Fatalf("expected 401, got %d", unauthResp.StatusCode)
	}

	// 3. Connect WebSocket to verify realtime broadcast
	wsURL := "ws" + strings.TrimPrefix(ts.URL, "http") + "/api/ws?token=" + url.QueryEscape(token) + "&device=TestClient"
	wsConn, _, err := websocket.DefaultDialer.Dial(wsURL, nil)
	if err != nil {
		t.Fatalf("WS dial: %v", err)
	}
	defer wsConn.Close()

	// 4. Send a text message
	req, _ := http.NewRequest(http.MethodPost, ts.URL+"/api/messages/text", strings.NewReader(`{"text":"hello relaybox","device_name":"MacBook"}`))
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Content-Type", "application/json")
	textResp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatalf("POST text: %v", err)
	}
	defer textResp.Body.Close()
	if textResp.StatusCode != http.StatusCreated {
		t.Fatalf("expected 201, got %d", textResp.StatusCode)
	}
	var createdText store.Message
	_ = json.NewDecoder(textResp.Body).Decode(&createdText)
	if createdText.ID == 0 || createdText.Text != "hello relaybox" {
		t.Fatalf("unexpected text msg: %+v", createdText)
	}

	// Verify WS received message.created
	_ = wsConn.SetReadDeadline(time.Now().Add(2 * time.Second))
	_, wsPayload, err := wsConn.ReadMessage()
	if err != nil {
		t.Fatalf("WS read: %v", err)
	}
	if !strings.Contains(string(wsPayload), `"message.created"`) || !strings.Contains(string(wsPayload), `"hello relaybox"`) {
		t.Fatalf("unexpected WS payload: %s", string(wsPayload))
	}

	// 5. Upload a PNG image and verify thumbnail + original download
	var pngBuf bytes.Buffer
	img := image.NewRGBA(image.Rect(0, 0, 800, 600))
	for y := 0; y < 600; y++ {
		for x := 0; x < 800; x++ {
			img.Set(x, y, color.RGBA{R: 59, G: 130, B: 246, A: 255})
		}
	}
	if err := png.Encode(&pngBuf, img); err != nil {
		t.Fatalf("png encode: %v", err)
	}

	var mpBuf bytes.Buffer
	mw := multipart.NewWriter(&mpBuf)
	_ = mw.WriteField("device_name", "iPhone")
	_ = mw.WriteField("text", "screenshot")
	fw, _ := mw.CreateFormFile("file", "shot.png")
	_, _ = fw.Write(pngBuf.Bytes())
	_ = mw.Close()

	upReq, _ := http.NewRequest(http.MethodPost, ts.URL+"/api/messages/file", &mpBuf)
	upReq.Header.Set("Authorization", "Bearer "+token)
	upReq.Header.Set("Content-Type", mw.FormDataContentType())
	upResp, err := http.DefaultClient.Do(upReq)
	if err != nil {
		t.Fatalf("POST file: %v", err)
	}
	defer upResp.Body.Close()
	if upResp.StatusCode != http.StatusCreated {
		b, _ := io.ReadAll(upResp.Body)
		t.Fatalf("expected 201, got %d: %s", upResp.StatusCode, string(b))
	}
	var createdImg store.Message
	_ = json.NewDecoder(upResp.Body).Decode(&createdImg)
	if createdImg.Type != store.TypeImage || !createdImg.HasThumb || createdImg.Width != 800 || createdImg.Height != 600 {
		t.Fatalf("unexpected image msg: %+v", createdImg)
	}

	// Verify thumbnail endpoint
	thumbResp, err := http.Get(ts.URL + "/api/files/" + strconv.FormatInt(createdImg.ID, 10) + "/thumb?token=" + url.QueryEscape(token))
	if err != nil {
		t.Fatalf("GET thumb: %v", err)
	}
	defer thumbResp.Body.Close()
	if thumbResp.StatusCode != http.StatusOK || thumbResp.Header.Get("Content-Type") != "image/jpeg" {
		t.Fatalf("unexpected thumb response: %d %s", thumbResp.StatusCode, thumbResp.Header.Get("Content-Type"))
	}

	// Verify original file endpoint
	origResp, err := http.Get(ts.URL + "/api/files/" + strconv.FormatInt(createdImg.ID, 10) + "?token=" + url.QueryEscape(token))
	if err != nil {
		t.Fatalf("GET orig: %v", err)
	}
	defer origResp.Body.Close()
	origBytes, _ := io.ReadAll(origResp.Body)
	if !bytes.Equal(origBytes, pngBuf.Bytes()) {
		t.Fatalf("downloaded original PNG does not match uploaded bytes")
	}

	// 6. Pin and then delete
	pinReq, _ := http.NewRequest(http.MethodPatch, ts.URL+"/api/messages/"+strconv.FormatInt(createdImg.ID, 10)+"/pin", strings.NewReader(`{"pinned":true}`))
	pinReq.Header.Set("Authorization", "Bearer "+token)
	pinResp, err := http.DefaultClient.Do(pinReq)
	if err != nil || pinResp.StatusCode != http.StatusOK {
		t.Fatalf("PATCH pin failed: %v", err)
	}
	pinResp.Body.Close()

	delReq, _ := http.NewRequest(http.MethodDelete, ts.URL+"/api/messages/"+strconv.FormatInt(createdImg.ID, 10), nil)
	delReq.Header.Set("Authorization", "Bearer "+token)
	delResp, err := http.DefaultClient.Do(delReq)
	if err != nil || delResp.StatusCode != http.StatusNoContent {
		t.Fatalf("DELETE failed: %v", err)
	}
	delResp.Body.Close()

	// 7. Verify QR endpoint
	qrResp, err := http.Get(ts.URL + "/api/pair/qr?token=" + url.QueryEscape(token))
	if err != nil {
		t.Fatalf("GET qr: %v", err)
	}
	defer qrResp.Body.Close()
	if qrResp.StatusCode != http.StatusOK || qrResp.Header.Get("Content-Type") != "image/png" {
		t.Fatalf("unexpected QR response: %d %s", qrResp.StatusCode, qrResp.Header.Get("Content-Type"))
	}
}
