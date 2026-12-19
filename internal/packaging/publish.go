package packaging

import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
)

func publishBundle(ctx context.Context, app, output string) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	info, err := os.Lstat(output)
	if errors.Is(err, os.ErrNotExist) {
		return renameBundle(app, output, false)
	}
	if err != nil {
		return err
	}
	if !info.IsDir() {
		return fmt.Errorf("la destination %q n’est pas une application Fauteuil", output)
	}
	executable, err := os.Lstat(filepath.Join(output, "Contents", "MacOS", "Cinema"))
	if err != nil || !executable.Mode().IsRegular() || executable.Mode().Perm()&0o111 == 0 {
		return fmt.Errorf("la destination %q n’est pas une application Fauteuil", output)
	}
	id, err := exec.CommandContext(ctx, "/usr/libexec/PlistBuddy", "-c", "Print :CFBundleIdentifier",
		filepath.Join(output, "Contents", "Info.plist")).Output()
	if err != nil || strings.TrimSpace(string(id)) != "io.github.nicopfr.fauteuil" {
		return fmt.Errorf("la destination %q n’est pas une application Fauteuil", output)
	}
	// The old bundle moves back into the build stage and is removed with it.
	return renameBundle(app, output, true)
}
