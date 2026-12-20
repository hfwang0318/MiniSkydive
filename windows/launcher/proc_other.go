//go:build !windows

package launcher

import "os/exec"

func ConfigureBackgroundProcess(_ *exec.Cmd) {}
