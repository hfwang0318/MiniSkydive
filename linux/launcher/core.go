package linuxlauncher

import (
	"bytes"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"
)

const DefaultPort = 8790

// WaitForHealth polls healthURL until HTTP 200 is returned or timeout expires.
func WaitForHealth(healthURL string, timeout time.Duration, interval time.Duration) bool {
	client := &http.Client{
		Timeout:   900 * time.Millisecond,
		Transport: &http.Transport{Proxy: nil},
	}
	deadline := time.Now().Add(timeout)
	for {
		resp, err := client.Get(healthURL)
		if err == nil {
			_ = resp.Body.Close()
			if resp.StatusCode == http.StatusOK {
				return true
			}
		}
		if time.Now().After(deadline) {
			return false
		}
		time.Sleep(interval)
	}
}

func BuildBrainArgs(rootDir string, target string, port int) []string {
	if target == "" {
		target = "linux"
	}
	return []string{
		"-m", "skydive_agent.cli", "serve",
		"--config", filepath.Join(rootDir, "config.toml"),
		"--target", target,
		"--live",
		"--host", "127.0.0.1",
		"--port", fmt.Sprintf("%d", port),
	}
}

func BuildClientArgs(rootDir string, port int, ownsBackend bool) []string {
	args := []string{
		filepath.Join(rootDir, "linux", "miniskydive_linux.py"),
		"--url", fmt.Sprintf("ws://127.0.0.1:%d/v1/session", port),
	}
	if ownsBackend {
		args = append(args, "--owns-backend")
	}
	return args
}

func ReadLogTail(logPath string, maxBytes int) string {
	if maxBytes <= 0 {
		maxBytes = 600
	}
	f, err := os.Open(logPath)
	if err != nil {
		return ""
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil || !info.Mode().IsRegular() || info.Size() == 0 {
		return ""
	}
	return readLogTail(f, info.Size(), maxBytes)
}

func readLogTail(r io.ReaderAt, size int64, maxBytes int) string {
	// Allow for trailing whitespace and the line boundary before the tail,
	// without scanning arbitrarily far back through a large log.
	const lookback = 4096
	tailStart := max(int64(0), size-int64(maxBytes))
	offset := max(int64(0), tailStart-lookback)
	data := make([]byte, size-offset)
	n, err := r.ReadAt(data, offset)
	// The log may have been truncated since Stat.
	if err != nil && err != io.EOF {
		return ""
	}
	trimmed := bytes.TrimSpace(data[:n])
	if len(trimmed) > maxBytes {
		sub := trimmed[len(trimmed)-maxBytes:]
		if idx := bytes.IndexByte(sub, '\n'); idx >= 0 && idx+1 < len(sub) {
			sub = sub[idx+1:]
		}
		trimmed = sub
	}
	return strings.TrimSpace(string(trimmed))
}

func LaunchApp(rootDir string, phoneMode bool, port int) error {
	readyStamp := filepath.Join(rootDir, ".venv", ".miniskydive_linux_ready")
	py := filepath.Join(rootDir, ".venv", "bin", "python")

	if _, err := os.Stat(readyStamp); err != nil || !fileExists(py) {
		bootstrap := filepath.Join(rootDir, "runtime", "bootstrap.sh")
		cmd := exec.Command("/bin/bash", bootstrap)
		cmd.Dir = rootDir
		cmd.Stdout = os.Stdout
		cmd.Stderr = os.Stderr
		if err := cmd.Run(); err != nil {
			return fmt.Errorf("first-launch Linux runtime setup failed: %w", err)
		}
	}

	logDir := filepath.Join(rootDir, "runs")
	_ = os.MkdirAll(logDir, 0o755)
	brainLogPath := filepath.Join(logDir, "brain.log")

	target := "linux"
	if phoneMode {
		target = "android"
	}
	healthURL := fmt.Sprintf("http://127.0.0.1:%d/health", port)
	pyEnv := append(os.Environ(), "PYTHONUTF8=1", "PYTHONIOENCODING=utf-8", "PYTHONUNBUFFERED=1")
	ownsBackend := false
	if !WaitForHealth(healthURL, 500*time.Millisecond, 100*time.Millisecond) {
		brainCmd := exec.Command(py, BuildBrainArgs(rootDir, target, port)...)
		brainCmd.Dir = rootDir
		brainCmd.Env = pyEnv
		var lf *os.File
		if f, err := os.OpenFile(brainLogPath, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o644); err == nil {
			lf = f
			brainCmd.Stdout = lf
			brainCmd.Stderr = lf
		}
		if err := brainCmd.Start(); err != nil {
			if lf != nil {
				_ = lf.Close()
			}
			return fmt.Errorf("failed to start MiniSkydive brain: %w", err)
		}
		if lf != nil {
			_ = lf.Close()
		}
		if !WaitForHealth(healthURL, 30*time.Second, 250*time.Millisecond) {
			if brainCmd.Process != nil {
				_ = brainCmd.Process.Kill()
			}
			tail := ReadLogTail(brainLogPath, 600)
			if tail != "" {
				return fmt.Errorf("MiniSkydive local runtime did not become ready on 127.0.0.1:%d within 30s.\n\nRecent brain.log:\n%s", port, tail)
			}
			return fmt.Errorf("MiniSkydive local runtime did not become ready on 127.0.0.1:%d within 30s (check %s)", port, brainLogPath)
		}
		ownsBackend = true
	}

	if phoneMode {
		if xdgOpen, err := exec.LookPath("xdg-open"); err == nil {
			_ = exec.Command(xdgOpen, fmt.Sprintf("http://127.0.0.1:%d/phone", port)).Start()
		}
	}

	clientCmd := exec.Command(py, BuildClientArgs(rootDir, port, ownsBackend && !phoneMode)...)
	clientCmd.Dir = rootDir
	clientCmd.Env = pyEnv
	if cf, err := os.OpenFile(filepath.Join(logDir, "client.log"), os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o644); err == nil {
		clientCmd.Stdout = cf
		clientCmd.Stderr = cf
		defer cf.Close()
	}
	return clientCmd.Start()
}

func fileExists(p string) bool {
	st, err := os.Stat(p)
	return err == nil && !st.IsDir()
}
