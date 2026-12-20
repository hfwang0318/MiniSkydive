package main

import (
	"flag"
	"os"
	"os/exec"
	"path/filepath"
	"strings"

	"miniskydive/launcher"
)

func showWindowsError(msg string) {
	safe := strings.ReplaceAll(strings.ReplaceAll(msg, "\r", " "), "\n", " ")
	safe = strings.ReplaceAll(safe, "'", "''")
	ps := `Add-Type -AssemblyName System.Windows.Forms; [System.Windows.Forms.MessageBox]::Show('` + safe + `', 'MiniSkydive', 'OK', 'Error')`
	_ = exec.Command("powershell.exe", "-NoProfile", "-WindowStyle", "Hidden", "-Command", ps).Run()
}

func main() {
	phone := flag.Bool("phone", false, "Start MiniSkydive targeting Android Phone over ADB")
	port := flag.Int("port", launcher.DefaultPort, "Local MiniSkydive brain port")
	flag.Parse()

	exePath, err := os.Executable()
	if err != nil {
		showWindowsError("Unable to locate MiniSkydive executable path.")
		os.Exit(1)
	}
	rootDir := filepath.Dir(exePath)
	if err := launcher.LaunchApp(rootDir, *phone, *port); err != nil {
		showWindowsError("MiniSkydive launch error: " + err.Error())
		os.Exit(1)
	}
}
