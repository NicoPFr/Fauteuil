// Command fauteuil-dist checks Fauteuil distribution archives and syncs release SBOMs.
package main

import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/signal"
	"path/filepath"

	"github.com/NicoPFr/Fauteuil/internal/distribution"
)

func main() {
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt)
	defer stop()
	if err := run(ctx, os.Args[1:]); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

func run(ctx context.Context, args []string) error {
	if len(args) == 2 || len(args) == 3 && (args[0] == "verify" || args[0] == "verify-compiled") {
		tag := os.Getenv("RELEASE_TAG")
		switch args[0] {
		case "verify", "verify-compiled":
			var bom string
			if len(args) == 3 {
				bom = args[2]
			}
			verify := distribution.VerifyArchive
			if args[0] == "verify-compiled" {
				if bom == "" {
					return errors.New("verify-compiled exige le SBOM du bundle")
				}
				verify = distribution.VerifyCompiledArchive
			}
			digest, err := verify(args[1], bom, tag)
			if err == nil {
				fmt.Printf("%s vérifié (%s)\n", filepath.Base(args[1]), digest)
			}
			return err
		case "audit-bundle":
			issues, err := distribution.AuditBundle(args[1])
			if err != nil {
				return err
			}
			for i, issue := range issues {
				if i == 30 {
					fmt.Fprintf(os.Stderr, "… %d autres fichiers\n", len(issues)-i)
					break
				}
				fmt.Fprintf(os.Stderr, "%q · %s\n", issue.Path, issue.Reason)
			}
			if len(issues) > 0 {
				return fmt.Errorf("%d incompatibilité(s) avec un bundle compilé", len(issues))
			}
			fmt.Printf("%s conforme au contrôle du bundle compilé\n", filepath.Base(args[1]))
			return nil
		case "dependency-track":
			return distribution.SyncDependencyTrack(ctx, args[1], tag, os.Stdout)
		case "glpi":
			return distribution.SyncGLPI(ctx, args[1], tag, os.Stdout)
		}
	}
	return errors.New("usage : fauteuil-dist verify ARCHIVE [SBOM] | verify-compiled ARCHIVE SBOM | audit-bundle APP_OU_ZIP | dependency-track DOSSIER | glpi DOSSIER")
}
