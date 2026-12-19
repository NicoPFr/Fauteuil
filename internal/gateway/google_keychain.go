package gateway

import "errors"

const (
	keychainService    = "io.github.nicopfr.fauteuil."
	googleClientSecret = "google-client-secret"
	googleRefreshToken = "google-refresh"
)

var errKeychain = errors.New("le Trousseau macOS n’est pas accessible")

// Each implementation distinguishes an absent item from denied access.
type googleSecrets interface {
	get(name string) (string, error)
	put(name, value string) error
	remove(name string) error
}

func restoreSecret(store googleSecrets, name, previous string) error {
	if previous == "" {
		return store.remove(name)
	}
	return store.put(name, previous)
}
