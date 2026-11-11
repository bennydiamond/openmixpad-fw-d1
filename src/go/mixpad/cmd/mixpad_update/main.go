package main

import (
	"flag"
	"fmt"
	"log"
	"os"
	"strings"

	"mixpad/internal/buildinfo"
	"mixpad/internal/logx"
	"mixpad/internal/updatepkg"
)

const defaultPublicKey = "/oem/update-ed25519.pub"

func main() {
	buildinfo.ExitIfVersionRequested()
	logger := logx.New("mixpad_update", false)
	if err := run(os.Args[1:], logger); err != nil {
		if len(os.Args) > 1 && (os.Args[1] == "apply" || os.Args[1] == "install") {
			logger.Printf("error: update command failed: %v", err)
		}
		fmt.Fprintln(os.Stderr, "mixpad_update:", err)
		os.Exit(1)
	}
	if len(os.Args) > 1 && (os.Args[1] == "apply" || os.Args[1] == "install") {
		logger.Printf("notice: update command completed successfully")
	}
}

func run(args []string, logger *log.Logger) error {
	if len(args) == 0 {
		return usage()
	}
	switch args[0] {
	case "component-version":
		flags := flag.NewFlagSet("component-version", flag.ContinueOnError)
		spec := flags.String("spec", "deploy/package.json", "package spec JSON")
		component := flags.String("component", "", "component name")
		gitHash := flags.String("git-hash", "", "Git commit hash for component build provenance")
		dirty := flags.Bool("dirty", false, "mark component versions as built from a dirty working tree")
		if err := flags.Parse(args[1:]); err != nil {
			return err
		}
		if *component == "" {
			return fmt.Errorf("provide a component with --component")
		}
		version, err := updatepkg.ComponentVersion(*spec, *component,
			updatepkg.BuildMetadata{GitHash: *gitHash, Dirty: *dirty})
		if err != nil {
			return err
		}
		fmt.Println(version)
		return nil
	case "version":
		flags := flag.NewFlagSet("version", flag.ContinueOnError)
		component := flags.String("component", "", "installed component name")
		root := flags.String("root", "/", "device filesystem root")
		if err := flags.Parse(args[1:]); err != nil {
			return err
		}
		if *component == "" {
			return fmt.Errorf("provide a component with --component")
		}
		version, err := updatepkg.InstalledComponentVersion(*root, *component)
		if err != nil {
			return err
		}
		fmt.Println(version)
		return nil
	case "keygen":
		flags := flag.NewFlagSet("keygen", flag.ContinueOnError)
		privatePath := flags.String("private", "update-ed25519-private.pem", "output private signing key")
		publicPath := flags.String("public", "update-ed25519.pub", "output public verification key")
		if err := flags.Parse(args[1:]); err != nil {
			return err
		}
		if err := updatepkg.GenerateKeys(*privatePath, *publicPath); err != nil {
			return err
		}
		fmt.Println("Created Ed25519 update signing keys.")
		fmt.Println("Keep the private key offline; provision the public key to the device once.")
		return nil
	case "package":
		flags := flag.NewFlagSet("package", flag.ContinueOnError)
		spec := flags.String("spec", "deploy/package.json", "package spec JSON")
		key := flags.String("key", "", "Ed25519 private key PEM")
		output := flags.String("out", "build/update/mixpad-update.tar.gz", "output archive path")
		version := flags.String("version", "", "package version (overrides spec)")
		components := flags.String("components", "", "comma-separated component names (default: all in spec)")
		gitHash := flags.String("git-hash", "", "Git commit hash for component build provenance")
		dirty := flags.Bool("dirty", false, "mark component versions as built from a dirty working tree")
		if err := flags.Parse(args[1:]); err != nil {
			return err
		}
		var selected []string
		if strings.TrimSpace(*components) != "" {
			selected = strings.Split(*components, ",")
		}
		if err := updatepkg.CreateSelectedPackageWithBuildMetadata(*spec, *key, *output, *version, selected,
			updatepkg.BuildMetadata{GitHash: *gitHash, Dirty: *dirty}); err != nil {
			return err
		}
		if *key == "" {
			fmt.Printf("Created checksum-validated unsigned update package %s\n", *output)
		} else {
			fmt.Printf("Created signed update package %s\n", *output)
		}
		return nil
	case "apply":
		flags := flag.NewFlagSet("apply", flag.ContinueOnError)
		archive := flags.String("package", "", "local signed update archive")
		publicKey := flags.String("public-key", defaultPublicKey, "trusted Ed25519 public key PEM")
		if err := flags.Parse(args[1:]); err != nil {
			return err
		}
		if *archive == "" {
			return fmt.Errorf("provide an archive with --package")
		}
		if err := updatepkg.ApplyPackage(*archive, updatepkg.ApplyOptions{PublicKeyPath: *publicKey, Log: logger}); err != nil {
			return err
		}
		fmt.Println("Update applied successfully.")
		return nil
	case "install":
		flags := flag.NewFlagSet("install", flag.ContinueOnError)
		url := flags.String("url", "", "HTTP(S) URL of a signed update archive")
		version := flags.String("version", "", "expected release version from signed metadata")
		sha256 := flags.String("sha256", "", "expected package SHA-256 from signed release metadata")
		publicKey := flags.String("public-key", defaultPublicKey, "trusted Ed25519 public key PEM")
		if err := flags.Parse(args[1:]); err != nil {
			return err
		}
		if *url == "" {
			return fmt.Errorf("provide a package URL with --url")
		}
		if err := updatepkg.DownloadAndApplyVersionAndHash(*url, *version, *sha256, updatepkg.ApplyOptions{PublicKeyPath: *publicKey, Log: logger}); err != nil {
			return err
		}
		fmt.Println("Update applied successfully.")
		return nil
	case "verify":
		flags := flag.NewFlagSet("verify", flag.ContinueOnError)
		components := flags.String("components", "", "comma-separated installed component names (default: all tracked files)")
		root := flags.String("root", "/", "device filesystem root")
		if err := flags.Parse(args[1:]); err != nil {
			return err
		}
		var selected []string
		if strings.TrimSpace(*components) != "" {
			selected = strings.Split(*components, ",")
		}
		count, err := updatepkg.VerifyInstalled(*root, selected)
		if err != nil {
			return err
		}
		fmt.Printf("Verified %d installed file(s).\n", count)
		return nil
	default:
		return usage()
	}
}

func usage() error {
	return fmt.Errorf("usage: mixpad_update {keygen|package|apply|install|verify|version} [options]")
}
