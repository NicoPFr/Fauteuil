//go:build !darwin || !cgo

package packaging

import (
	"errors"
	"os"
)

func renameBundle(source, destination string, replace bool) error {
	if replace {
		return errors.New("le remplacement atomique de Fauteuil exige un outil de build macOS compilé avec cgo")
	}
	return os.Rename(source, destination)
}
