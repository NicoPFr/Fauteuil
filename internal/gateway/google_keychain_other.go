//go:build !darwin || !cgo

package gateway

type systemGoogleSecrets struct{}

func (systemGoogleSecrets) get(string) (string, error) { return "", errKeychain }
func (systemGoogleSecrets) put(string, string) error   { return errKeychain }
func (systemGoogleSecrets) remove(string) error        { return errKeychain }
