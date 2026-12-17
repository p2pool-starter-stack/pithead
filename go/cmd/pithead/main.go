package main

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"

	"github.com/p2pool-starter-stack/pithead/go/internal/cli"
)

func main() {
	if helper := os.Getenv("PITHEAD_GO_HELPER"); helper != "" {
		err := cli.Helper(helper, os.Args[1:], os.Stdin, os.Stdout)
		if err == nil {
			return
		}
		var exitError *cli.ExitError
		if errors.As(err, &exitError) {
			os.Exit(exitError.Code)
		}
		os.Exit(1)
	}
	reference := os.Getenv("PITHEAD_GO_REFERENCE")
	if reference == "" {
		executable, err := os.Executable()
		if err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
		reference = filepath.Join(filepath.Dir(executable), "..", "..", "pithead")
	}
	fmt.Fprintln(os.Stderr, cli.Fallback(reference, os.Args[1:]))
	os.Exit(1)
}
