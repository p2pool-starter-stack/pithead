package cli

import (
	"bytes"
	"strings"
	"testing"
)

func envInput(rc string, pairs ...string) string {
	return strings.Join(pairs, "\x00") + "\x00\x00" + rc + "\x00"
}

func TestConfigEnvRendersPairsWithTerminalDot(t *testing.T) {
	var output bytes.Buffer
	input := envInput("0", "A", "plain", "B", "$x y ", "C", "")
	if err := configEnv(nil, strings.NewReader(input), &output); err != nil {
		t.Fatalf("configEnv() = %v", err)
	}
	if want := "A=plain\nB=\"$$x y \"\nC=\n."; output.String() != want {
		t.Fatalf("output = %q; want %q", output.String(), want)
	}
}

func TestConfigEnvDeclinesWithoutOutput(t *testing.T) {
	secret := "wallet-secret"
	tests := map[string]string{
		"producer failed":    envInput("1", "A", secret),
		"missing trailer":    "A\x00" + secret + "\x00",
		"empty":              "",
		"only trailer":       "\x00\x000\x00",
		"odd field count":    "A\x00" + secret + "\x00B\x00\x000\x00",
		"duplicate key":      envInput("0", "A", secret, "A", "other"),
		"lowercase key":      envInput("0", "a", secret),
		"invalid UTF-8":      envInput("0", "A", secret+"\xff"),
		"non-ASCII space":    envInput("0", "A", secret+" "),
		"trailing data":      envInput("0", "A", secret) + "extra",
		"non-numeric status": envInput("x", "A", secret),
	}
	for name, input := range tests {
		t.Run(name, func(t *testing.T) {
			var output bytes.Buffer
			err := configEnv(nil, strings.NewReader(input), &output)
			if exitCode(t, err) != 125 || output.Len() != 0 {
				t.Fatalf("configEnv() = %v with %q; want 125 and no output", err, output.String())
			}
		})
	}
}

func TestConfigEnvDeclinesArguments(t *testing.T) {
	var output bytes.Buffer
	err := configEnv([]string{"--x"}, strings.NewReader(envInput("0", "A", "b")), &output)
	if exitCode(t, err) != 125 || output.Len() != 0 {
		t.Fatalf("configEnv(args) = %v with %q; want 125 and no output", err, output.String())
	}
}
