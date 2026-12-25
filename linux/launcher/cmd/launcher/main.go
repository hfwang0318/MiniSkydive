package main

import (
	"flag"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"

	"miniskydive/linuxlauncher"
)

func notifyError(msg string) {
	fmt.Fprintln(os.Stderr, "[MiniSkydive ERROR]", msg)
	if zenity, err := exec.LookPath("zenity"); err == nil {
		_ = exec.Command(zenity, "--error", "--title=MiniSkydive", "--width=480", "--text="+msg).Run()
		return
	}
	if notify, err := exec.LookPath("notify-send"); err == nil {
		_ = exec.Command(notify, "-u", "critical", "MiniSkydive Startup Failed", msg).Run()
	}
}

func main() {
	phone := flag.Bool("phone", false, "Launch MiniSkydive in Android Phone (ADB) control mode")
	port := flag.Int("port", linuxlauncher.DefaultPort, "Local brain HTTP/WebSocket port")
	flag.Parse()

	exe, err := os.Executable()
	if err != nil {
		notifyError(err.Error())
		os.Exit(1)
	}
	resolvedExe, err := filepath.EvalSymlinks(exe)
	if err == nil {
		exe = resolvedExe
	}
	rootDir := filepath.Dir(exe)
	if err := linuxlauncher.LaunchApp(rootDir, *phone, *port); err != nil {
		notifyError(err.Error())
		os.Exit(1)
	}
}
