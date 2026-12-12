package cli

import (
	"bytes"
	"errors"
	"strings"
	"testing"
)

func exitCode(t *testing.T, err error) int {
	t.Helper()
	var exitError *ExitError
	if !errors.As(err, &exitError) {
		t.Fatalf("error = %v; want an ExitError", err)
	}
	return exitError.Code
}

func TestHelperDeclinesUnknownNames(t *testing.T) {
	for _, name := range []string{"unknown", "config-env-write", "CONFIG-ENV"} {
		var output bytes.Buffer
		err := Helper(name, nil, strings.NewReader(""), &output)
		if exitCode(t, err) != 125 || output.Len() != 0 {
			t.Fatalf("Helper(%q) = %v with %q; want 125 and no output", name, err, output.String())
		}
	}
}

func TestFallbackEnvForcesBashAndDropsReference(t *testing.T) {
	got := fallbackEnv([]string{"A=1", "PITHEAD_IMPL=env-render", "PITHEAD_GO_REFERENCE=/x/pithead", "PITHEAD_IMPL_LAUNCHED=1"})
	want := []string{"A=1", "PITHEAD_IMPL_LAUNCHED=1", "PITHEAD_IMPL=bash"}
	if strings.Join(got, "\n") != strings.Join(want, "\n") {
		t.Fatalf("fallbackEnv() = %q; want %q", got, want)
	}
}
