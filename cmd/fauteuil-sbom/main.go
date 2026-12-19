package main

import (
	"context"
	"fmt"
	"os"

	"github.com/NicoPFr/Fauteuil/internal/bom"
)

func main() {
	if len(os.Args) != 3 {
		fmt.Fprintln(os.Stderr, "Usage: fauteuil-sbom APP_OR_ZIP OUTPUT.json")
		os.Exit(2)
	}
	if err := bom.Write(context.Background(), os.Args[1], os.Args[2]); err != nil {
		fmt.Fprintln(os.Stderr, "fauteuil-sbom:", err)
		os.Exit(1)
	}
}
