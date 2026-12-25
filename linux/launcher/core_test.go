package linuxlauncher

import (
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestBuildBrainAndClientArgsLinux(t *testing.T) {
	b := BuildBrainArgs("/opt/MiniSkydive", "linux", 8790)
	if len(b) != 12 || b[6] != "linux" || b[11] != "8790" {
		t.Fatalf("unexpected Linux brain args: %#v", b)
	}
	cShared := BuildClientArgs("/opt/MiniSkydive", 8790, false)
	if len(cShared) != 3 || cShared[2] != "ws://127.0.0.1:8790/v1/session" {
		t.Fatalf("unexpected shared client args: %#v", cShared)
	}
	cOwned := BuildClientArgs("/opt/MiniSkydive", 8790, true)
	if len(cOwned) != 4 || cOwned[3] != "--owns-backend" {
		t.Fatalf("unexpected owned client args: %#v", cOwned)
	}
}

func TestWaitForHealthAndLogTailLinux(t *testing.T) {
	okSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusOK)
	}))
	defer okSrv.Close()
	if !WaitForHealth(okSrv.URL+"/health", time.Second, 20*time.Millisecond) {
		t.Fatal("expected WaitForHealth true on 200")
	}

	logPath := filepath.Join(t.TempDir(), "brain.log")
	_ = os.WriteFile(logPath, []byte("booting...\nRuntimeError: bind failed\n"), 0o644)
	if got := ReadLogTail(logPath, 28); got != "RuntimeError: bind failed" {
		t.Fatalf("unexpected tail: %q", got)
	}
}
