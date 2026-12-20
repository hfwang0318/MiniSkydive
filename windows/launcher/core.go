package launcher

import (
	"archive/zip"
	"bytes"
	"errors"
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

// ExtractZipSafely extracts zipBytes into destDir, stripping an optional single top-level prefix
// ("MiniSkydive-Windows/") and rejecting any zip-slip path traversal entries.
func ExtractZipSafely(zipBytes []byte, destDir string, stripPrefix string) (int, error) {
	if len(zipBytes) == 0 {
		return 0, errors.New("empty zip payload")
	}
	zr, err := zip.NewReader(bytes.NewReader(zipBytes), int64(len(zipBytes)))
	if err != nil {
		return 0, fmt.Errorf("invalid zip archive: %w", err)
	}
	cleanDest, err := filepath.Abs(destDir)
	if err != nil {
		return 0, err
	}
	if err := os.MkdirAll(cleanDest, 0o755); err != nil {
		return 0, err
	}

	written := 0
	for _, f := range zr.File {
		rel := filepath.ToSlash(f.Name)
		if stripPrefix != "" && strings.HasPrefix(rel, stripPrefix) {
			rel = strings.TrimPrefix(rel, stripPrefix)
		}
		rel = strings.TrimPrefix(rel, "/")
		if rel == "" {
			continue
		}
		if strings.Contains(rel, "..") {
			return written, fmt.Errorf("unsafe zip entry rejected: %s", f.Name)
		}
		outPath := filepath.Join(cleanDest, filepath.FromSlash(rel))
		absOut, err := filepath.Abs(outPath)
		if err != nil {
			return written, err
		}
		relCheck, err := filepath.Rel(cleanDest, absOut)
		if err != nil || strings.HasPrefix(relCheck, "..") {
			return written, fmt.Errorf("zip-slip entry rejected: %s", f.Name)
		}
		if f.FileInfo().IsDir() {
			if err := os.MkdirAll(absOut, 0o755); err != nil {
				return written, err
			}
			continue
		}
		if err := os.MkdirAll(filepath.Dir(absOut), 0o755); err != nil {
			return written, err
		}
		rc, err := f.Open()
		if err != nil {
			return written, err
		}
		outFile, err := os.OpenFile(absOut, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0o755)
		if err != nil {
			rc.Close()
			return written, err
		}
		_, copyErr := io.Copy(outFile, rc)
		closeErr := outFile.Close()
		rc.Close()
		if copyErr != nil {
			return written, copyErr
		}
		if closeErr != nil {
			return written, closeErr
		}
		written++
	}
	return written, nil
}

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

// BuildBrainArgs constructs the CLI arguments for `skydive_agent.cli serve`.
func BuildBrainArgs(rootDir string, target string, port int) []string {
	if target == "" {
		target = "windows"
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

// BuildClientArgs constructs the CLI arguments for `windows/miniskydive_win.py`.
func BuildClientArgs(rootDir string, port int, ownsBackend bool) []string {
	args := []string{
		filepath.Join(rootDir, "windows", "miniskydive_win.py"),
		"--url", fmt.Sprintf("ws://127.0.0.1:%d/v1/session", port),
	}
	if ownsBackend {
		args = append(args, "--owns-backend")
	}
	return args
}

// ReadLogTail returns up to the last maxBytes of a log file aligned to a clean line boundary.
func ReadLogTail(logPath string, maxBytes int) string {
	if maxBytes <= 0 {
		maxBytes = 600
	}
	data, err := os.ReadFile(logPath)
	if err != nil || len(data) == 0 {
		return ""
	}
	trimmed := bytes.TrimSpace(data)
	if len(trimmed) > maxBytes {
		sub := trimmed[len(trimmed)-maxBytes:]
		if idx := bytes.IndexByte(sub, '\n'); idx >= 0 && idx+1 < len(sub) {
			sub = sub[idx+1:]
		}
		trimmed = sub
	}
	return strings.TrimSpace(string(trimmed))
}

// ResolveInstallDir chooses `%LOCALAPPDATA%\Programs\MiniSkydive` on Windows.
func ResolveInstallDir() (string, error) {
	if override := strings.TrimSpace(os.Getenv("MINISKYDIVE_INSTALL_DIR")); override != "" {
		return override, nil
	}
	if localAppData := strings.TrimSpace(os.Getenv("LOCALAPPDATA")); localAppData != "" {
		return filepath.Join(localAppData, "Programs", "MiniSkydive"), nil
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(home, "AppData", "Local", "Programs", "MiniSkydive"), nil
}

// LaunchApp boots first-time setup if needed, ensures the local brain server is running,
// and launches the MiniSkydive Windows Floating Bar & Overlay.
func LaunchApp(rootDir string, phoneMode bool, port int) error {
	readyStamp := filepath.Join(rootDir, ".venv", ".miniskydive_win_ready")
	pyw := filepath.Join(rootDir, ".venv", "Scripts", "pythonw.exe")
	py := filepath.Join(rootDir, ".venv", "Scripts", "python.exe")

	if _, err := os.Stat(readyStamp); err != nil || !fileExists(py) {
		bootstrap := filepath.Join(rootDir, "runtime", "bootstrap.ps1")
		cmd := exec.Command("powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", bootstrap)
		cmd.Dir = rootDir
		if err := cmd.Run(); err != nil {
			return fmt.Errorf("first-launch runtime setup failed: %w", err)
		}
	}

	// Prefer python.exe launched with CREATE_NO_WINDOW (zero console flash AND valid log streams;
	// pythonw.exe leaves sys.stdout/sys.stderr detached on Windows which can break uvicorn/logging).
	pythonBin := py
	if !fileExists(pythonBin) {
		pythonBin = pyw
	}
	logDir := filepath.Join(rootDir, "runs")
	_ = os.MkdirAll(logDir, 0o755)

	target := "windows"
	if phoneMode {
		target = "android"
	}
	healthURL := fmt.Sprintf("http://127.0.0.1:%d/health", port)
	pyEnv := append(os.Environ(), "PYTHONUTF8=1", "PYTHONIOENCODING=utf-8", "PYTHONUNBUFFERED=1")
	brainLogPath := filepath.Join(logDir, "brain.log")
	ownsBackend := false
	if !WaitForHealth(healthURL, 500*time.Millisecond, 100*time.Millisecond) {
		brainCmd := exec.Command(pythonBin, BuildBrainArgs(rootDir, target, port)...)
		brainCmd.Dir = rootDir
		brainCmd.Env = pyEnv
		var lf *os.File
		if f, err := os.OpenFile(brainLogPath, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o644); err == nil {
			lf = f
			brainCmd.Stdout = lf
			brainCmd.Stderr = lf
		}
		ConfigureBackgroundProcess(brainCmd)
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
		openCmd := exec.Command("cmd.exe", "/c", "start", "", fmt.Sprintf("http://127.0.0.1:%d/phone", port))
		ConfigureBackgroundProcess(openCmd)
		_ = openCmd.Start()
	}

	clientCmd := exec.Command(pythonBin, BuildClientArgs(rootDir, port, ownsBackend && !phoneMode)...)
	clientCmd.Dir = rootDir
	clientCmd.Env = pyEnv
	var cf *os.File
	if f, err := os.OpenFile(filepath.Join(logDir, "client.log"), os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o644); err == nil {
		cf = f
		clientCmd.Stdout = cf
		clientCmd.Stderr = cf
	}
	ConfigureBackgroundProcess(clientCmd)
	err := clientCmd.Start()
	if cf != nil {
		_ = cf.Close()
	}
	return err
}

func fileExists(p string) bool {
	st, err := os.Stat(p)
	return err == nil && !st.IsDir()
}
