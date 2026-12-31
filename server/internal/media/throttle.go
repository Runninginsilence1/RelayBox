package media

import (
	"io"
	"time"
)

// ThrottledReader paces reads to at most bytesPerSec (using a simple leaky-bucket pacing).
type ThrottledReader struct {
	r           io.Reader
	bytesPerSec int64
	chunkLimit  int
	start       time.Time
	totalRead   int64
}

func NewThrottledReader(r io.Reader, maxMBps int) io.Reader {
	if maxMBps <= 0 {
		return r
	}
	bps := int64(maxMBps) * 1024 * 1024
	return &ThrottledReader{
		r:           r,
		bytesPerSec: bps,
		chunkLimit:  256 * 1024, // 256 KB per Read for smooth pacing
		start:       time.Now(),
	}
}

func (t *ThrottledReader) Read(p []byte) (int, error) {
	if len(p) > t.chunkLimit {
		p = p[:t.chunkLimit]
	}
	n, err := t.r.Read(p)
	if n > 0 {
		t.totalRead += int64(n)
		expected := time.Duration(float64(t.totalRead) / float64(t.bytesPerSec) * float64(time.Second))
		elapsed := time.Since(t.start)
		if expected > elapsed {
			time.Sleep(expected - elapsed)
		}
	}
	return n, err
}

// ThrottledReadSeeker wraps an io.ReadSeeker so http.ServeContent keeps Range support while pacing disk reads.
type ThrottledReadSeeker struct {
	rs io.ReadSeeker
	tr *ThrottledReader
}

func NewThrottledReadSeeker(rs io.ReadSeeker, maxMBps int) io.ReadSeeker {
	if maxMBps <= 0 {
		return rs
	}
	return &ThrottledReadSeeker{
		rs: rs,
		tr: &ThrottledReader{
			r:           rs,
			bytesPerSec: int64(maxMBps) * 1024 * 1024,
			chunkLimit:  256 * 1024,
			start:       time.Now(),
		},
	}
}

func (t *ThrottledReadSeeker) Read(p []byte) (int, error) {
	return t.tr.Read(p)
}

func (t *ThrottledReadSeeker) Seek(offset int64, whence int) (int64, error) {
	return t.rs.Seek(offset, whence)
}
