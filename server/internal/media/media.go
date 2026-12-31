package media

import (
	"context"
	"image"
	_ "image/gif"
	"image/jpeg"
	_ "image/png"
	"io"
	"log"
	"mime"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/google/uuid"
	"golang.org/x/image/draw"
	_ "golang.org/x/image/webp"

	"github.com/relaybox/server/internal/config"
	"github.com/relaybox/server/internal/store"
)

const maxThumbDimension = 640

type Manager struct {
	dataDir string
}

type SavedFile struct {
	FilePath  string
	ThumbPath string
	FileSize  int64
	MimeType  string
	Width     int
	Height    int
	IsImage   bool
}

func NewManager(dataDir string) (*Manager, error) {
	for _, sub := range []string{"files", "thumbs"} {
		if err := os.MkdirAll(filepath.Join(dataDir, sub), 0o755); err != nil {
			return nil, err
		}
	}
	return &Manager{dataDir: dataDir}, nil
}

func (m *Manager) AbsPath(relPath string) string {
	return filepath.Join(m.dataDir, filepath.FromSlash(relPath))
}

// Save streams r to disk without buffering the entire file in memory.
// If maxIOMbps > 0, disk write speed is paced to protect external drives.
func (m *Manager) Save(r io.Reader, origName, declaredMime string, maxIOMbps int) (*SavedFile, error) {
	r = NewThrottledReader(r, maxIOMbps)
	now := time.Now().UTC()
	dateDir := filepath.Join("files", now.Format("2006"), now.Format("01"), now.Format("02"))
	if err := os.MkdirAll(filepath.Join(m.dataDir, dateDir), 0o755); err != nil {
		return nil, err
	}

	ext := strings.ToLower(filepath.Ext(origName))
	if len(ext) > 16 {
		ext = ""
	}
	id := uuid.NewString()
	relPath := filepath.ToSlash(filepath.Join(dateDir, id+ext))
	absPath := m.AbsPath(relPath)

	f, err := os.Create(absPath)
	if err != nil {
		return nil, err
	}

	// Sniff first 512 bytes for MIME type.
	sniffBuf := make([]byte, 512)
	n, readErr := io.ReadFull(r, sniffBuf)
	if readErr != nil && readErr != io.EOF && readErr != io.ErrUnexpectedEOF {
		_ = f.Close()
		_ = os.Remove(absPath)
		return nil, readErr
	}
	sniffBuf = sniffBuf[:n]

	var total int64
	if n > 0 {
		wn, err := f.Write(sniffBuf)
		if err != nil {
			_ = f.Close()
			_ = os.Remove(absPath)
			return nil, err
		}
		total += int64(wn)
	}
	if readErr == nil {
		copied, err := io.Copy(f, r)
		if err != nil {
			_ = f.Close()
			_ = os.Remove(absPath)
			return nil, err
		}
		total += copied
	}
	if err := f.Close(); err != nil {
		_ = os.Remove(absPath)
		return nil, err
	}

	mimeType := detectMime(origName, declaredMime, sniffBuf)
	res := &SavedFile{
		FilePath: relPath,
		FileSize: total,
		MimeType: mimeType,
		IsImage:  strings.HasPrefix(mimeType, "image/"),
	}

	if res.IsImage {
		w, h, thumbRel := m.tryGenerateThumbnail(absPath, now, id)
		res.Width = w
		res.Height = h
		res.ThumbPath = thumbRel
	}

	return res, nil
}

func (m *Manager) DeleteFiles(filePath, thumbPath string) {
	if filePath != "" {
		_ = os.Remove(m.AbsPath(filePath))
	}
	if thumbPath != "" {
		_ = os.Remove(m.AbsPath(thumbPath))
	}
}

func (m *Manager) tryGenerateThumbnail(absImagePath string, now time.Time, id string) (int, int, string) {
	f, err := os.Open(absImagePath)
	if err != nil {
		return 0, 0, ""
	}
	defer f.Close()

	src, _, err := image.Decode(f)
	if err != nil {
		return 0, 0, ""
	}
	bounds := src.Bounds()
	w, h := bounds.Dx(), bounds.Dy()
	if w <= 0 || h <= 0 {
		return 0, 0, ""
	}

	tw, th := w, h
	if w > maxThumbDimension || h > maxThumbDimension {
		if w >= h {
			tw = maxThumbDimension
			th = max(1, h*maxThumbDimension/w)
		} else {
			th = maxThumbDimension
			tw = max(1, w*maxThumbDimension/h)
		}
	}

	dst := image.NewRGBA(image.Rect(0, 0, tw, th))
	draw.CatmullRom.Scale(dst, dst.Bounds(), src, bounds, draw.Over, nil)

	thumbDir := filepath.Join("thumbs", now.Format("2006"), now.Format("01"), now.Format("02"))
	if err := os.MkdirAll(filepath.Join(m.dataDir, thumbDir), 0o755); err != nil {
		return w, h, ""
	}
	thumbRel := filepath.ToSlash(filepath.Join(thumbDir, id+".jpg"))
	thumbAbs := m.AbsPath(thumbRel)

	out, err := os.Create(thumbAbs)
	if err != nil {
		return w, h, ""
	}
	defer out.Close()

	if err := jpeg.Encode(out, dst, &jpeg.Options{Quality: 82}); err != nil {
		_ = os.Remove(thumbAbs)
		return w, h, ""
	}
	return w, h, thumbRel
}

func detectMime(origName, declaredMime string, sniff []byte) string {
	if ext := filepath.Ext(origName); ext != "" {
		if byExt := mime.TypeByExtension(ext); byExt != "" {
			// Prefer extension for known formats when browser sends octet-stream.
			if declaredMime == "" || declaredMime == "application/octet-stream" {
				return strings.Split(byExt, ";")[0]
			}
		}
	}
	if declaredMime != "" && declaredMime != "application/octet-stream" {
		return strings.Split(declaredMime, ";")[0]
	}
	if len(sniff) > 0 {
		return strings.Split(http.DetectContentType(sniff), ";")[0]
	}
	return "application/octet-stream"
}

// StartCleaner periodically removes expired or over-quota unpinned messages.
func (m *Manager) StartCleaner(ctx context.Context, st *store.Store, cfg *config.Config, onDeleted func(id int64)) {
	ticker := time.NewTicker(30 * time.Minute)
	defer ticker.Stop()

	run := func() {
		snap := cfg.Snapshot()
		// 1. Retention days cleanup
		if snap.RetentionDays > 0 {
			cutoff := time.Now().UTC().AddDate(0, 0, -snap.RetentionDays)
			expired, err := st.ListExpiredUnpinned(cutoff, 200)
			if err != nil {
				log.Printf("cleaner: list expired error: %v", err)
			} else {
				for _, msg := range expired {
					if _, err := st.DeleteMessage(msg.ID); err == nil {
						m.DeleteFiles(msg.FilePath, msg.ThumbPath)
						if onDeleted != nil {
							onDeleted(msg.ID)
						}
					}
				}
			}
		}
		// 2. Max storage quota cleanup
		if snap.MaxStorageMB > 0 {
			maxBytes := snap.MaxStorageMB * 1024 * 1024
			stats, err := st.Stats()
			if err != nil {
				log.Printf("cleaner: stats error: %v", err)
				return
			}
			for stats.UsedStorageBytes > maxBytes {
				oldest, err := st.ListOldestUnpinnedFiles(20)
				if err != nil || len(oldest) == 0 {
					break
				}
				for _, msg := range oldest {
					if stats.UsedStorageBytes <= maxBytes {
						break
					}
					if _, err := st.DeleteMessage(msg.ID); err == nil {
						m.DeleteFiles(msg.FilePath, msg.ThumbPath)
						stats.UsedStorageBytes -= msg.FileSize
						if onDeleted != nil {
							onDeleted(msg.ID)
						}
					}
				}
			}
		}
	}

	run()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			run()
		}
	}
}
