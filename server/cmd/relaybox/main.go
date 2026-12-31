package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"mime"
	"mime/multipart"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/gorilla/websocket"
)

type ServerProfile struct {
	ID    string `json:"id"`
	Name  string `json:"name"`
	Host  string `json:"host"`
	Port  int    `json:"port"`
	Token string `json:"token"`
}

func (p ServerProfile) BaseURL() string {
	return fmt.Sprintf("http://%s:%d", p.Host, p.Port)
}

type CLIConfig struct {
	Profiles          []ServerProfile `json:"profiles"`
	PreferredServerID string          `json:"preferred_server_id,omitempty"`
	DeviceName        string          `json:"device_name,omitempty"`
	MaxIOMbps         *int            `json:"max_io_mbps,omitempty"`
}

func (c *CLIConfig) EffectiveMaxIOMbps() int {
	if c.MaxIOMbps == nil {
		return 100 // default 100 MB/s to protect external drives
	}
	return *c.MaxIOMbps
}

type Message struct {
	ID         int64     `json:"id"`
	Type       string    `json:"type"`
	Text       string    `json:"text"`
	FileName   string    `json:"file_name"`
	FileSize   int64     `json:"file_size"`
	MimeType   string    `json:"mime_type"`
	HasThumb   bool      `json:"has_thumb"`
	DeviceName string    `json:"device_name"`
	Pinned     bool      `json:"pinned"`
	CreatedAt  time.Time `json:"created_at"`
}

type MessagesPage struct {
	Messages []Message `json:"messages"`
	HasMore  bool      `json:"has_more"`
}

func main() {
	if len(os.Args) < 2 {
		printUsage()
		os.Exit(0)
	}

	cmd := os.Args[1]
	args := os.Args[2:]

	var err error
	switch cmd {
	case "pair":
		err = cmdPair(args)
	case "add":
		err = cmdAdd(args)
	case "servers":
		err = cmdServers()
	case "use":
		err = cmdUse(args)
	case "share":
		err = cmdShare(args)
	case "send", "put":
		err = cmdSend(args)
	case "ls", "list":
		err = cmdList(args)
	case "get", "pull":
		err = cmdGet(args)
	case "watch", "tail":
		err = cmdWatch(args)
	case "pin":
		err = cmdPin(args, true)
	case "unpin":
		err = cmdPin(args, false)
	case "rm", "del":
		err = cmdDelete(args)
	case "-h", "--help", "help":
		printUsage()
	default:
		err = fmt.Errorf("unknown command: %s (run 'relaybox help')", cmd)
	}

	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}
}

func printUsage() {
	fmt.Print(`RelayBox CLI — LAN asynchronous text/file relay

Usage:
  relaybox pair "<relaybox://pair?...>"        Add server from pairing URI
  relaybox add --host IP --port 9527 --token T [--name Office]
  relaybox servers                             List saved servers
  relaybox use <name|id>                       Set preferred server
  relaybox share [name|id]                     Print pairing URI to share with another device

  relaybox send [--limit 100] <text | file...> Send text or upload file(s) (MB/s, 0=unlimited)
  echo "hello" | relaybox send                 Pipe stdin text directly
  relaybox ls [-n 20]                          List recent messages
  relaybox get [id] [-o path]                  Print text or download file (default: latest)
  relaybox watch [--download ./dir]            Stream new messages live via WebSocket
  relaybox pin <id> / unpin <id>               Toggle pin (exempt from auto-cleanup)
  relaybox rm <id>                             Delete a message
`)
}

// --- Config storage (~/.config/relaybox/cli.json) ---

func configPath() string {
	if xdg := os.Getenv("XDG_CONFIG_HOME"); xdg != "" {
		return filepath.Join(xdg, "relaybox", "cli.json")
	}
	home, _ := os.UserHomeDir()
	return filepath.Join(home, ".config", "relaybox", "cli.json")
}

func loadConfig() (*CLIConfig, error) {
	p := configPath()
	raw, err := os.ReadFile(p)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			host, _ := os.Hostname()
			if host == "" {
				host = "Linux Shell"
			}
			return &CLIConfig{DeviceName: host}, nil
		}
		return nil, err
	}
	var cfg CLIConfig
	if err := json.Unmarshal(raw, &cfg); err != nil {
		return nil, err
	}
	if cfg.DeviceName == "" {
		cfg.DeviceName, _ = os.Hostname()
	}
	return &cfg, nil
}

func saveConfig(cfg *CLIConfig) error {
	p := configPath()
	if err := os.MkdirAll(filepath.Dir(p), 0o700); err != nil {
		return err
	}
	b, err := json.MarshalIndent(cfg, "", "  ")
	if err != nil {
		return err
	}
	return os.WriteFile(p, b, 0o600)
}

func upsertProfile(cfg *CLIConfig, prof ServerProfile) {
	for i := range cfg.Profiles {
		if cfg.Profiles[i].ID == prof.ID {
			cfg.Profiles[i] = prof
			cfg.PreferredServerID = prof.ID
			return
		}
	}
	cfg.Profiles = append(cfg.Profiles, prof)
	cfg.PreferredServerID = prof.ID
}

// --- Server auto-routing ---

func resolveActiveServer(cfg *CLIConfig) (ServerProfile, error) {
	if len(cfg.Profiles) == 0 {
		return ServerProfile{}, errors.New("no servers configured; run 'relaybox pair \"relaybox://pair?...\"' or 'relaybox add'")
	}

	// Put preferred server first.
	ordered := make([]ServerProfile, 0, len(cfg.Profiles))
	for _, p := range cfg.Profiles {
		if p.ID == cfg.PreferredServerID {
			ordered = append([]ServerProfile{p}, ordered...)
		} else {
			ordered = append(ordered, p)
		}
	}

	type probeRes struct {
		idx  int
		prof ServerProfile
		ok   bool
	}
	ch := make(chan probeRes, len(ordered))
	var wg sync.WaitGroup
	pingClient := &http.Client{Timeout: 800 * time.Millisecond}

	for i, p := range ordered {
		wg.Add(1)
		go func(idx int, prof ServerProfile) {
			defer wg.Done()
			resp, err := pingClient.Get(prof.BaseURL() + "/api/ping")
			if err != nil {
				return
			}
			defer resp.Body.Close()
			if resp.StatusCode != http.StatusOK {
				return
			}
			var body struct {
				ServerID string `json:"server_id"`
			}
			if json.NewDecoder(resp.Body).Decode(&body) == nil && (prof.ID == "" || body.ServerID == prof.ID) {
				ch <- probeRes{idx: idx, prof: prof, ok: true}
			}
		}(i, p)
	}
	go func() {
		wg.Wait()
		close(ch)
	}()

	bestIdx := len(ordered) + 1
	var best ServerProfile
	found := false
	for r := range ch {
		if r.ok && r.idx < bestIdx {
			bestIdx = r.idx
			best = r.prof
			found = true
		}
	}
	if !found {
		return ServerProfile{}, errors.New("no saved RelayBox server is reachable on this network")
	}
	return best, nil
}

// --- Commands ---

func cmdPair(args []string) error {
	if len(args) < 1 {
		return errors.New("usage: relaybox pair \"relaybox://pair?...\"")
	}
	u, err := url.Parse(strings.TrimSpace(args[0]))
	if err != nil || !strings.EqualFold(u.Scheme, "relaybox") {
		return errors.New("invalid pairing URI (expected relaybox://pair?...)")
	}
	q := u.Query()
	port, err := strconv.Atoi(q.Get("port"))
	if err != nil || q.Get("id") == "" || q.Get("host") == "" || q.Get("token") == "" {
		return errors.New("incomplete pairing URI parameters")
	}
	name := q.Get("name")
	if name == "" {
		name = q.Get("host")
	}

	cfg, err := loadConfig()
	if err != nil {
		return err
	}
	prof := ServerProfile{
		ID:    q.Get("id"),
		Name:  name,
		Host:  q.Get("host"),
		Port:  port,
		Token: q.Get("token"),
	}
	upsertProfile(cfg, prof)
	if err := saveConfig(cfg); err != nil {
		return err
	}
	fmt.Printf("Paired server %q (%s:%d)\n", prof.Name, prof.Host, prof.Port)
	return nil
}

func cmdAdd(args []string) error {
	fs := flag.NewFlagSet("add", flag.ContinueOnError)
	name := fs.String("name", "", "server display name")
	host := fs.String("host", "", "server LAN IP or hostname")
	port := fs.Int("port", 9527, "server port")
	token := fs.String("token", "", "access token")
	if err := fs.Parse(args); err != nil {
		return err
	}
	if *host == "" || *token == "" {
		return errors.New("--host and --token are required")
	}

	client := &http.Client{Timeout: 3 * time.Second}
	resp, err := client.Get(fmt.Sprintf("http://%s:%d/api/ping", *host, *port))
	if err != nil {
		return fmt.Errorf("ping failed: %w", err)
	}
	defer resp.Body.Close()
	var ping struct {
		ServerID string `json:"server_id"`
		Name     string `json:"name"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&ping); err != nil || ping.ServerID == "" {
		return errors.New("invalid ping response from server")
	}
	dispName := *name
	if dispName == "" {
		dispName = ping.Name
	}

	cfg, err := loadConfig()
	if err != nil {
		return err
	}
	prof := ServerProfile{
		ID:    ping.ServerID,
		Name:  dispName,
		Host:  *host,
		Port:  *port,
		Token: *token,
	}
	upsertProfile(cfg, prof)
	if err := saveConfig(cfg); err != nil {
		return err
	}
	fmt.Printf("Added server %q (%s:%d)\n", prof.Name, prof.Host, prof.Port)
	return nil
}

func cmdServers() error {
	cfg, err := loadConfig()
	if err != nil {
		return err
	}
	if len(cfg.Profiles) == 0 {
		fmt.Println("No servers configured.")
		return nil
	}
	for _, p := range cfg.Profiles {
		mark := " "
		if p.ID == cfg.PreferredServerID {
			mark = "*"
		}
		fmt.Printf("%s %-14s %s:%d  (id=%s)\n", mark, p.Name, p.Host, p.Port, p.ID[:min(8, len(p.ID))])
	}
	return nil
}

func cmdUse(args []string) error {
	if len(args) < 1 {
		return errors.New("usage: relaybox use <name|id>")
	}
	target := args[0]
	cfg, err := loadConfig()
	if err != nil {
		return err
	}
	for _, p := range cfg.Profiles {
		if strings.EqualFold(p.Name, target) || strings.HasPrefix(p.ID, target) {
			cfg.PreferredServerID = p.ID
			if err := saveConfig(cfg); err != nil {
				return err
			}
			fmt.Printf("Preferred server set to %q (%s:%d)\n", p.Name, p.Host, p.Port)
			return nil
		}
	}
	return fmt.Errorf("server %q not found", target)
}

func cmdShare(args []string) error {
	cfg, err := loadConfig()
	if err != nil {
		return err
	}
	var prof ServerProfile
	if len(args) > 0 {
		found := false
		for _, p := range cfg.Profiles {
			if strings.EqualFold(p.Name, args[0]) || strings.HasPrefix(p.ID, args[0]) {
				prof = p
				found = true
				break
			}
		}
		if !found {
			return fmt.Errorf("server %q not found", args[0])
		}
	} else {
		prof, err = resolveActiveServer(cfg)
		if err != nil {
			if len(cfg.Profiles) > 0 {
				prof = cfg.Profiles[0]
			} else {
				return err
			}
		}
	}
	q := url.Values{}
	q.Set("id", prof.ID)
	q.Set("name", prof.Name)
	q.Set("host", prof.Host)
	q.Set("port", strconv.Itoa(prof.Port))
	q.Set("token", prof.Token)
	fmt.Println("relaybox://pair?" + q.Encode())
	return nil
}

func cmdSend(args []string) error {
	fs := flag.NewFlagSet("send", flag.ContinueOnError)
	limitMBps := fs.Int("limit", -1, "max upload speed in MB/s (default 100, 0 = unlimited)")
	if err := fs.Parse(args); err != nil {
		return err
	}
	rest := fs.Args()

	cfg, err := loadConfig()
	if err != nil {
		return err
	}
	srv, err := resolveActiveServer(cfg)
	if err != nil {
		return err
	}

	effectiveLimit := cfg.EffectiveMaxIOMbps()
	if *limitMBps >= 0 {
		effectiveLimit = *limitMBps
	}

	// If no arguments, read text from stdin (pipe mode).
	if len(rest) == 0 {
		stat, _ := os.Stdin.Stat()
		if (stat.Mode() & os.ModeCharDevice) != 0 {
			return errors.New("provide text/files as arguments, or pipe content via stdin")
		}
		b, err := io.ReadAll(os.Stdin)
		if err != nil {
			return err
		}
		text := strings.TrimRight(string(b), "\r\n")
		if text == "" {
			return errors.New("stdin is empty")
		}
		msg, err := sendText(srv, text, cfg.DeviceName)
		if err != nil {
			return err
		}
		fmt.Printf("[%s] Sent text #%d\n", srv.Name, msg.ID)
		return nil
	}

	// Check if all args are existing local files.
	allFiles := true
	for _, a := range rest {
		info, err := os.Stat(a)
		if err != nil || info.IsDir() {
			allFiles = false
			break
		}
	}

	if allFiles {
		for _, path := range rest {
			msg, err := uploadFileStreaming(srv, path, cfg.DeviceName, effectiveLimit)
			if err != nil {
				return err
			}
			fmt.Printf("[%s] Uploaded #%d %s (%s)\n", srv.Name, msg.ID, msg.FileName, formatSize(msg.FileSize))
		}
		return nil
	}

	// Otherwise treat joined args as a text message.
	text := strings.Join(rest, " ")
	msg, err := sendText(srv, text, cfg.DeviceName)
	if err != nil {
		return err
	}
	fmt.Printf("[%s] Sent text #%d\n", srv.Name, msg.ID)
	return nil
}

func cmdList(args []string) error {
	fs := flag.NewFlagSet("ls", flag.ContinueOnError)
	limit := fs.Int("n", 15, "number of messages to list")
	if err := fs.Parse(args); err != nil {
		return err
	}

	cfg, err := loadConfig()
	if err != nil {
		return err
	}
	srv, err := resolveActiveServer(cfg)
	if err != nil {
		return err
	}

	page, err := fetchMessages(srv, 0, *limit)
	if err != nil {
		return err
	}
	fmt.Printf("Connected: %s (%s:%d)\n", srv.Name, srv.Host, srv.Port)
	for _, m := range page.Messages {
		printMessageLine(m)
	}
	return nil
}

func cmdGet(args []string) error {
	fs := flag.NewFlagSet("get", flag.ContinueOnError)
	outPath := fs.String("o", "", "output file path (for file/image messages)")
	if err := fs.Parse(args); err != nil {
		return err
	}

	cfg, err := loadConfig()
	if err != nil {
		return err
	}
	srv, err := resolveActiveServer(cfg)
	if err != nil {
		return err
	}

	var target *Message
	if fs.NArg() > 0 {
		id, err := strconv.ParseInt(fs.Arg(0), 10, 64)
		if err != nil {
			return errors.New("invalid message id")
		}
		page, err := fetchMessages(srv, 0, 200)
		if err != nil {
			return err
		}
		for i := range page.Messages {
			if page.Messages[i].ID == id {
				target = &page.Messages[i]
				break
			}
		}
		if target == nil {
			return fmt.Errorf("message #%d not found in recent 200 items", id)
		}
	} else {
		page, err := fetchMessages(srv, 0, 1)
		if err != nil {
			return err
		}
		if len(page.Messages) == 0 {
			return errors.New("no messages on server")
		}
		target = &page.Messages[len(page.Messages)-1]
	}

	if target.Type == "text" {
		if *outPath != "" {
			if err := os.WriteFile(*outPath, []byte(target.Text), 0o644); err != nil {
				return err
			}
			fmt.Fprintf(os.Stderr, "Saved text #%d to %s\n", target.ID, *outPath)
			return nil
		}
		fmt.Println(target.Text)
		return nil
	}

	dest := *outPath
	if dest == "" {
		dest = target.FileName
		if dest == "" {
			dest = fmt.Sprintf("relaybox-%d.bin", target.ID)
		}
	}
	if err := downloadFile(srv, target.ID, dest); err != nil {
		return err
	}
	fmt.Fprintf(os.Stderr, "Downloaded #%d -> %s (%s)\n", target.ID, dest, formatSize(target.FileSize))
	return nil
}

func cmdWatch(args []string) error {
	fs := flag.NewFlagSet("watch", flag.ContinueOnError)
	downloadDir := fs.String("download", "", "auto-download incoming files/images to directory")
	if err := fs.Parse(args); err != nil {
		return err
	}
	if *downloadDir != "" {
		if err := os.MkdirAll(*downloadDir, 0o755); err != nil {
			return err
		}
	}

	cfg, err := loadConfig()
	if err != nil {
		return err
	}
	srv, err := resolveActiveServer(cfg)
	if err != nil {
		return err
	}

	wsURL := fmt.Sprintf("ws://%s:%d/api/ws?token=%s&device=%s",
		srv.Host, srv.Port, url.QueryEscape(srv.Token), url.QueryEscape(cfg.DeviceName))
	conn, _, err := websocket.DefaultDialer.Dial(wsURL, nil)
	if err != nil {
		return fmt.Errorf("websocket connect: %w", err)
	}
	defer conn.Close()

	fmt.Fprintf(os.Stderr, "Watching %s (%s:%d)... Ctrl+C to stop\n", srv.Name, srv.Host, srv.Port)
	for {
		_, payload, err := conn.ReadMessage()
		if err != nil {
			return err
		}
		var env struct {
			Event string          `json:"event"`
			Data  json.RawMessage `json:"data"`
		}
		if json.Unmarshal(payload, &env) != nil {
			continue
		}
		if env.Event == "message.created" {
			var m Message
			if json.Unmarshal(env.Data, &m) == nil {
				printMessageLine(m)
				if *downloadDir != "" && (m.Type == "image" || m.Type == "file") {
					name := m.FileName
					if name == "" {
						name = fmt.Sprintf("relaybox-%d.bin", m.ID)
					}
					dest := filepath.Join(*downloadDir, fmt.Sprintf("%d-%s", m.ID, filepath.Base(name)))
					if err := downloadFile(srv, m.ID, dest); err == nil {
						fmt.Fprintf(os.Stderr, "  -> auto-saved: %s\n", dest)
					}
				}
			}
		}
	}
}

func cmdPin(args []string, pinned bool) error {
	if len(args) < 1 {
		return errors.New("usage: relaybox pin <id>")
	}
	cfg, err := loadConfig()
	if err != nil {
		return err
	}
	srv, err := resolveActiveServer(cfg)
	if err != nil {
		return err
	}
	body, _ := json.Marshal(map[string]bool{"pinned": pinned})
	req, _ := http.NewRequest(http.MethodPatch, fmt.Sprintf("%s/api/messages/%s/pin", srv.BaseURL(), args[0]), bytes.NewReader(body))
	req.Header.Set("Authorization", "Bearer "+srv.Token)
	req.Header.Set("Content-Type", "application/json")
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode >= 300 {
		return fmt.Errorf("HTTP %d", resp.StatusCode)
	}
	action := "Pinned"
	if !pinned {
		action = "Unpinned"
	}
	fmt.Printf("%s #%s\n", action, args[0])
	return nil
}

func cmdDelete(args []string) error {
	if len(args) < 1 {
		return errors.New("usage: relaybox rm <id>")
	}
	cfg, err := loadConfig()
	if err != nil {
		return err
	}
	srv, err := resolveActiveServer(cfg)
	if err != nil {
		return err
	}
	req, _ := http.NewRequest(http.MethodDelete, fmt.Sprintf("%s/api/messages/%s", srv.BaseURL(), args[0]), nil)
	req.Header.Set("Authorization", "Bearer "+srv.Token)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode >= 300 {
		return fmt.Errorf("HTTP %d", resp.StatusCode)
	}
	fmt.Printf("Deleted #%s\n", args[0])
	return nil
}

// --- HTTP helpers ---

func sendText(srv ServerProfile, text, device string) (*Message, error) {
	payload, _ := json.Marshal(map[string]string{
		"text":        text,
		"device_name": device,
	})
	req, _ := http.NewRequest(http.MethodPost, srv.BaseURL()+"/api/messages/text", bytes.NewReader(payload))
	req.Header.Set("Authorization", "Bearer "+srv.Token)
	req.Header.Set("Content-Type", "application/json")
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode >= 300 {
		b, _ := io.ReadAll(resp.Body)
		return nil, fmt.Errorf("HTTP %d: %s", resp.StatusCode, strings.TrimSpace(string(b)))
	}
	var msg Message
	if err := json.NewDecoder(resp.Body).Decode(&msg); err != nil {
		return nil, err
	}
	return &msg, nil
}

func uploadFileStreaming(srv ServerProfile, filePath, device string, maxMBps int) (*Message, error) {
	f, err := os.Open(filePath)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		return nil, err
	}

	pr, pw := io.Pipe()
	mw := multipart.NewWriter(pw)
	fileName := filepath.Base(filePath)

	go func() {
		_ = mw.WriteField("device_name", device)
		part, err := mw.CreateFormFile("file", fileName)
		if err != nil {
			_ = pw.CloseWithError(err)
			return
		}
		buf := make([]byte, 256*1024)
		var sent int64
		total := info.Size()
		start := time.Now()
		lastPrint := time.Time{}
		bps := int64(maxMBps) * 1024 * 1024
		for {
			n, rerr := f.Read(buf)
			if n > 0 {
				if _, werr := part.Write(buf[:n]); werr != nil {
					_ = pw.CloseWithError(werr)
					return
				}
				sent += int64(n)
				if bps > 0 {
					expected := time.Duration(float64(sent) / float64(bps) * float64(time.Second))
					if elapsed := time.Since(start); expected > elapsed {
						time.Sleep(expected - elapsed)
					}
				}
				if total > 1024*1024 && time.Since(lastPrint) > 150*time.Millisecond {
					fmt.Fprintf(os.Stderr, "\rUploading %s: %d%% (%s / %s)", fileName, sent*100/total, formatSize(sent), formatSize(total))
					lastPrint = time.Now()
				}
			}
			if rerr == io.EOF {
				break
			}
			if rerr != nil {
				_ = pw.CloseWithError(rerr)
				return
			}
		}
		if total > 1024*1024 {
			fmt.Fprintf(os.Stderr, "\rUploading %s: 100%% (%s / %s)\n", fileName, formatSize(total), formatSize(total))
		}
		_ = mw.Close()
		_ = pw.Close()
	}()

	req, _ := http.NewRequest(http.MethodPost, srv.BaseURL()+"/api/messages/file", pr)
	req.Header.Set("Authorization", "Bearer "+srv.Token)
	req.Header.Set("Content-Type", mw.FormDataContentType())
	if ext := filepath.Ext(fileName); ext != "" {
		_ = mime.TypeByExtension(ext)
	}

	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode >= 300 {
		b, _ := io.ReadAll(resp.Body)
		return nil, fmt.Errorf("HTTP %d: %s", resp.StatusCode, strings.TrimSpace(string(b)))
	}
	var msg Message
	if err := json.NewDecoder(resp.Body).Decode(&msg); err != nil {
		return nil, err
	}
	return &msg, nil
}

func fetchMessages(srv ServerProfile, afterID int64, limit int) (*MessagesPage, error) {
	u := fmt.Sprintf("%s/api/messages?limit=%d", srv.BaseURL(), limit)
	if afterID > 0 {
		u += fmt.Sprintf("&after_id=%d", afterID)
	}
	req, _ := http.NewRequest(http.MethodGet, u, nil)
	req.Header.Set("Authorization", "Bearer "+srv.Token)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode >= 300 {
		return nil, fmt.Errorf("HTTP %d", resp.StatusCode)
	}
	var page MessagesPage
	if err := json.NewDecoder(resp.Body).Decode(&page); err != nil {
		return nil, err
	}
	return &page, nil
}

func downloadFile(srv ServerProfile, id int64, dest string) error {
	partPath := dest + ".part"
	var offset int64
	if info, err := os.Stat(partPath); err == nil && info.Size() > 0 {
		offset = info.Size()
	}

	u := fmt.Sprintf("%s/api/files/%d?token=%s", srv.BaseURL(), id, url.QueryEscape(srv.Token))
	req, _ := http.NewRequest(http.MethodGet, u, nil)
	if offset > 0 {
		req.Header.Set("Range", fmt.Sprintf("bytes=%d-", offset))
	}

	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()

	var total int64
	flags := os.O_CREATE | os.O_WRONLY
	switch resp.StatusCode {
	case http.StatusPartialContent:
		flags |= os.O_APPEND
		if cr := resp.Header.Get("Content-Range"); cr != "" {
			if idx := strings.LastIndex(cr, "/"); idx >= 0 {
				total, _ = strconv.ParseInt(cr[idx+1:], 10, 64)
			}
		}
		fmt.Fprintf(os.Stderr, "Resuming %s from %s...\n", filepath.Base(dest), formatSize(offset))
	case http.StatusOK:
		offset = 0
		flags |= os.O_TRUNC
		total = resp.ContentLength
	case http.StatusRequestedRangeNotSatisfiable:
		_ = os.Remove(partPath)
		return downloadFile(srv, id, dest)
	default:
		return fmt.Errorf("HTTP %d", resp.StatusCode)
	}

	out, err := os.OpenFile(partPath, flags, 0o644)
	if err != nil {
		return err
	}

	buf := make([]byte, 64*1024)
	received := offset
	lastPrint := time.Time{}
	for {
		n, rerr := resp.Body.Read(buf)
		if n > 0 {
			if _, werr := out.Write(buf[:n]); werr != nil {
				_ = out.Close()
				return werr
			}
			received += int64(n)
			if total > 1024*1024 && time.Since(lastPrint) > 150*time.Millisecond {
				fmt.Fprintf(os.Stderr, "\rDownloading %s: %d%% (%s / %s)", filepath.Base(dest), received*100/total, formatSize(received), formatSize(total))
				lastPrint = time.Now()
			}
		}
		if rerr == io.EOF {
			break
		}
		if rerr != nil {
			_ = out.Close()
			return fmt.Errorf("%w (partial saved to %s, re-run 'relaybox get' to resume)", rerr, partPath)
		}
	}
	if err := out.Close(); err != nil {
		return err
	}
	if total > 1024*1024 {
		fmt.Fprintf(os.Stderr, "\rDownloading %s: 100%% (%s / %s)\n", filepath.Base(dest), formatSize(received), formatSize(total))
	}
	return os.Rename(partPath, dest)
}

func printMessageLine(m Message) {
	pin := " "
	if m.Pinned {
		pin = "★"
	}
	ts := m.CreatedAt.Local().Format("01-02 15:04")
	var summary string
	switch m.Type {
	case "text":
		norm := strings.ReplaceAll(m.Text, "\r\n", "\n")
		norm = strings.ReplaceAll(norm, "\r", "\n")
		lineCount := strings.Count(norm, "\n") + 1
		s := strings.Map(func(r rune) rune {
			switch {
			case r == '\n':
				return ' '
			case r == '\t':
				return ' '
			case r < 0x20 || r == 0x7f:
				return -1
			default:
				return r
			}
		}, norm)
		s = strings.Join(strings.Fields(s), " ")
		runes := []rune(s)
		if len(runes) > 60 {
			s = string(runes[:60]) + "…"
		}
		if lineCount > 1 {
			summary = fmt.Sprintf("%s (%d lines)", s, lineCount)
		} else {
			summary = s
		}
	case "image":
		summary = fmt.Sprintf("[IMG] %s (%s)", m.FileName, formatSize(m.FileSize))
	default:
		summary = fmt.Sprintf("[FILE] %s (%s)", m.FileName, formatSize(m.FileSize))
	}
	fmt.Printf("#%-4d %s %s [%-12s] %s\n", m.ID, pin, ts, truncate(m.DeviceName, 12), summary)
}

func truncate(s string, maxRunes int) string {
	r := []rune(s)
	if len(r) <= maxRunes {
		return s
	}
	return string(r[:maxRunes-1]) + "…"
}

func formatSize(b int64) string {
	if b <= 0 {
		return "0 B"
	}
	units := []string{"B", "KB", "MB", "GB"}
	n := float64(b)
	i := 0
	for n >= 1024 && i < len(units)-1 {
		n /= 1024
		i++
	}
	if i == 0 {
		return fmt.Sprintf("%d B", b)
	}
	return fmt.Sprintf("%.1f %s", n, units[i])
}
