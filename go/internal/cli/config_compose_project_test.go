package cli

import (
	"bytes"
	"strings"
	"testing"
)

func composeInput(raw, override, mode, rc string, overridePresent bool) string {
	flag := "0"
	if overridePresent {
		flag = "1"
	}
	return raw + "\x00" + flag + "\x00" + override + "\x00" + mode + "\x00" + rc + "\x00"
}

func TestConfigComposeProjectAnswers(t *testing.T) {
	tests := []struct {
		name  string
		input string
		want  string
	}{
		{"missing file defaults", composeInput("", "", "missing", "0", false), "pithead\x00\x000\x00"},
		{"file assignment", composeInput("A=1\nCOMPOSE_PROJECT_NAME=\"lab-1\"\n", "", "file", "0", false), "lab-1\x00\x000\x00"},
		{"override wins", composeInput("", "override_2", "missing", "0", true), "override_2\x00\x000\x00"},
		{"empty override defaults", composeInput("", "", "missing", "0", true), "pithead\x00\x000\x00"},
		{"uppercase refused", composeInput("", "Bad", "missing", "0", true), "\x00COMPOSE_PROJECT_NAME must be a literal lowercase Compose project name.\x001\x00"},
		{"two assignments refused", composeInput("COMPOSE_PROJECT_NAME=a\nCOMPOSE_PROJECT_NAME=b\n", "", "file", "0", false), "\x00Use one literal COMPOSE_PROJECT_NAME assignment in the environment file.\x001\x00"},
	}
	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			var output bytes.Buffer
			if err := configComposeProject(nil, strings.NewReader(test.input), &output); err != nil {
				t.Fatalf("configComposeProject() = %v", err)
			}
			if output.String() != test.want {
				t.Fatalf("output = %q; want %q", output.String(), test.want)
			}
		})
	}
}

func TestConfigComposeProjectDeclinesWithoutOutput(t *testing.T) {
	tests := map[string]string{
		"producer failed":      composeInput("COMPOSE_PROJECT_NAME=a", "", "file", "1", false),
		"unknown mode":         composeInput("", "", "other", "0", false),
		"raw without file":     composeInput("COMPOSE_PROJECT_NAME=a", "", "missing", "0", false),
		"override with file":   composeInput("", "a", "file", "0", true),
		"override text absent": composeInput("", "a", "missing", "0", false),
		"non-ASCII file":       composeInput("COMPOSE_PROJECT_NAME=café\n", "", "file", "0", false),
		"non-ASCII override":   composeInput("", "café", "missing", "0", true),
		"truncated":            "\x000\x00",
		"empty":                "",
	}
	for name, input := range tests {
		t.Run(name, func(t *testing.T) {
			var output bytes.Buffer
			err := configComposeProject(nil, strings.NewReader(input), &output)
			if exitCode(t, err) != 125 || output.Len() != 0 {
				t.Fatalf("configComposeProject() = %v with %q; want 125 and no output", err, output.String())
			}
		})
	}
}
