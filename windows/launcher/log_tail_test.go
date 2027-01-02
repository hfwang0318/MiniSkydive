package launcher

import (
	"bytes"
	"io"
	"strings"
	"testing"
)

type countingLogReader struct {
	io.ReaderAt
	requested int
}

func (r *countingLogReader) ReadAt(buf []byte, offset int64) (int, error) {
	r.requested += len(buf)
	return r.ReaderAt.ReadAt(buf, offset)
}

func TestLogTailReadBudget(t *testing.T) {
	const limit = 600
	for _, size := range []int{8 << 10, 1 << 20} {
		data := bytes.Repeat([]byte("x"), size)
		suffix := "\nfailed to start\r\n" + strings.Repeat(" ", 1024)
		copy(data[size-len(suffix):], suffix)
		r := &countingLogReader{ReaderAt: bytes.NewReader(data)}
		if got := readLogTail(r, int64(size), limit); got != "failed to start" {
			t.Fatalf("size %d: unexpected tail %q", size, got)
		}
		if r.requested > limit+4096 {
			t.Fatalf("size %d: requested %d bytes", size, r.requested)
		}
	}
}

func TestLogTailTruncatedAfterStat(t *testing.T) {
	r := strings.NewReader("startup failed\n")
	if got := readLogTail(r, 100, 600); got != "startup failed" {
		t.Fatalf("short read: got %q", got)
	}
	if got := readLogTail(r, 1<<20, 600); got != "" {
		t.Fatalf("tail no longer exists: got %q", got)
	}
}

func TestLogTailDoesNotScanPastTrailingWhitespace(t *testing.T) {
	data := "old message" + strings.Repeat(" ", 8192)
	r := &countingLogReader{ReaderAt: strings.NewReader(data)}
	if got := readLogTail(r, int64(len(data)), 600); got != "" || r.requested > 600+4096 {
		t.Fatalf("got %q after requesting %d bytes", got, r.requested)
	}
}

func TestLogTailWindowStartsInsideRune(t *testing.T) {
	// Trailing whitespace pushes the start of the read into a three-byte rune.
	data := "x\u754cexit" + strings.Repeat(" ", 4098)
	if got := readLogTail(strings.NewReader(data), int64(len(data)), 8); got != "exit" {
		t.Fatalf("got %q, want a complete UTF-8 suffix", got)
	}
}
