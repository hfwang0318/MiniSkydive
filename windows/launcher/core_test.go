package launcher

import (
	"archive/zip"
	"bytes"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sync/atomic"
	"testing"
	"time"
)

func makeZip(t *testing.T, entries map[string]string) []byte {
	t.Helper()
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	for name, body := range entries {
		w, err := zw.Create(name)
		if err != nil {
			t.Fatalf("create zip entry %s: %v", name, err)
		}
		if _, err := w.Write([]byte(body)); err != nil {
			t.Fatalf("write zip entry %s: %v", name, err)
		}
	}
	if err := zw.Close(); err != nil {
		t.Fatalf("close zip: %v", err)
	}
	return buf.Bytes()
}

func TestExtractZipSafelyAndStripPrefix(t *testing.T) {
	raw := makeZip(t, map[string]string{
		"MiniSkydive-Windows/config.toml":               "[server]\nport = 8790\n",
		"MiniSkydive-Windows/windows/miniskydive_win.py": "print('ok')\n",
		"MiniSkydive-Windows/MiniSkydive.exe":            "MZ-fake",
	})
	dest := t.TempDir()
	n, err := ExtractZipSafely(raw, dest, "MiniSkydive-Windows/")
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if n != 3 {
		t.Fatalf("expected 3 extracted files, got %d", n)
	}
	data, err := os.ReadFile(filepath.Join(dest, "windows", "miniskydive_win.py"))
	if err != nil || string(data) != "print('ok')\n" {
		t.Fatalf("extracted file mismatch: %v / %q", err, string(data))
	}
}

func TestExtractZipRejectsZipSlip(t *testing.T) {
	evil := makeZip(t, map[string]string{
		"MiniSkydive-Windows/../../evil.bat": "del *.*",
	})
	dest := t.TempDir()
	if _, err := ExtractZipSafely(evil, dest, "MiniSkydive-Windows/"); err == nil {
		t.Fatal("expected zip-slip path traversal to be rejected")
	}
}

func TestWaitForHealthPollsUntilReady(t *testing.T) {
	var hits atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		if hits.Add(1) < 3 {
			w.WriteHeader(http.StatusServiceUnavailable)
			return
		}
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte(`{"state":"idle"}`))
	}))
	defer srv.Close()

	if !WaitForHealth(srv.URL+"/health", 2*time.Second, 20*time.Millisecond) {
		t.Fatal("expected WaitForHealth to succeed once server returns 200")
	}
	if hits.Load() < 3 {
		t.Fatalf("expected at least 3 polls, got %d", hits.Load())
	}
}

func TestBuildBrainAndClientArgs(t *testing.T) {
	bArgs := BuildBrainArgs(`C:\MiniSkydive`, "android", 8790)
	if len(bArgs) != 12 || bArgs[6] != "android" || bArgs[11] != "8790" {
		t.Fatalf("unexpected brain args: %#v", bArgs)
	}
	cArgsShared := BuildClientArgs(`C:\MiniSkydive`, 8790, false)
	if len(cArgsShared) != 3 || cArgsShared[2] != "ws://127.0.0.1:8790/v1/session" {
		t.Fatalf("unexpected shared client args: %#v", cArgsShared)
	}
	cArgsOwned := BuildClientArgs(`C:\MiniSkydive`, 8790, true)
	if len(cArgsOwned) != 4 || cArgsOwned[3] != "--owns-backend" {
		t.Fatalf("unexpected owned client args: %#v", cArgsOwned)
	}
}

func TestWaitForHealthTimeoutReturnsFalseAndReadLogTail(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusServiceUnavailable)
	}))
	defer srv.Close()

	if WaitForHealth(srv.URL+"/health", 80*time.Millisecond, 20*time.Millisecond) {
		t.Fatal("expected WaitForHealth to return false when health stays 503")
	}

	logPath := filepath.Join(t.TempDir(), "brain.log")
	if err := os.WriteFile(logPath, []byte("header\nImportError: boom\n"), 0o644); err != nil {
		t.Fatalf("write log: %v", err)
	}
	tail := ReadLogTail(logPath, 20)
	if tail != "ImportError: boom" {
		t.Fatalf("unexpected log tail: %q", tail)
	}
}
