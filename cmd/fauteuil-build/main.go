// Command fauteuil-build assembles the native, compiled-only macOS application.
package main

import (
	"context"
	"flag"
	"fmt"
	"os"
	"os/signal"

	"github.com/NicoPFr/Fauteuil/internal/packaging"
)

func main() {
	if len(os.Args) > 1 && os.Args[1] == "copy-oauth" {
		if len(os.Args) != 4 {
			fmt.Fprintln(os.Stderr, "usage: fauteuil-build copy-oauth source.json destination.json")
			os.Exit(2)
		}
		if err := packaging.CopyDesktopOAuth(os.Args[2], os.Args[3]); err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
		return
	}

	var options packaging.Options
	flag.StringVar(&options.Project, "project", ".", "dossier des sources Fauteuil")
	flag.StringVar(&options.Output, "output", "build/Fauteuil.app", "emplacement du bundle")
	flag.StringVar(&options.Architecture, "arch", "native", "native, arm64, x86_64 ou universal")
	flag.StringVar(&options.Runtime, "ffmpeg-runtime", "", "racine des outils FFmpeg par architecture")
	flag.StringVar(&options.OAuth, "google-oauth", os.Getenv("FAUTEUIL_GOOGLE_OAUTH_FILE"), "client OAuth Google de type Desktop")
	flag.Parse()
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt)
	defer stop()
	if err := packaging.Build(ctx, options); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	fmt.Println(options.Output)
}
