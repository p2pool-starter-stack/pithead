//go:build parity

package config

import (
	"bytes"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
)

func repositoryRoot(t *testing.T) string {
	t.Helper()
	root, err := filepath.Abs(filepath.Join("..", "..", ".."))
	if err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(root, "pithead")); err != nil {
		t.Fatalf("the generated pithead is missing; run make pithead first: %v", err)
	}
	return root
}

func oracle(t *testing.T, mode string, stdin []byte, environment ...string) []byte {
	t.Helper()
	root := repositoryRoot(t)
	command := exec.Command("bash", filepath.Join(root, "tests", "go-parity", "env_oracle.sh"), mode)
	command.Env = append(os.Environ(), environment...)
	command.Stdin = bytes.NewReader(stdin)
	var stderr bytes.Buffer
	command.Stderr = &stderr
	output, err := command.Output()
	if err != nil {
		t.Fatalf("oracle %s: %v: %s", mode, err, stderr.String())
	}
	return output
}

var quotingCases = []string{
	"", "plain", "a b", "a-b_c.d/e:f", " leading", "trailing ", " both ", "a #b", "a#b", "#lead", "a  #b",
	"$", "a$b", "$$", "${HOME}", "$(id)", "`id`", `"`, `a"b`, `"a"`, "'", "a'b", "'a'", `\`, `a\b`, `\\`, `\n`, `a\"b`,
	"a\tb", "\ta", "a\t", "a\nb", "a\n", "\n", "a\rb", "a\r", "a\r\n", "a\n\n", "\f", "a\fb", "\fa", "a\f", "a\f#b", "\v", "a\vb", "a\v",
	"café", "日本語", "emoji \U0001F600", "a=b", "KEY=value", "a:b/c", "# comment", "a;b|c&d", "*", "~", "a\\\nb",
	strings.Repeat("x", 4096), strings.Repeat("$", 300), `mix "q" 'r' $s \t #u` + "\t\n\r",
}

func TestParityEnvQuotingMatchesBash(t *testing.T) {
	var stdin bytes.Buffer
	var pairs []EnvPair
	for index, value := range quotingCases {
		key := "CASE_" + strconv.Itoa(index)
		pairs = append(pairs, EnvPair{Key: key, Value: value})
		stdin.WriteString(key + "\x00" + value + "\x00")
	}
	want := oracle(t, "env", stdin.Bytes(), "LC_ALL=C.UTF-8")
	got, err := RenderEnv(pairs)
	if err != nil {
		t.Fatalf("RenderEnv() declined a supported case set: %v", err)
	}
	if !bytes.Equal(got, want) {
		gotLines := strings.Split(string(got), "\n")
		wantLines := strings.Split(string(want), "\n")
		for index := range gotLines {
			if index >= len(wantLines) || gotLines[index] != wantLines[index] {
				t.Fatalf("Go and Bash differ near case %d:\nGo:   %q\nBash: %q", index, gotLines[index], wantLines[min(index, len(wantLines)-1)])
			}
		}
		t.Fatalf("Go and Bash differ in length: %d versus %d", len(got), len(want))
	}
}

func TestParityEnvEachCaseAlone(t *testing.T) {
	for index, value := range quotingCases {
		stdin := "ONE\x00" + value + "\x00"
		want := oracle(t, "env", []byte(stdin), "LC_ALL=C")
		got, err := RenderEnv([]EnvPair{{Key: "ONE", Value: value}})
		if err != nil || !bytes.Equal(got, want) {
			t.Fatalf("case %d (%q): Go = %q, %v; Bash = %q", index, value, got, err, want)
		}
	}
}

func TestParityEnvUnsupportedInputDeclines(t *testing.T) {
	for _, value := range []string{"a\u00a0b", "a\u2003b", "a\u0085b", "a\u200eb", "\xff", "a\x00b"} {
		if _, err := RenderEnv([]EnvPair{{Key: "ONE", Value: value}}); !errors.Is(err, ErrUnsupportedEnv) {
			t.Fatalf("RenderEnv(%q) = %v; want the unsupported decline", value, err)
		}
	}
	if _, err := RenderEnv([]EnvPair{{Key: "ONE", Value: "a"}, {Key: "ONE", Value: "b"}}); !errors.Is(err, ErrUnsupportedEnv) {
		t.Fatalf("duplicate keys = %v; want the unsupported decline", err)
	}
}

type composeCase struct {
	name     string
	file     *string
	override *string
}

func text(value string) *string { return &value }

var composeCases = []composeCase{
	{"missing file", nil, nil},
	{"empty file", text(""), nil},
	{"other keys only", text("A=1\nB=2\n"), nil},
	{"plain assignment", text("COMPOSE_PROJECT_NAME=lab\n"), nil},
	{"no trailing newline", text("COMPOSE_PROJECT_NAME=lab"), nil},
	{"double quoted", text("COMPOSE_PROJECT_NAME=\"lab-1\"\n"), nil},
	{"single quoted", text("COMPOSE_PROJECT_NAME='lab_1'\n"), nil},
	{"one quote only", text("COMPOSE_PROJECT_NAME=\"lab\n"), nil},
	{"empty value", text("COMPOSE_PROJECT_NAME=\n"), nil},
	{"empty quoted value", text("COMPOSE_PROJECT_NAME=\"\"\n"), nil},
	{"two assignments", text("COMPOSE_PROJECT_NAME=a\nCOMPOSE_PROJECT_NAME=b\n"), nil},
	{"export prefix", text("export COMPOSE_PROJECT_NAME=lab\n"), nil},
	{"export without space", text("exportCOMPOSE_PROJECT_NAME=lab\n"), nil},
	{"leading space", text("  COMPOSE_PROJECT_NAME=lab\n"), nil},
	{"leading tab", text("\tCOMPOSE_PROJECT_NAME=lab\n"), nil},
	{"spaced equals", text("COMPOSE_PROJECT_NAME = lab\n"), nil},
	{"bare name", text("COMPOSE_PROJECT_NAME\n"), nil},
	{"longer name", text("COMPOSE_PROJECT_NAME_X=lab\nA=1\n"), nil},
	{"prefix name", text("XCOMPOSE_PROJECT_NAME=lab\n"), nil},
	{"commented", text("# COMPOSE_PROJECT_NAME=lab\n"), nil},
	{"carriage return", text("COMPOSE_PROJECT_NAME=lab\r\n"), nil},
	{"uppercase", text("COMPOSE_PROJECT_NAME=Lab\n"), nil},
	{"leading dash", text("COMPOSE_PROJECT_NAME=-lab\n"), nil},
	{"leading underscore", text("COMPOSE_PROJECT_NAME=_lab\n"), nil},
	{"digit first", text("COMPOSE_PROJECT_NAME=1lab\n"), nil},
	{"dot inside", text("COMPOSE_PROJECT_NAME=l.ab\n"), nil},
	{"space inside", text("COMPOSE_PROJECT_NAME=l ab\n"), nil},
	{"dollar", text("COMPOSE_PROJECT_NAME=$lab\n"), nil},
	{"between other lines", text("A=1\nCOMPOSE_PROJECT_NAME=mid\nB=2\n"), nil},
	{"override wins over file", text("COMPOSE_PROJECT_NAME=lab\n"), text("other")},
	{"override with bad file", text("COMPOSE_PROJECT_NAME=a\nCOMPOSE_PROJECT_NAME=b\n"), text("ok")},
	{"override only", nil, text("override-1")},
	{"empty override", text("COMPOSE_PROJECT_NAME=lab\n"), text("")},
	{"bad override", nil, text("Bad Name")},
	{"quoted override is literal", nil, text("\"lab\"")},
}

func TestParityComposeProjectMatchesBash(t *testing.T) {
	for _, test := range composeCases {
		t.Run(test.name, func(t *testing.T) {
			scratch := t.TempDir()
			environment := []string{"ORACLE_SCRATCH=" + scratch, "LC_ALL=C"}
			if test.file != nil {
				path := filepath.Join(scratch, "file.env")
				if err := os.WriteFile(path, []byte(*test.file), 0o600); err != nil {
					t.Fatal(err)
				}
				environment = append(environment, "ORACLE_FILE="+path)
			}
			if test.override != nil {
				environment = append(environment, "ORACLE_OVERRIDE="+*test.override)
			}
			fields := bytes.Split(oracle(t, "compose", nil, environment...), []byte{0})
			if len(fields) != 4 {
				t.Fatalf("oracle answered %q", fields)
			}
			raw := []byte{}
			if test.file != nil {
				raw = []byte(*test.file)
			}
			override := ""
			if test.override != nil {
				override = *test.override
			}
			project, warning, valid := ComposeProjectName(raw, test.file != nil, test.override != nil, override)
			wantRC := "0"
			if !valid {
				wantRC = "1"
			}
			if string(fields[1]) != wantRC {
				t.Fatalf("Bash status %s; Go valid=%v", fields[1], valid)
			}
			if string(fields[0]) != project {
				t.Fatalf("Bash project %q; Go %q", fields[0], project)
			}
			if !valid && !strings.Contains(string(fields[2]), warning) {
				t.Fatalf("Bash warning %q does not carry Go warning %q", fields[2], warning)
			}
		})
	}
}
