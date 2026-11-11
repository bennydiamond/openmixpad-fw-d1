package buildinfo

import (
	"fmt"
	"os"
)

var Version = "dev+unknown"

func ExitIfVersionRequested() {
	if len(os.Args) == 2 && os.Args[1] == "--version" {
		fmt.Println(Version)
		os.Exit(0)
	}
}
