package main

import (
	"flag"
	"fmt"
	"os"
	"strings"

	"mixpad/internal/updatepkg"
)

const defaultPublicKey = "/oem/update-ed25519.pub"

func main() {
	if err := run(os.Args[1:]); err != nil {
		fmt.Fprintln(os.Stderr, "mixpad_update:", err)
		os.Exit(1)
	}
}

func run(args []string) error {
	if len(args) == 0 {
		return usage()
	}
	switch args[0] {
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
		if err := flags.Parse(args[1:]); err != nil {
			return err
		}
		var selected []string
		if strings.TrimSpace(*components) != "" {
			selected = strings.Split(*components, ",")
		}
		if err := updatepkg.CreateSelectedPackage(*spec, *key, *output, *version, selected); err != nil {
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
		if err := updatepkg.ApplyPackage(*archive, updatepkg.ApplyOptions{PublicKeyPath: *publicKey}); err != nil {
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
		if err := updatepkg.DownloadAndApplyVersionAndHash(*url, *version, *sha256, updatepkg.ApplyOptions{PublicKeyPath: *publicKey}); err != nil {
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
	return fmt.Errorf("usage: mixpad_update {keygen|package|apply|install|verify} [options]")
}
