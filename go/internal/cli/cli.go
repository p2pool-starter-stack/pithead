package cli

import (
	"fmt"
	"io"
)

const unsupportedCode = 125

type ExitError struct {
	Code int
}

func (e *ExitError) Error() string {
	return fmt.Sprintf("exit status %d", e.Code)
}

func unsupported() error {
	return &ExitError{Code: unsupportedCode}
}

func Helper(name string, args []string, input io.Reader, output io.Writer) error {
	switch name {
	case "config-env":
		return configEnv(args, input, output)
	case "config-compose-project":
		return configComposeProject(args, input, output)
	}
	return unsupported()
}
