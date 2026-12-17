package cli

import (
	"os"
	"os/exec"
	"strings"
	"syscall"
)

func Fallback(reference string, args []string) error {
	bash, err := exec.LookPath("bash")
	if err != nil {
		return err
	}
	return syscall.Exec(bash, append([]string{"bash", reference}, args...), fallbackEnv(os.Environ()))
}

func fallbackEnv(env []string) []string {
	filtered := make([]string, 0, len(env)+1)
	for _, entry := range env {
		if !strings.HasPrefix(entry, "PITHEAD_IMPL=") && !strings.HasPrefix(entry, "PITHEAD_GO_REFERENCE=") {
			filtered = append(filtered, entry)
		}
	}
	return append(filtered, "PITHEAD_IMPL=bash")
}
