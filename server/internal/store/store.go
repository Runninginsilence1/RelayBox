package store

import (
	"database/sql"
	"errors"
	"path/filepath"
	"time"

	_ "modernc.org/sqlite"
)

var ErrNotFound = errors.New("message not found")

type MessageType string

const (
	TypeText  MessageType = "text"
	TypeImage MessageType = "image"
	TypeFile  MessageType = "file"
)

type Message struct {
	ID         int64       `json:"id"`
	Type       MessageType `json:"type"`
	Text       string      `json:"text"`
	FileName   string      `json:"file_name,omitempty"`
	FileSize   int64       `json:"file_size,omitempty"`
	MimeType   string      `json:"mime_type,omitempty"`
	Width      int         `json:"width,omitempty"`
	Height     int         `json:"height,omitempty"`
	HasThumb   bool        `json:"has_thumb"`
	DeviceName string      `json:"device_name"`
	Pinned     bool        `json:"pinned"`
	CreatedAt  time.Time   `json:"created_at"`

	// Internal relative storage paths (not exposed in JSON).
	FilePath  string `json:"-"`
	ThumbPath string `json:"-"`
}

type Stats struct {
	MessageCount     int64
	UsedStorageBytes int64
}

type Store struct {
	db *sql.DB
}

func Open(dataDir string) (*Store, error) {
	dbPath := filepath.Join(dataDir, "relaybox.db")
	db, err := sql.Open("sqlite", dbPath+"?_pragma=journal_mode(WAL)&_pragma=busy_timeout(5000)")
	if err != nil {
		return nil, err
	}
	// SQLite works best with a single writer connection in WAL mode.
	db.SetMaxOpenConns(1)

	s := &Store{db: db}
	if err := s.migrate(); err != nil {
		_ = db.Close()
		return nil, err
	}
	return s, nil
}

func (s *Store) Close() error {
	return s.db.Close()
}

func (s *Store) migrate() error {
	const schema = `
CREATE TABLE IF NOT EXISTS messages (
	id INTEGER PRIMARY KEY AUTOINCREMENT,
	type TEXT NOT NULL,
	text TEXT NOT NULL DEFAULT '',
	file_name TEXT NOT NULL DEFAULT '',
	file_size INTEGER NOT NULL DEFAULT 0,
	mime_type TEXT NOT NULL DEFAULT '',
	width INTEGER NOT NULL DEFAULT 0,
	height INTEGER NOT NULL DEFAULT 0,
	file_path TEXT NOT NULL DEFAULT '',
	thumb_path TEXT NOT NULL DEFAULT '',
	device_name TEXT NOT NULL DEFAULT '',
	pinned INTEGER NOT NULL DEFAULT 0,
	created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_messages_created_at ON messages(created_at);
CREATE INDEX IF NOT EXISTS idx_messages_pinned_created ON messages(pinned, created_at);
`
	_, err := s.db.Exec(schema)
	return err
}

func (s *Store) CreateMessage(m *Message) error {
	if m.CreatedAt.IsZero() {
		m.CreatedAt = time.Now().UTC()
	}
	pinnedInt := 0
	if m.Pinned {
		pinnedInt = 1
	}
	res, err := s.db.Exec(`
		INSERT INTO messages (type, text, file_name, file_size, mime_type, width, height, file_path, thumb_path, device_name, pinned, created_at)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
	`, string(m.Type), m.Text, m.FileName, m.FileSize, m.MimeType, m.Width, m.Height, m.FilePath, m.ThumbPath, m.DeviceName, pinnedInt, m.CreatedAt.UnixMilli())
	if err != nil {
		return err
	}
	id, err := res.LastInsertId()
	if err != nil {
		return err
	}
	m.ID = id
	m.HasThumb = m.ThumbPath != ""
	return nil
}

func (s *Store) GetMessage(id int64) (*Message, error) {
	row := s.db.QueryRow(`
		SELECT id, type, text, file_name, file_size, mime_type, width, height, file_path, thumb_path, device_name, pinned, created_at
		FROM messages WHERE id = ?
	`, id)
	m, err := scanMessage(row)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	return m, err
}

// ListMessages returns messages ordered oldest -> newest (id ASC).
func (s *Store) ListMessages(beforeID, afterID int64, limit int) ([]*Message, bool, error) {
	if limit <= 0 {
		limit = 50
	}
	if limit > 200 {
		limit = 200
	}

	var rows *sql.Rows
	var err error
	fetchLimit := limit + 1

	switch {
	case afterID > 0:
		rows, err = s.db.Query(`
			SELECT id, type, text, file_name, file_size, mime_type, width, height, file_path, thumb_path, device_name, pinned, created_at
			FROM messages WHERE id > ?
			ORDER BY id ASC LIMIT ?
		`, afterID, fetchLimit)
	case beforeID > 0:
		rows, err = s.db.Query(`
			SELECT id, type, text, file_name, file_size, mime_type, width, height, file_path, thumb_path, device_name, pinned, created_at
			FROM messages WHERE id < ?
			ORDER BY id DESC LIMIT ?
		`, beforeID, fetchLimit)
	default:
		rows, err = s.db.Query(`
			SELECT id, type, text, file_name, file_size, mime_type, width, height, file_path, thumb_path, device_name, pinned, created_at
			FROM messages
			ORDER BY id DESC LIMIT ?
		`, fetchLimit)
	}
	if err != nil {
		return nil, false, err
	}
	defer rows.Close()

	list := make([]*Message, 0, limit)
	for rows.Next() {
		m, err := scanMessage(rows)
		if err != nil {
			return nil, false, err
		}
		list = append(list, m)
	}
	if err := rows.Err(); err != nil {
		return nil, false, err
	}

	hasMore := len(list) > limit
	if hasMore {
		list = list[:limit]
	}

	// Reverse DESC queries so results are always oldest -> newest (chat order).
	if afterID == 0 {
		for i, j := 0, len(list)-1; i < j; i, j = i+1, j-1 {
			list[i], list[j] = list[j], list[i]
		}
	}
	return list, hasMore, nil
}

func (s *Store) SetPinned(id int64, pinned bool) (*Message, error) {
	pinnedInt := 0
	if pinned {
		pinnedInt = 1
	}
	res, err := s.db.Exec(`UPDATE messages SET pinned = ? WHERE id = ?`, pinnedInt, id)
	if err != nil {
		return nil, err
	}
	n, _ := res.RowsAffected()
	if n == 0 {
		return nil, ErrNotFound
	}
	return s.GetMessage(id)
}

func (s *Store) DeleteMessage(id int64) (*Message, error) {
	m, err := s.GetMessage(id)
	if err != nil {
		return nil, err
	}
	if _, err := s.db.Exec(`DELETE FROM messages WHERE id = ?`, id); err != nil {
		return nil, err
	}
	return m, nil
}

func (s *Store) Stats() (Stats, error) {
	var st Stats
	err := s.db.QueryRow(`SELECT COUNT(*), COALESCE(SUM(file_size), 0) FROM messages`).Scan(&st.MessageCount, &st.UsedStorageBytes)
	return st, err
}

func (s *Store) ListExpiredUnpinned(cutoff time.Time, limit int) ([]*Message, error) {
	rows, err := s.db.Query(`
		SELECT id, type, text, file_name, file_size, mime_type, width, height, file_path, thumb_path, device_name, pinned, created_at
		FROM messages
		WHERE pinned = 0 AND created_at < ?
		ORDER BY id ASC LIMIT ?
	`, cutoff.UnixMilli(), limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	var list []*Message
	for rows.Next() {
		m, err := scanMessage(rows)
		if err != nil {
			return nil, err
		}
		list = append(list, m)
	}
	return list, rows.Err()
}

func (s *Store) ListOldestUnpinnedFiles(limit int) ([]*Message, error) {
	rows, err := s.db.Query(`
		SELECT id, type, text, file_name, file_size, mime_type, width, height, file_path, thumb_path, device_name, pinned, created_at
		FROM messages
		WHERE pinned = 0 AND file_size > 0
		ORDER BY id ASC LIMIT ?
	`, limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	var list []*Message
	for rows.Next() {
		m, err := scanMessage(rows)
		if err != nil {
			return nil, err
		}
		list = append(list, m)
	}
	return list, rows.Err()
}

type scanner interface {
	Scan(dest ...any) error
}

func scanMessage(sc scanner) (*Message, error) {
	var m Message
	var typ string
	var pinnedInt int
	var createdMs int64
	if err := sc.Scan(
		&m.ID, &typ, &m.Text, &m.FileName, &m.FileSize, &m.MimeType,
		&m.Width, &m.Height, &m.FilePath, &m.ThumbPath, &m.DeviceName,
		&pinnedInt, &createdMs,
	); err != nil {
		return nil, err
	}
	m.Type = MessageType(typ)
	m.Pinned = pinnedInt != 0
	m.HasThumb = m.ThumbPath != ""
	m.CreatedAt = time.UnixMilli(createdMs).UTC()
	return &m, nil
}
